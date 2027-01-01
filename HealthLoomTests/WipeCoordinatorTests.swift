// WipeCoordinatorTests.swift
//
// WP-35 (implementation-plan.md) "Tests:" line: the wipe leaves
// keychain/store empty (scripted full run), and HK delete-by-source
// removes only app-written samples. Real Keychain can't run in the
// unsigned test process (WP-03 note), so keychain assertions go through
// `InMemoryCloudKeyStore`; real HealthKit needs granted authorization,
// so the app-written filter runs against stub samples with a
// metadata-keyed bundle-ID seam, plus a real-store integration test
// gated on authorization (SyncKit's integration precedent).

import CoreModel
import Foundation
import HealthKit
import Secrets
import SwiftData
import SyncKit
import Testing
@testable import HealthLoom

// MARK: - HealthKitSourceDeleter (stubbed store)

private enum StubSource {
    static let ownBundle = "com.healthloom.app.test"
    static let otherBundle = "com.watch.apple"

    static func sample(
        bundle: String?,
        steps: Double = 100,
        type: HKQuantityType
    ) -> HKQuantitySample {
        var metadata: [String: Any]? = nil
        if let bundle {
            metadata = ["stubSourceBundle": bundle]
        }
        return HKQuantitySample(
            type: type,
            quantity: HKQuantity(unit: .count(), doubleValue: steps),
            start: Date(timeIntervalSince1970: 1_700_000_000),
            end: Date(timeIntervalSince1970: 1_700_003_600),
            metadata: metadata
        )
    }

    /// Steps quantity type or a recorded issue (N2: no force-unwrap —
    /// the type object may be absent where HealthKit is unavailable).
    static func stepsType() throws -> HKQuantityType {
        try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
    }
}

@Suite("HealthKitSourceDeleter")
struct HealthKitSourceDeleterTests {
    @Test("deletes only this app's samples and reports per-type counts")
    func onlyOursDeleted() async throws {
        let steps = try StubSource.stepsType()
        let oursA = StubSource.sample(bundle: StubSource.ownBundle, steps: 100, type: steps)
        let oursB = StubSource.sample(bundle: StubSource.ownBundle, steps: 200, type: steps)
        let theirs = StubSource.sample(bundle: StubSource.otherBundle, steps: 9999, type: steps)
        let unknown = StubSource.sample(bundle: nil, type: steps)
        let deleted = Locked<[HKObject]>([])
        var progress: [Int] = []
        let deleter = HealthKitSourceDeleter(
            fetchAll: { _ in [oursA, oursB, theirs, unknown] },
            bundleID: { $0.metadata?["stubSourceBundle"] as? String },
            deleteObjects: { objects in
                deleted.append(contentsOf: objects)
            }
        )
        let stepsType = try StubSource.stepsType()
        let outcomes = await deleter.deleteAppWritten(
            types: [stepsType],
            ownBundleID: StubSource.ownBundle,
            onProgress: { _, count in progress.append(count) }
        )
        #expect(deleted.values.count == 2)
        #expect(!deleted.values.contains { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: .count()) == 9999 })
        let result = try #require(outcomes[stepsType])
        #expect(try result.get() == 2)
        #expect(progress == [2])
    }

    @Test("one failing type neither throws nor strands the others")
    func perTypeIsolation() async throws {
        let stepsType = try StubSource.stepsType()
        let sleepType = try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let deleter = HealthKitSourceDeleter(
            fetchAll: { type in
                if type == stepsType { throw WipeBoom() }
                return []
            },
            bundleID: { _ in nil },
            deleteObjects: { _ in }
        )
        let outcomes = await deleter.deleteAppWritten(types: [stepsType, sleepType], ownBundleID: "x")
        let stepsOutcome = try #require(outcomes[stepsType])
        guard case .failure = stepsOutcome else {
            Issue.record("steps should fail")
            return
        }
        let sleepOutcome = try #require(outcomes[sleepType])
        #expect(try sleepOutcome.get() == 0)
    }
}

/// Recording `HealthStoreProtocol` double (round-4-sync item 9): tracks
/// every query vs server-side delete, so the wipe-path test proves the
/// live route issues ZERO sample queries (no unbounded fetch) and
/// deletes per type via `deleteAppData`.
private final class RecordingWipeStore: HealthStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var queryCalls = 0
    /// One per type, however many requests it took.
    private(set) var deletedTypes: [HKObjectType] = []
    private(set) var scopes: Set<AppDataScope> = []
    private(set) var scopeByType: [HKObjectType: AppDataScope] = [:]
    /// How many batches the walk finds.
    var batches = 0
    /// Runs during each delete request.
    var onDelete: (() -> Void)?
    var deleteError: [String: HealthKitWriterError] = [:]
    var cannedCounts: [String: Int] = [:]

    func save(_ objects: [HKObject]) async throws(HealthKitWriterError) {}
    func existingExternalIDs(ofType sampleType: HKSampleType, start: Date, end: Date) async throws(HealthKitWriterError) -> Set<String> {
        lock.withLock { queryCalls += 1 }
        return []
    }
    func appWrittenSampleRecords(ofType sampleType: HKSampleType, start: Date, end: Date) async throws(HealthKitWriterError) -> [AppWrittenSampleRecord] {
        lock.withLock { queryCalls += 1 }
        return []
    }
    func deleteObjects(ofType objectType: HKObjectType, externalIDs: Set<String>) async throws(HealthKitWriterError) -> Int {
        0
    }
    func deleteDuplicateAppWrites(ofType sampleType: HKSampleType) async throws(HealthKitWriterError) -> Int {
        0
    }
    func nextAppData(ofType objectType: HKObjectType, scope: AppDataScope, from: Date, limit: Int) async throws(HealthKitWriterError) -> Range<Date>? {
        guard batches > 0 else { return nil }
        batches -= 1
        let start = max(from, Date(timeIntervalSince1970: 0))
        return start..<start.addingTimeInterval(1)
    }
    func deleteAppData(ofType objectType: HKObjectType, scope: AppDataScope, starting: Range<Date>?) async throws(HealthKitWriterError) -> Int {
        lock.withLock {
            deletedTypes.append(objectType)
            scopes.insert(scope)
            scopeByType[objectType] = scope
        }
        onDelete?()
        if let error = deleteError[objectType.identifier] { throw error }
        return cannedCounts[objectType.identifier] ?? 0
    }
    func sharingStatus(for objectType: HKObjectType) -> HKAuthorizationStatus { .sharingAuthorized }
}

@Suite("HealthKitSourceDeleter live path (server-side delete)")
struct HealthKitSourceDeleterLiveTests {
    @Test("live wipe issues zero queries and deletes per type")
    func liveWipeIsServerSide() async throws {
        // Round-4-sync item 9: the regression — 10k samples in the
        // store must NOT be fetched (queryCalls stays 0); each type is
        // deleted server-side exactly once with its count reported.
        let store = RecordingWipeStore()
        store.cannedCounts = [
            HKQuantityTypeIdentifier.stepCount.rawValue: 10_000,
            HKCategoryTypeIdentifier.sleepAnalysis.rawValue: 42,
        ]
        let stepsType = try StubSource.stepsType()
        let sleepType = try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let wipe = await HealthKitSourceDeleter.deleteAppWrittenLive(
            types: [stepsType, sleepType],
            writer: HealthKitWriter(store: store),
            scope: .imported,
            authorizationStatus: { _ in .sharingAuthorized }
        )
        #expect(store.scopes == [.imported]) // recordings aren't touched
        #expect(store.queryCalls == 0)
        #expect(store.deletedTypes == [stepsType, sleepType])
        #expect(wipe.counts[stepsType] == 10_000)
        #expect(wipe.counts[sleepType] == 42)
    }

    // catches: a denied grant's silent zero reported as wiped; and (stack
    // review F1) a never-asked type attempted -- HealthKit refuses it "not
    // authorized", so a fresh install's wipe failed on the retired SDNN
    // type with a step the user couldn't clear -- or the Food correlation,
    // never share-requested, skipped along with it.
    @Test("denied silent zero fails loud; never-asked types are provably empty")
    func wipeStatusTable() async throws {
        let store = RecordingWipeStore()
        let stepsType = try StubSource.stepsType()
        let sleepType = try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let restType = try #require(HKObjectType.quantityType(forIdentifier: .restingHeartRate))
        let food = try #require(HKObjectType.correlationType(forIdentifier: .food))
        store.cannedCounts = [sleepType.identifier: 7, food.identifier: 3]
        // The store refuses a type HealthKit was never asked about.
        store.deleteError = [restType.identifier: .underlying("not authorized")]
        let wipe = await HealthKitSourceDeleter.deleteAppWrittenLive(
            types: [stepsType, sleepType, restType, food],
            writer: HealthKitWriter(store: store),
            scope: .all,
            authorizationStatus: { type in
                switch type {
                case stepsType: .sharingDenied
                case sleepType: .sharingAuthorized
                default: .notDetermined
                }
            }
        )
        #expect(Array(wipe.failures.keys) == [stepsType])
        #expect(wipe.counts[sleepType] == 7)
        #expect(wipe.counts[restType] == 0) // never asked: provably empty
        #expect(wipe.counts[food] == 3)
        #expect(store.deletedTypes == [stepsType, sleepType, food])
    }

    @Test("live wipe isolates per-type failures")
    func liveWipePerTypeIsolation() async throws {
        // One failing type neither throws nor strands the other — same
        // contract as the seam path, now on the server-side route.
        struct WipeBoom: Error {}
        let store = RecordingWipeStore()
        let stepsType = try StubSource.stepsType()
        let sleepType = try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        store.deleteError = [stepsType.identifier: .underlying("boom")]
        store.cannedCounts = [sleepType.identifier: 7]
        let wipe = await HealthKitSourceDeleter.deleteAppWrittenLive(
            types: [stepsType, sleepType],
            writer: HealthKitWriter(store: store),
            scope: .all,
            authorizationStatus: { _ in .sharingAuthorized }
        )
        #expect(Array(wipe.failures.keys) == [stepsType])
        #expect(wipe.counts[sleepType] == 7)
    }

    // catches (WP-190): a wipe of one kind failing on a type turned off in
    // Health that this kind never has -- steps for the recordings, routes
    // for the imports.
    @Test("each scope tries only the types that can hold it")
    func typesFollowTheScope() async throws {
        let steps = try StubSource.stepsType()
        let heartRate = HKQuantityType(.heartRate) // the watch measures it; Apple saves it
        let route = HKSeriesType.workoutRoute(), workout = HKObjectType.workoutType()
        func deleted(_ scope: AppDataScope) async -> (types: Set<HKObjectType>, failed: Int) {
            let store = RecordingWipeStore()
            let wipe = await HealthKitSourceDeleter.deleteAppWrittenLive(
                types: [steps, heartRate, route, workout], writer: HealthKitWriter(store: store), scope: scope,
                authorizationStatus: { type in
                    let denied: [HKObjectType] = scope == .recorded ? [steps, heartRate] : [route]
                    return denied.contains(type) ? .sharingDenied : .sharingAuthorized
                }
            )
            return (Set(store.deletedTypes), wipe.failures.count)
        }
        #expect(await deleted(.imported) == ([steps, heartRate, workout], 0))
        #expect(await deleted(.recorded) == ([route, workout], 0))
        #expect(await deleted(.all) == ([steps, heartRate, route, workout], 1))
    }

    // catches (WP-190): a stopped wipe reported as finished -- and with it
    // "everything is deleted" -- or going on with the next type.
    @Test("a stop keeps the count, begins no other type and isn't complete")
    func stopEndsTheWalkOverTypes() async throws {
        let steps = try StubSource.stepsType()
        let workout = HKObjectType.workoutType()
        func stopped(failing: HealthKitWriterError?) async -> (wipe: HealthKitWipe, types: [HKObjectType]) {
            let store = RecordingWipeStore()
            store.cannedCounts = [steps.identifier: 7, workout.identifier: 7]
            store.onDelete = { withUnsafeCurrentTask { $0?.cancel() } }
            if let failing { store.deleteError = [steps.identifier: failing] }
            let wipe = await Task {
                await HealthKitSourceDeleter.deleteAppWrittenLive(
                    types: [steps, workout], writer: HealthKitWriter(store: store), scope: .all,
                    authorizationStatus: { _ in .sharingAuthorized }
                )
            }.value
            return (wipe, store.deletedTypes)
        }
        let plain = await stopped(failing: nil)
        #expect(plain.wipe.counts == [steps: 7] && plain.wipe.failures.isEmpty && !plain.wipe.isComplete)
        #expect(plain.types == [steps])
        let failed = await stopped(failing: .notAuthorized)
        #expect(Array(failed.wipe.failures.keys) == [steps] && !failed.wipe.isComplete)
        #expect(failed.types == [steps])
    }

    // catches (WP-190): with both kinds chosen, the heart rate and energy the
    // watch measured deleted by source, and nothing could bring them back.
    @Test("both kinds together still spare what the watch measured")
    func bothKindsSpareTheWatchsReadings() async throws {
        let store = RecordingWipeStore()
        let heartRate = HKQuantityType(.heartRate), energy = HKQuantityType(.activeEnergyBurned)
        let workout = HKObjectType.workoutType(), route = HKSeriesType.workoutRoute()
        _ = await HealthKitSourceDeleter.deleteAppWrittenLive(
            types: [heartRate, energy, workout, route], writer: HealthKitWriter(store: store), scope: .all,
            authorizationStatus: { _ in .sharingAuthorized }
        )
        #expect(store.scopeByType == [heartRate: .imported, energy: .imported, workout: .all, route: .all])
    }

    // catches (WP-190): a stop within the last type read as finished.
    @Test("a stop between two batches of the last type isn't complete")
    func stopWithinTheLastType() async throws {
        let steps = try StubSource.stepsType()
        let store = RecordingWipeStore()
        store.batches = 2
        store.cannedCounts = [steps.identifier: 7]
        store.onDelete = { withUnsafeCurrentTask { $0?.cancel() } }
        let wipe = await Task {
            await HealthKitSourceDeleter.deleteAppWrittenLive(
                types: [steps], writer: HealthKitWriter(store: store), scope: .all,
                authorizationStatus: { _ in .sharingAuthorized }
            )
        }.value
        #expect(wipe.counts == [steps: 7] && wipe.failures.isEmpty && !wipe.isComplete)
    }

    // catches: "Health data: 1,000 deleted" -- the line is there to say what.
    @Test("every type the wipe deletes has a name")
    func everyTypeHasAName() throws {
        for type in try HealthKitSourceDeleter.wipeableTypes() {
            #expect(HealthKitSourceDeleter.displayName(for: type) != "health data", "\(type)")
        }
    }
}

/// Trivial Sendable box (test-only).
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    var values: Value
    init(_ values: Value) { self.values = values }
    func append(contentsOf new: [HKObject]) where Value == [HKObject] {
        lock.withLock { values.append(contentsOf: new) }
    }
}

private struct WipeBoom: Error {}

/// Trivial Sendable box (test-only).

@Suite("StoreDeleter")
struct StoreDeleterTests {
    @Test("removes main plus SQLite sidecars; missing is success")
    func removesSidecars() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let main = dir.appending(path: "CoreModel.store")
        let urls = [main.path, main.path + "-wal", main.path + "-shm"].map { URL(fileURLWithPath: $0) }
        for url in urls {
            try Data("x".utf8).write(to: url)
        }
        let removed = try StoreDeleter.deleteStoreFiles(in: urls)
        #expect(removed.count == 3)
        #expect(!FileManager.default.fileExists(atPath: main.path))
        // Second run: nothing there, still success.
        #expect(try StoreDeleter.deleteStoreFiles(in: urls).isEmpty)
    }

    // catches (WP-183): one file that can't be deleted sparing those after it.
    @Test("the wipe goes on after a file it can't delete, and says so")
    func oneFailureDoesNotSpareTheRest() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let locked = dir.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let stuck = locked.appending(path: "a"), after = dir.appending(path: "b")
        for url in [stuck, after] { try Data("x".utf8).write(to: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: dir)
        }
        #expect(throws: (any Error).self) { try StoreDeleter.deleteStoreFiles(in: [stuck, after]) }
        #expect(FileManager.default.fileExists(atPath: stuck.path))
        #expect(!FileManager.default.fileExists(atPath: after.path))
    }

    @Test("wipe inventory covers journal mode and the sync log")
    func wipeInventoryComplete() throws {
        // Round-7 item 6: the wipe LIST (not just the loop) must name
        // `-journal` (rollback-mode sidecar) and `SyncLog.json` —
        // both survived the old list past a "cannot be undone" wipe.
        let names = try StoreDeleter.storeFileURLs().map(\.lastPathComponent)
        #expect(names.contains("CoreModel.store"))
        #expect(names.contains("CoreModel.store-wal"))
        #expect(names.contains("CoreModel.store-shm"))
        #expect(names.contains("CoreModel.store-journal"))
        #expect(names.contains("SyncLog.json"))
        // And the loop removes a journal file like any other entry.
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let journal = dir.appending(path: "CoreModel.store-journal")
        try Data("x".utf8).write(to: journal)
        #expect(try StoreDeleter.deleteStoreFiles(in: [journal]).count == 1)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test("store and export deletes are attempted independently")
    func storeAndExportsAggregate() throws {
        // Round-8 item 3: all four combinations — a throwing store
        // step must still sweep exports (and vice versa); the FIRST
        // error surfaces, nothing is skipped silently.
        struct Boom: Error {}
        let okURL = URL(fileURLWithPath: "/tmp/ok")
        #expect(try StoreDeleter.deleteStoreAndExports(deleteStore: { [okURL] }, deleteExports: { [okURL] }) == [okURL, okURL])
        #expect(throws: Boom.self) {
            try StoreDeleter.deleteStoreAndExports(deleteStore: { throw Boom() }, deleteExports: { [okURL] })
        }
        #expect(throws: Boom.self) {
            try StoreDeleter.deleteStoreAndExports(deleteStore: { [okURL] }, deleteExports: { throw Boom() })
        }
        // Both throw: the STORE error (first) surfaces.
        struct SecondBoom: Error {}
        do {
            _ = try StoreDeleter.deleteStoreAndExports(deleteStore: { throw Boom() }, deleteExports: { throw SecondBoom() })
            Issue.record("expected throw")
        } catch is Boom {
        } catch {
            Issue.record("expected the store error, got \(error)")
        }
    }

    @Test("enumeration cross-check names future files loudly")
    func uncoveredFilesTripwire() throws {
        // Round-7 fix N1: a directory holding exactly the inventory
        // reports nothing; one extra (future) file is named. The
        // production full-inventory path throws on a non-empty answer
        // (fail the step, never escape silently); explicit-subset
        // deletes stay quiet (their siblings are not their scope).
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let covered = dir.appending(path: "CoreModel.store")
        try Data("x".utf8).write(to: covered)
        #expect(try StoreDeleter.uncoveredFiles(in: dir, coveredBy: [covered]).isEmpty)
        let future = dir.appending(path: "FutureSidecar.db")
        try Data("x".utf8).write(to: future)
        #expect(try StoreDeleter.uncoveredFiles(in: dir, coveredBy: [covered]) == ["FutureSidecar.db"])
        // Explicit-subset deletes do not trip on siblings.
        #expect(try StoreDeleter.deleteStoreFiles(in: [covered]).count == 1)
    }
}

// MARK: - Full wipe (scripted doubles)

@Suite("WipeCoordinator")
struct WipeCoordinatorTests {
    @Test("ordered full wipe leaves keychain, store, and defaults empty")
    func fullWipe() async throws {
        let keys = InMemoryCloudKeyStore(values: [.googleRefreshToken: "rt", .claudeAPIKey: "ck"])
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storeFile = dir.appending(path: "CoreModel.store")
        try Data("x".utf8).write(to: storeFile)
        let ephemeralWipe = try EphemeralDefaults(prefix: "wipecoordinator")
        // Round-3 item 11: the one KEPT explicit lifetime — this holder
        // is bound-but-otherwise-unused after the projections below
        // (only `defaults`/`suiteName` escape), so without the defer the
        // suite could drop before the domain-contents assertion reads it.
        defer { withExtendedLifetime(ephemeralWipe) {} }
        let defaults = ephemeralWipe.defaults
        let suiteName = ephemeralWipe.suiteName
        defaults.set(true, forKey: "someKey")

        var revoked = false
        var hkCalls = 0
        var cloudCalls = 0
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: {
                    revoked = true
                    return .revoked
                },
                deleteAllKeys: {
                    try await SavedKeys.deleteAll(in: keys)
                },
                deleteHealthKit: { _, _ in
                    hkCalls += 1
                    // Absent type object (no HealthKit) fails the step
                    // instead of silently reporting zero types.
                    guard let steps = HKObjectType.quantityType(forIdentifier: .stepCount) else {
                        throw WipeBoom()
                    }
                    return HealthKitWipe(counts: [steps: 3])
                },
                deleteCloudKit: {
                    cloudCalls += 1
                    return 5
                },
                deleteStore: {
                    try StoreDeleter.deleteStoreFiles(in: [storeFile])
                },
                resetDefaults: {
                    defaults.removePersistentDomain(forName: suiteName)
                }
            ),
            healthKitScope: .all
        )
        await coordinator.run()

        #expect(revoked)
        #expect(coordinator.isFinished)
        #expect(coordinator.failedSteps.isEmpty)
        for step in WipeCoordinator.Step.allCases {
            guard case .done = coordinator.states[step] else {
                Issue.record("\(step) should be done")
                return
            }
        }
        // Keychain empty (every provider key, not just Google's).
        for key in SecretKey.allCases {
            #expect(try await keys.get(key) == nil)
        }
        // Store gone, defaults reset, HK path exercised. (Assert the
        // written key is gone rather than whole-domain emptiness — the
        // domain always carries ambient host keys.)
        #expect(!FileManager.default.fileExists(atPath: storeFile.path))
        #expect(defaults.object(forKey: "someKey") == nil)
        #expect(hkCalls == 1)
        // Round-6 item 1: the iCloud step ran with its ledger row.
        #expect(cloudCalls == 1)
        guard case .done(let cloudDetail) = coordinator.states[.cloudKit] else {
            Issue.record("cloudKit should be done")
            return
        }
        #expect(cloudDetail.contains("5"))
    }

    @Test("one failure never strands the rest")
    func failureContinues() async {
        struct Boom: Error {}
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { throw WipeBoom() },
                deleteAllKeys: {},
                deleteHealthKit: { _, _ in HealthKitWipe() },
                deleteCloudKit: { 0 },
                deleteStore: { [] },
                resetDefaults: {}
            ),
            healthKitScope: .all
        )
        await coordinator.run()
        guard case .failed = coordinator.states[.revokeGoogle] else {
            Issue.record("revoke should fail")
            return
        }
        guard case .done = coordinator.states[.keychain] else {
            Issue.record("keychain should still run")
            return
        }
        #expect(coordinator.failedSteps == [.revokeGoogle])
        #expect(coordinator.isFinished)
    }

    // catches (WP-103): the iCloud step's failure shown as an enum dump
    // (`retryable("CloudKit error 3")`) or promising a retry the wipe
    // never makes.
    @Test("an iCloud failure reads as words in the step list")
    func cloudFailureReadsAsWords() async {
        // One per arm, plus the purge's and the cursor's own messages.
        let errors: [CloudSyncError] = [
            .noAccount,
            .retryable(CloudSyncCopy.noConnection(code: 3)), .retryable(CloudSyncCopy.code(23)),
            .retryable(CloudSyncCopy.chatPurgeCancelled),
            .failed(CloudSyncCopy.rejected(code: 15)), .failed(CloudSyncCopy.cursorUndecodable),
            .rejectedFields(recordType: "SyncSettings", keys: ["x"]), .unknownRecordType("x"),
            .newerSchema(version: 9), .missingField("x"), .wipeBlockedBySync,
        ]
        for error in errors {
            let coordinator = WipeCoordinator(
                deps: WipeCoordinator.Dependencies(
                    revokeGoogle: { .nothingStored },
                    deleteAllKeys: {},
                    deleteHealthKit: { _, _ in HealthKitWipe() },
                    deleteCloudKit: { throw error },
                    deleteStore: { [] },
                    resetDefaults: {}
                ),
                healthKitScope: nil
            )
            await coordinator.run()
            guard case .failed(let detail) = coordinator.states[.cloudKit] else {
                Issue.record("the iCloud step should fail for \(error)")
                continue
            }
            #expect(detail == CloudSyncCopy.wipeStepDetail(for: error))
            #expect(detail.localizedCaseInsensitiveContains(CloudSyncCopy.runWipeAgain), "\(error)")
            // A whole sentence, then the advice (review round 2, N1: a
            // fragment like "…could not be decoded Run the wipe again."
            // came back unnoticed).
            #expect(detail.hasSuffix(" " + CloudSyncCopy.runWipeAgain) || error == .noAccount, "\(error)")
            #expect(!detail.contains("("+"\"") && !detail.contains("retryable") && !detail.contains("will retry"), "\(error)")
        }
    }

    @Test("opting out marks HealthKit skipped, not failed")
    func healthKitOptOut() async {
        var hkCalls = 0
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { .nothingStored },
                deleteAllKeys: {},
                deleteHealthKit: { _, _ in
                    hkCalls += 1
                    return HealthKitWipe()
                },
                deleteCloudKit: { 0 },
                deleteStore: { [] },
                resetDefaults: {}
            ),
            healthKitScope: nil
        )
        await coordinator.run()
        #expect(hkCalls == 0)
        guard case .done(let detail) = coordinator.states[.healthKit] else {
            Issue.record("healthKit should be done-skipped")
            return
        }
        #expect(detail == "kept in Apple Health")
        #expect(coordinator.failedSteps.isEmpty)
    }

    // catches (WP-190): a stop that ends the whole wipe half done, or isn't
    // told apart from a finished deletion -- closing the app was the only
    // way out of a deletion that took a quarter of an hour.
    @Test("stopping the Apple Health step keeps the count and runs the rest")
    func stoppingHealthKit() async throws {
        let steps = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        let (shown, show) = AsyncStream.makeStream(of: Void.self)
        var order: [String] = []
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { .revoked },
                deleteAllKeys: {},
                deleteHealthKit: { _, showProgress in
                    showProgress("Steps: 7 deleted")
                    show.yield()
                    try? await Task.sleep(for: .seconds(60)) // until stopped
                    return HealthKitWipe(counts: [steps: 7], isComplete: false)
                },
                deleteCloudKit: { order.append("cloud"); return 0 },
                deleteStore: { order.append("store"); return [] },
                resetDefaults: { order.append("defaults") }
            ),
            healthKitScope: .all
        )
        let started = ContinuousClock.now
        let run = Task { await coordinator.run() }
        for await _ in shown { break }
        #expect(coordinator.healthKitProgress == "Steps: 7 deleted")
        coordinator.stopDeletingHealthKit()
        await run.value
        #expect(ContinuousClock.now - started < .seconds(30))
        #expect(!coordinator.healthKitIsEmpty)
        #expect(coordinator.states[.healthKit] == .done(detail: "stopped after 7 sample(s); the rest stays in Apple Health"))
        #expect(coordinator.healthKitProgress == nil)
        #expect(order == ["cloud", "store", "defaults"])
        #expect(coordinator.failedSteps.isEmpty)
    }

    // catches (WP-190): a deletion that failed midway reported as "Deleted
    // 0", with advice about access when the phone was locked; and "everything
    // is deleted" after a failure, or when only one kind was chosen.
    @Test("the Apple Health step says what it did and what it didn't")
    func healthKitOutcomes() async throws {
        let heartRate = try #require(HKObjectType.quantityType(forIdentifier: .heartRate))
        func run(_ wipe: HealthKitWipe, _ scope: AppDataScope = .all) async -> (state: WipeCoordinator.StepState?, isEmpty: Bool) {
            let coordinator = WipeCoordinator(
                deps: WipeCoordinator.Dependencies(
                    revokeGoogle: { .revoked }, deleteAllKeys: {}, deleteHealthKit: { _, _ in wipe },
                    deleteCloudKit: { 0 }, deleteStore: { [] }, resetDefaults: {}
                ),
                healthKitScope: scope
            )
            await coordinator.run()
            return (coordinator.states[.healthKit], coordinator.healthKitIsEmpty)
        }
        let done = await run(HealthKitWipe(counts: [heartRate: 7]))
        #expect(done.state == .done(detail: "7 sample(s) deleted") && done.isEmpty)
        #expect(await run(HealthKitWipe(counts: [heartRate: 7]), .imported).isEmpty == false)

        let locked = await run(HealthKitWipe(counts: [heartRate: 900], failures: [heartRate: HealthKitWriterError.protectedDataUnavailable]))
        #expect(locked.state == .failed(
            "Deleted 900 sample(s); the phone was locked during heart rate. Keep the phone unlocked and run again."
        ) && !locked.isEmpty)
        let refused = await run(HealthKitWipe(
            counts: [heartRate: 5], failures: [heartRate: HealthKitWriterError.notAuthorized], isComplete: false
        ))
        #expect(refused.state == .failed(
            "Deleted 5 sample(s); couldn't verify heart rate. Stopped before the rest. Re-enable HealthKit access and run again."
        ))
        let steps = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        let both = await run(HealthKitWipe(failures: [
            heartRate: HealthKitWriterError.protectedDataUnavailable, steps: HealthKitWriterError.notAuthorized,
        ]))
        #expect(both.state == .failed(
            "Deleted 0 sample(s); the phone was locked during heart rate; couldn't verify steps. "
                + "Keep the phone unlocked, re-enable HealthKit access and run again."
        ))
    }

    @Test("the progress line names the type, the count and the month reached")
    func progressLine() throws {
        let type = try #require(HKObjectType.quantityType(forIdentifier: .heartRate))
        let text = WipeFlowView.progressText(
            for: type, deleted: 120_000, reached: Date(timeIntervalSince1970: 1_710_500_000), locale: Locale(identifier: "en_US")
        )
        #expect(text == "Heart rate: 120,000 deleted, up to March 2024")
    }

    @Test("quiesce runs before every step")
    func quiesceRunsFirst() async throws {
        // Round-10 item 1: writers latch before the first destructive
        // step — a racing writer must not resurrect records mid-wipe.
        var order: [String] = []
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                quiesceWriters: { order.append("quiesce") },
                revokeGoogle: { order.append("revoke"); return .revoked },
                deleteAllKeys: { order.append("keys") },
                deleteHealthKit: { _, _ in order.append("hk"); return HealthKitWipe() },
                deleteCloudKit: { order.append("cloud"); return 0 },
                deleteStore: { order.append("store"); return [] },
                resetDefaults: { order.append("defaults") }
            ),
            healthKitScope: .all
        )
        await coordinator.run()
        #expect(order.first == "quiesce")
        #expect(order == ["quiesce", "revoke", "keys", "hk", "cloud", "store", "defaults"])
    }

    @Test("hostile step error is redacted in the ledger")
    func hostileStepErrorRedacted() async throws {
        // Round-10 item 6: step ledgers render in-app — a dependency
        // error carrying token-shaped secrets must arrive redacted
        // (D11), never via a raw `String(describing:)`.
        struct HostileRevokeError: Error {
            let detail: String
        }
        let token = "ya29.hostileToken0123456789"
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { throw HostileRevokeError(detail: "revoke failed: \(token)") },
                deleteAllKeys: {},
                deleteHealthKit: { _, _ in HealthKitWipe() },
                deleteCloudKit: { 0 },
                deleteStore: { [] },
                resetDefaults: {}
            ),
            healthKitScope: .all
        )
        await coordinator.run()
        guard case .failed(let message) = coordinator.states[.revokeGoogle] else {
            Issue.record("expected revokeGoogle failed")
            return
        }
        #expect(message.contains("[REDACTED]"))
        #expect(!message.contains(token))
    }
}

@Suite("WipeableTypes derivation")
struct WipeableTypesTests {
    @Test("wipe set equals the authorized set plus unshareable correlations (F1/F2/F10 + r9 crash)")
    func matchesShareRequest() throws {
        // Pinned against the SHARED computation (F10), not rebuilt from
        // its sources: a future share extension through
        // `authorizedShareTypes` lands in the wipe automatically, and one
        // through any other channel breaks this equality loudly.
        // Third-party r9 amendment: the share-request set excludes correlations
        // (HealthKit terminates the app for a share-requested Food type), but the
        // wipe deletes by predicate (no share grant needed) — so the wipe is the
        // share set PLUS every correlation in the funnel, never less than share.
        let wipeable = try HealthKitSourceDeleter.wipeableTypes()
        let expected = try HealthKitAuth().authorizedShareTypes(
            sharing: SyncPreferences.healthKitWritableTypes,
            includingWorkoutShare: true
        )
        let funnelCorrelations = try HealthKitAuth().resolveAllSampleTypes(
            for: SyncPreferences.healthKitWritableTypes
        ).filter { $0 is HKCorrelationType }
        #expect(Set(wipeable) == expected.union(funnelCorrelations).union(HealthKitSourceDeleter.retiredWriteTypes))
        #expect(expected.isSubset(of: Set(wipeable)))
        // Every cleanup distance bucket rides along (F2: cycling /
        // swimming / rowing distances must not survive).
        for identifier in HealthKitWriter.distanceIdentifiersForCleanup {
            let distance = try #require(HKObjectType.quantityType(forIdentifier: identifier))
            #expect(wipeable.contains(distance))
        }
    }

    @Test("newly-writable types land in the wipe")
    func newlyWritableTypesWiped() throws {
        // Round-9 item 1: round-8 widened the share to the funnel but
        // the wipe still defaulted to p0Types — newly-writable types
        // authorized-but-never-wiped, no ledger row. `.floors` is in
        // the funnel and outside P0: its HealthKit type must wipe.
        #expect(SyncPreferences.healthKitWritableTypes.contains(.floors))
        #expect(!AppEnvironment.p0Types.contains(.floors))
        let wipeable = try HealthKitSourceDeleter.wipeableTypes()
        let flights = try #require(HKObjectType.quantityType(forIdentifier: .flightsClimbed))
        #expect(wipeable.contains(flights))
    }

    // catches (WP-95): HealthLoom's pre-WP-95 HRV samples (SDNN type)
    // surviving a wipe once HRV maps to RMSSD -- no request list reaches
    // the SDNN type any more -- or the new RMSSD type left out.
    @Test("HRV wipes in both the current and the retired type")
    func retiredHRVTypeStillWiped() throws {
        let wipeable = try HealthKitSourceDeleter.wipeableTypes(requesting: [.heartRateVariability])
        #expect(wipeable.contains(HKQuantityType(.heartRateVariabilitySDNN)))
        #expect(wipeable.contains(HKQuantityType(.heartRateVariabilityRMSSD)))
        #expect(HealthKitSourceDeleter.displayName(for: HKQuantityType(.heartRateVariabilityRMSSD)) == "heart rate variability")
    }

    // catches (WP-168): the watch's routes left in Apple Health by a wipe --
    // deleting a workout doesn't take its route, and the privacy policy says
    // the wipe does.
    @Test("the watch app's workout routes are wiped")
    func watchRoutesWiped() throws {
        let route = HKSeriesType.workoutRoute()
        #expect(try HealthKitSourceDeleter.wipeableTypes().contains(route))
        #expect(HealthKitSourceDeleter.displayName(for: route) == "workout routes")
    }

    @Test("narrowed request still wipes the historical floor")
    func narrowedRequestKeepsHistory() throws {
        // Round-6 item 14: if `p0Types` ever narrows (or a grant is
        // revoked), previously-written types stay in the wipe — a
        // narrowed request of just sleep must still wipe steps (and
        // the workout/energy/table types, which never depended on the
        // request list at all).
        let narrowed = try HealthKitSourceDeleter.wipeableTypes(requesting: [.sleep])
        let steps = try #require(HKObjectType.quantityType(forIdentifier: .stepCount))
        let sleep = try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        #expect(narrowed.contains(steps))
        #expect(narrowed.contains(sleep))
        #expect(narrowed.contains(HKObjectType.workoutType()))
        if let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
            #expect(narrowed.contains(energy))
        }
    }
}

// MARK: - Real HealthKit (integration, authorization-gated)

nonisolated private func hasRealHealthKitStepWriteAuthorization() -> Bool {
    guard HKHealthStore.isHealthDataAvailable() else { return false }
    guard let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) else { return false }
    return HKHealthStore().authorizationStatus(for: stepType) == .sharingAuthorized
}

@Suite("HealthKitSourceDeleter against the real store (integration)")
struct HealthKitSourceDeleterIntegrationTests {
    @Test(
        "real store: save two samples, delete-by-source removes both",
        .enabled(
            if: hasRealHealthKitStepWriteAuthorization(),
            "Needs granted HealthKit step-count write authorization (interactive only — same gap as SyncKit's integration suite)."
        )
    )
    func realDeleteBySource() async throws {
        let store = HKHealthStore()
        let stepsType = try StubSource.stepsType()
        let ownBundle = Bundle.main.bundleIdentifier ?? "com.healthloom.app"
        let base = Date().addingTimeInterval(-3600)
        let samples = (0..<2).map { i in
            HKQuantitySample(
                type: stepsType,
                quantity: HKQuantity(unit: .count(), doubleValue: Double(100 + i)),
                start: base.addingTimeInterval(Double(i) * 60),
                end: base.addingTimeInterval(Double(i) * 60 + 30)
            )
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            store.save(samples) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: HealthKitDeleteError.deleteReturnedFalse)
                }
            }
        }
        let deleter = HealthKitSourceDeleter.live(store: store)
        let outcomes = await deleter.deleteAppWritten(types: [stepsType], ownBundleID: ownBundle)
        let result = try #require(outcomes[stepsType])
        #expect(try result.get() == 2)
    }
}
