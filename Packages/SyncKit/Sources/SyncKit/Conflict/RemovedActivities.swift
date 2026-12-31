// RemovedActivities.swift
//
// WP-168: the activities the user deleted in HealthLoom. One rule, used
// where a Google session is imported (`RemovedActivityFilter`), where the
// Activities list and the coach's workout tools consolidate
// (`ActivityConsolidator`), and where the coach's health context counts
// sessions (`KnowledgeDerivation.workoutsField`).
//
// Deleting from Apple Health isn't enough on its own: Google Health keeps its
// copy of a session, and the next sync would bring it back.

import CoreModel
import Foundation
import GoogleHealthClient

/// One activity the user deleted.
nonisolated public struct RemovedActivity: Codable, Hashable, Sendable {
    /// The Apple Health workout, or nil for a Google session that never
    /// was one.
    public var workoutUUID: UUID?
    /// The Google sessions that are copies of it (`isCopy`), HealthLoom's own
    /// import included.
    public var sessionIDs: Set<String>
    public var start: Date
    public var end: Date
    /// The workout was recorded on the watch, not imported from Google. A copy of such a workout can still arrive from Google after
    /// the removal, and goes with it.
    public var tookOverSessions: Bool

    public init(
        workoutUUID: UUID?, sessionIDs: Set<String>, start: Date, end: Date, tookOverSessions: Bool
    ) {
        self.workoutUUID = workoutUUID
        self.sessionIDs = sessionIDs
        self.start = start
        self.end = end
        self.tookOverSessions = tookOverSessions
    }
}

/// Every removed activity, with the one test of what belongs to them.
nonisolated public struct RemovedActivities: Sendable, Equatable {
    public let all: [RemovedActivity]
    private let workoutUUIDs: Set<UUID>
    private let sessionIDs: Set<String>

    public init(_ all: [RemovedActivity] = []) {
        self.all = all
        workoutUUIDs = Set(all.compactMap(\.workoutUUID))
        sessionIDs = all.reduce(into: []) { $0.formUnion($1.sessionIDs) }
    }

    /// Whether a Google session records no more than a workout did, so that
    /// removing the workout removes it. Stricter than sync's own rule, which
    /// folds a 45-minute run into a watch workout stopped after one minute:
    /// deleting that false start must not lose the run.
    public static func isCopy(sessionFrom start: Date, to end: Date, ofWorkoutFrom workoutStart: Date, to workoutEnd: Date) -> Bool {
        let overlap = min(end, workoutEnd).timeIntervalSince(max(start, workoutStart))
        return overlap > 0 && overlap >= WatchConflictPolicy.default.sessionOverlapFraction * end.timeIntervalSince(start)
    }

    /// A workout read from Apple Health. `externalID` is the Google session
    /// HealthLoom imported it from, if it did.
    public func containsWorkout(_ uuid: UUID, externalID: String?) -> Bool {
        workoutUUIDs.contains(uuid) || externalID.map(sessionIDs.contains) ?? false
    }

    /// A Google session that belongs to no workout still there: removed
    /// itself, or a copy of a removed workout. It is one if it is linked to
    /// that workout or, unlinked, by its times -- the latter only with the
    /// watch-priority setting on, as in sync itself (`SessionWorkoutMatcher`).
    public func containsSession(
        _ externalID: String, linkedWorkoutUUID: UUID?, start: Date, end: Date, foldsByCoverage: Bool
    ) -> Bool {
        sessionIDs.contains(externalID) || all.contains { activity in
            guard activity.tookOverSessions,
                  linkedWorkoutUUID.map({ $0 == activity.workoutUUID }) ?? foldsByCoverage else { return false }
            return Self.isCopy(sessionFrom: start, to: end, ofWorkoutFrom: activity.start, to: activity.end)
        }
    }
}

nonisolated public protocol RemovedActivitiesReading: Sendable {
    nonisolated func removedActivities() -> RemovedActivities
}

/// Nothing removed: for constructions that don't wire a real store.
nonisolated public struct NoRemovedActivities: RemovedActivitiesReading {
    public init() {}
    public nonisolated func removedActivities() -> RemovedActivities { RemovedActivities() }
}

/// The stored list: a file beside the store, so it stays out of backups
/// (WP-181). Read anew at each use, never cached, so nothing survives
/// Disconnect & wipe, which deletes it.
nonisolated public struct StoredRemovedActivities: RemovedActivitiesReading {
    public static let fileURL = FileSyncLogPersistence.defaultFileURL()
        .deletingLastPathComponent().appending(path: "RemovedActivities.json", directoryHint: .notDirectory)
    /// Where the list was before WP-181.
    public static let retiredDefaultsKey = "com.healthloom.activities.removed"
    /// Posted after `add`, for a list on screen.
    public static let didChange = Notification.Name("com.healthloom.activities.removed.didChange")

    private let fileURL: URL

    public init(fileURL: URL = Self.fileURL) {
        self.fileURL = fileURL
    }

    public nonisolated func removedActivities() -> RemovedActivities {
        let data = try? Data(contentsOf: fileURL)
        return RemovedActivities(data.flatMap { try? JSONDecoder().decode([RemovedActivity].self, from: $0) } ?? [])
    }

    public func add(_ activity: RemovedActivity) {
        try? write(removedActivities().all + [activity])
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Adds the list an earlier build kept in the app's settings, and removes
    /// it there once it is saved here. Added, not only moved: after a failed
    /// try there can be newer deletions in the file already.
    public func takeOver(from defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: Self.retiredDefaultsKey) else { return }
        let current = removedActivities().all
        let earlier = (try? JSONDecoder().decode([RemovedActivity].self, from: data)) ?? []
        guard (try? write(earlier.filter { !current.contains($0) } + current)) != nil else { return }
        defaults.removeObject(forKey: Self.retiredDefaultsKey)
    }

    private func write(_ list: [RemovedActivity]) throws {
        try JSONEncoder().encode(list)
            .write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

#if canImport(HealthKit)
/// Keeps a deleted activity's Google session from being imported again. After
/// the watch-priority filter, so a session that belongs to a workout still in
/// Apple Health stays with it.
nonisolated public struct RemovedActivityFilter: ConflictFiltering {
    private let first: any ConflictFiltering
    private let removed: any RemovedActivitiesReading
    private let watchPriority: any WatchPriorityPreferenceReading

    public init(
        after first: any ConflictFiltering,
        removed: any RemovedActivitiesReading,
        watchPriority: any WatchPriorityPreferenceReading
    ) {
        self.first = first
        self.removed = removed
        self.watchPriority = watchPriority
    }

    public func resolve(_ mapped: MappedObject, for point: GoogleDataPoint) async -> MappedObject {
        let resolved = await first.resolve(mapped, for: point)
        guard case .workout(let workout) = resolved, removed.removedActivities().containsSession(
            point.id, linkedWorkoutUUID: nil, start: workout.start, end: workout.end,
            foldsByCoverage: watchPriority.isWatchPriorityEnabled()
        ) else { return resolved }
        return .empty
    }

    public func beginRun(type: GoogleDataType, windowStart: Date, windowEnd: Date) async throws(HealthKitWriterError) {
        try await first.beginRun(type: type, windowStart: windowStart, windowEnd: windowEnd)
    }

    public func drainDeferredSessionLinks(for type: GoogleDataType) async -> [String: UUID] {
        await first.drainDeferredSessionLinks(for: type)
    }

    public func drainSuppressedCount(for type: GoogleDataType) async -> Int {
        await first.drainSuppressedCount(for: type)
    }
}
#endif
