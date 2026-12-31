// ModelCatalog.swift
//
// WP-27 (implementation-plan.md step 1): the table of model tiers -- display
// name, `makeModel()`, `runsOnDevice`, `requiresAPIKey`, `requiresConsent`,
// availability check -- with `isEnabled` gating each tier. This WP ships the
// catalog with only `.onDevice` live; WP-28 fills the other rows.
//
// Testability split (the package's pure/impure rule): everything except
// `makeModel()` is toolchain-independent -- gating truth table,
// availability mapping -- so it compiles and tests on both matrix
// toolchains. Only `makeModel()` mentions `any LanguageModel` and it sits
// behind `#if swift(>=6.4)` (see ModelTier.swift's header for why the gate
// is a compiler version, not `@available`).

import Foundation
import FoundationModels
import os

/// Per-tier availability as reported to the UI. A `String` reason (not a
/// closed enum) because WP-28's rows bring provider-specific causes
/// (missing key, quota exhausted, no entitlement) that this WP can't
/// enumerate; call sites render the string verbatim.
public enum TierAvailability: Sendable, Equatable {
    case available
    case unavailable(reason: String)
}

/// Single edit point for the catalog's UI copy (WP-27 review R3): the
/// reasons used to be independent literals in source *and* duplicated on
/// the `#expect` side, so a copy edit was N coordinated edits. Tests
/// assert against these constants (verifying *which* blocker, not its
/// spelling); the deeper unification (one availability type) waits for
/// WP-29's Settings screen.
extension TierAvailability {
    // WP-29 F3: public so the app target and its tests can assert *which*
    // blocker a row renders (comparing the constant, not re-typing the
    // string) without reaching into CoachKit internals.
    public static let notLive = "Ships in a later update."
    public static let needsConsent = "Requires opt-in consent."
    public static let needsKey = "Requires an API key."
    public static let modelUnavailable = "Apple Intelligence is unavailable."
    public static let aiOff = "AI is off."
}

/// The tier table. Value type with injected seams: the catalog never touches
/// the Keychain, consent storage, or the model itself -- the app wires those
/// in (Keychain reads, `TierSettingsStore`, `AvailabilityGate`),
/// and tests inject fakes. That keeps the gating truth table (key x consent
/// x availability) a pure unit test on both toolchains.
public struct ModelCatalog: Sendable {
    /// Live on-device-model state. `@MainActor`-bound because the WP-22
    /// availability gate it usually reads is (like every coach type in this
    /// package); tests inject a constant. No default: a default argument
    /// evaluates in a nonisolated context, so it couldn't read the gate --
    /// callers wanting the live wiring use `live()` instead.
    public var onDeviceAvailable: @MainActor @Sendable () -> Bool
    /// The user's main switch (WP-176). Off, no tier serves, on the device or
    /// off it, whatever else is on.
    public var isAIOn: @MainActor @Sendable () -> Bool
    /// Whether opt-in consent is recorded for a tier (D11). Defaults to
    /// false -- no tier is consented until the app records it.
    public var hasConsent: @Sendable (ModelTier) -> Bool
    /// Whether the tier's API key is present in the Keychain. Defaults to
    /// false; the app wires `KeychainStore.get(tier.secretKey) != nil`.
    public var hasKey: @Sendable (ModelTier) -> Bool
    /// PCC runtime state (WP-28a, D14.3/D14.4). Fail-closed like
    /// `hasConsent`/`hasKey` (unavailable/exhausted): no caller gets a PCC
    /// tier asserting hardware and quota without wiring them. The app's
    /// live wiring reads the real model (see `live()`); tests inject
    /// states to render warning/fallback. `@MainActor`-bound like
    /// `onDeviceAvailable`.
    public var pccAvailable: @MainActor @Sendable () -> Bool
    public var pccQuota: @MainActor @Sendable () -> PCCQuota
    /// Rows that have shipped. Defaults to on-device only; WP-28 flips rows
    /// live by adding them to the default set. Tests inject extra rows to
    /// exercise cloud-tier gating (consent/key checks, tier-aware cache,
    /// no-escalation) without real providers.
    public var liveTiers: Set<ModelTier>
    /// The on-device model's real context window in tokens (WP-100), nil
    /// when the SDK can't say -- then `ContextAssembler.onDeviceTokenBudget`,
    /// the design-time working figure, stands in. `live()` reads
    /// `SystemLanguageModel.contextSize`; tests inject a size.
    public var onDeviceContextSize: @MainActor @Sendable () -> Int?
    /// The Apple cloud model's real context window (WP-138), nil until it
    /// has been read -- then `ContextAssembler.privateCloudComputeContextSize`,
    /// Apple's quoted figure, stands in. Synchronous: it answers what
    /// `preparePCCContextSize` has read. `live()` reads
    /// `PrivateCloudComputeLanguageModel.contextSize` through
    /// `PCCContextSizeCache`, only while the tier is live; tests inject a
    /// size.
    public var pccContextSize: @MainActor @Sendable () -> Int?
    /// Reads the Apple cloud window ahead of a turn, waiting a bounded time
    /// (`prepareBudget(for:)`). A no-op by default.
    public var preparePCCContextSize: @MainActor @Sendable () async -> Void

    public init(
        onDeviceAvailable: @MainActor @Sendable @escaping () -> Bool,
        isAIOn: @MainActor @Sendable @escaping () -> Bool = { true },
        hasConsent: @Sendable @escaping (ModelTier) -> Bool = { _ in false },
        hasKey: @Sendable @escaping (ModelTier) -> Bool = { _ in false },
        pccAvailable: @MainActor @Sendable @escaping () -> Bool = { false },
        pccQuota: @MainActor @Sendable @escaping () -> PCCQuota = { .exhausted(resetDate: nil) },
        liveTiers: Set<ModelTier> = [.onDevice],
        onDeviceContextSize: @MainActor @Sendable @escaping () -> Int? = { nil },
        pccContextSize: @MainActor @Sendable @escaping () -> Int? = { nil },
        preparePCCContextSize: @MainActor @Sendable @escaping () async -> Void = {}
    ) {
        self.onDeviceAvailable = onDeviceAvailable
        self.isAIOn = isAIOn
        self.hasConsent = hasConsent
        self.hasKey = hasKey
        self.pccAvailable = pccAvailable
        self.pccQuota = pccQuota
        self.liveTiers = liveTiers
        self.onDeviceContextSize = onDeviceContextSize
        self.pccContextSize = pccContextSize
        self.preparePCCContextSize = preparePCCContextSize
    }

    /// Catalog with the live on-device gate wired (`AvailabilityGate`,
    /// WP-22). The app's default; tests construct `init` directly with a
    /// constant so availability is a test input, not environment.
    /// Explicit `@MainActor` (see `isEnabled`).
    @MainActor
    public static func live(
        isAIOn: @MainActor @Sendable @escaping () -> Bool = { true },
        hasConsent: @Sendable @escaping (ModelTier) -> Bool = { _ in false },
        hasKey: @Sendable @escaping (ModelTier) -> Bool = { _ in false },
        liveTiers: Set<ModelTier> = [.onDevice]
    ) -> ModelCatalog {
        let pccWindow = PCCContextSizeCache(read: Self.livePCCContextSize)
        return ModelCatalog(
            onDeviceAvailable: { AvailabilityGate.current() == .available },
            isAIOn: isAIOn,
            hasConsent: hasConsent,
            hasKey: hasKey,
            pccAvailable: { Self.livePCCAvailability() },
            pccQuota: { Self.pccQuota(isAIOn: isAIOn(), liveTiers: liveTiers, read: Self.livePCCQuota) },
            liveTiers: liveTiers,
            onDeviceContextSize: { Self.liveOnDeviceContextSize() },
            pccContextSize: { Self.pccContextSize(liveTiers: liveTiers, cache: pccWindow) },
            preparePCCContextSize: { await Self.preparePCCContextSize(liveTiers: liveTiers, cache: pccWindow) }
        )
    }

    /// `SystemLanguageModel.contextSize` where the SDK has it (26.4+, the
    /// real window on 27), else nil.
    @MainActor
    static func liveOnDeviceContextSize() -> Int? {
        guard #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) else { return nil }
        return SystemLanguageModel.default.contextSize
    }

    /// Live PCC model reads. The stable matrix toolchain can't name these
    /// symbols at all, so the stable variant reports unavailable/ok without
    /// touching the framework (PCC never dispatches there -- `makeModel` is
    /// gated too). The beta variant carries the SDK's own availability: it
    /// only executes on iOS/macOS 27+ (package tests on macOS 26 take the
    /// early return, never the model read).
    // NOTE (review L2): each PCC turn constructs two framework handles
    // (one here, one in `livePCCQuota` below, plus the dispatch build's).
    // Plausibly cheap, unmeasured -- a unit test can't price handle
    // construction, so this stays as-is until the on-device manual pass
    // (test plan §7) either clears it or motivates a single read-per-turn.
    private static func livePCCAvailability() -> Bool {
#if swift(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable
        }
#endif
        return false
    }

    /// WP-125 review N1: a PCC tier that isn't live never asks Apple's
    /// servers -- an unentitled build has no business reading the quota,
    /// from AI Models or the overnight insight router. `read` runs only for
    /// a live tier.
    static func pccQuota(isAIOn: Bool, liveTiers: Set<ModelTier>, read: () -> PCCQuota) -> PCCQuota {
        isAIOn && liveTiers.contains(.privateCloudCompute) ? read() : .ok
    }

    /// WP-138: like the quota (N1 above), a PCC tier that isn't live never
    /// asks Apple for its window.
    static func pccContextSize(liveTiers: Set<ModelTier>, cache: PCCContextSizeCache) -> Int? {
        liveTiers.contains(.privateCloudCompute) ? cache.contextSize : nil
    }

    static func preparePCCContextSize(liveTiers: Set<ModelTier>, cache: PCCContextSizeCache) async {
        guard liveTiers.contains(.privateCloudCompute) else { return }
        await cache.prepare()
    }

    /// Reads what `tier`'s budget needs before a turn: the Apple cloud
    /// window, for an Apple cloud turn the user has enabled (never asks
    /// Apple for anyone else). Callers await this BEFORE their consent and
    /// quota checks, so nothing waits between those checks and the request
    /// (WP-138 review round 2, F10); `tokenBudget(for:)` then reads the
    /// result synchronously. The wait is bounded (`PCCContextSizeCache
    /// .readTimeLimit`, F11).
    @MainActor
    public func prepareBudget(for tier: ModelTier) async {
        guard tier == .privateCloudCompute, isEnabled(tier) else { return }
        await preparePCCContextSize()
    }

    private static let logger = Logger(subsystem: "app.healthloom", category: "ModelCatalog")

    /// `PrivateCloudComputeLanguageModel.contextSize`, which asks Apple and
    /// can throw: a failed read is nil, and the cache asks again next turn.
    /// Both outcomes are logged (review F2) -- the window read is what the
    /// device check confirms the budget from; a failure names its cause.
    /// Neither carries user data.
    private static func livePCCContextSize() async -> Int? {
#if swift(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            let clock = ContinuousClock()
            let start = clock.now
            do {
                let size = try await PrivateCloudComputeLanguageModel().contextSize
                logger.notice("Apple cloud context window: \(size, privacy: .public) tokens, read in \(String(describing: clock.now - start), privacy: .public)")
                return size
            } catch {
                logger.error("Apple cloud context window unread after \(String(describing: clock.now - start), privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }
#endif
        return nil
    }

    private static func livePCCQuota() -> PCCQuota {
#if swift(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            return PCCQuota(PrivateCloudComputeLanguageModel().quotaUsage)
        }
#endif
        return .ok
    }

    /// Gate: on-device runs when the model is available; every other tier
    /// needs recorded consent AND (no key needed, or key in Keychain).
    /// The `isLive` conjunct dominates (WP-27 review §12): even a fully
    /// consented+keyed cloud tier stays off until WP-28 flips its row --
    /// every WP-28 diff touches that predicate, not this gate.
    ///
    /// Explicit `@MainActor` (WP-27 review §10): the package default
    /// isolation would infer it, but off-main callers (PCC quota checks,
    /// background insights) must see the hop without reading Package.swift.
    @MainActor
    public func isEnabled(_ tier: ModelTier) -> Bool {
        guard isAIOn() else { return false }
        return switch tier {
        case .onDevice:
            onDeviceAvailable()
        case .privateCloudCompute:
            isLive(tier) && pccAvailable() && hasConsent(tier)
        case .claude, .gemini:
            // Live-row check doubles as the WP-28 fill-in point: each row
            // goes live by returning its consent/key gate here instead of
            // false.
            isLive(tier) && hasConsent(tier) && (!tier.requiresAPIKey || hasKey(tier))
        }
    }

    /// Availability detail for UI copy. On-device reflects the live gate;
    /// off-device rows report their setup blocker (consent, key) or their
    /// not-yet-live state, so Settings can render *why* a tier is off.
    /// Explicit `@MainActor` (see `isEnabled`).
    @MainActor
    public func availability(for tier: ModelTier) -> TierAvailability {
        guard isAIOn() else { return .unavailable(reason: TierAvailability.aiOff) }
        switch tier {
        case .onDevice:
            if onDeviceAvailable() {
                return TierAvailability.available
            }
            return TierAvailability.unavailable(reason: TierAvailability.modelUnavailable)
        case .privateCloudCompute:
            // PCC consults the model state (offline/entitlement surface as
            // unavailable, D14.4) before consent/key: no point consenting to
            // a tier that can't run.
            guard isLive(tier) else {
                return .unavailable(reason: TierAvailability.notLive)
            }
            guard pccAvailable() else {
                return .unavailable(reason: TierAvailability.modelUnavailable)
            }
            guard hasConsent(tier) else {
                return .unavailable(reason: TierAvailability.needsConsent)
            }
            return .available
        case .claude, .gemini:
            guard isLive(tier) else {
                return .unavailable(reason: TierAvailability.notLive)
            }
            guard hasConsent(tier) else {
                return .unavailable(reason: TierAvailability.needsConsent)
            }
            guard !tier.requiresAPIKey || hasKey(tier) else {
                return .unavailable(reason: TierAvailability.needsKey)
            }
            return .available
        }
    }

    /// Context window for a tier's turns (WP-27 review §5): the budget used
    /// to belong to each `respond` caller (defaulting to the 4K on-device
    /// window for every tier -- a forgotten override silently trimmed PCC
    /// turns to 4K or skipped on-device escalation). The catalog owns
    /// per-tier knowledge, so it owns the budget; `respond` keeps an
    /// explicit override for tests.
    /// Explicit `@MainActor` for the same reason as `isEnabled`.
    ///
    /// WP-100: on-device, half the model's real window after the reply's
    /// reserve, when the SDK reports it (`onDeviceBudget`). WP-138: the
    /// Apple cloud the same, over its real window (`pccBudget`). Claude and
    /// Gemini keep their working figure: their providers report no window.
    @MainActor
    public func tokenBudget(for tier: ModelTier) -> Int {
        switch tier {
        case .onDevice:
            Self.onDeviceBudget(contextSize: onDeviceContextSize())
        case .privateCloudCompute:
            Self.pccBudget(contextSize: pccContextSize())
        case .claude, .gemini:
            ContextAssembler.largeCloudTokenBudget
        }
    }

    /// The on-device turn budget for a reported window: half of what is
    /// left after the reply's reserve. The per-turn budget bounds the first
    /// turn, which carries the health context, but the whole conversation
    /// shares the same window: giving turn 1 all of it left ~2K for every
    /// later message, reply and tool result (WP-100 review F1).
    /// > Decided: an even split -- 3.6K for turn 1 on an 8K window, close to
    /// > the old 4K figure, the rest for the conversation.
    /// The split is also the estimator's safety margin, for every purpose:
    /// budgets count `PromptManager.estimatedTokens` (bytes / 4), and the
    /// model's tokenizer counts health-context JSON at ~1.4-1.6x that. A
    /// one-shot insight given the whole window overflowed the real 8K
    /// model from ~5K estimated tokens (WP-102 review round 2, measured);
    /// so one-shot requests take this budget too.
    /// Never below a quarter of the working figure (a nonsense report can't
    /// starve the turn); the working figure when the window is unknown.
    static func onDeviceBudget(contextSize: Int?) -> Int {
        guard let contextSize else { return ContextAssembler.onDeviceTokenBudget }
        return halvedWindow(contextSize)
    }

    /// The Apple cloud turn budget (WP-138, WP-102 review F4): the same even
    /// split, over the model's real window, or Apple's quoted 32K until it
    /// has been read (`prepareBudget(for:)`). The split is the estimator's margin here too: the
    /// 1.4-1.6x undercount was measured on the on-device tokenizer, and at
    /// that ratio the whole 32K would overflow from ~20K estimated tokens
    /// (projected, not observed on PCC). PCC has no tokenizer (`tokenCount` is
    /// `SystemLanguageModel`'s), so its turns can't be measured before
    /// sending; this budget is the only guard.
    static func pccBudget(contextSize: Int?) -> Int {
        halvedWindow(contextSize ?? ContextAssembler.privateCloudComputeContextSize)
    }

    /// Half of a window after the reply's reserve, never below a quarter
    /// of the on-device working figure (a nonsense report can't starve the
    /// turn).
    private static func halvedWindow(_ contextSize: Int) -> Int {
        max((contextSize - ContextFit.responseReserve) / 2, ContextAssembler.onDeviceTokenBudget / 4)
    }

#if swift(>=6.4)
    /// Builds the framework model for a tier -- the D9 seam: every tier
    /// answers as `any LanguageModel`, so sessions, streaming, `@Generable`
    /// guides and tool calls work identically across providers. Only
    /// `.onDevice` is live this WP; the other rows throw `.tierUnavailable`
    /// until WP-28 fills them (never a half-wired model).
    ///
    /// Carries the SDK's own availability: the protocol is a 27-SDK
    /// declaration, so this is unreachable below macOS/iOS 27 (the stable
    /// matrix toolchain can't even name the return type -- see
    /// ModelTier.swift's header).
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    @available(tvOS, unavailable)
    public func makeModel(for tier: ModelTier) throws -> any LanguageModel {
        // Liveness first: without this, a non-live row still hands back a
        // real model while `isEnabled`/`availability` report it off --
        // the single-predicate invariant this type promises. After the
        // Claude deferral this guard is the only thing keeping the dead
        // rows inert for this entry point.
        guard isLive(tier) else {
            throw CoachError.tierUnavailable(tier: tier, reason: TierAvailability.notLive)
        }
        return switch tier {
        case .onDevice:
            SystemLanguageModel.default
        case .privateCloudCompute:
            PrivateCloudComputeLanguageModel()
        case .claude, .gemini:
            // Not built here even when live: the Claude model lives in the
            // app target (`ClaudeTier`, WP-85), whose package CoachKit
            // doesn't link, and Gemini is deferred. Sessions for both come
            // from `CoachSessionFactory(providers:)`.
            throw CoachError.tierUnavailable(tier: tier, reason: TierAvailability.notLive)
        }
    }
#endif

    /// Live-row table. Single predicate (not per-row inline conditions)
    /// so `isEnabled`/`availability(for:)`/`makeModel` can never disagree
    /// about which rows are live. WP-28 flips rows by extending the default
    /// `liveTiers` set.
    /// WP-29 F3 (decision (a)): public so the settings screen can disable
    /// row toggles for tiers that can never serve instead of walking them
    /// through consent + live-network key validation for nothing.
    public func isLive(_ tier: ModelTier) -> Bool {
        liveTiers.contains(tier)
    }
}
