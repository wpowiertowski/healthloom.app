// HealthKitAuthTests.swift
//
// WP-06 (implementation-plan.md): exercises HealthKitAuth's own logic — type
// validation ordering, the isAvailable gate, and writeStatus's fallback —
// without ever triggering a real HealthKit permission prompt (this suite
// never calls requestAuthorization on a host where isAvailable is true).
//
// Guarded with #if canImport(HealthKit), matching HealthKitAuth itself.

#if canImport(HealthKit)
import CoreModel
import HealthKit
import Testing
@testable import SyncKit

@Suite struct HealthKitAuthTests {
    /// `requestWrite`/`requestRead` validate every type's HealthKit mapping
    /// *before* touching `isAvailable` or the store, so a `.localOnly`/`.skip`
    /// type is rejected the same way on every platform, regardless of whether
    /// this host actually has HealthKit data available.
    @Test func requestWriteThrowsNoHealthKitMappingForLocalOnlyType() async {
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestWrite(for: [.electrocardiogram])
        } throws: { error in
            guard case .noHealthKitMapping(.electrocardiogram) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    /// `requestShareAndRead` validates *both* sets before the
    /// `isAvailable` gate, so a bad mapping on either side is rejected the
    /// same way on every platform -- including the simulator, where the
    /// combined onboarding call must fail for the mapping reason, never
    /// with a presentation collision.
    @Test func requestShareAndReadThrowsNoHealthKitMappingForBadShareType() async {
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestShareAndRead(share: [.electrocardiogram], read: [.steps], includingWorkoutShare: false, extraRead: [])
        } throws: { error in
            guard case .noHealthKitMapping(.electrocardiogram) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    @Test func requestShareAndReadThrowsNoHealthKitMappingForBadReadType() async {
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestShareAndRead(share: [.steps], read: [.activityLevel], includingWorkoutShare: false, extraRead: [])
        } throws: { error in
            guard case .noHealthKitMapping(.activityLevel) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    @Test func requestShareAndReadThrowsHealthDataUnavailableWhenGated() async {
        let auth = HealthKitAuth()
        guard !auth.isAvailable else { return }
        await #expect {
            try await auth.requestShareAndRead(share: HealthKitAuth.p0WriteTypes, read: [.steps], includingWorkoutShare: false, extraRead: [])
        } throws: { error in
            guard case .healthDataUnavailable = error as? HealthKitAuthError else { return false }
            return true
        }
    }

    @Test func requestReadThrowsNoHealthKitMappingForSkipType() async {
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestRead([.activityLevel])
        } throws: { error in
            guard case .noHealthKitMapping(.activityLevel) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    /// `writeStatus(for:)` never throws; for a type with no HealthKit mapping
    /// it deterministically reports `.notDetermined` -- there is nothing to
    /// determine.
    @Test func writeStatusIsNotDeterminedForLocalOnlyType() {
        let auth = HealthKitAuth()
        #expect(auth.writeStatus(for: .electrocardiogram) == .notDetermined)
    }

    @Test func writeStatusIsNotDeterminedForSkipType() {
        let auth = HealthKitAuth()
        #expect(auth.writeStatus(for: .activityLevel) == .notDetermined)
    }

    /// Once every requested type resolves successfully, `requestWrite`/
    /// `requestRead` check `isAvailable` before calling the store. On this
    /// package's macOS test host `HKHealthStore.isHealthDataAvailable()` is
    /// false (WP-06's platform constraint), so a valid P0 request throws
    /// `.healthDataUnavailable` rather than presenting a system prompt. If
    /// this ever runs somewhere HealthKit data genuinely is available, the
    /// gate doesn't apply and this test steps aside rather than asserting the
    /// wrong thing.
    @Test func requestWriteThrowsHealthDataUnavailableWhenGated() async {
        let auth = HealthKitAuth()
        guard !auth.isAvailable else { return }
        await #expect {
            try await auth.requestWrite(for: HealthKitAuth.p0WriteTypes)
        } throws: { error in
            guard case .healthDataUnavailable = error as? HealthKitAuthError else { return false }
            return true
        }
    }

    @Test func requestReadThrowsHealthDataUnavailableWhenGated() async {
        let auth = HealthKitAuth()
        guard !auth.isAvailable else { return }
        await #expect {
            try await auth.requestRead([.exercise, .heartRate])
        } throws: { error in
            guard case .healthDataUnavailable = error as? HealthKitAuthError else { return false }
            return true
        }
    }

    /// `writeStatus(for:)` short-circuits to `.notDetermined` without
    /// querying the store when `isAvailable` is false -- same host-dependent
    /// caveat as above.
    @Test func writeStatusIsNotDeterminedWhenHealthDataUnavailable() {
        let auth = HealthKitAuth()
        guard !auth.isAvailable else { return }
        for type in HealthKitAuth.p0WriteTypes {
            #expect(auth.writeStatus(for: type) == .notDetermined)
        }
    }

    /// The P0 write set is exactly the four types WP-06 step 2 names.
    @Test func p0WriteTypesMatchesSpec() {
        #expect(HealthKitAuth.p0WriteTypes == [.steps, .heartRate, .weight, .sleep])
    }

    // MARK: - Third-party r9: Food-correlation share crash
    //
    // `requestAuthorization(toShare:)` with `HKCorrelationTypeIdentifierFood`
    // terminates the app (`NSInvalidArgumentException`, uncatchable) — the
    // onboarding crash. These pin the structural fix at the seam, without ever
    // prompting (same `isAvailable == false` host posture as the tests above).

    @Test func shareSetNeverContainsCorrelationTypes() throws {
        // Catches: `healthKitWritableTypes` (the onboarding share list) includes
        // `.food`/`.nutritionLog`; the old `authorizedShareTypes` passed the Food
        // correlation straight into `toShare` and the app terminated on the sheet.
        let auth = HealthKitAuth()
        let share = try auth.authorizedShareTypes(
            sharing: [.food, .nutritionLog, .steps, .hydrationLog],
            includingWorkoutShare: true
        )
        #expect(share.allSatisfy { !($0 is HKCorrelationType) })
        // Nothing silently lost: quantities still share-requested, workout union intact.
        #expect(share.contains { $0 == HKObjectType.quantityType(forIdentifier: .stepCount) })
        #expect(share.contains { $0 == HKObjectType.workoutType() })
    }

    // catches: the launch "still unasked?" check asking about a narrower
    // set than the sheet requests -- the reported strays were exactly the
    // types only the full request carries: the workout distance buckets
    // (via the workout union) and respiratory rate.
    @Test func launchCheckAsksAboutTheSameSetsTheSheetRequests() throws {
        let auth = HealthKitAuth()
        let (toShare, toRead) = try auth.shareAndReadRequest(
            share: [.steps, .respiratoryRateSleepSummary, .food],
            read: [.exercise],
            includingWorkoutShare: true,
            extraRead: []
        )
        let shareIDs = Set(toShare.map(\.identifier))
        #expect(shareIDs.contains(HKQuantityTypeIdentifier.distanceSwimming.rawValue))
        #expect(shareIDs.contains(HKQuantityTypeIdentifier.respiratoryRate.rawValue))
        #expect(!toShare.contains { $0 is HKCorrelationType })
        // The workout attachments are read-requested too: the duplicate
        // cleanup reads its own samples in a bucket it can't write.
        #expect(Set(toRead.map(\.identifier)) == Set(HealthKitWriter.workoutShareTypes.map(\.identifier)))
    }

    // catches (WP-122): the activity detail's reads (workout metrics, route)
    // left out of the one request -- the detail would have to ask for them
    // alone, and answering that read-only sheet turned Flights Climbed's and
    // Respiratory Rate's write permission to "not allowed" -- or a share
    // type dropped when they join.
    @Test func extraReadTypesJoinTheSameRequest() throws {
        let flights = HKQuantityType(.flightsClimbed)
        let power = HKQuantityType(.runningPower)
        let (toShare, toRead) = try HealthKitAuth().shareAndReadRequest(
            share: [.floors], read: [.steps], includingWorkoutShare: false,
            extraRead: [flights, power, HKSeriesType.workoutRoute(), HKObjectType.workoutType()]
        )
        #expect(Set(toShare.map(\.identifier)) == [flights.identifier])
        #expect(Set(toRead.map(\.identifier)) == [
            HKQuantityTypeIdentifier.stepCount.rawValue, flights.identifier, power.identifier,
            HKSeriesType.workoutRoute().identifier, HKObjectType.workoutType().identifier,
        ])
    }

    // catches (WP-122 review F4): a workout route requested without its
    // workout type -- HealthKit raises an uncatchable exception, and the
    // launch check runs it before RootView's crash guard, so every launch
    // would crash.
    @Test func aRouteIsRequestedWithItsWorkoutType() throws {
        let (_, toRead) = try HealthKitAuth().shareAndReadRequest(
            share: [], read: [], includingWorkoutShare: false, extraRead: [HKSeriesType.workoutRoute()]
        )
        #expect(Set(toRead.map(\.identifier)) == [
            HKSeriesType.workoutRoute().identifier, HKObjectType.workoutType().identifier,
        ])
    }

    // catches (WP-95): Apple Watch HRV going unread once HealthLoom's own
    // HRV moved to the RMSSD type -- the SDNN read grant used to ride on
    // the write type -- or RMSSD share-requested without its read.
    @Test func hrvIsReadInBothStatistics() throws {
        let (toShare, toRead) = try HealthKitAuth().shareAndReadRequest(
            share: [.heartRateVariability], read: [.heartRateVariability], includingWorkoutShare: false,
            extraRead: []
        )
        let rmssd = "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD"
        #expect(Set(toShare.map(\.identifier)) == [rmssd])
        #expect(Set(toRead.map(\.identifier)) == [rmssd, HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue])
        #expect(Set(NightlyHRV.sampleTypes.map(\.type.identifier)) == Set(toRead.map(\.identifier)))
    }

    // catches: the launch check raising a sheet (or throwing) on a device
    // without Health data -- it must just say there's nothing to ask.
    @Test func launchCheckAsksNothingWhenHealthDataIsUnavailable() async throws {
        let auth = HealthKitAuth()
        guard !auth.isAvailable else { return } // only meaningful on the gated test host
        #expect(try await auth.needsShareAndReadRequest(share: [.steps], read: [.steps], includingWorkoutShare: false, extraRead: []) == false)
    }

    @Test func partitionExcludesCorrelationFromBothSets() throws {
        // Catches (second crash): the first fix moved share-listed Food to `read` —
        // this platform disallows it there too (same termination frame), so
        // correlations reach NEITHER set. Requestable types still land correctly.
        let auth = HealthKitAuth()
        let food = try auth.resolveSampleType(for: .food)
        let steps = try auth.resolveSampleType(for: .steps)
        let sleep = try auth.resolveSampleType(for: .sleep)
        let (toShare, toRead) = HealthKitAuth.partitionedAuthorization(
            share: [food, steps],
            read: [sleep, food]
        )
        #expect(!toShare.contains { $0 is HKCorrelationType })
        #expect(toShare.contains(steps))
        let readIDs = Set(toRead.map(\.identifier))
        #expect(!readIDs.contains(food.identifier))
        #expect(readIDs.contains(sleep.identifier))
    }

    @Test func requestReadThrowsReadDisallowedForFood() async {
        // Catches: the standalone read path fails LOUD (typed error) instead of
        // crashing — checked before the availability gate so it fails identically
        // on every platform, including this host.
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestRead([.food])
        } throws: { error in
            guard case .readDisallowed(.food, _) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    @Test func requestWriteThrowsSharingDisallowedForFood() async {
        // Catches: the standalone share path fails LOUD (typed error naming the
        // type) instead of crashing — checked before the availability gate so it
        // fails identically on every platform, including this host.
        let auth = HealthKitAuth()
        await #expect {
            try await auth.requestWrite(for: [.food])
        } throws: { error in
            guard case .sharingDisallowed(.food, _) = error as? HealthKitAuthError else {
                return false
            }
            return true
        }
    }

    @Test func resolveAllIncludesCorrelationForWipe() throws {
        // Pins the wipe side of the split: the unfiltered resolve set still carries
        // Food (deletion needs no share grant) — deriving wipe membership from the
        // share set would strand Food samples outside the wipe.
        let auth = HealthKitAuth()
        let all = try auth.resolveAllSampleTypes(for: [.food, .steps])
        #expect(all.contains { $0 is HKCorrelationType })
    }

    // catches: a refusal no sheet can lift (Food, never share-requestable)
    // reported as needsPermission -- the row would tell the user, for good,
    // to tap a button that asks for nothing relevant.
    @Test func onlyARefusalTheSheetCanLiftNeedsPermission() throws {
        let food = try #require(HKObjectType.correlationType(forIdentifier: .food))
        let steps = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        let refused = HealthKitWriterError.notAuthorized
        #expect(HealthKitAuth.refusalNeedsPermission(refused, sampleType: steps))
        #expect(!HealthKitAuth.refusalNeedsPermission(refused, sampleType: food))
        #expect(!HealthKitAuth.refusalNeedsPermission(refused, sampleType: nil))
        #expect(!HealthKitAuth.refusalNeedsPermission(HealthKitWriterError.underlying("x"), sampleType: steps))
    }
}
#endif
