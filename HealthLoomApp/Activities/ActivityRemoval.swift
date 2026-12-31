// ActivityRemoval.swift
//
// WP-168: deleting one activity. A workout HealthLoom saved -- its watch app's
// recording, or a Google session it imported -- is deleted from Apple Health
// too, and remembered in SyncKit's `RemovedActivities`, so the Google import
// doesn't bring it back. Apple Health lets no app delete another's workout, so
// one another app saved has no such action.

import CoreModel
import Foundation
import HealthKit
import SwiftData
import SwiftUI
import SyncKit

/// What deleting an activity does, by what it is.
enum ActivityRemoval: Equatable {
    case deletesRecording(UUID)
    case deletesImport(sessionID: String)
    /// A Google session with no Apple Health workout of HealthLoom's.
    case deletesSession

    var explanation: String {
        switch self {
        case .deletesRecording:
            return "It's deleted from HealthLoom and Apple Health, with its route. Heart rate and calories your watch measured stay in Apple Health. This can't be undone."
        case .deletesImport:
            return "It's deleted from HealthLoom and Apple Health. Google Health keeps its own copy. This can't be undone."
        case .deletesSession:
            return "It's deleted from HealthLoom. Google Health keeps its own copy. This can't be undone."
        }
    }
}

extension ActivityEntry {
    /// Nil for a workout another app saved.
    var removal: ActivityRemoval? {
        guard case .workout(let workout) = kind else { return .deletesSession }
        if let sessionID = workout.externalID { return .deletesImport(sessionID: sessionID) }
        return workout.isHealthLoomRecording ? .deletesRecording(workout.uuid) : nil
    }

    var removedActivity: RemovedActivity {
        var sessions = sessionIDs
        var workoutUUID: UUID?
        var tookOverSessions = false
        if case .workout(let workout) = kind {
            workoutUUID = workout.uuid
            if let sessionID = workout.externalID {
                sessions.insert(sessionID)
            } else {
                tookOverSessions = true
            }
        }
        return RemovedActivity(
            workoutUUID: workoutUUID, sessionIDs: sessions, start: start, end: end, tookOverSessions: tookOverSessions
        )
    }
}

/// Apple Health kept the workout: HealthLoom isn't allowed to delete it, or
/// something that belongs to it.
struct WorkoutNotDeletable: Error {}

@MainActor
struct ActivityRemover {
    var deleteRecording: (UUID) async throws -> Void
    var deleteImport: (_ sessionID: String, _ start: Date, _ end: Date) async throws -> Void
    var deleteStoredSessions: (Set<String>) throws -> Void
    var removed = StoredRemovedActivities()

    func remove(_ entry: ActivityEntry) async throws {
        guard let removal = entry.removal else { return }
        let activity = entry.removedActivity
        switch removal {
        case .deletesRecording(let uuid):
            try await deleteRecording(uuid)
        case .deletesImport(let sessionID):
            try await deleteImport(sessionID, entry.start, entry.end)
        case .deletesSession:
            break
        }
        // Once it's gone, not before: the list drops the row, and the screen
        // a refusal would be shown on with it.
        // Not behind a wipe, which has deleted the list.
        if !WipeQuiesce.isLatched { removed.add(activity) }
        // Left behind, they'd still be out of sight.
        try? deleteStoredSessions(activity.sessionIDs)
    }
}

extension ActivityRemover {
    static func live(modelContainer: ModelContainer, healthStore: HKHealthStore = HKHealthStore()) -> ActivityRemover {
        ActivityRemover(
            deleteRecording: { try await deleteRecording($0, from: healthStore) },
            deleteImport: { sessionID, start, end in
                let writer = HealthKitWriter(healthStore: healthStore)
                guard try await writer.deleteImportedWorkouts([sessionID], start: start, end: end).contains(sessionID) else {
                    throw WorkoutNotDeletable()
                }
            },
            deleteStoredSessions: { ids in
                let context = modelContainer.mainContext
                let stored = try context.fetch(FetchDescriptor<LocalSample>(predicate: #Predicate { ids.contains($0.externalID) }))
                stored.forEach(context.delete)
                try context.save()
            }
        )
    }

    /// The workout and its route together: deleting a workout leaves its
    /// route in Apple Health (seen on iOS 27). One that's already gone is
    /// what was asked for.
    nonisolated private static func deleteRecording(_ uuid: UUID, from store: HKHealthStore) async throws {
        let workouts = try await samples(of: .workoutType(), matching: HKQuery.predicateForObject(with: uuid), in: store)
        guard let workout = workouts.first as? HKWorkout else { return }
        let routes = try await samples(of: HKSeriesType.workoutRoute(), matching: HKQuery.predicateForObjects(from: workout), in: store)
        try await store.delete(routes + [workout])
    }

    nonisolated private static func samples(
        of type: HKSampleType, matching predicate: NSPredicate, in store: HKHealthStore
    ) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            store.execute(HKSampleQuery(
                sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            })
        }
    }
}

/// The detail screen's last box: delete, asked once more.
struct ActivityRemovalSection: View {
    let removal: ActivityRemoval
    let remove: () async throws -> Void

    @State private var asks = false
    @State private var isRemoving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThemedPanel {
                ThemedActionRow(title: "Delete workout", isBusy: isRemoving, accessibilityIdentifier: "activity.detail.remove") {
                    asks = true
                }
                .disabled(isRemoving)
            }
            if failed {
                ThemedErrorText(
                    message: "Apple Health didn't let HealthLoom delete this workout. In the Health app, tap your picture, then Apps, then HealthLoom, and allow it to write everything listed. Then try again.",
                    accessibilityIdentifier: "activity.detail.remove.error"
                )
            }
        }
        .padding(.top, 28)
        .confirmationDialog("Delete this workout?", isPresented: $asks, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    isRemoving = true
                    failed = false
                    do {
                        try await remove()
                    } catch {
                        failed = true
                    }
                    isRemoving = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removal.explanation)
        }
    }
}
