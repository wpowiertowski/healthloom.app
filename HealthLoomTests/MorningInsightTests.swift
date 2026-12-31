// MorningInsightTests.swift
//
// WP-34 (implementation-plan.md) "Tests:" line: scheduling pure function,
// tier routing, notification redaction, and the runner's gate chain
// through scripted doubles — never the model, never HealthKit, never the
// real notification center. The permission-flow UI test lives in
// `HealthLoomUITests/InsightUITests.swift` (stubbed center).

import CoachKit
import CoreModel
import Foundation
import FoundationModels
import SwiftData
import Testing
@testable import HealthLoom

// MARK: - Scheduling (pure)

@Suite("InsightPreferences init")
struct InsightPreferencesInitTests {
    // Regression (found via iCloud-sync testing): `@Observable` `didSet`
    // fires during `init` on this toolchain, so assigning
    // `morningInsightsEnabled` persisted the still-default later fields
    // OVER their stored values — every launch reset lockDetails/viaCloud/
    // lastRun whenever insights were enabled. Init must be read-only.
    @Test("reload preserves externally-changed fields (no stale write-back)")
    func reloadPreservesExternalChanges() throws {
        // Round-6 item 2: without the suppressPersist guard, assigning
        // `morningInsightsEnabled` inside reload() fires didSet→persist,
        // writing this instance's STALE details/viaCloud/lastRun OVER
        // the stored values before they are read — only the first field
        // ever actually reloads. Pre-fix every assert below fails.
        let ephemeralR = try EphemeralDefaults(prefix: "morninginsight-reload")
        let defaults = ephemeralR.defaults
        // The runner's long-lived copy, snapshotted while all-false.
        let stale = InsightPreferences(defaults: defaults)
        // Settings (a separate instance) enables everything behind its back.
        let settings = InsightPreferences(defaults: defaults)
        settings.morningInsightsEnabled = true
        settings.lockScreenDetails = true
        settings.insightsViaCloud = true
        let stamp = Date(timeIntervalSince1970: 1_800_000_100)
        settings.lastRun = stamp
        stale.reload()
        #expect(stale.morningInsightsEnabled == true)
        #expect(stale.lockScreenDetails == true)
        #expect(stale.insightsViaCloud == true)
        #expect(stale.lastRun == stamp)
        // And the store itself was never clobbered mid-reload.
        #expect(InsightPreferences(defaults: defaults).lockScreenDetails == true)
        #expect(InsightPreferences(defaults: defaults).lastRun == stamp)
    }

    @Test("init from populated defaults preserves every field")
    func initPreservesAllFields() throws {
        let ephemeralInit = try EphemeralDefaults(prefix: "morninginsight-init")
        let defaults = ephemeralInit.defaults
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let first = InsightPreferences(defaults: defaults)
        first.morningInsightsEnabled = true
        first.lockScreenDetails = true
        first.insightsViaCloud = true
        first.lastRun = stamp
        let second = InsightPreferences(defaults: defaults)
        #expect(second.morningInsightsEnabled)
        #expect(second.lockScreenDetails)
        #expect(second.insightsViaCloud)
        #expect(second.lastRun == stamp)
    }
}

@Suite("InsightScheduler")
struct InsightSchedulerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ string: String) -> Date? {
        dateFormatter().date(from: string)
    }

    /// Fixed-locale parsing (N2): month names and separators must not depend
    /// on the test host's locale.
    private func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.timeZone = calendar.timeZone
        return formatter
    }

    @Test("first run after 5am fires, before does not") func firstRunWindow() throws {
        let morning = try #require(date("2026-09-08 06:30"))
        let early = try #require(date("2026-09-08 04:59"))
        let boundary = try #require(date("2026-09-08 05:00"))
        #expect(InsightScheduler.shouldRun(lastRun: nil, now: morning, calendar: calendar))
        #expect(!InsightScheduler.shouldRun(lastRun: nil, now: early, calendar: calendar))
        #expect(InsightScheduler.shouldRun(lastRun: nil, now: boundary, calendar: calendar))
    }

    @Test("one run per calendar day") func onceDaily() throws {
        let todayMorning = try #require(date("2026-09-08 06:00"))
        let todayEvening = try #require(date("2026-09-08 18:00"))
        let tomorrowMorning = try #require(date("2026-09-09 06:00"))
        #expect(!InsightScheduler.shouldRun(lastRun: todayMorning, now: todayEvening, calendar: calendar))
        #expect(InsightScheduler.shouldRun(lastRun: todayMorning, now: tomorrowMorning, calendar: calendar))
    }

    @Test("sync gate needs a post-5am completion") func syncGate() throws {
        let now = try #require(date("2026-09-08 08:00"))
        #expect(!InsightScheduler.syncAllowsRun(lastSync: nil, now: now, calendar: calendar))
        let lastNight = try #require(date("2026-09-07 23:00"))
        #expect(!InsightScheduler.syncAllowsRun(lastSync: lastNight, now: now, calendar: calendar))
        let preDawn = try #require(date("2026-09-08 04:00"))
        #expect(!InsightScheduler.syncAllowsRun(lastSync: preDawn, now: now, calendar: calendar))
        let dawn = try #require(date("2026-09-08 06:00"))
        #expect(InsightScheduler.syncAllowsRun(lastSync: dawn, now: now, calendar: calendar))
        let future = try #require(date("2026-09-08 09:00"))
        #expect(!InsightScheduler.syncAllowsRun(lastSync: future, now: now, calendar: calendar))
    }
}

// MARK: - Tier routing (pure)

@Suite("InsightTierRouter")
struct InsightTierRouterTests {
    @Test("PCC needs row toggle, tier, consent-gated enablement, and the separate opt-in")
    func pccNeedsAllFour() {
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: true)
            == .privateCloudCompute)
        // Missing opt-in falls back to on-device — never widens silently.
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: false, pccQuotaExhausted: false, onDeviceAvailable: true)
            == .onDevice)
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: false, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: true)
            == .onDevice)
    }

    // catches (WP-125 review F1): an exhausted Apple cloud quota still
    // routing the insight to PCC -- it fails, every later sync retries it,
    // and no insight comes that day while on-device could have served it
    // (D14.3).
    @Test("an exhausted PCC quota falls back to on-device")
    func exhaustedQuotaFallsBack() {
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: true, onDeviceAvailable: true)
            == .onDevice)
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: true, onDeviceAvailable: false)
            == nil)
    }

    @Test("row switched off routes away from PCC")
    func rowOffRoutesAwayFromPCC() {
        // Round-7 item 2: catalog + opt-in are not enough — a
        // switched-off row serves on-device, never PCC overnight.
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: false, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: true)
            == .onDevice)
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: false, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: false)
            == nil)
    }

    @Test("nothing available routes nowhere")
    func noTier() {
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: false, viaCloudOptIn: false, pccQuotaExhausted: false, onDeviceAvailable: false)
            == nil)
        // PCC alone still serves when on-device is down.
        #expect(InsightTierRouter.route(isAIOn: true, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: false)
            == .privateCloudCompute)
    }

    // catches (WP-176): the morning insight running with AI off.
    @Test func nothingServesWithAIOff() {
        #expect(InsightTierRouter.route(isAIOn: false, pccRowOn: true, pccTierEnabled: true, viaCloudOptIn: true, pccQuotaExhausted: false, onDeviceAvailable: true) == nil)
    }
}

// MARK: - Notification content (pure, redaction at construction)

@Suite("InsightNotificationContent")
struct InsightNotificationContentTests {
    // catches (WP-179): anything of the insight on a lock screen that isn't
    // meant to show it.
    @Test("without details it only says that the insight is ready")
    func withoutDetailsNothingOfTheInsight() {
        func built(_ headline: String) -> InsightNotificationContent.Built {
            InsightNotificationContent.make(headline: headline, suggestions: ["Walk after lunch."], fullText: false)
        }
        #expect(built("Resting heart rate is down 4 bpm") == built("You slept badly"))
        #expect(built("You slept badly").title == "Your morning insight is ready")
    }

    @Test("full-text mode is verbatim")
    func fullTextVerbatim() {
        let built = InsightNotificationContent.make(
            headline: "Steady day.",
            suggestions: ["Walk 8,240 steps.", "Lights out."],
            fullText: true
        )
        #expect(built.title == "Your morning insight")
        #expect(built.body.contains("8,240"))
    }
}

// MARK: - Runner (scripted doubles)

/// `CoachSession` returning one fixed insight (generation path without a
/// model). File scope: local types cannot carry protocol conformances.
///
/// With a `Measure` it also counts like the on-device model (WP-140):
/// `fixed` tokens for the instructions plus `ratio` model tokens per
/// estimated (bytes / 4) prompt token, against `contextSize` -- what the
/// real `contextFit` counts (the transcript and the prompt; the insight's
/// schema is added when generating and comes out of the reply's reserve).
/// Without one, `contextFit` is nil, as on every tier but on-device. Either
/// way it records each prompt it measured and the one it generated from, so
/// a test reads what would have been sent.
private final class ScriptedInsightSession: CoachSession, Sendable {
    struct Measure {
        let contextSize: Int
        var fixed = 0
        let ratio: Double
    }

    let insight: DailyInsight
    let measure: Measure?
    private let lock = NSLock()
    private var measuredPrompts: [String] = []
    private var generatedPrompts: [String] = []

    init(_ insight: DailyInsight, measuring measure: Measure? = nil) {
        self.insight = insight
        self.measure = measure
    }

    var measured: [String] { lock.withLock { measuredPrompts } }
    var generated: [String] { lock.withLock { generatedPrompts } }

    /// The model tokens `prompt` counts as; 0 without a `Measure`.
    func tokens(for prompt: String) -> Int {
        guard let measure else { return 0 }
        return measure.fixed + Int((Double(prompt.utf8.count) / 4 * measure.ratio).rounded(.up))
    }

    var isResponding: Bool { false }
    func prewarm() {}
    func contextFit(adding prompt: String) async -> ContextFit? {
        guard let measure else { return nil }
        lock.withLock { measuredPrompts.append(prompt) }
        return ContextFit(tokens: tokens(for: prompt), contextSize: measure.contextSize)
    }
    func servedModelID() async -> String? { nil }
    func respond(to prompt: String) async throws -> String { "ok" }
    func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
        lock.withLock { generatedPrompts.append(prompt) }
        guard let casted = insight as? Content else { throw StreamBoom() }
        return casted
    }
    func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// Always-throwing session for the runner's failure path.
private final class ThrowingSession: CoachSession, Sendable {
    struct Boom: Error {}
    var isResponding: Bool { false }
    func prewarm() {}
    func contextFit(adding prompt: String) async -> ContextFit? { nil }
    func servedModelID() async -> String? { nil }
    func respond(to prompt: String) async throws -> String { throw Boom() }
    func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
        throw Boom()
    }
    func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: Boom()) }
    }
}

/// Scripted route answers for the TOCTOU test. An actor (not a locked
/// class): the runner's route closure is async, so `await` fits
/// naturally, and actor isolation replaces the lock.
private actor TierScript {
    private var answers: [ModelTier?]

    init(_ answers: [ModelTier?]) {
        self.answers = answers
    }

    func next() -> ModelTier? {
        guard !answers.isEmpty else { return nil }
        return answers.removeFirst() ?? nil
    }

    /// Every answer still to come becomes `tier`: a consent or toggle
    /// change while the run is in flight.
    func answerFromNow(_ tier: ModelTier?) {
        answers = answers.map { _ in tier }
    }
}

@Suite("MorningInsightRunner")
@MainActor
struct MorningInsightRunnerTests {
    static func makeDefaults() throws -> EphemeralDefaults {
        try EphemeralDefaults(prefix: "morninginsight")
    }

    static func at(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: string)
    }

    static func signalInputs() -> ReadinessInputs {
        var inputs = ReadinessInputs()
        inputs.hrvRatio = 1.0
        inputs.restingHRDeltaBeatsPerMinute = 0
        inputs.sleepHours = 7.5
        inputs.sleepEfficiency = 0.9
        return inputs
    }

    static func scriptedInsight() -> DailyInsight {
        DailyInsight(headline: "Steady at 78.", suggestions: ["Walk 8,240 steps."], effortLevel: "moderate")
    }

    static func testCatalog(onDeviceWindow: Int? = nil) -> ModelCatalog {
        ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in false },
            hasKey: { _ in false },
            pccAvailable: { false },
            pccQuota: { .ok },
            liveTiers: [.onDevice],
            onDeviceContextSize: { onDeviceWindow }
        )
    }

    private func makePrefs(in defaults: UserDefaults, enabled: Bool) -> InsightPreferences {
        let prefs = InsightPreferences(defaults: defaults)
        prefs.morningInsightsEnabled = enabled
        return prefs
    }

    /// Session-build counter (round-8 item 10): file scope like the
    /// session doubles above. Lock-guarded: the factory build closure
    /// is `@Sendable`, the assertions read post-run.
    private final class SessionBuildCounter: Sendable {
        private let lock = NSLock()
        private var builds = 0
        func next() -> Int {
            lock.withLock {
                builds += 1
                return builds
            }
        }
        var count: Int { lock.withLock { builds } }
    }

    /// One-shot rendezvous for overlap tests (round-7 item 1): file
    /// scope like the session doubles above (local types cannot carry
    /// protocol conformances; a bare actor needs none).
    private actor InsightTestGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            opened = true
            let pending = waiters
            waiters = []
            for continuation in pending { continuation.resume() }
        }
    }

    private func makeRunner(
        container: ModelContainer,
        defaults: UserDefaults,
        prefs: InsightPreferences? = nil,
        enabled: Bool = true,
        notifier: StubInsightNotifier,
        tier: TierScript? = nil,
        inputs: ReadinessInputs? = nil,
        readInputs: (() async -> ReadinessInputs)? = nil,
        sharedWithAI: @escaping (ReadinessInputs) throws -> ReadinessInputs? = { _ in nil },
        factory: CoachSessionFactory? = nil,
        catalog: ModelCatalog = MorningInsightRunnerTests.testCatalog(),
        history: ReadinessScoreHistory = ReadinessScoreHistory(file: temporaryKeptFile()),
        isWiping: @escaping () -> Bool = { false },
        now: Date
    ) -> (MorningInsightRunner, InsightPreferences) {
        let prefs = prefs ?? makePrefs(in: defaults, enabled: enabled)
        let session = ScriptedInsightSession(Self.scriptedInsight())
        let runner = MorningInsightRunner(deps: MorningInsightRunner.Dependencies(
            container: container,
            prefs: prefs,
            notifier: notifier,
            factory: factory ?? CoachSessionFactory(build: { _, _, _ in session }),
            assembler: ContextAssembler(modelContainer: container),
            promptManager: PromptManager(modelContainer: container),
            history: history,
            availability: FixedCoachAvailabilityChecker(availability: .available),
            catalog: catalog,
            // No script means on-device; a scripted nil stays nil (a
            // `?? .onDevice` here would mask the no-tier answer).
            routeTier: {
                guard let tier else { return .onDevice }
                return await tier.next()
            },
            // Nil inputs mean empty inputs (the `.noSignals` path) —
            // tests wanting signals pass them explicitly; a gated
            // closure parks the run mid-flight for overlap tests.
            readInputs: readInputs ?? { await MainActor.run { inputs ?? ReadinessInputs() } },
            sharedWithAI: sharedWithAI,
            isWiping: isWiping,
            now: { now },
            calendar: .current
        ))
        return (runner, prefs)
    }

    private func seedSync(container: ModelContainer, at date: Date) throws {
        let context = ModelContext(container)
        context.insert(SyncState(dataType: GoogleDataType.steps.rawValue, lastSyncedAt: date))
        try context.save()
    }

    // catches (WP-102): an insight on the Apple cloud tier assembled under
    // the on-device budget -- its context trimmed to what a 4K model holds --
    // and (review R2-1) an on-device insight given more than half the
    // window, which the real model can't hold once the bytes/4 estimate's
    // undercount shows.
    @Test("the insight's context fits the serving tier's window") func insightUsesTheTiersBudget() async throws {
        func fieldsSent(on tier: ModelTier, window: Int?) async throws -> Int {
            let container = try CoreModel.makeContainer(inMemory: true)
            let ephemeral = try Self.makeDefaults()
            let now = try #require(Self.at("2026-09-08 08:00"))
            try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
            let context = ModelContext(container)
            context.insert(KnowledgeProfile(sections: Self.bulkyProfile(asOf: now)))
            try context.save()
            let (runner, _) = makeRunner(
                container: container, defaults: ephemeral.defaults, enabled: true,
                notifier: StubInsightNotifier(status: .authorized), tier: TierScript([tier, tier]),
                inputs: Self.signalInputs(), catalog: Self.testCatalog(onDeviceWindow: window), now: now
            )
            #expect(await runner.runIfDue() == .ran(tier: tier))
            let insight = try #require(try ModelContext(container).fetch(FetchDescriptor<DerivedInsight>()).first)
            return insight.sourceFields.count
        }
        let onDevice8K = try await fieldsSent(on: .onDevice, window: 8_192)
        let onDeviceFallback = try await fieldsSent(on: .onDevice, window: nil)
        let pcc = try await fieldsSent(on: .privateCloudCompute, window: nil)
        // Half of an 8K window after the reserve (3.6K) holds fewer fields
        // than the 4K fallback; both trim a profile this size; PCC takes it.
        #expect(onDevice8K < onDeviceFallback)
        #expect(onDeviceFallback < 100)
        #expect(pcc == 100)
    }

    /// 100 fields of ~400 characters: more than any on-device window holds.
    nonisolated private static func bulkyProfile(asOf now: Date) -> [ProfileField] {
        (0 ..< 100).map { i in
            ProfileField(
                key: "test.bulky.\(i)", displayText: String(repeating: "datum \(i) ", count: 40),
                source: "HealthKit", asOf: now
            )
        }
    }

    /// 20 short fields, then one far past any budget: field selection stops
    /// there, so the context uses well under its budget.
    nonisolated private static func profileStoppingShort(asOf now: Date) -> [ProfileField] {
        (0 ..< 20).map { i in
            ProfileField(
                key: "test.short.\(i)", displayText: String(repeating: "datum \(i) ", count: 10),
                source: "HealthKit", asOf: now
            )
        } + [ProfileField(
            key: "test.huge", displayText: String(repeating: "datum huge ", count: 3_000),
            source: "HealthKit", asOf: now
        )]
    }

    /// A run on `tier` over `fields` whose session measures with `session`,
    /// for the WP-140 tests: the outcome, and the fields the insight was
    /// built from (none when it didn't run).
    private func runMeasured(
        on tier: ModelTier, window: Int, session: ScriptedInsightSession,
        fields: (Date) -> [ProfileField] = MorningInsightRunnerTests.bulkyProfile(asOf:)
    ) async throws -> (MorningInsightRunner.Outcome, fields: Int) {
        let container = try CoreModel.makeContainer(inMemory: true)
        let ephemeral = try Self.makeDefaults()
        let now = try #require(Self.at("2026-09-08 08:00"))
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let context = ModelContext(container)
        context.insert(KnowledgeProfile(sections: fields(now)))
        try context.save()
        let (runner, _) = makeRunner(
            container: container, defaults: ephemeral.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized), tier: TierScript([tier, tier]),
            inputs: Self.signalInputs(), factory: CoachSessionFactory(build: { _, _, _ in session }),
            catalog: Self.testCatalog(onDeviceWindow: window), now: now
        )
        let outcome = await runner.runIfDue()
        let insights = try ModelContext(container).fetch(FetchDescriptor<DerivedInsight>())
        return (outcome, insights.first?.sourceFields.count ?? 0)
    }

    /// The model-tokens-per-estimated-token ratio that puts the prompt a
    /// roomy run sent over `fields` at `factor` times what an 8K window
    /// holds after the reply's reserve, and that run's field count.
    private func ratio(
        putting fields: @escaping (Date) -> [ProfileField], at factor: Double
    ) async throws -> (ratio: Double, roomyFields: Int) {
        let roomy = ScriptedInsightSession(Self.scriptedInsight(), measuring: .init(contextSize: 8_192, ratio: 1))
        let (outcome, roomyFields) = try await runMeasured(on: .onDevice, window: 8_192, session: roomy, fields: fields)
        #expect(outcome == .ran(tier: .onDevice))
        #expect(roomy.measured.count == 1)
        let roomyTokens = try #require(roomy.measured.first.map(roomy.tokens(for:)))
        return (factor * Double(8_192 - ContextFit.responseReserve) / Double(roomyTokens), roomyFields)
    }

    /// Expects `session` measured twice and sent the second, fitting prompt.
    private func expectSentTheRefit(_ session: ScriptedInsightSession) {
        #expect(session.measured.count == 2)
        #expect(session.generated == [session.measured.last])
        if let sent = session.generated.last {
            #expect(session.tokens(for: sent) + ContextFit.responseReserve <= 8_192)
        } else {
            Issue.record("nothing was generated")
        }
    }

    // catches (WP-140): an on-device insight sent although the model's own
    // count puts it past the window (bytes / 4 undercounts health JSON), so
    // it fails mid-generation every morning; or a refit that doesn't cut the
    // context (sent unchanged), or cuts all of it.
    @Test("an on-device insight measured past the window is sent with less context")
    func anOverfullInsightIsRefitted() async throws {
        // 20% past the window by count, though inside half by estimate.
        let (ratio, roomyFields) = try await ratio(putting: Self.bulkyProfile(asOf:), at: 1.2)
        let dense = ScriptedInsightSession(Self.scriptedInsight(), measuring: .init(contextSize: 8_192, ratio: ratio))
        let (outcome, fields) = try await runMeasured(on: .onDevice, window: 8_192, session: dense)
        #expect(outcome == .ran(tier: .onDevice))
        expectSentTheRefit(dense)
        #expect(fields > 0)
        #expect(fields < roomyFields)
    }

    // catches (review F1): a refit cut from the budget rather than from what
    // the first assembly used. Selection stopped at a field far past the
    // budget, so a small overshoot cut from the budget still leaves room
    // for every field kept: the same prompt is assembled and measured
    // again, and the run is skipped though dropping a field would fit.
    @Test("a context that stopped short of its budget is still cut by the refit")
    func aRefitCutsWhatWasUsed() async throws {
        let (ratio, roomyFields) = try await ratio(putting: Self.profileStoppingShort(asOf:), at: 1.05)
        #expect(roomyFields == 20)
        let dense = ScriptedInsightSession(Self.scriptedInsight(), measuring: .init(contextSize: 8_192, ratio: ratio))
        let (outcome, fields) = try await runMeasured(
            on: .onDevice, window: 8_192, session: dense, fields: Self.profileStoppingShort(asOf:)
        )
        #expect(outcome == .ran(tier: .onDevice))
        expectSentTheRefit(dense)
        #expect(fields > 0)
        #expect(fields < roomyFields)
    }

    // catches (review F3): an overshoot larger than the field budget skipped
    // as "the coach prompt leaves no room" on the estimate, unmeasured,
    // though the refit keeps one field and that request fits.
    @Test("a refit below the prompt's own estimate is measured, not skipped")
    func aDeepRefitIsMeasured() async throws {
        // Three times what the window holds: the cut exceeds the whole
        // field budget, and the assembler keeps its first field.
        let (ratio, _) = try await ratio(putting: Self.bulkyProfile(asOf:), at: 3)
        let dense = ScriptedInsightSession(Self.scriptedInsight(), measuring: .init(contextSize: 8_192, ratio: ratio))
        let (outcome, fields) = try await runMeasured(on: .onDevice, window: 8_192, session: dense)
        #expect(outcome == .ran(tier: .onDevice))
        expectSentTheRefit(dense)
        #expect(fields == 1)
    }

    // catches (WP-140): a request still past the window after the refit sent
    // anyway (a failure every morning) instead of skipped by name.
    @Test("an insight still past the window after the refit is skipped")
    func anInsightThatStillDoesNotFitSkips() async throws {
        // Most of the window taken by the instructions, and an estimate that
        // overcounts: cutting the overshoot isn't enough.
        let session = ScriptedInsightSession(
            Self.scriptedInsight(), measuring: .init(contextSize: 8_192, fixed: 7_000, ratio: 0.5)
        )
        let (outcome, fields) = try await runMeasured(on: .onDevice, window: 8_192, session: session)
        #expect(outcome == .skipped(.doesNotFit))
        #expect(session.measured.count == 2)
        #expect(session.generated.isEmpty)
        #expect(fields == 0)
    }

    // catches (WP-140): the measurement asked of a cloud insight -- a wait
    // after the consent re-check, before a request that leaves the phone.
    @Test("a cloud insight isn't measured")
    func aCloudInsightIsNotMeasured() async throws {
        let session = ScriptedInsightSession(Self.scriptedInsight(), measuring: .init(contextSize: 8_192, ratio: 100))
        let (outcome, _) = try await runMeasured(on: .privateCloudCompute, window: 8_192, session: session)
        #expect(outcome == .ran(tier: .privateCloudCompute))
        #expect(session.measured.isEmpty)
        #expect(session.generated.count == 1)
    }

    // catches (WP-140, review F1): a refit budget that ignores the reply's
    // reserve, starts from the budget rather than what was used, lets a
    // keep-one context's use exceed the budget, or goes negative.
    @Test("the refit budget drops the measured overshoot from what was used")
    func refittedBudget() {
        let over = ContextFit(tokens: 8_250, contextSize: 8_192)
        let overshoot = 8_250 + ContextFit.responseReserve - 8_192
        #expect(MorningInsightRunner.refittedBudget(used: 3_492, of: 3_596, after: over) == 3_492 - overshoot)
        #expect(MorningInsightRunner.refittedBudget(used: 5_000, of: 3_596, after: over) == 3_596 - overshoot)
        #expect(MorningInsightRunner.refittedBudget(used: 3_492, of: 3_596, after: ContextFit(tokens: 2_000, contextSize: 8_192)) == 3_492)
        #expect(MorningInsightRunner.refittedBudget(used: 500, of: 3_596, after: ContextFit(tokens: 20_000, contextSize: 8_192)) == 0)
    }

    // catches (review F5): a custom prompt that leaves no room for health
    // context sending an insight about nothing, reported as having run.
    @Test("a prompt too long for the window skips the insight") func promptTooLongSkips() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let ephemeral = try Self.makeDefaults()
        let now = try #require(Self.at("2026-09-08 08:00"))
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        // ~9.7 KB (under the editor's 10 KB cap), ~2.4K estimated tokens,
        // against a 3K window (2K one-shot budget).
        _ = try PromptManager(modelContainer: container).save(base: String(repeating: "Be thorough. ", count: 750))
        let notifier = StubInsightNotifier(status: .authorized)
        let (runner, _) = makeRunner(
            container: container, defaults: ephemeral.defaults, enabled: true,
            notifier: notifier, inputs: Self.signalInputs(),
            catalog: Self.testCatalog(onDeviceWindow: 3_000), now: now
        )
        #expect(await runner.runIfDue() == .skipped(.promptTooLong))
        #expect(try ModelContext(container).fetch(FetchDescriptor<DerivedInsight>()).isEmpty)
    }

    @Test("full run persists, notifies without details, and records") func fullRun() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let ephemeral1 = try Self.makeDefaults()
        let defaults = ephemeral1.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let notifier = StubInsightNotifier(status: .authorized)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let (runner, prefs) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: Self.signalInputs(), now: now
        )

        #expect(await runner.runIfDue() == .ran(tier: .onDevice))

        let context = ModelContext(container)
        let insights = try context.fetch(FetchDescriptor<DerivedInsight>())
        #expect(insights.count == 1)
        #expect(insights.first?.sourceProvider.hasPrefix("morningInsight") == true)
        // By default the notification says nothing of the insight.
        let body = try #require(notifier.scheduled.first?.body)
        #expect(!body.contains(Self.scriptedInsight().headline))
        #expect(prefs.lastRun != nil)
        // Once-daily: a second call skips.
        #expect(await runner.runIfDue() == .skipped(.notDue))
    }

    @Test("every gate skips with its own reason") func gates() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let syncDate = try #require(Self.at("2026-09-08 06:00"))
        let now = try #require(Self.at("2026-09-08 08:00"))

        // Disabled.
        let ephemeral2 = try Self.makeDefaults()
        let (offRunner, _) = makeRunner(
            container: container, defaults: ephemeral2.defaults, enabled: false,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), now: now
        )
        #expect(await offRunner.runIfDue() == .skipped(.disabled))

        // Not due (ran today).
        let ephemeral3 = try Self.makeDefaults()
        let doneDefaults = ephemeral3.defaults
        let (doneRunner, donePrefs) = makeRunner(
            container: container, defaults: doneDefaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), now: now
        )
        donePrefs.lastRun = now
        #expect(await doneRunner.runIfDue() == .skipped(.notDue))

        // No fresh sync.
        let ephemeral4 = try Self.makeDefaults()
        let (staleRunner, _) = makeRunner(
            container: container, defaults: ephemeral4.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), now: now
        )
        #expect(await staleRunner.runIfDue() == .skipped(.noFreshSync))

        // Fresh sync from here on.
        try seedSync(container: container, at: syncDate)

        // No tier.
        let ephemeral5 = try Self.makeDefaults()
        let (noTierRunner, _) = makeRunner(
            container: container, defaults: ephemeral5.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            tier: TierScript([nil]),
            inputs: Self.signalInputs(), now: now
        )
        #expect(await noTierRunner.runIfDue() == .skipped(.noTier))

        // Unauthorized (never requests inside the runner).
        let ephemeral6 = try Self.makeDefaults()
        let (deniedRunner, _) = makeRunner(
            container: container, defaults: ephemeral6.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .denied),
            inputs: Self.signalInputs(), now: now
        )
        #expect(await deniedRunner.runIfDue() == .skipped(.unauthorized))

        // No signals.
        let ephemeral7 = try Self.makeDefaults()
        let (emptyRunner, _) = makeRunner(
            container: container, defaults: ephemeral7.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized), now: now
        )
        #expect(await emptyRunner.runIfDue() == .skipped(.noSignals))
    }

    @Test("runner sees Settings writes without relaunch (F1)") func seesFreshToggles() async throws {
        // The app wiring holds TWO instances on one defaults domain
        // (Settings' copy + the runner's); flipping through one must be
        // visible to the other after the runner's reload.
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral8 = try Self.makeDefaults()
        let defaults = ephemeral8.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let settingsCopy = makePrefs(in: defaults, enabled: false)
        let (runner, runnerCopy) = makeRunner(
            container: container, defaults: defaults,
            prefs: InsightPreferences(defaults: defaults),
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), now: now
        )
        #expect(runnerCopy.morningInsightsEnabled == false)
        // The user enables in Settings (a different instance).
        settingsCopy.morningInsightsEnabled = true
        #expect(await runner.runIfDue() == .ran(tier: .onDevice))
    }

    // catches (WP-138 review round 3, F18): the Apple cloud window read
    // moved after the dispatch re-check -- consent withdrawn during the read
    // (up to its time limit) and the insight still sent to Apple, unattended.
    @Test("consent withdrawn during the Apple cloud window read stops the insight")
    func consentWithdrawnDuringTheWindowReadSkips() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral = try Self.makeDefaults()
        let now = try #require(Self.at("2026-09-08 08:00"))
        let route = TierScript([.privateCloudCompute, .privateCloudCompute])
        let builds = SessionBuildCounter()
        let session = ScriptedInsightSession(Self.scriptedInsight())
        let catalog = ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in true },
            pccAvailable: { true },
            pccQuota: { .ok },
            liveTiers: [.onDevice, .privateCloudCompute],
            preparePCCContextSize: { await route.answerFromNow(nil) }
        )
        let (runner, _) = makeRunner(
            container: container, defaults: ephemeral.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized), tier: route,
            inputs: Self.signalInputs(),
            factory: CoachSessionFactory(build: { _, _, _ in
                _ = builds.next()
                return session
            }),
            catalog: catalog, now: now
        )
        #expect(await runner.runIfDue() == .skipped(.tierChangedMidFlight))
        #expect(builds.count == 0)
    }

    @Test("tier flip mid-flight aborts") func toctou() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral9 = try Self.makeDefaults()
        let defaults = ephemeral9.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let (runner, prefs) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            tier: TierScript([.onDevice, nil]),
            inputs: Self.signalInputs(), now: now
        )
        #expect(await runner.runIfDue() == .skipped(.tierChangedMidFlight))
        #expect(prefs.lastRun == nil)
    }

    @Test("notify failure keeps the row but unmarks the day (F5)") func notifyFailureDedupes() async throws {
        struct NotifyBoom: Error {}
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral10 = try Self.makeDefaults()
        let defaults = ephemeral10.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let notifier = StubInsightNotifier(status: .authorized)
        notifier.scheduleError = NotifyBoom()
        let (runner, prefs) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: Self.signalInputs(), now: now
        )
        // Persist happened, notify threw: failed, day unmarked.
        let outcome = await runner.runIfDue()
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(prefs.lastRun == nil)
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<DerivedInsight>()).count == 1)
        // Retry after the outage: succeeds, still exactly one row.
        notifier.scheduleError = nil
        #expect(await runner.runIfDue() == .ran(tier: .onDevice))
        #expect(try context.fetch(FetchDescriptor<DerivedInsight>()).count == 1)
    }

    @Test("dedupe day-boundary honors the injected calendar") func dedupeCalendar() throws {
        // Round-4-sync item 11: Sep-07 23:30Z vs Sep-08 01:00Z straddle
        // a UTC midnight inside one Kiritimati (+14, DST-free) day —
        // same-day under +14, different-day under UTC. Both calendars
        // are explicit, so this holds on ANY host whatever its own time
        // zone: the INJECTED calendar decides, never ambient
        // `Calendar.current`. Pre-fix `persist` hardcoded `.current`,
        // so this pair duplicated on UTC hosts (and agreed everywhere
        // else by luck of geography, not by contract).
        var plus14 = Calendar(identifier: .gregorian)
        plus14.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "Etc/UTC"))
        func at(day: Int, hour: Int, minute: Int) throws -> Date {
            try #require(utc.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute)))
        }
        let a = try at(day: 7, hour: 23, minute: 30)
        let b = try at(day: 8, hour: 1, minute: 0)
        #expect(MorningInsightRunner.isSameInsightDay(a, b, calendar: plus14))
        #expect(!MorningInsightRunner.isSameInsightDay(a, b, calendar: utc))
    }

    @Test("concurrent triggers coalesce into one inference and notify") func concurrentTriggersCoalesce() async throws {
        // Round-7 item 1: two overlapping HOST triggers join one run —
        // single inference, single notify. The readInputs gate parks
        // run 1 mid-flight (the entry flag proves it before trigger 2
        // starts, so trigger 2 deterministically joins instead of
        // racing entry). Without coalescing, trigger 2 would start a
        // second run (2 entries, 2 notifies).
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeralC = try Self.makeDefaults()
        let defaults = ephemeralC.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let notifier = StubInsightNotifier(status: .authorized)
        let signals = Self.signalInputs()
        let gate = InsightTestGate()
        var readEntries = 0
        let (runner, _) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: nil,
            readInputs: {
                readEntries += 1
                await gate.wait()
                return signals
            },
            now: now
        )
        let savedHost = InsightRunnerHost.runner
        InsightRunnerHost.runner = runner
        defer { InsightRunnerHost.runner = savedHost }
        let first = Task { await InsightRunnerHost.runIfDue() }
        let start = Date.now
        while readEntries != 1 {
            await Task.yield()
            if Date.now.timeIntervalSince(start) > 5 {
                Issue.record("first trigger never reached readInputs")
                break
            }
        }
        let second = Task { await InsightRunnerHost.runIfDue() }
        try await Task.sleep(for: .milliseconds(300))
        await gate.open()
        await first.value
        await second.value
        #expect(readEntries == 1)
        #expect(notifier.scheduled.count == 1)
    }

    // catches (WP-177): the score made from what the user keeps from AI in the
    // prompt, its trend against such scores, or the phone's own history
    // changed by the choice.
    @Test("the insight's score leaves out what is kept from AI") func scoreWithoutKeptSignals() async throws {
        func run(_ shared: @escaping (ReadinessInputs) -> ReadinessInputs?) async throws -> (MorningInsightRunner.Outcome, String?, [Int]) {
            let container = try CoreModel.makeContainer(inMemory: true)
            try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
            let ephemeral = try Self.makeDefaults()
            let now = try #require(Self.at("2026-09-08 08:00"))
            let history = ReadinessScoreHistory(file: temporaryKeptFile())
            history.record(score: 50, today: now - 86_400)
            let session = ScriptedInsightSession(Self.scriptedInsight())
            let (runner, _) = makeRunner(
                container: container, defaults: ephemeral.defaults, enabled: true, notifier: StubInsightNotifier(status: .authorized),
                inputs: Self.signalInputs(), sharedWithAI: shared, factory: CoachSessionFactory(build: { _, _, _ in session }), history: history, now: now
            )
            return (await runner.runIfDue(), session.generated.first, history.recentScores(today: now + 86_400))
        }
        let (_, whole, scores) = try await run { _ in nil }
        #expect(whole?.contains("based on 3 of 4 signals") == true)
        #expect(whole?.contains("vs recent average") == true)
        let (_, part, samePartScores) = try await run { var inputs = $0; inputs.hrvRatio = nil; return inputs }
        #expect(part?.contains("(based on 2 of 4 signals)") == true)
        #expect(samePartScores == scores)
        // The kept signal has no reading today: the same score, no trend.
        let (_, trendless, _) = try await run { $0 }
        #expect(trendless?.contains("based on 3 of 4 signals") == true)
        #expect(trendless?.contains("vs recent average") == false)
        let (outcome, none, _) = try await run { _ in ReadinessInputs() }
        #expect(outcome == .skipped(.noSignals))
        #expect(none == nil)
    }

    // catches (WP-176): an insight saved and posted after AI was turned off
    // while it was being written.
    @Test("AI turned off while an insight is written stops it") func aiTurnedOffMeanwhile() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral = try Self.makeDefaults()
        let notifier = StubInsightNotifier(status: .authorized)
        let ai = AISwitch()
        let session = ScriptedInsightSession(Self.scriptedInsight())
        let (runner, prefs) = makeRunner(
            container: container, defaults: ephemeral.defaults, enabled: true, notifier: notifier, inputs: Self.signalInputs(),
            // The session is built just before the model writes.
            factory: CoachSessionFactory(build: { _, _, _ in ai.isOn = false; return session }),
            catalog: ModelCatalog(onDeviceAvailable: { true }, isAIOn: { ai.isOn }),
            now: try #require(Self.at("2026-09-08 08:00"))
        )
        #expect(await runner.runIfDue() == .skipped(.noTier))
        #expect(notifier.scheduled.isEmpty)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<DerivedInsight>()) == 0)
        #expect(prefs.lastRun == nil)
    }

    @MainActor private final class AISwitch { var isOn = true }

    // catches (WP-179): an insight saved and posted after a wipe began while
    // it was being written.
    @Test("a wipe begun while an insight is written stops it") func wipeBegunMeanwhile() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral = try Self.makeDefaults()
        let notifier = StubInsightNotifier(status: .authorized)
        let (runner, prefs) = makeRunner(
            container: container, defaults: ephemeral.defaults, enabled: true, notifier: notifier,
            inputs: Self.signalInputs(), isWiping: { true }, now: try #require(Self.at("2026-09-08 08:00"))
        )
        #expect(await runner.runIfDue() == .skipped(.disabled))
        #expect(notifier.scheduled.isEmpty)
        #expect(prefs.lastRun == nil)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<DerivedInsight>()) == 0)
    }

    @Test("dispatch re-check skips a run completed mid-flight") func dispatchRecheckSkips() async throws {
        // Round-7 item 1, true-once half: runner S parks post-gate at
        // readInputs; runner F (same defaults) completes fully, setting
        // lastRun; S resumes into the set day and must SKIP at dispatch
        // (no second persist/notify). Fully ordered (flags + awaits,
        // no timing assumptions): entry flag → F awaited → gate opened.
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeralD = try Self.makeDefaults()
        let defaults = ephemeralD.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let notifier = StubInsightNotifier(status: .authorized)
        let signals = Self.signalInputs()
        let gate = InsightTestGate()
        var readEntries = 0
        let (runnerS, _) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: nil,
            readInputs: {
                readEntries += 1
                await gate.wait()
                return signals
            },
            now: now
        )
        let (runnerF, _) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: signals, now: now
        )
        let slow = Task { await runnerS.runIfDue() }
        let start = Date.now
        while readEntries != 1 {
            await Task.yield()
            if Date.now.timeIntervalSince(start) > 5 {
                Issue.record("slow run never reached readInputs")
                break
            }
        }
        #expect(await runnerF.runIfDue() == .ran(tier: .onDevice))
        await gate.open()
        let slowOutcome = await slow.value
        #expect(slowOutcome == .skipped(.notDue))
        #expect(notifier.scheduled.count == 1)
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<DerivedInsight>()).count == 1)
    }

    @Test("failed run does not strand its retry") func failedRunRetryRuns() async throws {
        // Round-8 item 10: a first-run failure (`lastRun` unset) must
        // be retryable — the trigger right after completion must RUN
        // (and, with a healed session, succeed), not join a settled
        // slot and silently skip, leaving no insight that day. The
        // window itself is scheduler-timed (closed by construction:
        // the task clears its own slot in its tail); this pins the
        // retry contract it threatened: fail, then succeed, one notify.
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeralR = try Self.makeDefaults()
        let defaults = ephemeralR.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let notifier = StubInsightNotifier(status: .authorized)
        let counter = SessionBuildCounter()
        let insight = Self.scriptedInsight()
        let factory = CoachSessionFactory(build: { _, _, _ in
            counter.next() == 1 ? ThrowingSession() as any CoachSession : ScriptedInsightSession(insight)
        })
        let (runner, _) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: notifier, inputs: Self.signalInputs(), factory: factory, now: now
        )
        let savedHost = InsightRunnerHost.runner
        InsightRunnerHost.runner = runner
        defer { InsightRunnerHost.runner = savedHost }
        await InsightRunnerHost.runIfDue() // fails (throwing session)
        await InsightRunnerHost.runIfDue() // must RUN again, then succeed
        #expect(counter.count == 2)
        #expect(notifier.scheduled.count == 1)
    }

    @Test("quiesced host runs nothing") func quiescedHostNoOps() async throws {
        // Round-10 item 1: post-wipe triggers must not infer, persist,
        // or notify — a latched host returns before touching the runner.
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeralQ = try Self.makeDefaults()
        let now = try #require(Self.at("2026-09-08 08:00"))
        let counter = SessionBuildCounter()
        let factory = CoachSessionFactory(build: { _, _, _ in
            _ = counter.next()
            return ScriptedInsightSession(Self.scriptedInsight())
        })
        let (runner, _) = makeRunner(
            container: container, defaults: ephemeralQ.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), factory: factory, now: now
        )
        let savedHost = InsightRunnerHost.runner
        let savedQuiesce = InsightRunnerHost.quiesceCheck
        InsightRunnerHost.runner = runner
        InsightRunnerHost.quiesceCheck = { true }
        defer {
            InsightRunnerHost.runner = savedHost
            InsightRunnerHost.quiesceCheck = savedQuiesce
        }
        await InsightRunnerHost.runIfDue()
        #expect(counter.count == 0)
    }

    @Test("hostile session error is redacted in the failure") func hostileErrorRedacted() async throws {
        // Round-10 item 6: the runner's failure message renders in
        // Diagnostics — a session error carrying a token-shaped secret
        // must arrive redacted (D11), never via a raw
        // `String(describing:)`.
        struct HostileBoom: Error {
            let detail: String
        }
        final class HostileSession: CoachSession, Sendable {
            let detail: String
            init(detail: String) { self.detail = detail }
            var isResponding: Bool { false }
            func prewarm() {}
            func contextFit(adding prompt: String) async -> ContextFit? { nil }
            func servedModelID() async -> String? { nil }
            func respond(to prompt: String) async throws -> String { throw HostileBoom(detail: detail) }
            func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
                throw HostileBoom(detail: detail)
            }
            func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
                let detail = detail
                return AsyncThrowingStream { $0.finish(throwing: HostileBoom(detail: detail)) }
            }
        }
        let token = "sk-ant-hostileKey0123456789"
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeralH = try Self.makeDefaults()
        let now = try #require(Self.at("2026-09-08 08:00"))
        let factory = CoachSessionFactory(build: { _, _, _ in HostileSession(detail: "stream blew up: \(token)") })
        let (runner, _) = makeRunner(
            container: container, defaults: ephemeralH.defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), factory: factory, now: now
        )
        let outcome = await runner.runIfDue()
        guard case .failed(let message) = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(message.contains("[REDACTED]"))
        #expect(!message.contains(token))
    }

    @Test("generation failure records nothing") func failure() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        try seedSync(container: container, at: try #require(Self.at("2026-09-08 06:00")))
        let ephemeral11 = try Self.makeDefaults()
        let defaults = ephemeral11.defaults
        let now = try #require(Self.at("2026-09-08 08:00"))
        let factory = CoachSessionFactory(build: { _, _, _ in ThrowingSession() })
        let (runner, prefs) = makeRunner(
            container: container, defaults: defaults, enabled: true,
            notifier: StubInsightNotifier(status: .authorized),
            inputs: Self.signalInputs(), factory: factory, now: now
        )
        let outcome = await runner.runIfDue()
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(prefs.lastRun == nil)
    }
}
