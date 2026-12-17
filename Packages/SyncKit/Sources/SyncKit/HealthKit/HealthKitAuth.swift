// HealthKitAuth.swift
//
// WP-06 (implementation-plan.md) / architecture.md §2 (SyncKit module map),
// §4 D2 (writable types flow Google → HealthKit directly), §6 ("HealthKit
// write denied" error-posture row).
//
// Guarded with #if canImport(HealthKit) per WP-06's platform constraint — see
// HealthKitObjectTypeResolver.swift's header for the same note in more detail.

#if canImport(HealthKit)
import CoreModel
import HealthKit

/// Wraps a single shared `HKHealthStore` and mediates every HealthKit
/// read/write authorization request HealthLoom makes (architecture.md §2:
/// SyncKit; implementation-plan.md WP-06).
///
/// The app should construct exactly **one** `HealthKitAuth` and share it
/// (dependency-injected, same pattern as `Secrets.KeychainStore` and
/// `GoogleHealthClient.GoogleAuthManager`) rather than creating one per call
/// site — `HKHealthStore` is safe to share (it's `Sendable`), and Apple's own
/// guidance is one store per app.
///
/// ## HealthKit's read-denial blind spot
/// HealthKit **never reveals whether the user denied read access.** Only
/// write (share) denial is visible, via `HKHealthStore.authorizationStatus(for:)`
/// reporting `.sharingDenied` (see `writeStatus(for:)`). If a user denies read
/// access to, say, heart rate, that same query still reports whatever the
/// *write* status happens to be (usually `.sharingAuthorized` or
/// `.notDetermined`; a read decision isn't meant to change it, but answering
/// a read-only *request* did -- see `requestRead(_:)`, WP-122), and any query
/// against denied-read data simply returns zero results, indistinguishable
/// from "no data recorded yet." **Every reader of HealthKit must code
/// defensively**: treat an empty/zero result set as "no data OR denied read
/// access," never as a hard error, and never gate a user-facing flow solely on
/// a read query returning something.
public final class HealthKitAuth: Sendable {
    private let store: HKHealthStore

    /// P0 write set (implementation-plan.md WP-06 step 2 / architecture.md P0
    /// vertical slice): steps, heart rate, weight, sleep — the four
    /// `GoogleDataType`s whose `writability` the first onboarding permission
    /// sheet requests write access for. Derived from CoreModel's writability
    /// table, not hand-duplicated: `.steps` → `HKQuantityTypeIdentifierStepCount`,
    /// `.heartRate` → `HKQuantityTypeIdentifierHeartRate`, `.weight` →
    /// `HKQuantityTypeIdentifierBodyMass`, `.sleep` →
    /// `HKCategoryTypeIdentifierSleepAnalysis`.
    public static let p0WriteTypes: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep]

    public init() {
        self.store = HKHealthStore()
    }

    /// `HKHealthStore.isHealthDataAvailable()` — false on iPad models without
    /// Health support, and always false on a host HealthKit doesn't run on at
    /// all (this package's macOS test host, per WP-06's platform constraint).
    /// Every other method here is safe to call regardless — they check this
    /// gate themselves — but UI code should check it up front to skip showing
    /// HealthKit-dependent screens entirely.
    public var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    /// Request write (share) authorization for `types`.
    ///
    /// Not used by the app, which asks through `requestShareAndRead` only:
    /// a one-direction request can change the other direction's answer
    /// (see `requestRead(_:)`, WP-122).
    ///
    /// Validates every type's HealthKit mapping *before* checking
    /// `isAvailable` or touching the store, so a request for a type with no
    /// HealthKit mapping (or an unresolvable identifier string) fails the same
    /// way on every platform — throwing `.noHealthKitMapping` /
    /// `.unresolvedIdentifier` — rather than being masked by an
    /// availability-gate short-circuit. Only once every type resolves does
    /// this check `isAvailable` (throwing `.healthDataUnavailable`, no system
    /// prompt shown, if false) and then call
    /// `HKHealthStore.requestAuthorization(toShare:read:)`.
    ///
    /// Fails fast on the first type that doesn't resolve — it does not
    /// silently drop that type and proceed with the rest.
    public func requestWrite(for types: [GoogleDataType]) async throws(HealthKitAuthError) {
        let sampleTypes = try resolveSampleTypes(for: types)
        // Crash fix (third-party r9 amendment): a share-disallowed type (Food
        // correlation) fails LOUD here with a typed error naming it — the old path
        // passed it into `toShare` and HealthKit terminated the app with an
        // uncatchable `NSInvalidArgumentException`. Checked before the gate so it
        // fails identically on every platform (same posture as the mapping checks).
        for type in types {
            if case .healthKit(let identifier) = type.writability,
               let resolved = try? resolveSampleType(for: type),
               !Self.isShareRequestable(resolved)
            {
                throw .sharingDisallowed(dataType: type, identifier: identifier)
            }
        }
        guard isAvailable else { throw .healthDataUnavailable }
        do {
            try await store.requestAuthorization(toShare: sampleTypes, read: [])
        } catch {
            throw .underlying(String(describing: error))
        }
    }

    /// Whether `sampleType` may appear in a `toShare` authorization set.
    /// HealthKit terminates the app (`NSInvalidArgumentException`, uncatchable)
    /// when a correlation type (Food) is share-requested. The mapping seam only
    /// ever produces quantity/category/workout/correlation kinds
    /// (`HealthKitIdentifierClassifier`), so excluding `HKCorrelationType` here is
    /// exhaustive over every reachable type, not ad hoc for Food — a future
    /// correlation kind is fail-closed (read-only) until deliberately allowed.
    public nonisolated static func isShareRequestable(_ sampleType: HKSampleType) -> Bool {
        !(sampleType is HKCorrelationType)
    }

    /// Whether HealthKit's refusal `error` is one the user can lift: an
    /// authorization refusal (`HealthKitWriterError.notAuthorized`) for a
    /// type the share sheet can ask about -- THE test SyncEngine and
    /// Backfill apply before reporting `SyncStatus.needsPermission`, whose
    /// copy sends the user to that sheet. A type no sheet can grant (the
    /// Food correlation, `isShareRequestable`) or a run with no HealthKit
    /// type stays an error: telling the user to tap a button that asks for
    /// nothing relevant would leave them stuck for good.
    nonisolated static func refusalNeedsPermission(_ error: any Error, sampleType: HKSampleType?) -> Bool {
        guard (error as? HealthKitWriterError) == .notAuthorized, let sampleType else { return false }
        return isShareRequestable(sampleType)
    }

    /// Whether `sampleType` may appear in a `read:` authorization set. Same fail-closed
    /// shape as `isShareRequestable`: on this platform (iOS 27 sim, crash frame still
    /// `_throwIfAuthorizationDisallowedForSharing`) the Food correlation is disallowed
    /// for READ too — partitioning it to read merely moved the termination. Same
    /// exhaustiveness argument (the mapping seam yields only 4 kinds), same single
    /// source: every `requestAuthorization` call site routes through
    /// `partitionedAuthorization` / the single-half guards below.
    public nonisolated static func isReadRequestable(_ sampleType: HKSampleType) -> Bool {
        !(sampleType is HKCorrelationType)
    }

    /// The exact share set `requestShareAndRead` requests (F10, amended third-party
    /// r9): the mapped types MINUS share-disallowed correlations, plus the writer's
    /// workout-attachment union. The Food correlation (`GoogleDataType.food` /
    /// `.nutritionLog`) resolves fine but must never reach `toShare` — HealthKit
    /// terminates the app for it — nor `read` (disallowed there too on this
    /// platform). `requestShareAndRead` excludes correlations from both sets via
    /// `partitionedAuthorization`; the wipe still covers them via `resolveAllSampleTypes`.
    /// Public so WP-35's wipe derives from the same function the share sheet uses --
    /// a future share extension through this function lands in the wipe
    /// automatically; one through any other channel stays visible in
    /// review (this is the only share-set computation to grep).
    /// NOTE: the wipe resolves via `resolveAllSampleTypes(for:)`, a superset of this
    /// set, so it attempts every type this app could have written. A delete in a type
    /// the app can't share is expected to be refused like a save (code 4; Apple
    /// documents it for saves) -- `deleteAllAppData(types:)` throws it, so the wipe's
    /// HealthKit step shows as failed instead of done.
    public func authorizedShareTypes(
        sharing types: [GoogleDataType],
        includingWorkoutShare: Bool
    ) throws(HealthKitAuthError) -> Set<HKSampleType> {
        var shareTypes = try resolveSampleTypes(for: types).filter(Self.isShareRequestable)
        if includingWorkoutShare {
            shareTypes.formUnion(HealthKitWriter.workoutShareTypes)
        }
        return shareTypes
    }

    /// Pure share/read partition over resolved types (third-party r9 crash fixes):
    /// correlations are excluded from BOTH sets — share-disallowed (first crash) AND
    /// read-disallowed (second crash: partitioning to read merely moved the
    /// termination, same `_throwIfAuthorizationDisallowedForSharing` frame). A Food
    /// type is therefore unauthorizable on this platform, full stop: its writes fail
    /// at save time with an authorization error and its reads return empty (both
    /// graceful, existing postures), while the wipe still attempts it by predicate via
    /// `resolveAllSampleTypes` (a refusal fails that wipe step visibly) — nothing is silently
    /// dropped from the product, only from the ungrantable prompt. Pure over values
    /// (no store, no prompt) so tests pin it directly — `requestShareAndRead` is the
    /// thin adapter that resolves then calls.
    public nonisolated static func partitionedAuthorization(
        share: Set<HKSampleType>,
        read: Set<HKSampleType>
    ) -> (toShare: Set<HKSampleType>, toRead: Set<HKObjectType>) {
        let toShare = share.filter(isShareRequestable)
        let toRead = read.filter(isReadRequestable)
        return (toShare, Set(toRead.map { $0 as HKObjectType }))
    }

    /// Request share AND read authorization in a single system prompt.
    ///
    /// Same validation order as the separate calls (every type in both sets
    /// must resolve before the `isAvailable` gate, before the store call),
    /// then one `HKHealthStore.requestAuthorization(toShare:read:)`.
    /// Prefer this whenever a screen needs both halves *now* (onboarding):
    /// two back-to-back `requestAuthorization` calls present the second
    /// sheet while the first is still dismissing, which HealthKit's remote
    /// presentation can reject with a "view is not in the window
    /// hierarchy" failure. And it is the app's only request (WP-122): a
    /// one-direction request can change the other direction's answer
    /// (`requestRead(_:)`).
    public func requestShareAndRead(
        share: [GoogleDataType],
        read: [GoogleDataType],
        includingWorkoutShare: Bool = false,
        extraRead: Set<HKSampleType>
    ) async throws(HealthKitAuthError) {
        let (toShare, toRead) = try shareAndReadRequest(
            share: share, read: read, includingWorkoutShare: includingWorkoutShare, extraRead: extraRead
        )
        guard isAvailable else { throw .healthDataUnavailable }
        do {
            try await store.requestAuthorization(toShare: toShare, read: toRead)
        } catch {
            throw .underlying(String(describing: error))
        }
    }

    /// Whether `requestShareAndRead` with the same arguments still has
    /// something to ask: true when HealthKit reports any type in the exact
    /// same sets as never asked about (`.shouldRequest`). Asks without
    /// prompting. Exists because the request only ever ran at onboarding or
    /// from a Settings button: a type the share set gained in a later
    /// version (a workout distance bucket, respiratory rate) stayed unasked
    /// for good -- absent from Health settings, so nothing there looked off
    /// -- and every write or query of it failed "Not authorized". False when
    /// Health data is unavailable, and when HealthKit can't say (`.unknown`,
    /// or the status call fails): never raise a sheet on a guess.
    public func needsShareAndReadRequest(
        share: [GoogleDataType],
        read: [GoogleDataType],
        includingWorkoutShare: Bool = false,
        extraRead: Set<HKSampleType>
    ) async throws(HealthKitAuthError) -> Bool {
        let (toShare, toRead) = try shareAndReadRequest(
            share: share, read: read, includingWorkoutShare: includingWorkoutShare, extraRead: extraRead
        )
        guard isAvailable else { return false }
        let status = try? await store.statusForAuthorizationRequest(toShare: toShare, read: toRead)
        return status == .shouldRequest
    }

    /// WP-119: what HealthKit says about each type in the exact sets
    /// `requestShareAndRead` asks for (the same `shareAndReadRequest`), one
    /// entry per type, plus its answer for the whole request -- the Sync
    /// Log's Apple Health access check. Asks without prompting. A write
    /// type carries its recorded answer (`authorizationStatus(for:)`); a read
    /// type's is hidden by HealthKit. Each type is also asked about alone,
    /// so a sheet that keeps coming back names the type behind it.
    public func accessReport(
        share: [GoogleDataType],
        read: [GoogleDataType],
        includingWorkoutShare: Bool = false,
        extraRead: Set<HKSampleType>
    ) async throws(HealthKitAuthError) -> HealthAccessReport {
        let (toShare, toRead) = try shareAndReadRequest(
            share: share, read: read, includingWorkoutShare: includingWorkoutShare, extraRead: extraRead
        )
        guard isAvailable else { throw .healthDataUnavailable }
        let store = store
        func wouldAsk(share: Set<HKSampleType>, read: Set<HKObjectType>) async -> HealthAccessEntry.WouldAsk {
            guard let status = try? await store.statusForAuthorizationRequest(toShare: share, read: read) else {
                return .unknown
            }
            switch status {
            case .shouldRequest: return .yes
            case .unnecessary: return .no
            case .unknown: return .unknown
            @unknown default: return .unknown
            }
        }
        var entries: [HealthAccessEntry] = []
        for type in toShare {
            let permission: HealthAccessEntry.Permission
            switch store.authorizationStatus(for: type) {
            case .sharingAuthorized: permission = .allowed
            case .sharingDenied: permission = .denied
            case .notDetermined: permission = .notAsked
            @unknown default: permission = .notAsked
            }
            entries.append(HealthAccessEntry(
                typeIdentifier: type.identifier,
                access: .write,
                permission: permission,
                wouldAsk: await wouldAsk(share: Self.shareableAlone(type), read: [])
            ))
        }
        for type in toRead {
            entries.append(HealthAccessEntry(
                typeIdentifier: type.identifier,
                access: .read,
                permission: .hidden,
                wouldAsk: await wouldAsk(share: [], read: Self.readableAlone(type))
            ))
        }
        return HealthAccessReport(
            wholeRequestWouldAsk: await wouldAsk(share: toShare, read: toRead),
            entries: entries
        )
    }

    /// `type` as HealthKit accepts it in a request on its own: a workout
    /// route must come with the workout type. Asked about alone, HealthKit
    /// raises an exception (`_throwIfParentTypeNotRequestedForSharing`) that
    /// terminates the app -- the access check crashed on its first run
    /// with the activity detail's set (WP-119).
    nonisolated static func readableAlone(_ type: HKObjectType) -> Set<HKObjectType> {
        type == HKSeriesType.workoutRoute() ? [type, HKObjectType.workoutType()] : [type]
    }

    /// The same for a write (review N2): no route is in a share set today,
    /// but one added later must not crash the check.
    nonisolated static func shareableAlone(_ type: HKSampleType) -> Set<HKSampleType> {
        type == HKSeriesType.workoutRoute() ? [type, HKObjectType.workoutType()] : [type]
    }

    /// The exact sets `requestShareAndRead` asks for -- shared with
    /// `needsShareAndReadRequest` so the "still unasked?" check can never
    /// ask about a different set than the sheet requests. Validates every
    /// type first (same order as the separate calls). `extraRead` is read
    /// access for HealthKit types no `GoogleDataType` maps to (the activity
    /// detail's workout metrics and routes, WP-122): asked in the same sheet,
    /// never in a request of their own (see `requestRead(_:)`). No default:
    /// every caller states it, so the sheet, the launch check and the report
    /// can't drift apart by one of them forgetting it (WP-122 review F2).
    func shareAndReadRequest(
        share: [GoogleDataType],
        read: [GoogleDataType],
        includingWorkoutShare: Bool,
        extraRead: Set<HKSampleType>
    ) throws(HealthKitAuthError) -> (toShare: Set<HKSampleType>, toRead: Set<HKObjectType>) {
        var shareTypes = try resolveSampleTypes(for: share)
        if includingWorkoutShare {
            // Workout-attachment buckets (cycling/swimming/rowing distance) are
            // unreachable from `GoogleDataType.writability`, so no type list
            // can ever authorize them (rationale on `authorizedShareTypes`).
            shareTypes.formUnion(HealthKitWriter.workoutShareTypes)
        }
        var readTypes = try resolveSampleTypes(for: read)
        if includingWorkoutShare {
            // Read too: the duplicate cleanup reads HealthLoom's own
            // attachments in a bucket it can no longer write (so it never
            // deletes a workout and strands its sample), and HealthKit may
            // refuse a query of a type the app never asked to read.
            readTypes.formUnion(HealthKitWriter.workoutShareTypes)
        }
        readTypes.formUnion(extraRead)
        // A route without its workout type raises an uncatchable exception
        // (`readableAlone`); RootView's launch check would hit it before its
        // crash guard, at every launch (WP-122 review F4).
        readTypes = Set(readTypes.flatMap { Self.readableAlone($0).compactMap { $0 as? HKSampleType } })
        if read.contains(.heartRateVariability) {
            // HRV is read in both statistics (WP-95): the RMSSD type it
            // resolves to is HealthLoom's own, Apple Watch saves SDNN.
            readTypes.formUnion(NightlyHRV.sampleTypes.map(\.type))
        }
        // Third-party r9 crash fixes: partition — correlations (Food) reach NEITHER
        // `toShare` NOR `read` (read is disallowed too on this platform; the first
        // fix's move-to-read merely relocated the termination). Same
        // `authorizedShareTypes` subset lands in `toShare` (workout union included);
        // correlations stay covered by predicate deletion, never by the prompt.
        return Self.partitionedAuthorization(share: shareTypes, read: readTypes)
    }

    /// Request read authorization for `types`.
    ///
    /// **Never for a type HealthLoom also writes (WP-122).** On the owner's
    /// phone, answering a read-only sheet for Flights Climbed and
    /// Respiratory Rate turned their write permission to "not allowed", and
    /// the next launch asked again -- a cycle with each new build. The app
    /// asks through one request, `requestShareAndRead`, both directions at
    /// once; this stays for packages' own tests and tools.
    ///
    /// Shaped for **incremental** calls: pass only the types you need read
    /// access to *right now*. `HKHealthStore.requestAuthorization` only
    /// prompts for types whose authorization is still `.notDetermined` —
    /// types already granted or denied in an earlier call are silently
    /// no-ops — so calling this repeatedly with different (and growing) sets
    /// over the app's lifetime is the normal, correct usage pattern, not a
    /// workaround. Two known future call sites (implementation-plan.md
    /// WP-06 step 3): WP-12b's `WatchCoverageIndex` calls this with
    /// `[.exercise, .heartRate]` to detect Apple Watch recording windows; P2's
    /// `KnowledgeStore` calls it later with its own (larger, unrelated) read
    /// set. Neither needs to know about the other's requested types.
    ///
    /// Same validation order as `requestWrite(for:)`: type mapping is
    /// resolved before the `isAvailable` gate, before the store call.
    ///
    /// **Read denial is invisible — see this type's header.** A successful
    /// return from this method does not mean the user will actually see data
    /// when queried; it only means the permission prompt (if any) was shown
    /// and the call itself didn't fail.
    public func requestRead(_ types: [GoogleDataType]) async throws(HealthKitAuthError) {
        let sampleTypes = try resolveSampleTypes(for: types)
        // Third-party r9 second crash: a read-disallowed type (Food correlation)
        // fails LOUD here with a typed error — the old path passed it into `read:`
        // and HealthKit terminated the app. Checked before the gate so it fails
        // identically on every platform (same posture as `requestWrite`'s guard).
        for type in types {
            if case .healthKit(let identifier) = type.writability,
               let resolved = try? resolveSampleType(for: type),
               !Self.isReadRequestable(resolved)
            {
                throw .readDisallowed(dataType: type, identifier: identifier)
            }
        }
        guard isAvailable else { throw .healthDataUnavailable }
        let readTypes = Set(sampleTypes.map { $0 as HKObjectType })
        do {
            try await store.requestAuthorization(toShare: [], read: readTypes)
        } catch {
            throw .underlying(String(describing: error))
        }
    }

    /// Current write (share) authorization status for `type`
    /// (implementation-plan.md WP-06 step 4).
    ///
    /// Returns `.notDetermined` without querying the store at all when
    /// `isAvailable` is false, or when `type` has no resolvable HealthKit
    /// mapping (`.localOnly`/`.skip` writability, or an identifier string this
    /// package's classifier doesn't recognize) — there is nothing to
    /// determine in either case. Otherwise maps
    /// `HKAuthorizationStatus.sharingAuthorized` → `.authorized`,
    /// `.sharingDenied` → `.denied`, `.notDetermined` → `.notDetermined`.
    ///
    /// This reports **write** status only — see this type's header for why
    /// there is no read-status equivalent.
    public func writeStatus(for type: GoogleDataType) -> HealthKitAuthorizationStatus {
        guard isAvailable, let sampleType = try? resolveSampleType(for: type) else {
            return .notDetermined
        }
        switch store.authorizationStatus(for: sampleType) {
        case .sharingAuthorized:
            return .authorized
        case .sharingDenied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    // MARK: - Private

    private func resolveSampleTypes(
        for types: [GoogleDataType]
    ) throws(HealthKitAuthError) -> Set<HKSampleType> {
        var result = Set<HKSampleType>()
        for type in types {
            result.insert(try resolveSampleType(for: type))
        }
        return result
    }

    /// Every resolvable type in `types`, INCLUDING share-disallowed correlations
    /// (third-party r9 crash fix): the wipe set must be a SUPERSET of the
    /// share-request set, so the wipe attempts every type this app could have
    /// written — deriving it from `authorizedShareTypes` would skip Food silently.
    /// Whether HealthKit accepts a delete without a share grant: see the NOTE on
    /// `authorizedShareTypes` (the one place that says it).
    public func resolveAllSampleTypes(
        for types: [GoogleDataType]
    ) throws(HealthKitAuthError) -> Set<HKSampleType> {
        try resolveSampleTypes(for: types)
    }

    /// Maps one type the way `requestShareAndRead` does (WP-35's wipe
    /// set derives from this, so wipe covers exactly what onboarding
    /// authorized — a future P0 addition lands in both or neither).
    public func resolveSampleType(
        for type: GoogleDataType
    ) throws(HealthKitAuthError) -> HKSampleType {
        guard case .healthKit(let identifier) = type.writability else {
            throw .noHealthKitMapping(type)
        }
        do {
            return try HealthKitObjectTypeResolver.sampleType(for: identifier)
        } catch {
            throw .unresolvedIdentifier(dataType: type, identifier: identifier)
        }
    }
}
#endif
