// CoachOrchestratorTests.swift
//
// WP-27 "Tests" line: the orchestrator always includes the suffix
// regardless of tier (asserted on a spy at the factory seam -- see below),
// a snapshot is stored per turn, and escalation is offered exactly on the
// documented triggers.
//
// On the "spy `LanguageModel` conformance" the plan names: the framework
// protocol carries an associated type (`Executor`), so a hand-written test
// double can't conform. The suite instead spies one layer down, at
// `CoachSessionFactory`'s build closure, capturing the `instructions` every
// tier dispatches through -- instructions are the tier-independent carrier
// of the suffix (the factory receives them for any model), so the capture
// asserts exactly what the plan's spy would. All ungated: runs on both
// matrix toolchains with no model.

import CoreModel
import Foundation
import FoundationModels
import SwiftData
import Testing

@testable import CoachKit

/// Recording `CoachSessionFactory` build: captures factory-level
/// instructions per build (the suffix carrier -- distinct from the
/// session-level turn prompts `ScriptedCoachSession.receivedPrompts`
/// records) and answers through the shared scripted double (WP-27 review
/// R2). `@MainActor`-bound (the factory calls it there); the suite is
/// `@MainActor`, so no lock is needed.
@MainActor
final class RecordingBuild {
    var instructions: [String] = []
    var sessions: [ScriptedCoachSession] = []
    var builds: Int { sessions.count }
    var answer: String = "reply"
    var failure: Error?
    /// What every built session's `contextFit` reports (WP-86).
    var fit: ContextFit?
    /// What every built session's `servedModelID()` reports (WP-87).
    var modelID: String?
    /// Whether every built session holds its stream open (WP-100 Stop tests).
    var holdsStream = false

    func factory() -> CoachSessionFactory {
        // The build closure is `@MainActor`-isolated, so `self` (also
        // `@MainActor`) is directly accessible -- no lock, no hopping.
        CoachSessionFactory(build: { _, instructions, _ in
            self.instructions.append(instructions)
            let session = ScriptedCoachSession(chunks: [self.answer])
            session.failure = self.failure
            session.scriptedFit = self.fit
            session.scriptedModelID = self.modelID
            session.holdsStream = self.holdsStream
            self.sessions.append(session)
            return session
        })
    }
}

/// Seeds a profile with bulky fields (~50 tokens each at the
/// bytes/4 estimator) for the trimming true-arm (N4). Ten fields ≈ 500+
/// tokens of trimmable context -- wide enough that a probing budget lands
/// between the prompt-reserve floor (`promptOverBudget`) and the full
/// total (`didTrim`) without hand-computing either.
@MainActor
private func seedBulkyProfile(into container: ModelContainer) throws {
    let context = ModelContext(container)
    context.insert(KnowledgeProfile(sections: (0 ..< 10).map { i in
        field("test.bulky.\(i)", String(repeating: "datum \(i) ", count: 30))
    }))
    try context.save()
}

/// Simulates a key deleted between the gate and the dispatch check
/// (WP-27 review §4): the two guards run synchronously back-to-back, so
/// only a key that vanishes mid-turn -- or a future refactor that
/// decouples the predicates -- reaches the second one.
final class FlakyKey: @unchecked Sendable {
    // `nonisolated(unsafe)`: guarded by `lock` by hand (or immutable),
    // safe under the class's `@unchecked Sendable`.
    private let lock = NSLock()
    nonisolated(unsafe) private var calls = 0
    // Explicitly nonisolated: the test target defaults to MainActor
    // isolation, and the catalog's `hasKey` seam is nonisolated `@Sendable`.
    nonisolated private func hasKey(_: ModelTier) -> Bool {
        lock.withLock {
            calls += 1
            return calls == 1
        }
    }
    // Nonisolated factory: a bare `flaky.hasKey` reference formed in a
    // `@MainActor` context inherits MainActor isolation and won't
    // convert to the catalog's nonisolated `@Sendable` seam.
    nonisolated func check() -> @Sendable (ModelTier) -> Bool {
        { [self] in self.hasKey($0) }
    }
}


/// A consent the test withdraws mid-turn (WP-138 review round 2, F10).
/// Nonisolated like `FlakyKey`: the catalog's `hasConsent` seam is.
final class ConsentSwitch: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var granted = true

    nonisolated func withdraw() {
        lock.withLock { granted = false }
    }

    nonisolated func check() -> @Sendable (ModelTier) -> Bool {
        { [self] _ in lock.withLock { granted } }
    }
}

@Suite("CoachOrchestrator")
@MainActor
struct CoachOrchestratorTests {
    private func makeOrchestrator(
        recording: RecordingBuild = RecordingBuild(),
        catalog: ModelCatalog = ModelCatalog(onDeviceAvailable: { true }),
        // Wired by default: cloud-tier tests exercise gating/escalation,
        // not miswiring (the unwired test below passes `[:]` explicitly).
        providers: [ModelTier: CoachSessionFactory]? = nil
    ) throws -> (CoachOrchestrator, ModelContainer, RecordingBuild) {
        let container = try CoreModel.makeContainer(inMemory: true)
        let factory = recording.factory()
        let orchestrator = CoachOrchestrator(
            prompts: PromptManager(modelContainer: container),
            assembler: ContextAssembler(modelContainer: container),
            sessions: factory,
            providerFactories: providers ?? [.claude: factory, .privateCloudCompute: factory],
            catalog: catalog
        )
        return (orchestrator, container, recording)
    }

    @Test("unwired cloud tier throws instead of answering wrong-provider")
    func unwiredTierThrows() async throws {
        // Finding 2's failure scenario, pinned: a live-but-unwired row must
        // fail loudly, never feed a 32K PCC context to the on-device model.
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: cloudCatalog(),
            providers: [:]
        )
        await #expect {
            try await orchestrator.respond(to: "Hi", tier: .claude)
        } throws: { error in
            guard case .tierUnavailable(let tier, _) = error as? CoachError else { return false }
            return tier == .claude
        }
        #expect(recording.builds == 0)
    }

    @Test("instructions carry the safety suffix on every turn")
    func suffixOnEveryTurn() async throws {
        let (orchestrator, _, recording) = try makeOrchestrator()
        let turn = try await orchestrator.respond(to: "How am I doing?")
        guard case .reply = turn else {
            Issue.record("expected a reply, got \(turn)")
            return
        }
        #expect(recording.builds == 1)
        #expect(recording.instructions.count == 1)
        #expect(recording.instructions[0].hasSuffix("\n\n" + SafetyLayer.text))
    }

    @Test("a snapshot is stored per turn and linked on the result")
    func snapshotStoredPerTurn() async throws {
        let (orchestrator, container, _) = try makeOrchestrator()
        let turn = try await orchestrator.respond(to: "How am I doing?")
        guard case .reply(_, let snapshotID, _) = turn else {
            Issue.record("expected a reply, got \(turn)")
            return
        }
        let context = ModelContext(container)
        let stored = try context.fetch(FetchDescriptor<ContextSnapshot>(
            predicate: #Predicate { $0.id == snapshotID }
        ))
        #expect(stored.count == 1)
    }

    @Test("context-over-budget offers escalation and never dispatches")
    func overBudgetOffersEscalation() async throws {
        let (orchestrator, _, recording) = try makeOrchestrator()
        // A one-token window overflows on the prompt reserve alone, forcing
        // `promptOverBudget` without needing any health data.
        let turn = try await orchestrator.respond(to: "How am I doing?", tokenBudget: 1)
        guard case .escalationOffer(let reason, _) = turn else {
            Issue.record("expected an escalation offer, got \(turn)")
            return
        }
        #expect(reason == .contextOverBudget)
        // Offering IS the turn: no session was built, nothing was generated.
        #expect(recording.builds == 0)
    }

    @Test("explicit deeper-analysis ask offers escalation")
    func deeperAnalysisOffersEscalation() async throws {
        let (orchestrator, _, recording) = try makeOrchestrator()
        let turn = try await orchestrator.respond(to: "Give me a deeper analysis of my week.")
        guard case .escalationOffer(let reason, _) = turn else {
            Issue.record("expected an escalation offer, got \(turn)")
            return
        }
        #expect(reason == .deeperAnalysisRequested)
        #expect(recording.builds == 0)
    }

    @Test("budget overflow dominates a simultaneous deeper ask")
    func overflowDominatesDeeperAsk() async throws {
        let (orchestrator, _, _) = try makeOrchestrator()
        let turn = try await orchestrator.respond(
            to: "Go deeper on my week.",
            tokenBudget: 1
        )
        guard case .escalationOffer(let reason, _) = turn else {
            Issue.record("expected an escalation offer, got \(turn)")
            return
        }
        #expect(reason == .contextOverBudget)
    }

    @Test("deeper-analysis trigger phrases")
    func deeperAnalysisPhrases() {
        for phrase in [
            "a deeper analysis please",
            "GO DEEPER into my sleep",
            "think harder about this",
            "give me a thorough analysis",
        ] {
            #expect(CoachOrchestrator.requestsDeeperAnalysis(phrase), "missed: \(phrase)")
        }
        for plain in ["How am I doing?", "log a run", "deeper"] {
            #expect(!CoachOrchestrator.requestsDeeperAnalysis(plain), "false hit: \(plain)")
        }
        // Near-misses: the trigger is the phrase, not its object. A workout
        // question containing "go deeper" escalates today by design (the
        // user asked for depth); beta tuning (D15.4) may narrow this, and
        // these pins force that change to be deliberate.
        for nearMiss in ["go deeper on my run route", "a detailed analysis of last night's sleep"] {
            #expect(CoachOrchestrator.requestsDeeperAnalysis(nearMiss), "changed: \(nearMiss)")
        }
    }

    @Test("disabled tier throws before touching the store or sessions")
    func disabledTierThrows() async throws {
        let (orchestrator, _, recording) = try makeOrchestrator(
            catalog: ModelCatalog(onDeviceAvailable: { false })
        )
        await #expect {
            try await orchestrator.respond(to: "Hi")
        } throws: { error in
            guard case .tierUnavailable(let tier, _) = error as? CoachError else { return false }
            return tier == .onDevice
        }
        #expect(recording.builds == 0)
    }

    @Test("session failures normalize to underlying")
    func sessionFailureNormalizes() async throws {
        struct Boom: Error {}
        let recording = RecordingBuild()
        recording.failure = Boom()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        await #expect {
            try await orchestrator.respond(to: "Hi")
        } throws: { error in
            guard case .underlying(let description) = error as? CoachError else { return false }
            return description.contains("Boom")
        }
    }

    @Test("a session's CoachError survives normalization")
    func coachErrorPassesThrough() async throws {
        // catches: the Claude adapter's `missingCredential` wrapped into
        // `.underlying`, losing its "re-enter your key" copy.
        let recording = RecordingBuild()
        recording.failure = CoachError.missingCredential(tier: .claude)
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        await #expect(throws: CoachError.missingCredential(tier: .claude)) {
            try await orchestrator.respond(to: "Hi")
        }
    }

    /// Drains a live stream turn, returning the error it finished with.
    private func streamFailure(_ orchestrator: CoachOrchestrator) async throws -> Error? {
        let turn = try await orchestrator.stream(to: "Hi")
        guard case .live(let deltas, _, _, _, _) = turn else {
            Issue.record("expected a live stream")
            return nil
        }
        do {
            for try await _ in deltas {}
            return nil
        } catch {
            return error
        }
    }

    @Test("stream failures normalize like one-shot failures")
    func streamFailureNormalizes() async throws {
        // catches: a raw framework error reaching the chat as its debug
        // text ("Provided 10,890 tokens…") because the live stream
        // bypassed `normalize`.
        struct Boom: Error {}
        let recording = RecordingBuild()
        recording.failure = Boom()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        let error = try await streamFailure(orchestrator)
        guard case .underlying(let description) = error as? CoachError else {
            Issue.record("expected .underlying, got \(String(describing: error))")
            return
        }
        #expect(description.contains("Boom"))
    }

    @Test("a live turn reports the serving session's model")
    func liveTurnReportsServedModel() async throws {
        // catches: the chat asking some other session (or none) which
        // model answered, so the reply's caption names the wrong model.
        let recording = RecordingBuild()
        recording.modelID = "claude-opus-5-5"
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        let turn = try await orchestrator.stream(to: "Hi")
        guard case .live(let deltas, _, _, _, let servedModelID) = turn else {
            Issue.record("expected a live stream")
            return
        }
        for try await _ in deltas {}
        #expect(await servedModelID() == "claude-opus-5-5")
    }

    @Test("stream cancellation stays a CancellationError")
    func streamCancellationPassesThrough() async throws {
        // catches: a stop-button cancel normalized into `.underlying` and
        // rendered as a failure instead of persisting the partial.
        let recording = RecordingBuild()
        recording.failure = CancellationError()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        #expect(try await streamFailure(orchestrator) is CancellationError)
    }

    @Test("a full on-device conversation offers instead of sending")
    func conversationFullOffers() async throws {
        // catches: the reported bug -- a transcript past the window sent
        // anyway and failing mid-stream with `contextSizeExceeded`.
        let recording = RecordingBuild()
        recording.fit = ContextFit(tokens: 7_500, contextSize: 8_192)
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        let turn = try await orchestrator.respond(to: "How am I doing?")
        guard case .escalationOffer(let reason, _) = turn else {
            Issue.record("expected an offer, got \(turn)")
            return
        }
        #expect(reason == .conversationFull)
        #expect(recording.sessions.allSatisfy { $0.receivedPrompts.isEmpty }, "nothing was sent")
        // The streaming path decides the same way.
        let streamed = try await orchestrator.stream(to: "How am I doing?")
        guard case .offer(.conversationFull, _) = streamed else {
            Issue.record("expected a conversationFull offer on stream")
            return
        }
    }

    @Test("a fitting or unmeasured on-device conversation sends")
    func fittingConversationSends() async throws {
        for fit in [ContextFit(tokens: 1_000, contextSize: 8_192), nil] {
            let recording = RecordingBuild()
            recording.fit = fit
            let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
            let turn = try await orchestrator.respond(to: "How am I doing?")
            guard case .reply = turn else {
                Issue.record("expected a reply for fit \(String(describing: fit)), got \(turn)")
                continue
            }
        }
    }

    @Test("cloud tiers answer whatever a session's fit reports")
    func cloudTiersNeverOfferConversationFull() async throws {
        // catches: an offer on a tier with nowhere bigger to go -- the
        // offer rule stays on-device-only like the budget check.
        let recording = RecordingBuild()
        recording.fit = ContextFit(tokens: 9_000, contextSize: 8_192)
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording, catalog: cloudCatalog())
        let turn = try await orchestrator.respond(to: "How am I doing?", tier: .claude)
        guard case .reply = turn else {
            Issue.record("expected a reply, got \(turn)")
            return
        }
    }

    @Test("a suppressed full conversation throws instead of offering")
    func suppressedConversationFullThrows() async throws {
        // catches: a quota-fallback turn offering the exhausted rung it
        // fell back from.
        let recording = RecordingBuild()
        recording.fit = ContextFit(tokens: 9_000, contextSize: 8_192)
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        await #expect(throws: CoachError.contextOverflow(offerEscalation: false)) {
            try await orchestrator.runTurn(
                to: "Hi",
                purpose: .chat,
                tier: .onDevice,
                tools: [],
                toolSetID: nil,
                tokenBudget: nil,
                quotaWarning: false,
                quotaResetDate: nil,
                suppressOffers: true
            )
        }
        #expect(recording.sessions.allSatisfy { $0.receivedPrompts.isEmpty })
    }

    @Test("ContextFit keeps the response reserve free")
    func contextFitReservesResponse() {
        // catches: an off-by-reserve check that sends a turn with no room
        // left for the reply.
        let size = 8_192
        #expect(ContextFit(tokens: size - ContextFit.responseReserve, contextSize: size).fits)
        #expect(!ContextFit(tokens: size - ContextFit.responseReserve + 1, contextSize: size).fits)
    }

    @Test("turn prompt routes through the shared composer")
    func turnPromptDelegation() async throws {
        // The literal is pinned once in CoreModel (`promptBlock`); here we
        // pin that the session actually receives the shared framing --
        // referenced via the constant, not a re-typed literal, so a future
        // local edit can't silently refork it (R1).
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        _ = try await orchestrator.respond(to: "Hi")
        guard let sent = recording.sessions.first?.receivedPrompts.first else {
            Issue.record("no session was built -- nothing received the turn")
            return
        }
        #expect(sent.hasPrefix("Hi\n\n" + HealthContext.dataFramingSentence))
    }

    // MARK: - WP-100: the health context once per conversation

    /// Seeds (or replaces, newest-first) the profile the next turn assembles.
    private func seedProfile(_ text: String, into container: ModelContainer) throws {
        let context = ModelContext(container)
        context.insert(KnowledgeProfile(sections: [field("test.wp100", text)]))
        try context.save()
    }

    /// Every prompt the conversation's sessions received, in order.
    private func sent(_ recording: RecordingBuild) -> [String] {
        recording.sessions.flatMap(\.receivedPrompts)
    }

    // catches: every turn re-sending the whole health context (an on-device
    // conversation with a full profile filled its window on turn two), or a
    // later turn sent with no context at all.
    @Test("a conversation sends its health context once")
    func contextSentOncePerConversation() async throws {
        let (orchestrator, container, recording) = try makeOrchestrator()
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try await orchestrator.respond(to: "First")
        _ = try await orchestrator.respond(to: "Second")
        let prompts = sent(recording)
        #expect(prompts.count == 2)
        #expect(prompts.first?.contains("Steps: 9,000 a day") == true)
        #expect(prompts.last == HealthContext.followUpBlock(message: "Second"))
        #expect(recording.builds == 1, "one conversation session")
    }

    // catches: new data (a sync between turns) never reaching the coach
    // because the conversation already had "the context".
    @Test("a changed context is sent again")
    func changedContextIsResent() async throws {
        let (orchestrator, container, recording) = try makeOrchestrator()
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try await orchestrator.respond(to: "First")
        try seedProfile("Steps: 12,000 a day", into: container)
        _ = try await orchestrator.respond(to: "Second")
        #expect(sent(recording).last?.contains("Steps: 12,000 a day") == true)
    }

    // catches: a failed first turn (its prompt maybe never in the
    // transcript) counting as sent, so the next turn runs without the data;
    // and (review F2) a failed follow-up clearing the record, so the next
    // turn repeats the whole block and fills the window again.
    @Test("a failed turn records nothing; an earlier block stays sent")
    func failedTurnsAndTheRecord() async throws {
        struct Boom: Error {}
        let recording = RecordingBuild()
        recording.failure = Boom()
        let (orchestrator, container, _) = try makeOrchestrator(recording: recording)
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try? await orchestrator.respond(to: "Fails first")
        recording.sessions.first?.failure = nil
        _ = try await orchestrator.respond(to: "Second")
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
        recording.sessions.first?.failure = Boom()
        _ = try? await orchestrator.respond(to: "Fails later")
        recording.sessions.first?.failure = nil
        _ = try await orchestrator.respond(to: "Fourth")
        #expect(sent(recording).last == HealthContext.followUpBlock(message: "Fourth"))
    }

    // catches: the streaming chat path recording the context as sent before
    // the reply completes -- a failed first stream left the next turn
    // without the data -- or never recording it (every turn full again).
    @Test("a stream records the context only when it completes")
    func streamRecordsContextOnCompletion() async throws {
        struct Boom: Error {}
        let recording = RecordingBuild()
        recording.failure = Boom()
        let (orchestrator, container, _) = try makeOrchestrator(recording: recording)
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try await streamFailure(orchestrator)
        recording.sessions.first?.failure = nil
        #expect(try await streamFailure(orchestrator) == nil)
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
        #expect(try await streamFailure(orchestrator) == nil)
        #expect(sent(recording).last == HealthContext.followUpBlock(message: "Hi"))
    }

    // catches (review F3): Stop during the first reply counting the context
    // as sent (the stream's inner loop just ends on cancellation), so the
    // next turn runs without the data.
    @Test("a stopped first reply leaves the context to be sent again")
    func stoppedTurnResendsContext() async throws {
        let recording = RecordingBuild()
        recording.holdsStream = true
        let (orchestrator, container, _) = try makeOrchestrator(recording: recording)
        try seedProfile("Steps: 9,000 a day", into: container)
        let turn = try await orchestrator.stream(to: "First")
        guard case .live(let deltas, _, _, _, _) = turn else {
            Issue.record("expected a live stream")
            return
        }
        // The user taps Stop mid-reply: the chat cancels the task reading the
        // stream (breaking out of the loop wouldn't end it -- `turn` still
        // holds the stream).
        let reader = Task { for try await _ in deltas {} }
        for _ in 0..<50 { await Task.yield() }
        reader.cancel()
        _ = try? await reader.value
        for _ in 0..<200 { await Task.yield() } // let the pump wind down
        recording.sessions.first?.holdsStream = false
        _ = try await orchestrator.respond(to: "Second")
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
    }

    // catches: switching tiers and back losing a tier's record (the block
    // re-sent) or sharing one tier's record with another (Claude's first
    // turn sent without the data).
    @Test("each tier's conversation keeps its own record across a switch")
    func tierSwitchKeepsEachRecord() async throws {
        let (orchestrator, container, recording) = try makeOrchestrator(catalog: cloudCatalog())
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try await orchestrator.respond(to: "On device", tier: .onDevice)
        _ = try await orchestrator.respond(to: "On Claude", tier: .claude)
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
        _ = try await orchestrator.respond(to: "Back", tier: .onDevice)
        // Per session: the flattened list is in session order, not time order.
        #expect(recording.builds == 2)
        #expect(recording.sessions.first?.receivedPrompts.last == HealthContext.followUpBlock(message: "Back"))
    }

    // catches: a fresh conversation ("Start fresh", a prompt edit) or a
    // one-shot insight skipping the context because an earlier session had it.
    @Test("a new conversation or a one-shot turn gets the full context")
    func newSessionsGetTheFullContext() async throws {
        let (orchestrator, container, recording) = try makeOrchestrator()
        try seedProfile("Steps: 9,000 a day", into: container)
        _ = try await orchestrator.respond(to: "First")
        _ = try await orchestrator.respond(to: "Insight", purpose: .dailyInsight)
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
        orchestrator.sessions.resetConversation(for: .onDevice)
        _ = try await orchestrator.respond(to: "Fresh")
        #expect(sent(recording).last?.contains("Steps: 9,000 a day") == true)
    }

    // catches: the on-device budget ignoring a window the model reports,
    // (review F1) the first turn taking the whole window so later turns run
    // out of room, or a nonsense report starving the turn.
    @Test("the on-device budget comes from the model's window")
    func onDeviceBudgetFromContextSize() {
        #expect(ModelCatalog.onDeviceBudget(contextSize: nil) == ContextAssembler.onDeviceTokenBudget)
        let half = (8_192 - ContextFit.responseReserve) / 2
        #expect(ModelCatalog.onDeviceBudget(contextSize: 8_192) == half)
        #expect(ModelCatalog.onDeviceBudget(contextSize: 10) == ContextAssembler.onDeviceTokenBudget / 4)
        let catalog = ModelCatalog(onDeviceAvailable: { true }, onDeviceContextSize: { 8_192 })
        #expect(catalog.tokenBudget(for: .onDevice) == half)
        #expect(catalog.tokenBudget(for: .claude) == ContextAssembler.largeCloudTokenBudget)
    }

    @Test("reply surfaces fields-dropped signal")
    func replySurfacesDidTrim() async throws {
        // Full budget: nothing trimmed, flag false...
        let (orchestrator, _, _) = try makeOrchestrator()
        let full = try await orchestrator.respond(to: "Hi")
        guard case .reply(_, _, let info) = full else {
            Issue.record("expected a reply, got \(full)")
            return
        }
        #expect(info == TurnInfo())
    }

    @Test("trimmed-but-fitting turns answer with the flag set")
    func replyTrueArm() async throws {
        // N4: the flag's whole purpose is the true arm -- force trimming
        // (fields must drop) while the prompt reserve still fits (no
        // escalation offer). Budgets probe downward; the first
        // trimmed reply wins. Failing here means the window between the
        // reserve floor and the full total collapsed -- investigate, don't
        // just widen the probe.
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedBulkyProfile(into: container)
        let recording = RecordingBuild()
        let orchestrator = CoachOrchestrator(
            prompts: PromptManager(modelContainer: container),
            assembler: ContextAssembler(modelContainer: container),
            sessions: recording.factory(),
            catalog: ModelCatalog(onDeviceAvailable: { true })
        )
        for budget in [2_000, 1_500, 1_000, 800] {
            let turn = try await orchestrator.respond(to: "Hi", tokenBudget: budget)
            if case .reply(let text, _, let info) = turn, info.didTrim {
                #expect(text == "reply")
                return
            }
            // An offer means the probe dropped past the reserve floor --
            // keep going only while turns still answer.
            guard case .reply = turn else { break }
        }
        Issue.record("no probed budget produced a trimmed reply -- trimming window collapsed?")
    }

    /// Cloud-tier gating without real providers (WP-28 foundation):
    /// `liveTiers` flips a row live in-test; the scripted factory means no
    /// test ever constructs a model.
    private func cloudCatalog(
        consent: Bool = true,
        key: Bool = true
    ) -> ModelCatalog {
        ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in consent },
            hasKey: { _ in key },
            liveTiers: [.onDevice, .claude]
        )
    }

    @Test("keyless cloud tier throws before any dispatch")
    func missingCredentialBeforeDispatch() async throws {
        // The always-keyless catalog stops at the gate (`tierUnavailable`);
        // the vanishing key passes the gate, then must throw
        // `missingCredential` before any session is built.
        let recording = RecordingBuild()
        let gated = try makeOrchestrator(
            recording: recording,
            catalog: cloudCatalog(key: false)
        )
        await #expect {
            try await gated.0.respond(to: "Hi", tier: .claude)
        } throws: { error in
            guard case .tierUnavailable = error as? CoachError else { return false }
            return true
        }
        let flaky = FlakyKey()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: ModelCatalog(
                onDeviceAvailable: { true },
                hasConsent: { _ in true },
                hasKey: flaky.check(),
                liveTiers: [.onDevice, .claude]
            )
        )
        await #expect {
            try await orchestrator.respond(to: "Hi", tier: .claude)
        } throws: { error in
            guard case .missingCredential(let tier) = error as? CoachError else { return false }
            return tier == .claude
        }
        #expect(recording.builds == 0)
    }

    @Test("over-budget cloud turns answer, never offer")
    func cloudNeverEscalates() async throws {
        // WP-27 review §2's dispatch half: nowhere bigger to go, so a cloud
        // overflow answers on trimmed context instead of offering.
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: cloudCatalog()
        )
        let turn = try await orchestrator.respond(to: "Hi", tier: .claude, tokenBudget: 1)
        guard case .reply(let text, _, _) = turn else {
            Issue.record("expected an answer, got \(turn)")
            return
        }
        #expect(text == "reply")
        #expect(recording.builds == 1)
    }

    @Test("quota decision table")
    func quotaTable() {
        #expect(PCCQuota(isLimitReached: false, isApproachingLimit: false) == .ok)
        #expect(PCCQuota(isLimitReached: false, isApproachingLimit: true) == .nearLimit(resetDate: nil))
        #expect(PCCQuota(isLimitReached: true, isApproachingLimit: false) == .exhausted(resetDate: nil))
        // Limit-reached dominates a lagging status payload.
        #expect(PCCQuota(isLimitReached: true, isApproachingLimit: true) == .exhausted(resetDate: nil))
    }

    private func pccCatalog(
        available: Bool = true,
        quota: PCCQuota = .ok
    ) -> ModelCatalog {
        ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in true },
            pccAvailable: { available },
            pccQuota: { quota },
            liveTiers: [.onDevice, .privateCloudCompute]
        )
    }

    @Test("exhausted quota falls back to on-device")
    func quotaFallback() async throws {
        // D14.3: the turn runs on-device instead of failing -- fresh window
        // (a 32K PCC budget must not suppress on-device escalation), same
        // snapshot linkage.
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: pccCatalog(quota: .exhausted(resetDate: nil))
        )
        let turn = try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
        guard case .reply(let text, _, let info) = turn else {
            Issue.record("expected a fallback answer, got \(turn)")
            return
        }
        #expect(text == "reply")
        // F3: the fallback flag is how the UI says so (D14.3).
        #expect(info.fellBackFromTier == .privateCloudCompute)
        #expect(info.quotaResetDate == nil)
        #expect(recording.builds == 1)
    }

    @Test("near-limit quota warns on the reply")
    func quotaWarning() async throws {
        let (orchestrator, _, _) = try makeOrchestrator(
            catalog: pccCatalog(quota: .nearLimit(resetDate: nil))
        )
        let turn = try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
        guard case .reply(_, _, let info) = turn else {
            Issue.record("expected a warned reply, got \(turn)")
            return
        }
        #expect(info.quotaWarning)
    }

    @Test("unwarned replies carry no warning")
    func noWarningByDefault() async throws {
        let (orchestrator, _, _) = try makeOrchestrator()
        let turn = try await orchestrator.respond(to: "Hi")
        guard case .reply(_, _, let info) = turn else {
            Issue.record("expected a reply, got \(turn)")
            return
        }
        #expect(!info.quotaWarning)
        #expect(info.fellBackFromTier == nil)
    }

    @Test("fallback deeper-ask answers instead of offering exhausted PCC")
    func fallbackDeeperAskAnswers() async throws {
        // Finding 3's loop, pinned shut: exhausted PCC + deeper ask falls
        // back, and the fallback turn answers -- offering PCC here would
        // accept-loop forever (the offered rung is the exhausted tier).
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: pccCatalog(quota: .exhausted(resetDate: nil))
        )
        let turn = try await orchestrator.respond(
            to: "Give me a deeper analysis of my week.",
            tier: .privateCloudCompute
        )
        guard case .reply(let text, _, let info) = turn else {
            Issue.record("expected a fallback answer, got \(turn)")
            return
        }
        #expect(text == "reply")
        #expect(info.fellBackFromTier == .privateCloudCompute)
        #expect(recording.builds == 1)
    }

    @Test("suppressed overflow throws without an offer")
    func suppressedOverflowThrows() async throws {
        // The fallback turn that still can't fit: offering would loop
        // (exhausted rung), answering would exceed the window -- loud
        // error, no offer bit. Driven through `runTurn` directly: with
        // production budgets the 10KB prompt cap always fits 4K, so the
        // arm is reachable only on explicit test budgets.
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        await #expect {
            try await orchestrator.runTurn(
                to: "Hi",
                purpose: .chat,
                tier: .onDevice,
                tools: [],
                toolSetID: nil,
                tokenBudget: 1,
                quotaWarning: false,
                quotaResetDate: nil,
                suppressOffers: true
            )
        } throws: { error in
            guard case .contextOverflow(let offer) = error as? CoachError else { return false }
            return !offer
        }
        #expect(recording.builds == 0)
    }

    @Test("reset date threads to warning and fallback replies")
    func resetDateThreading() async throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let (warned, _, _) = try makeOrchestrator(catalog: pccCatalog(quota: .nearLimit(resetDate: date)))
        let warnTurn = try await warned.respond(to: "Hi", tier: .privateCloudCompute)
        guard case .reply(_, _, let warnInfo) = warnTurn else {
            Issue.record("expected a warned reply, got \(warnTurn)")
            return
        }
        #expect(warnInfo.quotaResetDate == date)
        let (fallback, _, _) = try makeOrchestrator(catalog: pccCatalog(quota: .exhausted(resetDate: date)))
        let fbTurn = try await fallback.respond(to: "Hi", tier: .privateCloudCompute)
        guard case .reply(_, _, let fbInfo) = fbTurn else {
            Issue.record("expected a fallback reply, got \(fbTurn)")
            return
        }
        #expect(fbInfo.quotaResetDate == date)
    }

    @Test("quota fallback honors the on-device gate")
    func quotaFallbackGate() async throws {
        // PCC enabled but exhausted, Apple Intelligence off: the fallback
        // must report `.tierUnavailable` for on-device, not build a session
        // over an unavailable model and die opaque.
        let recording = RecordingBuild()
        let catalog = ModelCatalog(
            onDeviceAvailable: { false },
            hasConsent: { _ in true },
            pccAvailable: { true },
            pccQuota: { .exhausted(resetDate: nil) },
            liveTiers: [.onDevice, .privateCloudCompute]
        )
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording, catalog: catalog)
        await #expect {
            try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
        } throws: { error in
            guard case .tierUnavailable(let tier, _) = error as? CoachError else { return false }
            return tier == .onDevice
        }
        #expect(recording.builds == 0)
    }

    // catches (WP-138 review round 2, F10): consent withdrawn while the
    // Apple cloud window is read -- the turn still sent to Apple because
    // the consent check ran before the wait and nothing ran it again.
    @Test("consent withdrawn while the Apple cloud window is read stops the turn")
    func consentWithdrawnDuringTheWindowReadStopsTheTurn() async throws {
        for streaming in [false, true] {
            let consent = ConsentSwitch()
            let recording = RecordingBuild()
            let catalog = ModelCatalog(
                onDeviceAvailable: { true },
                hasConsent: consent.check(),
                pccAvailable: { true },
                pccQuota: { .ok },
                liveTiers: [.onDevice, .privateCloudCompute],
                preparePCCContextSize: { consent.withdraw() }
            )
            let (orchestrator, _, _) = try makeOrchestrator(recording: recording, catalog: catalog)
            await #expect {
                if streaming {
                    _ = try await orchestrator.stream(to: "Hi", tier: .privateCloudCompute)
                } else {
                    _ = try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
                }
            } throws: { error in
                guard case .tierUnavailable(let tier, _) = error as? CoachError else { return false }
                return tier == .privateCloudCompute
            }
            #expect(recording.builds == 0)
        }
    }

    // catches (WP-177): a turn stopped while the Apple cloud window is read
    // still saving the health context it would send, or sending it.
    @Test("a turn stopped before it is sent sends and saves nothing")
    func stoppedBeforeSending() async throws {
        for streaming in [false, true] {
            let recording = RecordingBuild()
            let catalog = ModelCatalog(
                onDeviceAvailable: { true },
                hasConsent: { _ in true },
                pccAvailable: { true },
                pccQuota: { .ok },
                liveTiers: [.onDevice, .privateCloudCompute],
                preparePCCContextSize: { withUnsafeCurrentTask { $0?.cancel() } }
            )
            let (orchestrator, container, _) = try makeOrchestrator(recording: recording, catalog: catalog)
            let turn = Task {
                if streaming {
                    _ = try await orchestrator.stream(to: "Hi", tier: .privateCloudCompute)
                } else {
                    _ = try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
                }
            }
            await #expect(throws: CoachError.self) { try await turn.value }
            #expect(recording.builds == 0)
            #expect(try ModelContext(container).fetchCount(FetchDescriptor<ContextSnapshot>()) == 0)
        }
    }

    @Test("unavailable PCC stays off despite consent")
    func pccAvailabilityGates() async throws {
        // Offline / missing entitlement surface as unavailable (D14.4) --
        // consenting to a tier that can't run is pointless.
        let recording = RecordingBuild()
        let (orchestrator, _, _) = try makeOrchestrator(
            recording: recording,
            catalog: pccCatalog(available: false)
        )
        await #expect {
            try await orchestrator.respond(to: "Hi", tier: .privateCloudCompute)
        } throws: { error in
            guard case .tierUnavailable(let tier, _) = error as? CoachError else { return false }
            return tier == .privateCloudCompute
        }
        #expect(recording.builds == 0)
    }

    @Test("deeper-analysis ask on a cloud tier answers")
    func cloudDeeperAnalysisAnswers() async throws {
        // Symmetric to `cloudNeverEscalates`: the second D14.2 trigger is
        // equally on-device-only, so a cloud deeper-ask answers.
        let (orchestrator, _, _) = try makeOrchestrator(catalog: cloudCatalog())
        let turn = try await orchestrator.respond(
            to: "Give me a deeper analysis of my week.",
            tier: .claude
        )
        guard case .reply(let text, _, _) = turn else {
            Issue.record("expected an answer, got \(turn)")
            return
        }
        #expect(text == "reply")
    }

    @Test("offer turns persist a linkable snapshot")
    func offerSnapshotStored() async throws {
        // §8: offers link like replies -- the persisted row must exist for
        // the trace UI even though no model ran.
        let (orchestrator, container, _) = try makeOrchestrator()
        let turn = try await orchestrator.respond(to: "Hi", tokenBudget: 1)
        guard case .escalationOffer(_, let snapshotID) = turn else {
            Issue.record("expected an offer, got \(turn)")
            return
        }
        let context = ModelContext(container)
        let stored = try context.fetch(FetchDescriptor<ContextSnapshot>(
            predicate: #Predicate { $0.id == snapshotID }
        ))
        #expect(stored.count == 1)
    }

    @Test("error payloads are single-line and bounded")
    func errorPayloadSanitized() async throws {
        struct Messy: Error, CustomStringConvertible {
            var description: String {
                String(repeating: "x", count: 500) + "\nsecond line with details"
            }
        }
        let recording = RecordingBuild()
        recording.failure = Messy()
        let (orchestrator, _, _) = try makeOrchestrator(recording: recording)
        await #expect {
            try await orchestrator.respond(to: "Hi")
        } throws: { error in
            guard case .underlying(let summary) = error as? CoachError else { return false }
            return !summary.contains("\n") && summary.count <= 300
        }
    }
}
