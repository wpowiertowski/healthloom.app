// MorningInsightRunner.swift
//
// WP-34 (implementation-plan.md): the unattended morning-insight pipeline.
// One function, ordered gates, each with a named skip reason:
//
//   enabled? → due today (5am+)? → sync fresh since 5am? → tier routed?
//   → notification authorized? → readiness signals? → tier re-checked at
//   dispatch (TOCTOU: gates can flip between scheduling and serving —
//   consent withdrawn mid-flight must not serve PCC) → measured fit
//   (on-device; WP-140) → generate → persist
//   → notify → record.
//
// The runner never requests notification permission itself: the only
// in-context moment is the Settings toggle ("in context, not at launch"),
// so an unauthorized status is a skip, not a prompt. Failures record
// nothing — the next launch retries.
//
// Invocation (both call the same entry; the once-daily guard dedupes):
// foreground `scenePhase(.active)` for the usual case, and the BG-sync
// completion path (via `InsightRunnerHost`, the Sendable holder below —
// the static BG context can't capture `AppEnvironment`) for overnights.
// PCC generation inside a BG task is attempted like any other tier; a
// time-box failure surfaces as `.failed` and the foreground retry covers
// it, since nothing is recorded on failure. Deliberately no on-device
// fallback when the routed tier fails (F4): fail-closed — a PCC-preferring
// user gets no insight rather than a wrong-tier one — and the `.failed`
// log above makes that choice observable instead of silent.

import CoachKit
import CoreModel
import Foundation
import os
import SwiftData
import SyncKit

@MainActor
struct MorningInsightRunner {
    // F4: failures are logged here (the only place outcomes are produced),
    // so both discarding call sites (the host and the scene-phase hook)
    // stay thin. The message is the failure case — static reasons, counts,
    // typed model errors — never insight text or health values.
    private static let logger = Logger(subsystem: "app.healthloom", category: "MorningInsight")
    /// `sourceProvider` stamped on persisted insights. A namespace, not a
    /// `ProviderID`: these rows are insight deliveries, and the tier that
    /// served is in the trace (WP-30 reads `ChatTurn`, not this).
    static let insightSourceProvider = "morningInsight"

    enum SkipReason: Equatable {
        case disabled
        case notDue
        case noFreshSync
        case noTier
        case tierChangedMidFlight
        case unauthorized
        case noSignals
        /// WP-102 (review F5): the coach prompt alone leaves no room for
        /// health context in the tier's window. An insight without the
        /// data would read as one about it, so the run is skipped.
        case promptTooLong
        /// WP-140: measured on-device, the request runs past the model's
        /// window even after the context was cut by the measured overshoot.
        /// Sending it would fail as `contextSizeExceeded` mid-generation.
        case doesNotFit
    }

    // `failed` carries the message as a String (not Error) so the outcome
    // stays Equatable for tests — the message is diagnostics, identity is
    // the case.
    enum Outcome: Equatable {
        case ran(tier: ModelTier)
        case skipped(SkipReason)
        case failed(String)
    }

    struct Dependencies {
        let container: ModelContainer
        let prefs: InsightPreferences
        let notifier: any InsightNotifying
        let factory: CoachSessionFactory
        let assembler: ContextAssembler
        let promptManager: PromptManager
        let history: ReadinessScoreHistory
        let availability: any CoachAvailabilityChecking
        let catalog: ModelCatalog
        /// Fresh reads at call time (gates flip): evaluated at scheduling
        /// AND re-evaluated just before generation (TOCTOU). Async because
        /// on-device availability is a live async read, not a cached flag.
        let routeTier: () async -> ModelTier?
        /// HealthKit boundary seam: production reads the provider, tests
        /// inject inputs (simulator HealthKit is always empty, which
        /// would force `.noSignals` and make generation untestable).
        let readInputs: () async -> ReadinessInputs
        /// The inputs without what the user keeps from AI; nil when that is
        /// none of them (`KnowledgeStore`).
        let sharedWithAI: (ReadinessInputs) throws -> ReadinessInputs?
        /// A wipe has begun (`WipeQuiesce`).
        let isWiping: () -> Bool
        let now: () -> Date
        let calendar: Calendar
    }

    private let deps: Dependencies

    init(deps: Dependencies) {
        self.deps = deps
    }

    @discardableResult
    func runIfDue() async -> Outcome {
        let outcome = await run()
        // F4: a persistent failure (PCC pre-flip, assembler regression)
        // would otherwise be invisible — daily, silent, unmeasured.
        if case .failed(let message) = outcome {
            Self.logger.error("morning insight failed: \(message, privacy: .private)")
        }
        // WP-102 (review R2-3): a prompt too long for the window skips every
        // day until it's shortened -- log it as loudly as a failure.
        if case .skipped(.promptTooLong) = outcome {
            Self.logger.error("morning insight skipped: the coach prompt leaves no room for health context")
        }
        if case .skipped(.doesNotFit) = outcome {
            Self.logger.error("morning insight skipped: the request runs past the on-device window after trimming")
        }
        return outcome
    }

    private func run() async -> Outcome {
        // F1: the runner's prefs instance is not the one Settings writes
        // (it lives for days) — reload from defaults first so a fresh
        // toggle is visible without relaunch.
        deps.prefs.reload()
        guard deps.prefs.morningInsightsEnabled else { return .skipped(.disabled) }
        let now = deps.now()
        guard InsightScheduler.shouldRun(lastRun: deps.prefs.lastRun, now: now, calendar: deps.calendar) else {
            return .skipped(.notDue)
        }
        guard Self.syncFreshSince5am(in: deps.container, now: now, calendar: deps.calendar) else {
            return .skipped(.noFreshSync)
        }
        guard let tier = await deps.routeTier() else { return .skipped(.noTier) }
        guard await deps.notifier.authorizationStatus() == .authorized else {
            return .skipped(.unauthorized)
        }
        do {
            let inputs = await deps.readInputs()
            let readiness = ReadinessEngine.score(
                inputs: inputs,
                recentScores: deps.history.recentScores(today: now)
            )
            guard readiness.signalsUsed > 0 else { return .skipped(.noSignals) }
            // The serving tier's own window, for a one-shot request (WP-102):
            // the assembler's old default was the on-device figure, which trimmed
            // an Apple cloud insight's context to a fraction of what that
            // tier can take. Half the window on either tier: the margin the
            // bytes/4 estimate needs (`ModelCatalog.onDeviceBudget`,
            // `pccBudget`). On Apple's cloud the window is read from Apple
            // (WP-138, a bounded wait): prepared before the re-check below,
            // so the re-check stays the last wait before anything goes to
            // Apple (an on-device run may still measure after it; WP-140).
            await deps.catalog.prepareBudget(for: tier)
            // Dispatch re-check (TOCTOU): consent/toggles may have flipped
            // since scheduling. A changed or vanished tier aborts — a
            // withdrawn PCC consent must never serve PCC unattended.
            guard await deps.routeTier() == tier else { return .skipped(.tierChangedMidFlight) }

            // The model gets a score made without what the user keeps from
            // AI, read after the waits above. Then there's no trend: the
            // scores before were made with it.
            let shared = try deps.sharedWithAI(inputs)
                .map { ReadinessEngine.score(inputs: $0, recentScores: []) } ?? readiness
            guard shared.signalsUsed > 0 else { return .skipped(.noSignals) }
            let instructions = try deps.promptManager.effectivePrompt()
            let promptTokens = PromptManager.estimatedTokens(for: instructions)
            var context = try deps.assembler.assemble(
                for: .dailyInsight,
                now: now,
                tokenBudget: deps.catalog.tokenBudget(for: tier),
                promptTokens: promptTokens
            )
            guard !context.promptOverBudget else { return .skipped(.promptTooLong) }
            let session = deps.factory.makeSession(
                for: .oneShot,
                instructions: instructions,
                tier: tier
            )
            var prompt = DailyInsight.prompt(readiness: shared, context: context.context)
            // WP-140: measured before sending, as chat does (WP-86). The
            // budget counts bytes / 4, which undercounts health JSON; the
            // even split is the margin, and this measures the instructions
            // and the prompt in the model's own tokens. (The insight's
            // schema is added when generating and isn't counted: it comes
            // out of the reply's reserve.) Only the on-device model can
            // count (`contextFit` is nil elsewhere), and an on-device
            // insight never leaves the phone, so this wait after the
            // re-check above can't carry a withdrawn consent anywhere.
            // Over the window: assemble once more, the overshoot below what
            // the first assembly used, then measure again; still over skips
            // the run. No `promptOverBudget` check on the second assembly:
            // under any budget it keeps at least one field, and the second
            // measurement, not the estimate, decides.
            if tier == .onDevice, let fit = await session.contextFit(adding: prompt), !fit.fits {
                context = try deps.assembler.assemble(
                    for: .dailyInsight,
                    now: now,
                    tokenBudget: Self.refittedBudget(
                        used: context.estimatedTokens,
                        of: deps.catalog.tokenBudget(for: tier),
                        after: fit
                    ),
                    promptTokens: promptTokens
                )
                prompt = DailyInsight.prompt(readiness: shared, context: context.context)
                if let refit = await session.contextFit(adding: prompt), !refit.fits {
                    return .skipped(.doesNotFit)
                }
            }
            let generator = DailyInsightGenerator {
                session
            }
            let insight = try await generator.insight(forPrompt: prompt)
            // Dispatch re-check (round-7 item 1, true-once): another
            // run may have completed between this run's gate and now —
            // the gate read a stale `lastRun`, but inference takes long
            // enough (BG + foreground overlap) for a full run to land
            // in between. Reload and re-verify the once-daily guard: a
            // set `lastRun` skips instead of double-persisting +
            // double-notifying (which would also contradict the
            // header's dedupe claim).
            deps.prefs.reload()
            guard InsightScheduler.shouldRun(lastRun: deps.prefs.lastRun, now: deps.now(), calendar: deps.calendar) else {
                return .skipped(.notDue)
            }
            // AI turned off while it was being written: nothing is kept or
            // posted.
            guard deps.catalog.isAIOn() else { return .skipped(.noTier) }
            // Nor when a wipe began meanwhile.
            guard !deps.isWiping() else { return .skipped(.disabled) }
            try Self.persist(insight, tier: tier, fields: context.context.fields, now: now, in: deps.container, calendar: deps.calendar)
            let content = InsightNotificationContent.make(
                headline: insight.headline,
                suggestions: insight.suggestions,
                fullText: deps.prefs.lockScreenDetails
            )
            try await deps.notifier.schedule(title: content.title, body: content.body)
            deps.history.record(score: readiness.score, today: now)
            deps.prefs.lastRun = now
            return .ran(tier: tier)
        } catch {
            // Round-10 item 6: redacted (D11) — the failure message
            // renders in Diagnostics, same bearer-token/URL surface
            // SyncEngine redacts.
            return .failed(SyncLogRedactor.redact(String(describing: error)))
        }
    }

    /// WP-140: the estimated budget for a second assembly after a measured
    /// overflow -- what the first assembly used, less the overshoot in real
    /// tokens. From what was used, not from the budget (review F1): fields
    /// are kept in order up to the first that doesn't fit, so the first
    /// assembly can stop well short of its budget, and a cut smaller than
    /// that gap would assemble the same prompt again. `used` is capped at
    /// `budget` (the keep-one fallback can exceed it). The estimate
    /// undercounts real tokens (bytes / 4 against a tokenizer that reads
    /// health JSON at ~1.5x), so removing as many estimated tokens as the
    /// overshoot removes at least that many real ones.
    static func refittedBudget(used: Int, of budget: Int, after fit: ContextFit) -> Int {
        let overshoot = fit.tokens + ContextFit.responseReserve - fit.contextSize
        return max(min(used, budget) - max(overshoot, 0), 0)
    }

    /// Fresh-sync gate over existing `SyncState` rows: some sync completed
    /// since today's 5am. Pure over the fetched dates (the fetch is the
    /// only impure step) so tests drive it without SwiftData.
    static func syncFreshSince5am(lastSync: Date?, now: Date, calendar: Calendar) -> Bool {
        InsightScheduler.syncAllowsRun(lastSync: lastSync, now: now, calendar: calendar)
    }

    private static func syncFreshSince5am(in container: ModelContainer, now: Date, calendar: Calendar) -> Bool {
        let context = ModelContext(container)
        let states = (try? context.fetch(FetchDescriptor<SyncState>())) ?? []
        return syncFreshSince5am(
            lastSync: states.newestSyncedAt,
            now: now,
            calendar: calendar
        )
    }

    /// Same-day predicate for the F5 replace-don't-duplicate rule
    /// (round-4-sync item 11): pure so tests pin it under explicit
    /// non-system calendars — the boundary is the INJECTED calendar,
    /// never ambient `Calendar.current`.
    static func isSameInsightDay(_ a: Date, _ b: Date, calendar: Calendar) -> Bool {
        calendar.isDate(a, inSameDayAs: b)
    }

    private static func persist(
        _ insight: DailyInsight,
        tier: ModelTier,
        fields: [ProfileField],
        now: Date,
        in container: ModelContainer,
        calendar: Calendar
    ) throws {
        let context = ModelContext(container)
        // F5 day-dedupe: notify can throw *after* this insert (revoked
        // mid-flight), and `lastRun` is only recorded after notify — so a
        // retry would persist a second identical row. Same-day rows are
        // replaced, never duplicated; the plan's only-on-success rule
        // still refers to `lastRun`, which stays unset on failure.
        // Round-4-sync item 11: `deps.calendar`, never
        // `Calendar.current` — the dedupe day-boundary must agree with
        // the scheduling gates above, or a retry under a non-system
        // calendar duplicates instead of replacing.
        let stale = try context.fetch(FetchDescriptor<DerivedInsight>()).filter {
            $0.sourceProvider.hasPrefix(insightSourceProvider)
                && Self.isSameInsightDay($0.createdAt, now, calendar: calendar)
        }
        for row in stale {
            context.delete(row)
        }
        context.insert(DerivedInsight(
            text: ([insight.headline] + insight.suggestions).joined(separator: "\n"),
            createdAt: now,
            sourceProvider: "\(insightSourceProvider).\(tier.rawValue)",
            sourceFields: fields.map(\.key)
        ))
        try context.save()
    }
}

/// Sendable holder so the static background-sync context (which cannot
/// capture `AppEnvironment`) and the foreground scene-phase hook share one
/// configured runner. Set once in `AppEnvironment.init`.
enum InsightRunnerHost {
    @MainActor static var runner: MorningInsightRunner?

    /// Quiesce probe (round-10 item 1): production wires
    /// `{ WipeQuiesce.isLatched }` (set once in `AppEnvironment.init`,
    /// next to `runner`); tests script it. A latched host runs nothing
    /// — post-wipe insights would write `DerivedInsight` rows and a
    /// fresh `lastRun` over cleared state.
    @MainActor static var quiesceCheck: () -> Bool = { false }

    /// In-flight run (round-7 item 1): concurrent triggers (scene-phase
    /// hook + BG completion) JOIN one run instead of double-inferring +
    /// double-notifying — the once-daily guard alone cannot dedupe them
    /// (both pass it while `lastRun` is still unset). Check-and-claim is
    /// synchronous on the MainActor (no suspension between), so no
    /// second run slips in. A joiner adopts the run's outcome.
    @MainActor private static var inFlight: Task<Void, Never>?

    static func runIfDue() async {
        // Round-10 item 1: quiesced means NO work — not even joining
        // (a join is harmless but the contract is total silence).
        guard !quiesceCheck() else { return }
        if let running = inFlight {
            await running.value
            return
        }
        guard let runner else { return }
        // Round-8 item 10: the TASK clears the slot (converging on
        // `SyncEngine.sync` + `TipStore.runLoad`'s proven shape) — the
        // old launcher-clears left a post-completion/pre-clear window
        // where an arrival joined a settled task and silently skipped
        // its run. That window specifically ate first-run RETRIES
        // (failed, `lastRun` unset — the retry is correct and expected,
        // and dropping it meant no insight that day). Create-then-claim
        // is atomic here: the child inherits MainActor, so it cannot
        // execute before this task's first suspension (`await` below).
        // Explicit `@MainActor` (the creator may run anywhere): the
        // slot assignment below stays synchronous with the guarded
        // check, and the child still cannot execute before it.
        let task = Task<Void, Never> { @MainActor [runner] in
            defer { inFlight = nil }
            await runner.runIfDue()
        }
        inFlight = task
        await task.value
    }
}
