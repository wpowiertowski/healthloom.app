// CoachOrchestrator.swift
//
// WP-27 (implementation-plan.md step 2): owns prompt assembly (always via
// `PromptManager` => safety suffix on every tier, D10/D8), context
// snapshotting, dispatch through `CoachSessionFactory` (WP-22), and error
// normalization into `CoachError`.
//
// Escalation (D14.2) is offer-only: on-device context-over-budget (reported
// by WP-20's `promptOverBudget`), a conversation whose measured transcript
// no longer fits the on-device window (WP-86), or an explicit "deeper
// analysis" request returns `.escalationOffer`, never an automatic tier
// switch. The UI renders
// the offer; switching stays a user action (D14.2).

import CoreModel
import Foundation
import FoundationModels

/// Why the orchestrator offers a bigger tier instead of answering.
public enum EscalationReason: String, Sendable, Equatable {
    /// The assembled context (prompt reserve included) overflowed the
    /// on-device window.
    case contextOverBudget
    /// The user explicitly asked for deeper analysis.
    case deeperAnalysisRequested
    /// The conversation so far plus this turn won't fit the on-device
    /// window (WP-86), measured by the model's tokenizer before sending.
    /// Distinct from `contextOverBudget`: this turn alone fits; the
    /// session's transcript is what filled the window.
    case conversationFull
}

/// One orchestrated turn. Either a model reply or an escalation offer --
/// both carry the persisted snapshot ID so the trace UI (WP-32) links
/// offers exactly like replies.
public enum OrchestratorTurn: Sendable, Equatable {
    /// `didTrim` surfaces WP-20's fields-dropped signal on the reply (WP-27
    /// review §3, option b): trimmed-but-fitting turns answer, deliberately
    /// without an escalation offer (per-turn offers on every rich-profile
    /// turn would be offer fatigue -- the context fit, only reduced), and
    /// the UI can render a quiet "reduced context" affordance instead.
    /// Only `promptOverBudget` (the prompt itself can't fit) offers.
    case reply(text: String, snapshotID: UUID, info: TurnInfo)
    case escalationOffer(reason: EscalationReason, snapshotID: UUID)
}

/// Reply metadata (F4): the third associated value was the signal --
/// at four flags the tuple became match-noise across every call site, and
/// the serving-tier stamp (D15) is already coming. One struct, memberwise
/// defaults, `Equatable` so tests compare whole values.
public struct TurnInfo: Sendable, Equatable {
    /// Fields were dropped to fit the window (quiet reduced-context
    /// affordance; only `promptOverBudget` offers).
    public var didTrim: Bool
    /// PCC quota is near its daily limit (D14.3 -- the UI says so).
    public var quotaWarning: Bool
    /// When the framework provides one, the quota reset date both warning
    /// and fallback replies carry (round-2 F7 -- previously threaded into
    /// the enum and discarded at the only consumer). Nil means unstated.
    public var quotaResetDate: Date?
    /// The turn was requested on this tier but served on-device after
    /// quota exhaustion (D14.3 -- the UI says so: "PCC limit reached,
    /// answered on-device"). Nil when the serving tier is the requested
    /// tier. Offers pass through untouched (no serving happened).
    public var fellBackFromTier: ModelTier?
    public init(didTrim: Bool = false, quotaWarning: Bool = false, fellBackFromTier: ModelTier? = nil, quotaResetDate: Date? = nil) {
        self.didTrim = didTrim
        self.quotaWarning = quotaWarning
        self.fellBackFromTier = fellBackFromTier
        self.quotaResetDate = quotaResetDate
    }
}

/// Owns the turn pipeline. A `@MainActor final class` like its
/// collaborators (`PromptManager`, `ContextAssembler`,
/// `CoachSessionFactory` are all actor-isolated classes, not `Sendable`
/// values). Session construction stays injected (defaulting to the live
/// on-device factory) so unit tests script the model seam and the
/// suffix/escalation/snapshot assertions run on both matrix toolchains
/// without a model.
@MainActor
public final class CoachOrchestrator: Sendable {
    /// `let`, not `var` (WP-27 review O4): collaborators are fixed at
    /// construction -- any holder could otherwise swap the factory
    /// mid-stream and the compiler wouldn't stop it. Tests construct fresh
    /// orchestrators rather than mutating.
    public let prompts: PromptManager
    public let assembler: ContextAssembler
    public let sessions: CoachSessionFactory
    /// Per-tier session factories (F2 finding 2). `sessions` serves
    /// on-device; any other dispatched tier MUST have an entry here --
    /// without one, `respond` throws instead of silently answering from
    /// whatever provider `sessions` was built with (e.g. a PCC-sized
    /// context fed to the on-device model, dying with no escalation offer).
    /// The app wires Claude (WP-85) and the Apple cloud (WP-125, live with
    /// its entitlement since WP-138).
    public let providerFactories: [ModelTier: CoachSessionFactory]
    public let catalog: ModelCatalog

    public init(
        prompts: PromptManager,
        assembler: ContextAssembler,
        sessions: CoachSessionFactory = CoachSessionFactory(),
        providerFactories: [ModelTier: CoachSessionFactory] = [:],
        catalog: ModelCatalog? = nil
    ) {
        self.prompts = prompts
        self.assembler = assembler
        self.sessions = sessions
        self.providerFactories = providerFactories
        // Nil means the live wiring. Not a default argument (`= .live()`)
        // because default arguments evaluate outside actor isolation and
        // the live catalog reads the MainActor-bound availability gate.
        self.catalog = catalog ?? ModelCatalog.live()
    }

    /// Runs one turn on `tier`: effective prompt (suffix always on) as
    /// session instructions, assembled + snapshotted context framed as data
    /// under the user message, dispatch through the session factory, errors
    /// normalized to `CoachError`.
    ///
    /// - Parameter tokenBudget: context window for this turn. Defaults to
    ///   the tier's own window (`ModelCatalog.tokenBudget(for:)` -- WP-27
    ///   review §5), so PCC turns aren't silently trimmed to 4K and
    ///   on-device turns escalate when they should. Explicit override stays
    ///   for tests forcing the escalation path.
    public func respond(
        to message: String,
        purpose: ContextAssembler.Purpose = .chat,
        tier: ModelTier = .onDevice,
        tools: [any Tool] = [],
        toolSetID: String? = nil,
        tokenBudget: Int? = nil
    ) async throws(CoachError) -> OrchestratorTurn {
        // Shared quota pre-dispatch (round-7 item 13 — same route
        // `stream` takes). Availability stays green on fallback (the
        // turn CAN run — via on-device) and the reply carries the
        // fallback flag so the UI says so (D14.3). Offers are suppressed
        // on fallback turns (round-2 F3): the offered rung would be the
        // exhausted PCC tier itself — accept loops forever.
        // WP-138: the budget's inputs are read first, so no wait falls
        // between the route's consent/quota checks and the request.
        await catalog.prepareBudget(for: tier)
        try Self.throwIfStopped()
        let route = try quotaRoute(for: tier)
        let turn = try await runTurn(
            to: message,
            purpose: purpose,
            tier: route.serving,
            tools: tools,
            toolSetID: toolSetID,
            tokenBudget: route.fellBackFrom != nil ? nil : tokenBudget,
            quotaWarning: route.quotaWarning,
            quotaResetDate: route.quotaResetDate,
            suppressOffers: route.suppressOffers
        )
        guard case .reply(let text, let snapshotID, var info) = turn else {
            return turn
        }
        info.fellBackFromTier = route.fellBackFrom
        return .reply(text: text, snapshotID: snapshotID, info: info)
    }

    /// One streaming turn (round-7 item 13): the chat path's shared
    /// mechanism. Same prelude as `respond` (catalog gate, key defense,
    /// quota pre-dispatch with fallback, prompt, assemble, offer
    /// checks, provider resolution) — then the session's LIVE stream
    /// instead of a one-shot answer, so streaming UX (draft deltas,
    /// stop button, partial persist) is preserved while quota
    /// fallback, escalation offers, and keyless-tier defense actually
    /// fire on the real chat path. Either an offer (render, don't
    /// answer) or a live stream with its snapshot ID + reply info +
    /// the ACTUAL serving tier (quota fallback serves on-device).
    /// MainActor-local (streams never cross isolation domains).
    public enum StreamTurn {
        case offer(reason: EscalationReason, snapshotID: UUID)
        case live(
            deltas: AsyncThrowingStream<String, Error>,
            snapshotID: UUID,
            info: TurnInfo,
            servingTier: ModelTier,
            /// The serving session's `servedModelID()`, for after `deltas`
            /// finishes (WP-87): only the session knows, and only then.
            servedModelID: @MainActor () async -> String?
        )
    }

    public func stream(
        to message: String,
        purpose: ContextAssembler.Purpose = .chat,
        tier: ModelTier = .onDevice,
        tools: [any Tool] = [],
        toolSetID: String? = nil,
        tokenBudget: Int? = nil
    ) async throws(CoachError) -> StreamTurn {
        // WP-138: as `respond` -- read the budget's inputs before the route.
        await catalog.prepareBudget(for: tier)
        try Self.throwIfStopped()
        let route = try quotaRoute(for: tier)
        let planned = try await prepareTurn(
            to: message,
            purpose: purpose,
            tier: route.serving,
            tools: tools,
            toolSetID: toolSetID,
            tokenBudget: route.fellBackFrom != nil ? nil : tokenBudget,
            suppressOffers: route.suppressOffers
        )
        switch planned {
        case .offer(let reason, let snapshotID):
            return .offer(reason: reason, snapshotID: snapshotID)
        case .ready(_, let assembled, let session, let prompt, let context):
            // The session's stream with its failures normalized (WP-86):
            // a raw framework error reached the chat as its debug text
            // ("Provided 10,890 tokens, but the maximum allowed is
            // 8,192"), which `CoachError` exists to prevent (D11).
            // Gates, defense, fallback, and offers all fired above;
            // nothing below can add to them.
            var info = TurnInfo(
                didTrim: assembled.didTrim,
                quotaWarning: route.quotaWarning,
                quotaResetDate: route.quotaResetDate
            )
            info.fellBackFromTier = route.fellBackFrom
            return .live(
                deltas: Self.normalizing(
                    session.stream(to: prompt), on: route.serving,
                    onEnd: { completed in if completed { context.completed() } }
                ),
                snapshotID: assembled.snapshotID,
                info: info,
                servingTier: route.serving,
                servedModelID: { await session.servedModelID() }
            )
        }
    }

    /// After each wait before a request: the turn may have been stopped
    /// meanwhile, by the user or by something taken back (WP-177). Then
    /// nothing more is put together or sent. The caller, whose task is
    /// cancelled, shows no error.
    private static func throwIfStopped() throws(CoachError) {
        if Task.isCancelled { throw .underlying("Stopped.") }
    }

    /// Quota pre-dispatch shared by `respond` and `stream` (round-7
    /// item 13): resolves the serving tier, warning bits, and whether
    /// offers are suppressed — one decision point, not two parallel
    /// quota arms.
    private struct QuotaRoute {
        var serving: ModelTier
        var quotaWarning: Bool
        var quotaResetDate: Date?
        var suppressOffers: Bool
        var fellBackFrom: ModelTier?
    }

    private func quotaRoute(for tier: ModelTier) throws(CoachError) -> QuotaRoute {
        guard catalog.isEnabled(tier) else {
            throw .tierUnavailable(tier: tier, reason: Self.unavailableReason(for: tier, in: catalog))
        }
        // Defense in depth (WP-27 review §4): the catalog gate should have
        // stopped a keyless tier first, but a TOCTOU key deletion (or a
        // miswired `hasKey`) must throw before any dispatch, never build a
        // keyless session.
        guard !tier.requiresAPIKey || catalog.hasKey(tier) else {
            throw CoachError.missingCredential(tier: tier)
        }
        if tier == .privateCloudCompute {
            switch catalog.pccQuota() {
            case .exhausted(let resetDate):
                guard catalog.isEnabled(.onDevice) else {
                    throw .tierUnavailable(tier: .onDevice, reason: Self.unavailableReason(for: .onDevice, in: catalog))
                }
                return QuotaRoute(
                    serving: .onDevice,
                    quotaWarning: false,
                    quotaResetDate: resetDate,
                    suppressOffers: true,
                    fellBackFrom: .privateCloudCompute
                )
            case .nearLimit(let resetDate):
                return QuotaRoute(
                    serving: tier, quotaWarning: true, quotaResetDate: resetDate,
                    suppressOffers: false, fellBackFrom: nil
                )
            case .ok:
                break
            }
        }
        return QuotaRoute(
            serving: tier, quotaWarning: false, quotaResetDate: nil,
            suppressOffers: false, fellBackFrom: nil
        )
    }

    /// Turn preparation shared by `runTurn` and `stream` (round-7 item
    /// 13): prompt, assemble+snapshot, offer checks, provider
    /// resolution. Offers and the ready-to-dispatch plan come from one
    /// home — the chat path and the one-shot path can never disagree
    /// on when to offer vs answer.
    enum TurnPlan {
        case offer(reason: EscalationReason, snapshotID: UUID)
        case ready(
            instructions: String,
            assembled: ContextAssembler.AssembledContext,
            session: any CoachSession,
            prompt: String,
            context: ContextDelivery
        )
    }

    /// WP-100: whether a turn carries the health context block, and the
    /// bookkeeping after it. A conversation's transcript keeps what earlier
    /// turns sent, so the block goes once and again only when it changes;
    /// the factory remembers it only once a turn carrying it completes. A
    /// failed or stopped turn records nothing: an earlier completed turn's
    /// block is still in the transcript, and a block that never completed
    /// was never recorded, so the next turn sends it.
    struct ContextDelivery {
        /// The factory that built `session`. It tracks only its cached
        /// conversation session, by identity, so a one-shot session is never
        /// recorded and never skips the block.
        let factory: CoachSessionFactory
        let tier: ModelTier
        let session: any CoachSession
        let block: String

        /// The turn completed: the transcript now holds `block`.
        func completed() {
            factory.recordSentContext(block, for: tier, session: session)
        }
    }

    private func prepareTurn(
        to message: String,
        purpose: ContextAssembler.Purpose,
        tier: ModelTier,
        tools: [any Tool],
        toolSetID: String?,
        tokenBudget: Int?,
        suppressOffers: Bool
    ) async throws(CoachError) -> TurnPlan {
        // PromptManager is the ONLY source of instructions (D10/D8): every
        // tier, every turn, user base + immutable safety suffix. A store
        // failure is a turn failure, not a silent suffix-less fallback.
        let instructions: String
        do {
            instructions = try prompts.effectivePrompt()
        } catch {
            throw CoachError.underlying(CoachError.sanitizedSummary(String(describing: error)))
        }
        // Snapshot persists inside `assemble` (WP-20); the ID rides the
        // result so chat turns link to it (WP-32 trace UI). Offer turns
        // persist too, deliberately (WP-27 review §8).
        let assembled: ContextAssembler.AssembledContext
        do {
            assembled = try assembler.assemble(
                for: purpose,
                tokenBudget: tokenBudget ?? catalog.tokenBudget(for: tier),
                promptTokens: PromptManager.estimatedTokens(for: instructions)
            )
        } catch {
            throw CoachError.underlying(CoachError.sanitizedSummary(String(describing: error)))
        }
        // D14.2 offers, in documented-trigger order: budget overflow first,
        // then the explicit deeper-analysis ask. Either returns instead of
        // dispatching: offering IS the turn. PCC is the offered tier today;
        // only on-device turns can escalate.
        if tier == .onDevice, assembled.promptOverBudget {
            if suppressOffers {
                throw CoachError.contextOverflow(offerEscalation: false)
            }
            return .offer(reason: .contextOverBudget, snapshotID: assembled.snapshotID)
        }
        if tier == .onDevice, !suppressOffers, Self.requestsDeeperAnalysis(message) {
            return .offer(reason: .deeperAnalysisRequested, snapshotID: assembled.snapshotID)
        }
        // Provider resolution (F2 finding 2): on-device uses the
        // shared factory; every other tier needs its wired entry.
        let session: any CoachSession
        let factory: CoachSessionFactory
        if tier == .onDevice {
            factory = sessions
            session = sessions.makeSession(
                for: CoachSessionFactory.Purpose(purpose),
                instructions: instructions,
                tools: tools,
                toolSetID: toolSetID,
                tier: tier
            )
        } else {
            guard let wired = providerFactories[tier] else {
                throw CoachError.tierUnavailable(tier: tier, reason: UnwiredTierSession.unwiredReason)
            }
            factory = wired
            session = wired.makeSession(
                for: CoachSessionFactory.Purpose(purpose),
                instructions: instructions,
                tools: tools,
                toolSetID: toolSetID,
                tier: tier
            )
        }
        // Framing via the shared composer (R1): the user message plus
        // context-as-data block, one literal owned by `HealthContext`.
        // WP-100: a conversation whose transcript already holds this exact
        // block gets the message and a one-line note instead -- the block
        // is still assembled and snapshotted every turn (the trace shows
        // what the coach has), it just isn't repeated.
        let block = assembled.context.contextBlock()
        let context = ContextDelivery(factory: factory, tier: tier, session: session, block: block)
        let prompt = factory.sentContext(for: tier, session: session) == block
            ? HealthContext.followUpBlock(message: message)
            : assembled.context.promptBlock(message: message)
        // WP-86: the per-turn budget above bounds this turn only; the
        // conversation session also carries every earlier turn. Measure
        // the real transcript before sending, so a full window is an offer
        // here instead of `contextSizeExceeded` mid-stream. Sessions that
        // can't measure (cloud providers) return nil and send. Same
        // on-device-only offer rule as the budget check above.
        if tier == .onDevice, let fit = await session.contextFit(adding: prompt), !fit.fits {
            if suppressOffers {
                throw CoachError.contextOverflow(offerEscalation: false)
            }
            return .offer(reason: .conversationFull, snapshotID: assembled.snapshotID)
        }
        try Self.throwIfStopped()
        return .ready(instructions: instructions, assembled: assembled, session: session, prompt: prompt, context: context)
    }

    /// The turn pipeline past quota pre-dispatch. `suppressOffers` is true
    /// only on quota-fallback turns (see above); all other callers pass
    /// false. Extracted (not inlined in a flag on `respond`) so the public
    /// signature -- and every existing call site -- is untouched. Internal
    /// (not private) so tests can drive the suppressed-overflow arm, which
    /// is unreachable through `respond` with production budgets (the 10KB
    /// prompt cap fits the on-device budget with room to spare -- over-budget only
    /// fires on explicit test budgets).
    func runTurn(
        to message: String,
        purpose: ContextAssembler.Purpose,
        tier: ModelTier,
        tools: [any Tool],
        toolSetID: String?,
        tokenBudget: Int?,
        quotaWarning: Bool,
        quotaResetDate: Date?,
        suppressOffers: Bool
    ) async throws(CoachError) -> OrchestratorTurn {
        // Shared preparation (round-7 item 13 — same plan `stream`
        // takes): prompt, assemble+snapshot, offer checks, provider.
        let planned = try await prepareTurn(
            to: message,
            purpose: purpose,
            tier: tier,
            tools: tools,
            toolSetID: toolSetID,
            tokenBudget: tokenBudget,
            suppressOffers: suppressOffers
        )
        let assembled: ContextAssembler.AssembledContext
        let session: any CoachSession
        let prompt: String
        let context: ContextDelivery
        switch planned {
        case .offer(let reason, let snapshotID):
            return .escalationOffer(reason: reason, snapshotID: snapshotID)
        case .ready(_, let plannedAssembled, let plannedSession, let plannedPrompt, let plannedContext):
            assembled = plannedAssembled
            session = plannedSession
            prompt = plannedPrompt
            context = plannedContext
        }
        do {
            let text = try await session.respond(to: prompt)
            context.completed()
            return .reply(
                text: text,
                snapshotID: assembled.snapshotID,
                info: TurnInfo(
                    didTrim: assembled.didTrim,
                    quotaWarning: quotaWarning,
                    quotaResetDate: quotaResetDate
                )
            )
        } catch {
            throw Self.normalize(error, on: tier)
        }
    }

    /// Explicit "deeper analysis" ask (D14.2, second trigger). One
    /// locale-independent case-insensitive pass per phrase (WP-27 review
    /// O2): the earlier `lowercased().contains` mis-folded Turkic dotted-İ
    /// and friends. Still substring matching without word boundaries -- the
    /// beta tuning point (architecture.md D15.4) -- and the table test pins
    /// both hits and near-miss behavior.
    static func requestsDeeperAnalysis(_ message: String) -> Bool {
        Self.deeperAnalysisPhrases.contains {
            message.range(of: $0, options: .caseInsensitive) != nil
        }
    }

    private static let deeperAnalysisPhrases = [
        "deeper analysis",
        "more detailed analysis",
        "go deeper",
        "think harder",
        "thorough analysis",
        "detailed analysis",
    ]

    /// Maps a catalog availability report onto the `tierUnavailable` reason
    /// so the thrown error and the Settings copy agree word-for-word. The
    /// `.available` arm is unreachable by construction (WP-27 review §11):
    /// `isEnabled` and `availability == .available` are the same
    /// `isLive`+consent+key predicate, so a disabled tier always carries a
    /// reason -- the fallback survives only as defense against future drift.
    private static func unavailableReason(for tier: ModelTier, in catalog: ModelCatalog) -> String {
        switch catalog.availability(for: tier) {
        case .available:
            "This tier is unavailable right now."
        case .unavailable(let reason):
            reason
        }
    }

    /// Session-thrown errors become `CoachError`. The framework mapping is
    /// toolchain-gated (the declaration is 27-SDK-only); everything else is
    /// a transport/store failure the UI renders generically per D11. The
    /// tier rides along so overflow-escalation is decided structurally in
    /// the mapping (F2), not adjusted at the catch site.
    private static func normalize(_ error: Error, on tier: ModelTier) -> CoachError {
        // Sessions that already speak `CoachError` (the Claude adapter's
        // credential mapping, `UnwiredTierSession`) keep their case: wrapping
        // them in `.underlying` would bury `missingCredential`'s copy.
        if let coachError = error as? CoachError {
            return coachError
        }
#if swift(>=6.4)
        // The cast needs the SDK's own availability: package tests execute
        // on macOS 26 hosts, where the 27-only conformance can't run.
        // Unreachable there in practice (a `LanguageModelError` can only
        // be thrown by 27-only framework code), so the fallthrough is the
        // live path on 26 and dead code on 27+.
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *),
           let lmError = error as? LanguageModelError
        {
            return CoachError(languageModelError: lmError, on: tier)
        }
#endif
        return .underlying(CoachError.sanitizedSummary(String(describing: error)))
    }

    /// A session stream with every failure but cancellation passed through
    /// `normalize`. Cancellation stays `CancellationError` so the consumer's
    /// stop/partial-persist path is unchanged; consumer termination cancels
    /// the pump, which ends the inner stream's iteration in turn. `onEnd`
    /// hears once whether the stream completed (WP-100): a stop or a failure
    /// is `false`.
    static func normalizing(
        _ deltas: AsyncThrowingStream<String, Error>,
        on tier: ModelTier,
        onEnd: @escaping @MainActor (_ completed: Bool) -> Void = { _ in }
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await delta in deltas {
                        continuation.yield(delta)
                    }
                    try Task.checkCancellation()
                    onEnd(true)
                    continuation.finish()
                } catch is CancellationError {
                    onEnd(false)
                    continuation.finish(throwing: CancellationError())
                } catch {
                    onEnd(false)
                    continuation.finish(throwing: normalize(error, on: tier))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
