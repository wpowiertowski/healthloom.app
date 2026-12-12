// SyncEngineTypes.swift
//
// WP-09 (implementation-plan.md): pure, HealthKit-free types `SyncEngine`
// (SyncEngine.swift, `#if canImport(HealthKit)`) is built on -- the same
// pure/impure split WP-06/07/08 established (HealthKitIdentifierClassifier/
// HealthKitObjectTypeResolver; MappedDecision/MappedObject;
// HealthKitWriterTypes.swift/HealthKitWriter.swift). Everything here compiles
// on any platform `swift test` runs on, independent of HealthKit's
// availability, and is `nonisolated` throughout so it never needs an actor
// hop from `actor SyncEngine` (a distinct, non-MainActor actor -- see
// architecture.md §3) to read/call, mirroring GoogleHealthClient's
// `TokenClock`/`BackoffSleeper`/`JitterSource` seams (Networking/Clock.swift,
// Networking/BackoffPolicy.swift) and `HTTPSession` (Networking/HTTPSession.swift).

import CoreModel
import GoogleHealthClient
import Foundation

// MARK: - Window configuration (architecture.md D3)

/// Cursor + lookback window sizing (architecture.md §4 D3): every sync pulls
/// `since: (lastSyncedAt ?? now - initialWindow) - lookback(type)` .. `now`.
/// A pure value type -- `nonisolated` so `SyncEngine` (a distinct actor) can
/// call `lookback(for:)` without an actor hop.
nonisolated public struct SyncConfiguration: Sendable, Equatable {
    /// First-ever sync for a type with no `lastSyncedAt` yet pulls this much
    /// history (WP-09: "initialWindow: 7 d (backfill is WP-15)" -- this is
    /// *not* WP-15's user-chosen backfill horizon, just the incremental
    /// engine's own bootstrap window).
    public var initialWindow: TimeInterval
    /// Default lookback for every type except sleep and heart rate
    /// (architecture.md D3: 72h).
    public var defaultLookback: TimeInterval
    /// Sleep-specific lookback (architecture.md D3: 7d -- "since sleep
    /// sessions finalize late").
    public var sleepLookback: TimeInterval
    /// WP-82: heart rate's lookback, 24h. It is the densest stream (tens of
    /// thousands of points a day, nearly all already written), and 72h of
    /// it made every run re-pull and re-check three days to find a few
    /// minutes' new readings. Readings a watch uploads more than a day late
    /// fall outside it; a Historical Backfill still recovers them.
    public var heartRateLookback: TimeInterval
    /// WP-52: a window is walked this much at a time, oldest first, and the
    /// cursor commits after each span. A first heart-rate sync is hundreds
    /// of thousands of points; walked as one piece it outlived every
    /// foreground session and background wake, restarting from scratch
    /// each run, and a page-cap hit advanced the cursor past the unwalked
    /// rest of the window.
    public var chunkSpan: TimeInterval
    /// WP-63: the types walked in `chunkSpan` pieces -- the dense streams,
    /// thousands of points a day. Every other type (weight, sleep, HRV,
    /// VO2 max, ...) fetches its whole window in one request: a handful of
    /// points needs no day-by-day checkpoint, and one request per day cost
    /// three or four round trips per type for nothing.
    public var spannedTypes: Set<GoogleDataType>

    /// The dense streams by volume in real sync logs: heart rate runs to
    /// tens of thousands of points a day, the activity streams and SpO2 to
    /// thousands. The next densest, HRV, is a few hundred a day.
    public static let denseTypes: Set<GoogleDataType> = [
        .heartRate, .steps, .distance, .activeEnergyBurned,
        .activeMinutes, .activeZoneMinutes, .oxygenSaturation,
    ]

    public init(
        initialWindow: TimeInterval = 7 * 24 * 3600,
        defaultLookback: TimeInterval = 72 * 3600,
        sleepLookback: TimeInterval = 7 * 24 * 3600,
        heartRateLookback: TimeInterval = 24 * 3600,
        chunkSpan: TimeInterval = 24 * 3600,
        spannedTypes: Set<GoogleDataType> = SyncConfiguration.denseTypes
    ) {
        self.initialWindow = initialWindow
        self.defaultLookback = defaultLookback
        self.sleepLookback = sleepLookback
        self.heartRateLookback = heartRateLookback
        self.chunkSpan = chunkSpan
        self.spannedTypes = spannedTypes
    }

    /// The pieces `type`'s window is walked in: `chunkSpan` pieces for a
    /// spanned type, the whole window as one piece for any other.
    public nonisolated func chunks(for type: GoogleDataType, from start: Date, to end: Date) -> [DateInterval] {
        guard spannedTypes.contains(type) else {
            return end > start ? [DateInterval(start: start, end: end)] : []
        }
        return chunks(from: start, to: end)
    }

    /// `start ..< end` cut into consecutive `chunkSpan` pieces, oldest
    /// first; the last piece ends exactly at `end`. Empty when `end` isn't
    /// after `start`; a non-positive span means one piece (never a loop
    /// that can't advance).
    public nonisolated func chunks(from start: Date, to end: Date) -> [DateInterval] {
        var pieces: [DateInterval] = []
        var cursor = start
        while cursor < end {
            let next = chunkSpan > 0 ? min(cursor.addingTimeInterval(chunkSpan), end) : end
            pieces.append(DateInterval(start: cursor, end: next))
            cursor = next
        }
        return pieces
    }

    /// `.sleep` gets the 7-day lookback (sessions finalize late),
    /// `.heartRate` 24h (WP-82); every other type gets the 72h default.
    /// Switches on `GoogleDataType` cases directly -- not one of CoreModel's
    /// MainActor-isolated *computed* properties
    /// (`.writability`/`.filterName`/`.endpointName`), so this needs no
    /// `await` even from `SyncEngine`'s own (non-MainActor) actor.
    public nonisolated func lookback(for type: GoogleDataType) -> TimeInterval {
        switch type {
        case .sleep: sleepLookback
        case .heartRate: heartRateLookback
        default: defaultLookback
        }
    }
}

// MARK: - Sync clock (mirrors GoogleHealthClient's TokenClock)

/// Supplies "now" to `SyncEngine`, exactly mirroring
/// `GoogleHealthClient.TokenClock`'s seam (Networking/Clock.swift) for the
/// same reason: window-boundary math (architecture.md D3) must be testable
/// against an exact, manually-advanced fake clock, never real wall-clock
/// time -- WP-09's explicit instruction not to call `Date()` directly in
/// testable logic.
nonisolated public protocol SyncClock: Sendable {
    nonisolated func now() -> Date
}

/// Production clock: wall-clock time.
nonisolated public struct SystemSyncClock: SyncClock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - Google client seam

/// Narrow protocol over `GoogleHealthClient` (the DataClient struct,
/// GoogleHealthClient/DataClient/GoogleHealthDataClient.swift) covering only
/// the one method `SyncEngine` calls -- WP-09: "the Google client (or a
/// narrow protocol over it so tests can stub it)". The real
/// `GoogleHealthClient` conforms via `GoogleHealthClient+SyncEngine.swift`;
/// tests substitute their own scripted/stub conformer instead of a
/// network-backed client.
nonisolated public protocol GoogleReconcileClient: Sendable {
    nonisolated func reconcile(
        type: GoogleDataType,
        since: Date,
        until: Date,
        pageToken: String?
    ) async throws(GoogleHealthClientError) -> Page
}

// MARK: - Conflict filter hook (WP-09 -> WP-12b)

/// Pass-through hook sitting between `TypeMapper`'s output and the
/// existence-diff/write step (architecture.md D13; WP-09's explicit
/// instruction to leave this seam for WP-12b's `ConflictResolver` -- "not
/// built out further" here). Operates on `MappedObject` -- the already
/// HK-wrapped decision -- because that's exactly what D13.2's real resolver
/// needs to downgrade (e.g. `.quantity`/`.category` -> `.localOnly` when a
/// Google Exercise session overlaps a watch workout) and exactly what the
/// existence-diff/write step immediately downstream in `SyncEngine`
/// consumes. Declared `async` (even though this WP's own conformer,
/// `IdentityConflictFilter`, never suspends) because WP-12b's real resolver
/// will need to consult `WatchCoverageIndex`, itself backed by HealthKit
/// reads -- inherently async; declaring the seam `async` now avoids a
/// signature-breaking change later.
nonisolated public protocol ConflictFiltering: Sendable {
    nonisolated func resolve(_ mapped: MappedObject, for point: GoogleDataPoint) async -> MappedObject

    // WP-12b additions. All three have no-op default implementations (the
    // extension below) so `IdentityConflictFilter` and every pre-existing
    // test conformer keep compiling and behaving identically -- only
    // `WatchConflictResolver` (Conflict/WatchConflictResolver.swift)
    // implements them for real.

    /// Called by `SyncEngine.performSync`/`BackfillCoordinator.pullMapWrite`
    /// once at the start of each type's run, **before** the batched
    /// existence query, with the run's full window. The real resolver
    /// refreshes its per-run coverage cache here and performs D13.4's
    /// retroactive cleanup (deleting app-written objects that now conflict
    /// with watch coverage -- they're re-pulled and re-resolved by the very
    /// window this call precedes). A thrown error fails the run (cursor
    /// untouched, safely retried) -- but see `WatchConflictResolver
    /// .beginRun`'s doc comment: coverage *read* failures degrade gracefully
    /// instead of throwing; only cleanup *delete* failures propagate.
    nonisolated func beginRun(
        type: GoogleDataType,
        windowStart: Date,
        windowEnd: Date
    ) async throws(HealthKitWriterError)

    /// Drains (returns, then clears) the external-ID → watch-workout-UUID
    /// links for every Google Exercise session `resolve` deferred to a watch
    /// workout since the last drain (architecture.md D13.2). The caller
    /// applies them to the matching `LocalSample` rows' `linkedWatchWorkoutUUID`
    /// after its local upserts -- the resolver can't set the field itself
    /// because the row doesn't exist yet when `resolve` runs. Called after
    /// each committed span (WP-52), so it must not end the run: the run's
    /// state lives until `drainSuppressedCount`, always the last call.
    /// Drains only `type`'s recorded links, leaving any
    /// concurrently-running type's run state untouched (one resolver per
    /// pipeline serves every type that pipeline syncs). There is
    /// deliberately no typeless overload: it would cross-contaminate runs,
    /// and a stale conformer must fail to compile, not fail silently.
    nonisolated func drainDeferredSessionLinks(for type: GoogleDataType) async -> [String: UUID]

    /// Drains (returns, then clears) the count of data points `resolve`
    /// suppressed -- fully or by splitting -- in favor of Apple Watch data
    /// since the last drain. Surfaces in `SyncOutcome.suppressedCount` and
    /// the sync log as "deferred to Apple Watch" (test-plan.md §2.3).
    nonisolated func drainSuppressedCount(for type: GoogleDataType) async -> Int
}

extension ConflictFiltering {
    nonisolated public func beginRun(
        type: GoogleDataType,
        windowStart: Date,
        windowEnd: Date
    ) async throws(HealthKitWriterError) {}

    nonisolated public func drainDeferredSessionLinks(for type: GoogleDataType) async -> [String: UUID] { [:] }

    nonisolated public func drainSuppressedCount(for type: GoogleDataType) async -> Int { 0 }
}

/// P0 default (WP-09): identity. WP-12b installs the real watch-priority
/// resolver in this exact seam (architecture.md D13) without `SyncEngine`'s
/// structure changing at all.
nonisolated public struct IdentityConflictFilter: ConflictFiltering {
    public init() {}
    public func resolve(_ mapped: MappedObject, for point: GoogleDataPoint) async -> MappedObject {
        mapped
    }
    // Explicit (not defaulted): identity records no links and suppresses
    // nothing, so the drains are honest zeros -- written out so a future
    // reader sees the conformance is complete, not inherited.
    public func drainDeferredSessionLinks(for type: GoogleDataType) async -> [String: UUID] { [:] }
    public func drainSuppressedCount(for type: GoogleDataType) async -> Int { 0 }
}

// MARK: - Per-type sync result (WP-09 step 3: syncAll's per-type report)

/// `SyncState.lastStatus`'s and `.backfillStatus`'s in-memory counterpart
/// -- THE list of values those strings hold, besides `"idle"`; `SyncEngine` never
/// writes `"idle"` itself (that's the model's own default for a type never
/// yet synced).
nonisolated public enum SyncStatus: String, Sendable, Equatable, Codable {
    case ok
    case error
    /// The run was cancelled (task cancellation / `.cancelled` from the
    /// data client) before finishing: a stop, not a failure. Pipelines
    /// persist this WITHOUT an error message so the dashboard never shows
    /// a red row for the system winding the run down; the cursor is
    /// untouched and the next run retries the same window.
    case cancelled
    /// HealthKit refused for authorization (`HealthKitWriterError
    /// .notAuthorized`): the type is turned off in Health settings, or was
    /// never asked about on this install. Not a failure retrying can fix,
    /// so no red error row: the cursor holds (the window re-pulls once
    /// allowed) and the row shows `needsPermissionText` instead.
    case needsPermission

    /// The short label for a `.needsPermission` type, where a row has room
    /// for a value only (the first-sync summary). Opens `needsPermissionText`.
    public static let needsPermissionLabel = "Needs Apple Health access"

    /// The Settings button that re-asks for still-unasked Health types --
    /// THE title, shown on the button and named by `needsPermissionText`,
    /// so a rename can't leave the guidance pointing at a missing button.
    public static let healthSharingButtonTitle = "Update Apple Health Sharing"

    /// What a row shows for `.needsPermission` -- THE wording for the Data
    /// tab, Backfill, the first-sync summary, the Sync Log and its export.
    /// Names the in-app repair and the system screen for a type that was
    /// turned off.
    public static let needsPermissionText =
        "\(needsPermissionLabel): tap \(healthSharingButtonTitle) in Settings, or turn it on in iOS Settings › Privacy & Security › Health › HealthLoom."
}

/// One type's outcome from `SyncEngine.sync(type:)`/`.syncAll(types:)` (WP-09
/// step 3: "collecting a per-type result report").
nonisolated public struct SyncOutcome: Sendable, Equatable {
    public var dataType: GoogleDataType
    public var status: SyncStatus
    /// Items processed *this run* -- see `SyncEngine`'s doc comment for
    /// exactly what counts. Reported even on failure (partial progress up to
    /// the page that failed), though only a fully-successful run's count is
    /// added to the persisted `SyncState.itemCount`.
    public var itemCount: Int
    /// WP-12b: data points suppressed this run in favor of Apple Watch data
    /// (architecture.md D13.3's stream suppression + D13.2's deferred
    /// sessions, drained from the run's `ConflictFiltering`). Rendered in
    /// the sync log as "deferred to Apple Watch" (test-plan.md §2.3).
    /// Defaults to 0 so every pre-WP-12b construction site compiles and
    /// behaves identically.
    public var suppressedCount: Int
    /// WP-64: of `itemCount`, the points the mapper skipped -- implausible
    /// or incomplete, never written. Counted in `itemCount` too, so without
    /// this a run that wrote nothing read as "ok, 244 items" (Fitbit HRV).
    public var skippedCount: Int
    public var errorMessage: String?

    public init(
        dataType: GoogleDataType,
        status: SyncStatus,
        itemCount: Int,
        suppressedCount: Int = 0,
        skippedCount: Int = 0,
        errorMessage: String? = nil
    ) {
        self.dataType = dataType
        self.status = status
        self.itemCount = itemCount
        self.suppressedCount = suppressedCount
        self.skippedCount = skippedCount
        self.errorMessage = errorMessage
    }
}

// MARK: - Per-type progress (WP-89)

/// How far one type's run has walked its window: spans committed out of
/// the spans the run planned (`SyncConfiguration.chunks(for:from:to:)`).
/// A first heart-rate sync is weeks of day-long spans and runs for minutes;
/// this is what the Data tab's percentage and the system's background
/// progress banner read. Spans, not points: a span's point count is unknown
/// until its pages are walked, and the span is the unit the cursor commits.
nonisolated public struct SyncProgress: Sendable, Equatable {
    public let completedSpans: Int
    public let totalSpans: Int

    /// Clamped to `0 ... totalSpans`, and a negative total reads as none,
    /// so `fraction` is always in `0 ... 1`.
    public init(completedSpans: Int, totalSpans: Int) {
        self.totalSpans = max(0, totalSpans)
        self.completedSpans = min(max(0, completedSpans), self.totalSpans)
    }

    /// `0 ... 1`. A window with no spans (nothing to walk) is complete.
    public var fraction: Double {
        totalSpans == 0 ? 1 : Double(completedSpans) / Double(totalSpans)
    }
}

/// Where `SyncEngine` delivers a run's `SyncProgress`: once when the run has
/// planned its spans, then after each span commits. Awaited by the engine,
/// so a receiver sees the reports in order.
public typealias SyncProgressHandler = @Sendable (SyncProgress) async -> Void
