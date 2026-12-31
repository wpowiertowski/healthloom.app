// AvailabilityGateTests.swift
//
// WP-22 "Tests" line: availability/quota mapping (inject each case); session
// lifecycle rules (fresh vs reused) as unit logic. No unit test touches the
// model: the factory test injects a scripted `CoachSession` builder, and real
// generation is covered by on-device manual tests (test plan §7).

import Foundation
import FoundationModels
import Testing

@testable import CoachKit

@Suite("AvailabilityGate")
@MainActor
struct AvailabilityGateTests {
    @Test("maps every on-device availability case")
    func mapsEveryCase() {
        #expect(
            AvailabilityGate.status(for: .available) == .available
        )
        #expect(
            AvailabilityGate.status(for: .unavailable(.deviceNotEligible)) == .deviceNotEligible
        )
        #expect(
            AvailabilityGate.status(for: .unavailable(.appleIntelligenceNotEnabled))
                == .appleIntelligenceNotEnabled
        )
        #expect(
            AvailabilityGate.status(for: .unavailable(.modelNotReady)) == .modelNotReady
        )
    }

    @Test("unavailable states carry user copy and a fallback direction")
    func unavailableCopyAndFallback() {
        for state: CoachAvailability in [
            .deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady, .unavailable,
        ] {
            #expect(!state.userMessage.isEmpty)
            #expect(!state.fallbackSuggestion.isEmpty)
        }
        #expect(CoachAvailability.available.fallbackSuggestion.isEmpty)
        #expect(!CoachAvailability.available.userMessage.isEmpty)
    }

    @Test("the neutral case names no specific cause")
    func neutralCaseNamesNoCause() {
        // The @unknown-default mapping must never assert a download (or any
        // other cause) that may never complete.
        let copy = CoachAvailability.unavailable.userMessage.lowercased()
            + CoachAvailability.unavailable.fallbackSuggestion.lowercased()
        #expect(!copy.contains("download"))
    }

    @Test("lifecycle rule: conversations reuse, one-shots are fresh")
    func lifecycleRules() {
        #expect(!CoachSessionFactory.requiresFreshSession(for: .conversation))
        #expect(CoachSessionFactory.requiresFreshSession(for: .oneShot))
    }

    @Test("factory reuses the conversation session and freshens one-shots")
    func factoryLifecycleIsLoadBearing() {
        // Scripted builder: the factory under test never constructs a real
        // `LanguageModelSession`, so this suite has no model dependency.
        let factory = CoachSessionFactory(build: { _, _, _ in ScriptedCoachSession(chunks: ["ok"]) })
        let conversationA = factory.makeSession(for: .conversation, instructions: "base")
        let conversationB = factory.makeSession(for: .conversation, instructions: "base")
        // Same conversation, same instructions: identical session (shared
        // transcript) -- `!==` here CAN fail, unlike comparing two fresh
        // allocations.
        #expect(conversationA === conversationB)
        // Tier switch uses a separate slot (round-2 F12): the same
        // prompt on another tier must not reuse this session -- wrong
        // model, wrong privacy boundary -- AND toggling back must recover
        // this tier's transcript instead of rebuilding it.
        let otherTier = factory.makeSession(for: .conversation, instructions: "base", tier: .privateCloudCompute)
        #expect(otherTier !== conversationA)
        #expect(factory.makeSession(for: .conversation, instructions: "base", tier: .privateCloudCompute) === otherTier)
        // Toggling back recovers the on-device transcript: per-tier slots,
        // bounded by construction (one entry per tier), not a prompt-keyed
        // dict and not a reset-on-switch.
        #expect(factory.makeSession(for: .conversation, instructions: "base") === conversationA)
        // One-shot tasks never share: each call builds fresh so insights
        // can't inherit chat history.
        let oneShotA = factory.makeSession(for: .oneShot, instructions: "base")
        let oneShotB = factory.makeSession(for: .oneShot, instructions: "base")
        #expect(oneShotA !== oneShotB)
        #expect(oneShotA !== conversationA)
        // A prompt edit busts the conversation cache: turns never run under
        // stale instructions.
        let conversationEdited = factory.makeSession(for: .conversation, instructions: "edited")
        #expect(conversationEdited !== conversationA)
        #expect(factory.makeSession(for: .conversation, instructions: "edited") === conversationEdited)
        // A changed tool set busts it too: same instructions but new tools
        // must not return a session built with the old tool set.
        let withTools = factory.makeSession(
            for: .conversation,
            instructions: "edited",
            tools: [StubTool(name: "steps"), StubTool(name: "sleep")]
        )
        #expect(withTools !== conversationEdited)
        #expect(factory.makeSession(
            for: .conversation,
            instructions: "edited",
            tools: [StubTool(name: "steps"), StubTool(name: "sleep")]
        ) === withTools)
        // Explicit reset drops the cache.
        factory.resetConversation()
        #expect(factory.makeSession(for: .conversation, instructions: "edited") !== conversationEdited)
        // A per-tier reset (WP-86 Start fresh) drops only that tier's slot.
        // catches: Start fresh on one tier wiping another tier's memory.
        let onDevice = factory.makeSession(for: .conversation, instructions: "edited", tier: .onDevice)
        let pcc = factory.makeSession(for: .conversation, instructions: "edited", tier: .privateCloudCompute)
        factory.resetConversation(for: .onDevice)
        #expect(factory.makeSession(for: .conversation, instructions: "edited", tier: .onDevice) !== onDevice)
        #expect(factory.makeSession(for: .conversation, instructions: "edited", tier: .privateCloudCompute) === pcc)
        // WP-177: forgetting drops the same, and stops the reply first.
        var stops: [(ModelTier?, Bool)] = []
        factory.onStopReply { stops.append(($0, $1)) }
        let kept = factory.makeSession(for: .conversation, instructions: "edited", tier: .onDevice)
        factory.forget(for: .privateCloudCompute)
        #expect(factory.makeSession(for: .conversation, instructions: "edited", tier: .privateCloudCompute) !== pcc)
        #expect(factory.makeSession(for: .conversation, instructions: "edited", tier: .onDevice) === kept)
        factory.forget(discardingReply: true)
        #expect(factory.makeSession(for: .conversation, instructions: "edited", tier: .onDevice) !== kept)
        #expect(stops.map(\.0) == [.privateCloudCompute, nil])
        #expect(stops.map(\.1) == [false, true])
        // Same tool names, different caller IDs: distinct configurations of
        // one tool type must not collide on names alone.
        let sevenDay = factory.makeSession(
            for: .conversation,
            instructions: "tools",
            tools: [StubTool(name: "query")],
            toolSetID: "v1:7d"
        )
        #expect(factory.makeSession(
            for: .conversation,
            instructions: "tools",
            tools: [StubTool(name: "query")],
            toolSetID: "v1:7d"
        ) === sevenDay)
        let thirtyDay = factory.makeSession(
            for: .conversation,
            instructions: "tools",
            tools: [StubTool(name: "query")],
            toolSetID: "v2:30d"
        )
        #expect(thirtyDay !== sevenDay)
    }

    @Test("an explicit tool-set ID never collides with a name-derived key")
    func toolSetIDIsNamespacedAgainstToolNames() {
        // Round-4 #12: the key was `toolSetID ?? joined names`, one flat
        // space -- so an explicit ID that happened to spell the same string
        // as a tool's name handed the second caller the first caller's
        // session, the exact stale-tool-set bug the key exists to prevent.
        let factory = CoachSessionFactory { _, instructions, _ in
            ScriptedCoachSession(chunks: [instructions])
        }
        let byID = factory.makeSession(
            for: .conversation,
            instructions: "base",
            tools: [],
            toolSetID: "query"
        )
        let byName = factory.makeSession(
            for: .conversation,
            instructions: "base",
            tools: [StubTool(name: "query")]
        )
        #expect(byName !== byID)
    }

    @Test("a provider serves only its own tier; the rest stay fail-closed")
    func providersRouteByTier() {
        // WP-85: the live factory's Claude arm. Catches a provider build
        // answering another tier (tier-blind routing) and an unlisted tier
        // falling through to anything but `UnwiredTierSession`.
        let builds = ProviderBuilds()
        let factory = CoachSessionFactory(providers: [.claude: builds.provider(configuration: { "opus" })])
        let served = factory.makeSession(
            for: .oneShot,
            instructions: "base",
            tools: [StubTool(name: "steps")],
            tier: .claude
        )
        #expect(served === builds.sessions.last)
        #expect(builds.received.map(\.configuration) == ["opus"])
        #expect(builds.received.map(\.instructions) == ["base"])
        #expect(builds.received.map(\.tools) == [["steps"]])
        for tier in [ModelTier.privateCloudCompute, .gemini] {
            let session = factory.makeSession(for: .oneShot, instructions: "base", tier: tier)
            #expect((session as? UnwiredTierSession)?.tier == tier)
        }
        #expect(builds.received.count == 1)
    }

    @Test("a provider configuration change builds a new conversation session")
    func providerConfigurationKeysTheCache() {
        // WP-85: the picked Claude model is a dimension of the
        // conversation cache key. Catches a model change in Settings that
        // keeps answering from the session built for the old model.
        final class Picked {
            var model = "opus"
        }
        let picked = Picked()
        let builds = ProviderBuilds()
        let factory = CoachSessionFactory(providers: [.claude: builds.provider(configuration: { picked.model })])
        let first = factory.makeSession(for: .conversation, instructions: "base", tier: .claude)
        #expect(factory.makeSession(for: .conversation, instructions: "base", tier: .claude) === first)
        picked.model = "sonnet"
        let second = factory.makeSession(for: .conversation, instructions: "base", tier: .claude)
        #expect(second !== first)
        #expect(builds.received.map(\.configuration) == ["opus", "sonnet"])
        #expect(factory.makeSession(for: .conversation, instructions: "base", tier: .claude) === second)
    }

    @Test("assembly purpose maps to the matching session lifecycle")
    func purposeMapping() {
        // Round-4 #11: the translation between the two Purpose enums lives in
        // one place, so a WP-23/WP-25 call site can't hand a one-shot the
        // cached conversation session and leak chat history into an insight.
        #expect(CoachSessionFactory.Purpose(ContextAssembler.Purpose.chat) == .conversation)
        #expect(CoachSessionFactory.Purpose(ContextAssembler.Purpose.dailyInsight) == .oneShot)
        #expect(!CoachSessionFactory.requiresFreshSession(
            for: CoachSessionFactory.Purpose(ContextAssembler.Purpose.chat)
        ))
        #expect(CoachSessionFactory.requiresFreshSession(
            for: CoachSessionFactory.Purpose(ContextAssembler.Purpose.dailyInsight)
        ))
    }
}

// MARK: - Scripted seam check (the WP-25 UI-test seam, exercised early)

/// Scripted `CoachSession` double: proves the protocol seam WP-25's UI test
/// will rely on can drive send → stream → done without a model. The one
/// shared session double for the whole target (WP-27 review R2): suites
/// needing error injection set `failure` instead of minting a bespoke fake.
@MainActor
final class ScriptedCoachSession: CoachSession, Sendable {
    private let chunks: [String]
    private(set) var receivedPrompts: [String] = []
    /// When set, every `respond` throws it (and `stream` finishes with it)
    /// instead of answering -- failure-path tests without a second double.
    var failure: Error?
    var isResponding: Bool { false }

    /// What `contextFit(adding:)` reports; nil = can't measure (sends).
    var scriptedFit: ContextFit?
    /// What `servedModelID()` reports; nil = the provider names none.
    var scriptedModelID: String?
    /// When true, `stream` yields its first chunk and then stays open until
    /// the consumer stops -- a reply in flight, for Stop tests (WP-100).
    var holdsStream = false

    /// Scripted answer for the structured (`@Generable`) requirement, as
    /// `Any` because the protocol method is generic. Unset (or wrong-typed)
    /// throws, so unconfigured structured calls fail loudly, never silently.
    var scriptedStructured: Any?

    struct NoStructuredResponse: Error {}

    init(chunks: [String]) {
        self.chunks = chunks
    }

    func prewarm() {}

    func respond(to prompt: String) async throws -> String {
        receivedPrompts.append(prompt)
        if let failure { throw failure }
        return chunks.joined()
    }

    func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
        receivedPrompts.append(prompt)
        if let failure { throw failure }
        guard let value = scriptedStructured as? Content else { throw NoStructuredResponse() }
        return value
    }

    func contextFit(adding prompt: String) async -> ContextFit? {
        scriptedFit
    }

    func servedModelID() async -> String? {
        scriptedModelID
    }

    func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
        receivedPrompts.append(prompt)
        let chunks = chunks
        let failure = failure
        let holds = holdsStream
        return AsyncThrowingStream { continuation in
            if let failure {
                continuation.finish(throwing: failure)
                return
            }
            if holds {
                if let first = chunks.first { continuation.yield(first) }
                return
            }
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }
}

/// Minimal `Tool` double: only its `name` matters (the factory's cache key).
/// The schema body never executes in unit tests -- the injected builder
/// ignores the tools array; real tool wiring is covered by on-device manual
/// tests (test plan §7). Lives here (not `CoachSessionTests.swift`) because
/// this file is its only user (WP-27 review N8) -- same colocation rule as
/// `ScriptedCoachSession` above.
struct StubTool: Tool {
    let name: String
    var description: String { name }
    var parameters: GenerationSchema { GenerationSchema(type: StubArgs.self, properties: []) }
    var includesSchemaInInstructions: Bool { true }
    func call(arguments: StubArgs) async throws -> String { arguments.query }
}

@Generable
struct StubArgs {
    @Guide(description: "The query.")
    var query: String
}

/// Records each provider build (WP-85 factory tests) and answers with a
/// fresh scripted session, so identity checks can tell builds apart.
final class ProviderBuilds {
    private(set) var received: [(configuration: String, instructions: String, tools: [String])] = []
    private(set) var sessions: [ScriptedCoachSession] = []

    func provider(configuration: @escaping @MainActor @Sendable () -> String) -> CoachSessionFactory.Provider {
        CoachSessionFactory.Provider(configuration: configuration) { configuration, instructions, tools in
            self.received.append((configuration, instructions, tools.map(\.name)))
            let session = ScriptedCoachSession(chunks: [configuration])
            self.sessions.append(session)
            return session
        }
    }
}

@Suite("CoachSession seam")
@MainActor
struct CoachSessionSeamTests {
    @Test("scripted session streams chunks in order")
    func scriptedStream() async throws {
        let session = ScriptedCoachSession(chunks: ["Hello", ", ", "world"])
        var collected = ""
        for try await chunk in session.stream(to: "Hi") {
            collected += chunk
        }
        #expect(collected == "Hello, world")
        #expect(try await session.respond(to: "Hi") == "Hello, world")
        #expect(session.receivedPrompts == ["Hi", "Hi"])
    }
}
