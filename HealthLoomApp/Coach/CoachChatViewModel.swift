// CoachChatViewModel.swift
//
// WP-25 (implementation-plan.md): the Coach tab's conversation owner. One
// `CoachSessionFactory` conversation session per view-model lifetime
// (WP-22: the transcript is the memory), tools registered from
// `CoachTools.all(store:workouts:goals:activity:)` (WP-24, WP-77, WP-78), instructions from the effective prompt
// (user base + safety suffix, D10), per-turn context assembled + snapshotted
// for `.chat` (WP-20) with the snapshot ID linked on the assistant turn --
// the "What did the coach see?" expander reads it back via
// `ContextAssembler.decodeSnapshot`.
//
// Streaming contract: `session.stream(to:)` yields incremental deltas
// (WP-22); joining them reproduces the reply. Every exit path with a
// non-empty `draft` persists it (success, stop-button cancellation, or
// mid-stream error) so the stored transcript never contradicts what the
// user saw; only a cancellation before the first token leaves no turn.

import CoachKit
import CoreModel
import Foundation
import FoundationModels
import Observation
import OSLog
import SwiftData

@MainActor
@Observable
final class CoachChatViewModel {
    /// Everything the view model touches, so tests and the UI-test launch
    /// (scripted factory) inject without subclassing. Not `Sendable` (the
    /// store/manager/assembler are `@MainActor`-bound) -- it never leaves
    /// this view model's isolation.
    struct Dependencies {
        var container: ModelContainer
        var store: KnowledgeStore
        var prompts: PromptManager
        var assembler: ContextAssembler
        var factory: CoachSessionFactory
        /// Tiers the injected factory actually serves (round-10 item
        /// 11): the orchestrator map holds ONLY these, so unwired tiers
        /// hit its `tierUnavailable` guard instead of being answered by
        /// a tier-blind double and persisted under a false provider.
        /// Default is production truth (the default factory serves
        /// on-device live and fail-closes everything else inside
        /// itself); tier-blind test doubles pass `.allCases` explicitly.
        /// (No property-level default — explicit init below carries it;
        /// a default in both places double-initializes.)
        var wiredTiers: Set<ModelTier>
        var availability: any CoachAvailabilityChecking
        /// WP-29: the tier slot renders the effectively-on tiers (row
        /// toggle AND catalog gate) from this shared wiring -- the same
        /// instance the AI Models screen mutates, so the slot tracks
        /// Settings without a relaunch. Interactive switching stays WP-32's.
        var tierSettings: TierSettingsStore
        var tierCatalog: ModelCatalog
        /// The workout tools' reads (WP-77): HealthKit and the Activities
        /// view live in the app, so the app hands them to CoachKit.
        var workouts: CoachWorkoutQueries
        /// WP-156: what the coach's tool sets and the tab shows above the
        /// conversation.
        var runGoals: RunGoalsStore
        /// The unit paces are in, as the workout tools list them.
        var units: @MainActor () -> UnitPreferences

        /// Explicit init (round-10 item 1 toolchain note, same as
        /// `WipeCoordinator.Dependencies`): this toolchain's memberwise
        /// initializer excludes defaulted properties, so the defaulted
        /// `wiredTiers` needs a hand-written init to stay both
        /// defaulted and passable.
        init(
            container: ModelContainer,
            store: KnowledgeStore,
            prompts: PromptManager,
            assembler: ContextAssembler,
            factory: CoachSessionFactory,
            wiredTiers: Set<ModelTier> = [.onDevice],
            availability: any CoachAvailabilityChecking,
            tierSettings: TierSettingsStore,
            tierCatalog: ModelCatalog,
            workouts: CoachWorkoutQueries,
            runGoals: RunGoalsStore,
            units: @escaping @MainActor () -> UnitPreferences
        ) {
            self.container = container
            self.store = store
            self.prompts = prompts
            self.assembler = assembler
            self.factory = factory
            self.wiredTiers = wiredTiers
            self.availability = availability
            self.tierSettings = tierSettings
            self.tierCatalog = tierCatalog
            self.workouts = workouts
            self.runGoals = runGoals
            self.units = units
        }
    }

    /// Tool-set identity for the chat session (WP-22 `toolSetID` contract:
    /// a new tool set must bust the cached conversation session). Bump when
    /// the registered tools change -- nothing enforces this at compile
    /// time, so review the bump whenever `CoachTools.all(store:workouts:goals:activity:)` changes.
    static let chatToolSetID = "wp156-chat-v6"

    /// Newest turns kept in memory. The read is newest-first with a
    /// display-order reverse (WP-25 review #1): growth past the cap drops
    /// the oldest turns, never the newest, and sends append in hand (#10)
    /// with `onAppear` the only re-fetch.
    static let maxLoadedTurns = 500

    /// Minimum wall-clock gap between warm-up refreshes (review #9): tab
    /// switches rebuild this view and re-fire `onAppear`, and without a
    /// throttle every bounce would re-run the HealthKit + profile pipeline.
    static let warmupRefreshInterval: TimeInterval = 3600

    private static let logger = Logger(subsystem: "app.healthloom", category: "Coach")

    private let deps: Dependencies
    /// The view model's one `ModelContext` for its whole lifetime (round-2
    /// #6): every retained `ChatTurn` in `turns` stays within its
    /// originating context's scope, matching the codebase convention of
    /// never letting a live model object outlive a throwaway context.
    private let viewContext: ModelContext
    private var streamTask: Task<Void, Never>?
    /// The tier the reply in progress was asked of; nil with none.
    private var replyingTier: ModelTier?
    /// The chat was erased while a reply arrived: what there is of it isn't
    /// saved.
    private var isReplyDiscarded = false
    private var warmupTask: Task<Void, Never>?
    private var lastWarmupRefreshAt: Date?

    private(set) var turns: [ChatTurn] = []
    private(set) var draft = ""
    private(set) var isResponding = false
    /// Tools running right now, oldest first (WP-78): the typing indicator
    /// names the newest.
    private(set) var toolActivity: [String] = []
    /// Every tool the current turn has called, in order (WP-107): saved on
    /// the reply, so "What did the coach see?" shows what it looked up.
    private(set) var turnToolCalls: [String] = []
    /// Optimistic until the async gate resolves on first appear. `send`
    /// guards on this cached value for instant feedback, then re-queries
    /// the live gate as the stream task's first step (round-2 #4) -- the
    /// window between appear and gate resolution, or a state change since,
    /// aborts with an error instead of streaming under a stale `.available`.
    private(set) var availability: CoachAvailability = .available

    /// WP-93 (review F5): the on-device model's availability decides only
    /// for the on-device tier. A cloud tier (Claude) answers without Apple
    /// Intelligence, so a device without it can still use the coach.
    static func onDeviceAvailabilityBlocks(tier: ModelTier, availability: CoachAvailability) -> Bool {
        tier == .onDevice && availability != .available
    }

    /// Whether the selected tier is blocked by the on-device model's
    /// availability -- THE check `send`, the banner and the input bar read.
    var isBlockedByOnDeviceAvailability: Bool {
        Self.onDeviceAvailabilityBlocks(tier: selectedTier, availability: availability)
    }
    var errorMessage: String?
    /// Selected serving tier (WP-32). Starts on the tier last picked from
    /// the menu (WP-86, `TierSettingsStore.chatTier`), else on-device; the
    /// menu offers only enabled tiers, `onAppear` clamps a stale selection
    /// (without forgetting the pick), and `send` re-validates at dispatch
    /// — so this is always enabled at the moment a turn streams, never
    /// merely at the moment it was picked.
    var selectedTier: ModelTier

    /// The tier whose conversation no longer fits its model (WP-86): set by
    /// a `conversationFull` offer or a mid-reply overflow, it shows the
    /// Start fresh action until the user starts fresh, sends, or switches.
    private(set) var startFreshTier: ModelTier?

    /// Enabled tiers in ladder order (row toggle AND catalog gate: consent,
    /// key, liveness, availability). The single source for the menu, the
    /// slot text, and the dispatch gate below.
    var enabledTiers: [ModelTier] {
        ModelTier.allCases.filter { isTierEnabled($0) }
    }

    /// Effectively-on tier display names ("On-device, Apple cloud (PCC)"):
    /// the tier menu's accessibility value, comma-joined so VoiceOver reads
    /// a list (WP-109 review F7). Read live on every render -- no cache to
    /// invalidate when Settings changes under this tab.
    var enabledTierNames: String {
        enabledTiers.map(\.displayName).joined(separator: ", ")
    }

    /// The tier slot's text (WP-109): the selected tier -- the one `send`
    /// dispatches to, so the header and a send never disagree (review F3)
    /// -- not the enabled list, which read as Claude answering. "Off" when
    /// nothing can serve (the unavailable banner carries the reason).
    var tierSlotName: String {
        enabledTiers.isEmpty ? "Off" : selectedTier.displayName
    }

    /// Whether `tier` can serve right now, read live (toggle + gate).
    func isTierEnabled(_ tier: ModelTier) -> Bool {
        deps.tierSettings.isTurnedOn(tier) && deps.tierCatalog.isEnabled(tier)
    }

    /// The single choke point for tier changes: the menu, (future)
    /// escalation offers (WP-27.3 routes through this when chat surfaces
    /// them), and tests. Returns false — leaving the selection untouched —
    /// when the tier is not enabled, so a non-consented/non-live tier is
    /// blocked here even if a stale menu row offered it. Switching never
    /// touches the transcript (`turns` live here, per-tier sessions keep
    /// their model-side history in the factory's slots); an in-flight
    /// stream keeps its captured session.
    @discardableResult
    func selectTier(_ tier: ModelTier) -> Bool {
        guard isTierEnabled(tier) else {
            errorMessage = "\(tier.displayName) isn't enabled right now. Pick an available tier."
            return false
        }
        // WP-32 F2 (the WP-29 F4 shape, one round later): success clears a
        // previous failure's banner instead of leaving it stale.
        errorMessage = nil
        startFreshTier = nil
        selectedTier = tier
        deps.tierSettings.setChatTier(tier)
        return true
    }

    /// Start fresh (WP-86): the full tier's model forgets this conversation
    /// (the visible transcript stays), and the message it couldn't answer
    /// goes back in the composer so asking again is one tap.
    func startFresh() {
        guard let tier = startFreshTier else { return }
        deps.factory.resetConversation(for: tier)
        startFreshTier = nil
        errorMessage = nil
        if inputText.isEmpty, let lastAsk = turns.last(where: { $0.role == "user" }) {
            inputText = lastAsk.content
        }
    }

    /// Unsent composer text. Owned here (not view `@State`, round-2 #15):
    /// `HomeView`'s switch unmounts the chat view on tab change, which
    /// would discard view-local text; the view model outlives it.
    var inputText = ""

    /// Resolved expander lists by snapshot ID, populated from row tasks
    /// (never during render -- review #5). Snapshots are immutable and
    /// prune-only (a pruned ID stays missing), so a never-invalidated cache
    /// is correct. Assign via a named `let`, never a bare `nil` literal --
    /// a literal deletes the key instead of caching the miss.
    private var contextCache: [UUID: [String]?] = [:]

    /// The turn pipeline (round-7 item 13): the chat path routes
    /// THROUGH the orchestrator instead of re-implementing its subset
    /// inline — quota fallback, escalation offers, and keyless-tier
    /// defense fire on real turns. Streaming UX (draft deltas, stop,
    /// partial persist, tab-switch survival) stays here — the
    /// orchestrator decides and streams, this model owns the
    /// transcript.
    private let orchestrator: CoachOrchestrator

    init(deps: Dependencies) {
        self.deps = deps
        self.selectedTier = deps.tierSettings.chatTier ?? .onDevice
        self.viewContext = ModelContext(deps.container)
        self.orchestrator = CoachOrchestrator(
            prompts: deps.prompts,
            assembler: deps.assembler,
            sessions: deps.factory,
            // Round-10 item 11: ONLY wired tiers are present — unwired
            // tiers hit the orchestrator's `tierUnavailable` guard
            // instead of being answered by a tier-blind factory and
            // persisted under a false provider.
            providerFactories: Dictionary(
                uniqueKeysWithValues: deps.wiredTiers.map { ($0, deps.factory) }
            ),
            catalog: deps.tierCatalog
        )
        deps.factory.onStopReply { [weak self] tier, discarding in
            guard let self else { return }
            // A suggestion goes with the chat it came from, and with AI.
            if discarding || !deps.tierCatalog.isAIOn() { deps.runGoals.declineSuggestion() }
            guard let replyingTier, tier == nil || tier == replyingTier else { return }
            isReplyDiscarded = isReplyDiscarded || discarding
            stop()
        }
    }

    /// History load + availability check + warm-up (prewarm + throttled
    /// knowledge refresh so first-turn context isn't empty when HealthKit
    /// has data but no refresh has run yet). Refresh failure stays silent
    /// in the UI by design (a persistent failure surfaces at send time
    /// instead) but is logged, keeping the diagnostic trail `refresh()`'s
    /// throwing contract promises (review #8).
    func onAppear() {
        reloadTurns()
        // WP-109: a tier picked for the coach in Settings (the offer after
        // turning it on) applies from the next appearance.
        // Through `selectTier`, so the switch clears what belonged to the
        // old tier (Start fresh, its error) -- review F2.
        if let picked = deps.tierSettings.chatTier, picked != selectedTier, isTierEnabled(picked) {
            selectTier(picked)
        }
        // WP-32: Settings may have disabled the selection while chat was
        // unmounted (tab switches rebuild the view). Clamp quietly to the
        // first enabled tier — the menu/slot already communicate state, and
        // `send` still guards the (now unreachable except by reordering)
        // disabled-selection case at dispatch.
        if !isTierEnabled(selectedTier), let fallback = enabledTiers.first {
            selectedTier = fallback
        }
        // A repeated appear without an intervening disappear (documented
        // SwiftUI corner) must not orphan the previous warm-up (round-2
        // #9). The stream is deliberately NOT touched here: a tab switch
        // mid-reply leaves it running and this same view model reattaches
        // on return (round-2 #1).
        warmupTask?.cancel()
        warmupTask = Task {
            availability = await deps.availability.current()
            // A stream already in flight means a send already passed every
            // gate: skip best-effort warm-up (notably `prewarm()` on the
            // busy shared session) and let it finish undisturbed. Only the
            // on-device tier needs the on-device model: Claude without
            // Apple Intelligence still needs the profile built here (the
            // stack review's F3 -- its turns otherwise carried no health
            // context).
            guard !Self.onDeviceAvailabilityBlocks(tier: selectedTier, availability: availability),
                  !isResponding
            else { return }
            if KnowledgeRefreshThrottle.shouldFire(
                lastFiredAt: lastWarmupRefreshAt,
                now: .now,
                minimumInterval: Self.warmupRefreshInterval
            ) {
                do {
                    _ = try await deps.store.refresh()
                    lastWarmupRefreshAt = .now
                } catch {
                    Self.logger.warning(
                        "Coach warm-up refresh failed: \(error.localizedDescription, privacy: .private)"
                    )
                }
            }
            // A prompt-fetch failure silences `prewarm()` exactly like a
            // refresh failure -- so it gets the same diagnostic trail
            // (round-2 #5), not a bare `try?`.
            if !Task.isCancelled {
                do {
                    chatSession(
                        instructions: try deps.prompts.effectivePrompt(),
                        tier: selectedTier
                    ).prewarm()
                } catch {
                    Self.logger.warning(
                        "Coach warm-up prompt fetch failed: \(error.localizedDescription, privacy: .private)"
                    )
                }
            }
        }
    }

    /// Tab switch: warm-up is best-effort and safe to drop, but an
    /// in-flight reply keeps streaming (round-2 #1) -- this view model (and
    /// its turns/draft/isResponding) outlives the unmounted view and the
    /// next `onAppear()` reattaches to it. Only the stop button cancels a
    /// stream.
    func onDisappear() {
        warmupTask?.cancel()
    }

    /// Sends one user turn. Returns `false` (and leaves the caller's input
    /// intact) when nothing was queued: empty text, already responding,
    /// unavailable, or the user-turn save failed (review #4).
    @discardableResult
    func send(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isResponding, !isBlockedByOnDeviceAvailability else { return false }
        // WP-32 dispatch gate: the selection may have lost enablement
        // (consent withdrawn, key deleted) since it was picked. Block with
        // a named error instead of dispatching on a dead tier or silently
        // falling back to another one. Captured here so a mid-stream
        // switch can't retarget the in-flight turn.
        let servingTier = selectedTier
        guard isTierEnabled(servingTier) else {
            errorMessage = "\(servingTier.displayName) isn't enabled right now. Pick an available tier."
            return false
        }
        errorMessage = nil
        startFreshTier = nil
        let userTurn = ChatTurn(role: "user", content: trimmed)
        do {
            try persist(userTurn)
        } catch {
            errorMessage = "Couldn't save your message. Try again."
            return false
        }
        turns.append(userTurn)
        trimTurnsToCap()
        // A queued send supersedes best-effort warm-up: both drive the same
        // shared conversation session, and overlapping calls throw
        // `concurrentRequests` there (review #3). Streaming gets its own
        // handle so `stop()` never touches warm-up either.
        warmupTask?.cancel()
        isResponding = true
        replyingTier = servingTier
        isReplyDiscarded = false
        draft = ""
        turnToolCalls = []
        streamTask = Task {
            defer {
                isResponding = false
                replyingTier = nil
                toolActivity = []
            }
            // Live re-check (round-2 #4): the sync guard above ran on the
            // cached value, which is optimistic before first appear. A
            // mismatch aborts before any model/streaming work, leaving the
            // already-queued user turn with an explanatory error.
            availability = await deps.availability.current()
            guard !Self.onDeviceAvailabilityBlocks(tier: servingTier, availability: availability) else {
                errorMessage = "The coach isn't available right now. Try again later."
                return
            }
            // Stopped before anything was sent: send nothing.
            guard !Task.isCancelled else { return }
            do {
                // Round-7 item 13: the turn runs through the
                // orchestrator — quota fallback, escalation offers, and
                // keyless-tier defense fire here, on the real path.
                // Streaming UX below is unchanged (deltas, stop,
                // partial persist, tab-switch survival).
                let turn = try await orchestrator.stream(
                    to: trimmed,
                    tier: servingTier,
                    tools: tools,
                    toolSetID: Self.chatToolSetID
                )
                switch turn {
                case .offer(let reason, let snapshotID):
                    // An offer IS the turn (D14.2): render the row with
                    // its trace snapshot — switching tiers stays a user
                    // action via the existing tier menu (the row copy
                    // says so). No model ran, nothing streams.
                    let offer = ChatTurn(
                        role: "assistant",
                        content: Self.offerMessage(for: reason, tier: servingTier),
                        provider: servingTier.rawValue,
                        contextSnapshotID: snapshotID
                    )
                    guard !isReplyDiscarded else { break }
                    do {
                        try persist(offer)
                        turns.append(offer)
                        trimTurnsToCap()
                    } catch {
                        errorMessage = "Couldn't save the coach's reply. Try again."
                    }
                    if reason == .conversationFull {
                        startFreshTier = servingTier
                    }
                case .live(let deltas, let snapshotID, _, let serving, let servedModelID):
                    var streamError: Error?
                    var finished = false
                    do {
                        for try await delta in deltas {
                            draft += delta
                        }
                        finished = true
                    } catch is CancellationError {
                        // Stop button / disappearance: fall through to the
                        // partial persist below (a consumer-side cancel can also
                        // end iteration without throwing -- either way, what
                        // matters is the `Task.isCancelled` check after).
                    } catch {
                        streamError = error
                    }
                    if !draft.isEmpty, !isReplyDiscarded {
                        // WP-87: the model the provider reported, read only
                        // for a reply that streamed to the end — after a
                        // failure or a stop, the session's latest response
                        // is still the PREVIOUS turn's, and stamping it
                        // would name the wrong model.
                        let modelID = finished && !Task.isCancelled ? await servedModelID() : nil
                        // Again: the chat may have been erased in that wait.
                        guard !isReplyDiscarded else { break }
                        do {
                            // Provider stamps the ACTUAL serving tier
                            // (quota fallback answers on-device) — the
                            // honest trace for fallback turns.
                            let reply = ChatTurn(
                                role: "assistant",
                                content: draft,
                                provider: serving.rawValue,
                                contextSnapshotID: snapshotID,
                                servedModelID: modelID,
                                toolCalls: turnToolCalls.isEmpty ? nil : turnToolCalls
                            )
                            try persist(reply)
                            turns.append(reply)
                            trimTurnsToCap()
                        } catch {
                            errorMessage = "Couldn't save the coach's reply. Try again."
                        }
                    }
                    if !Task.isCancelled, let streamError {
                        logLookups(ofFailedTurnWith: streamError)
                        report(streamError, on: serving)
                    }
                }
            } catch {
                // Stopped before it was sent: what the user did, not an error.
                if !Task.isCancelled {
                    logLookups(ofFailedTurnWith: error)
                    report(error, on: servingTier)
                }
            }
            draft = ""
        }
        return true
    }

    /// The always-visible caption under an assistant reply (WP-87): the
    /// tier that served it, plus the model the provider reported, verbatim
    /// (the API's ID is the evidence; a display name would be our claim).
    /// Nil when the turn records no tier -- a missed writer must not render
    /// a bare "Served by". Unknown tier strings render raw (WP-30 F2).
    static func servedByCaption(for turn: ChatTurn) -> String? {
        guard turn.role == "assistant", !turn.provider.isEmpty else { return nil }
        let tier = ModelTier(rawValue: turn.provider)?.displayName ?? turn.provider
        if let model = turn.servedModelID, !model.isEmpty {
            return "Served by \(tier) · \(model)"
        }
        return "Served by \(tier)"
    }

    /// Offer-row copy (round-7 item 13): the turn was offered, not
    /// answered — the copy names the reason and points at the existing
    /// tier menu (switching stays a user action; D14.2). Accept-flow
    /// UI (one-tap switch + resend) is a follow-up, tracked, not silently
    /// dropped: offers render and link snapshots today.
    static func offerMessage(for reason: EscalationReason, tier: ModelTier) -> String {
        switch reason {
        case .contextOverBudget:
            return "This needs more context than \(tier.displayName) can hold right now. Switch to a larger tier from the tier menu above to continue."
        case .deeperAnalysisRequested:
            return "Happy to take a deeper look — switch to a larger tier from the tier menu above and ask again."
        case .conversationFull:
            return "This conversation has grown too long for \(tier.displayName) to keep in memory. Switch to a larger tier from the tier menu above, or start fresh so \(tier.displayName) forgets the earlier messages."
        }
    }

    /// Review F7: a turn that fails with nothing to save keeps no trace, so
    /// what it looked up goes to the log -- private: the labels carry the
    /// model's free text (review N9).
    private func logLookups(ofFailedTurnWith error: Error) {
        guard draft.isEmpty, !turnToolCalls.isEmpty else { return }
        Self.logger.notice(
            "Coach turn failed (\(String(describing: type(of: error)), privacy: .public)) after: \(self.turnToolCalls.joined(separator: "; "), privacy: .private)"
        )
    }

    /// The heading over a reply's tool calls in "What did the coach see?"
    /// (WP-107).
    static func toolCallsHeading(count: Int) -> String {
        count == 1 ? "1 lookup" : "\(count) lookups"
    }

    /// What the typing indicator says: the newest running tool, else
    /// that the model is thinking.
    var activityLabel: String {
        (toolActivity.last ?? "Thinking") + "\u{2026}"
    }

    /// Where the tools report (WP-78). Weak: cached sessions keep their
    /// tools, and with them this closure, past any one turn.
    var toolActivityReporter: CoachToolActivity {
        CoachToolActivity(
            began: { [weak self] label in
                self?.toolActivity.append(label)
                self?.turnToolCalls.append(label)
            },
            ended: { [weak self] label in
                guard let self, let index = self.toolActivity.firstIndex(of: label) else { return }
                self.toolActivity.remove(at: index)
            }
        )
    }

    /// Stop button: cancels the in-flight stream only (never warm-up); the
    /// cancellation path above persists any visible partial.
    func stop() {
        streamTask?.cancel()
    }

    /// Backing data for the per-message "What did the coach see?" expander.
    /// Called from row tasks on expansion, never during render (review #5):
    /// the row decides visibility from `contextSnapshotID != nil` alone.
    /// Returns `nil` for user turns, unlinked turns, pruned snapshots, and
    /// snapshots that no longer decode.
    func resolveSharedContext(for turn: ChatTurn) -> [String]? {
        guard turn.role == "assistant", let snapshotID = turn.contextSnapshotID else { return nil }
        if let cached = contextCache[snapshotID] {
            return cached
        }
        var descriptor = FetchDescriptor<ContextSnapshot>(
            predicate: #Predicate { $0.id == snapshotID }
        )
        descriptor.fetchLimit = 1
        let resolved: [String]? = (try? viewContext.fetch(descriptor).first)
            .flatMap { try? ContextAssembler.decodeSnapshot($0) }
            .map { $0.fields.map(\.displayText) }
        let cached: [String]? = resolved
        contextCache[snapshotID] = cached
        return cached
    }

    // MARK: - Private

    /// The single persistence path for turns (round-2 #14): insert +
    /// save on the view model's long-lived context (round-2 #6), so a
    /// future change to turn persistence lands once.
    private func persist(_ turn: ChatTurn) throws {
        viewContext.insert(turn)
        try viewContext.save()
    }

    /// Shows a failed turn's copy, and offers Start fresh when the failure
    /// was the conversation outgrowing the serving tier's window.
    private func report(_ error: Error, on tier: ModelTier) {
        errorMessage = Self.replyErrorMessage(error, on: tier)
        if case .contextOverflow? = error as? CoachError {
            startFreshTier = tier
        }
    }

    /// Copy for a failed turn. Every `CoachError` case names what happened
    /// on which tier (WP-86): the orchestrator normalizes stream failures,
    /// so framework debug text ("Provided 10,890 tokens…") never renders
    /// (D11). A non-`CoachError` (a save or transport failure outside the
    /// orchestrator) keeps the generic line.
    static func replyErrorMessage(
        _ error: Error, on tier: ModelTier, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        guard let coachError = error as? CoachError else {
            return "The coach couldn't reply. \(error.localizedDescription)"
        }
        switch coachError {
        case .tierUnavailable(let tier, let reason):
            return "\(tier.displayName) isn't available right now (\(reason))."
        case .missingCredential(let tier):
            // Round-7 item 13: the keyless-tier defense firing on a
            // real turn (TOCTOU key deletion) — named, not opaque.
            return "\(tier.displayName) needs its API key again before it can reply. Re-enter it in Settings."
        case .contextOverflow(let offerEscalation):
            let freshStart = "start fresh so \(tier.displayName) forgets the earlier messages."
            return offerEscalation
                ? "This conversation got too long for \(tier.displayName) to finish the reply. Switch to a larger tier from the tier menu above, or \(freshStart)"
                : "This conversation got too long for \(tier.displayName) to finish the reply. You can \(freshStart)"
        case .rateLimited(let retryAfter):
            // WP-125 review F3: a daily limit with a reset time (Apple
            // cloud's quota) says when, instead of "wait a moment".
            guard let retryAfter, retryAfter > now else {
                return "\(tier.displayName) is busy right now. Wait a moment, then try again."
            }
            let when = calendar.isDate(retryAfter, inSameDayAs: now)
                ? retryAfter.formatted(date: .omitted, time: .shortened)
                : retryAfter.formatted(date: .abbreviated, time: .shortened)
            return "\(tier.displayName) has reached its limit until \(when). Switch tiers from the tier menu above, or try again then."
        case .requestTimeout:
            return "\(tier.displayName) took too long to answer. Try again."
        case .declined:
            return "The coach can't help with that request. Try asking another way."
        case .unsupported(let summary):
            return "The coach can't handle that request (\(summary))."
        case .underlying(let summary):
            return "The coach couldn't reply (\(summary))."
        }
    }

    /// The one tool set both paths to the model use.
    private var tools: [any Tool] {
        CoachTools.all(
            store: deps.store,
            workouts: deps.workouts,
            goals: coachRunGoals,
            activity: toolActivityReporter
        )
    }

    /// The goals as the coach's tool reads them and suggests others.
    var coachRunGoals: CoachRunGoals {
        CoachRunGoals(
            read: { [runGoals = deps.runGoals] in runGoals.goals },
            suggestion: { [runGoals = deps.runGoals] in runGoals.suggestion },
            suggest: { [runGoals = deps.runGoals] in runGoals.suggest($0) },
            unit: { [units = deps.units] in units().distance },
            recentMessages: { [weak self] in
                // A few, for "8:35 per mile", "shall I set it?", "yes".
                (self?.turns ?? []).reversed().lazy.filter { $0.role == "user" }.prefix(4).map(\.content)
            }
        )
    }

    /// The coach's goals for the next run, in the user's units; empty with none.
    var runGoalsText: [String] { deps.runGoals.goals?.parts(unit: deps.units().distance) ?? [] }

    func clearRunGoals() { deps.runGoals.set(nil) }

    /// What the coach suggests for them, line by line; nil without one.
    var runGoalsSuggestion: [String]? {
        switch deps.runGoals.suggestion {
        case .set(let goals): goals.parts(unit: deps.units().distance)
        case .clear: ["remove your run goals"]
        case nil: nil
        }
    }

    func answerRunGoalsSuggestion(accepted: Bool) {
        if accepted { deps.runGoals.acceptSuggestion() } else { deps.runGoals.declineSuggestion() }
    }

    private func chatSession(instructions: String, tier: ModelTier) -> any CoachSession {
        deps.factory.makeSession(
            for: .conversation,
            instructions: instructions,
            tools: tools,
            toolSetID: Self.chatToolSetID,
            tier: tier
        )
    }

    private func trimTurnsToCap() {
        if turns.count > Self.maxLoadedTurns {
            turns.removeFirst(turns.count - Self.maxLoadedTurns)
        }
    }

    private func reloadTurns() {
        var descriptor = FetchDescriptor<ChatTurn>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = Self.maxLoadedTurns
        let rows = (try? viewContext.fetch(descriptor)) ?? []
        turns = Array(rows.reversed())
    }
}


