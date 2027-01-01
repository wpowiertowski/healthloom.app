// ActivityDetailProvider.swift
//
// WP-73: reads everything recorded during one activity -- every HealthKit
// quantity in `ActivityMetric`'s catalog, from any device, plus Fitbit's
// in-app per-minute rows -- and the workout's route when it has one.
// Thin adapter: it only reads and reduces to `ActivitySample`s; the
// series logic is ActivitySeries.swift's, and tested there.
//
// Error/empty posture matches ActivitiesProvider: a failed or unauthorized
// query contributes nothing (reads never reveal denial), so the screen
// shows whatever did come back.

import CoreLocation
import CoreModel
import Foundation
import HealthKit
import SwiftData
import SyncKit

/// What the detail screen shows below the summary: every sample read,
/// kept in canonical units so the screen converts them to whatever units
/// are chosen when it draws (WP-79), and the route.
nonisolated struct ActivityDetail: Equatable, Sendable {
    var samples: [ActivitySample]
    var route: ActivityRoute?
}

@MainActor
final class ActivityDetailProvider {
    private let healthStore: HKHealthStore
    private let healthKitAuth: HealthKitAuth
    private let modelContainer: ModelContainer
    /// UI tests never see the system permission sheet (it would block them).
    private let requestsAuthorization: Bool

    init(
        healthKitAuth: HealthKitAuth,
        modelContainer: ModelContainer,
        requestsAuthorization: Bool,
        healthStore: HKHealthStore = HKHealthStore()
    ) {
        self.healthKitAuth = healthKitAuth
        self.modelContainer = modelContainer
        self.requestsAuthorization = requestsAuthorization
        self.healthStore = healthStore
    }

    /// The types this screen reads beyond the sync's own read set --
    /// workout metrics and routes. Asked in the one Apple Health request
    /// (`SyncPreferences.healthSharingRequest`, WP-122), never alone.
    nonisolated static var readTypes: Set<HKSampleType> {
        var types = Set<HKSampleType>(ActivityMetric.allCases.compactMap { healthKitType(for: $0) }.map { HKQuantityType($0.identifier) })
        types.insert(HKSeriesType.workoutRoute())
        types.insert(HKObjectType.workoutType())
        return types
    }

    /// Everything recorded during `entry`, plus its route when asked --
    /// the coach never is (WP-77: routes stay out of its answers).
    func detail(for entry: ActivityEntry, includingRoute: Bool) async -> ActivityDetail {
        if requestsAuthorization {
            // The whole request: a no-op once the launch catch-up has asked
            // (HealthKit prompts only for unanswered types), and both
            // directions together whenever it does ask (WP-122).
            try? await SyncPreferences.requestHealthSharing(healthKitAuth)
        }
        let start = entry.start
        let end = entry.end
        let store = healthStore
        var samples = await withTaskGroup(of: [ActivitySample].self) { group in
            for metric in ActivityMetric.allCases {
                guard let type = Self.healthKitType(for: metric) else { continue }
                group.addTask { await Self.quantitySamples(metric: metric, type: type, start: start, end: end, store: store) }
            }
            var all: [ActivitySample] = []
            for await batch in group { all.append(contentsOf: batch) }
            return all
        }
        let local = try? await ActivityLocalSampleReader.samples(in: modelContainer, from: start, to: end)
        samples.append(contentsOf: local ?? [])

        var route: ActivityRoute?
        if includingRoute, case .workout(let workout) = entry.kind {
            route = await Self.route(workoutUUID: workout.uuid, store: store)
        }
        return ActivityDetail(samples: samples, route: route)
    }

    /// Each HealthKit-backed metric's type and the canonical unit
    /// `ActivityMetric.displayValue` expects; nil for the in-app metrics.
    /// Exhaustive, so a new metric can't be added without deciding.
    nonisolated static func healthKitType(for metric: ActivityMetric) -> (identifier: HKQuantityTypeIdentifier, unit: HKUnit)? {
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        switch metric {
        case .heartRate: return (.heartRate, perMinute)
        case .activeEnergy: return (.activeEnergyBurned, .kilocalorie())
        case .distance: return (.distanceWalkingRunning, .meter())
        case .cyclingDistance: return (.distanceCycling, .meter())
        case .swimmingDistance: return (.distanceSwimming, .meter())
        case .steps: return (.stepCount, .count())
        case .runningSpeed: return (.runningSpeed, .meter().unitDivided(by: .second()))
        case .runningPower: return (.runningPower, .watt())
        case .runningStrideLength: return (.runningStrideLength, .meter())
        case .runningVerticalOscillation: return (.runningVerticalOscillation, .meterUnit(with: .centi))
        case .runningGroundContactTime: return (.runningGroundContactTime, .secondUnit(with: .milli))
        case .cyclingSpeed: return (.cyclingSpeed, .meter().unitDivided(by: .second()))
        case .cyclingPower: return (.cyclingPower, .watt())
        case .cyclingCadence: return (.cyclingCadence, perMinute)
        case .swimmingStrokes: return (.swimmingStrokeCount, .count())
        case .flightsClimbed: return (.flightsClimbed, .count())
        case .respiratoryRate: return (.respiratoryRate, perMinute)
        case .oxygenSaturation: return (.oxygenSaturation, .percent())
        case .activeZoneMinutes, .activeMinutes: return nil
        }
    }

    // MARK: - HealthKit reads (nonisolated: they complete in HealthKit's handlers)

    nonisolated private static func quantitySamples(
        metric: ActivityMetric,
        type: (identifier: HKQuantityTypeIdentifier, unit: HKUnit),
        start: Date,
        end: Date,
        store: HKHealthStore
    ) async -> [ActivitySample] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKQuantityType(type.identifier), predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let reduced = (samples ?? []).compactMap { $0 as? HKQuantitySample }.map {
                    activitySample($0, metric: metric, unit: type.unit)
                }
                continuation.resume(returning: reduced)
            }
            store.execute(query)
        }
    }

    /// One HealthKit sample as the screen plots it -- including whether
    /// it's a synced workout's attached total (WP-106), which decides
    /// whether the workout is counted once.
    nonisolated static func activitySample(_ sample: HKQuantitySample, metric: ActivityMetric, unit: HKUnit) -> ActivitySample {
        ActivitySample(
            metric: metric, start: sample.startDate, end: sample.endDate,
            value: sample.quantity.doubleValue(for: unit),
            origin: SleepSourceSelection.origin(of: sample),
            isWorkoutTotal: MappedMetadata.isWorkoutAttachment(sample.metadata)
        )
    }

    nonisolated private static func route(workoutUUID: UUID, store: HKHealthStore) async -> ActivityRoute? {
        guard let workout = await workout(uuid: workoutUUID, store: store) else { return nil }
        let routes: [HKWorkoutRoute] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: workout),
                limit: HKObjectQueryNoLimit, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, _ in
                continuation.resume(returning: (samples ?? []).compactMap { $0 as? HKWorkoutRoute })
            }
            store.execute(query)
        }
        var coordinates: [CLLocationCoordinate2D] = []
        for route in routes {
            coordinates.append(contentsOf: await locations(of: route, store: store))
        }
        return ActivityRoute(coordinates: coordinates)
    }

    nonisolated private static func workout(uuid: UUID, store: HKHealthStore) async -> HKWorkout? {
        await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(), predicate: HKQuery.predicateForObject(with: uuid),
                limit: 1, sortDescriptors: nil
            ) { _, samples, _ in
                continuation.resume(returning: samples?.first as? HKWorkout)
            }
            store.execute(query)
        }
    }

    /// A route's locations; HealthKit delivers them in batches on one
    /// serial callback until `done`.
    nonisolated private static func locations(of route: HKWorkoutRoute, store: HKHealthStore) async -> [CLLocationCoordinate2D] {
        await withCheckedContinuation { continuation in
            let collected = CoordinateBox()
            let query = HKWorkoutRouteQuery(route: route) { _, locations, done, error in
                collected.coordinates.append(contentsOf: (locations ?? []).map(\.coordinate))
                if done || error != nil {
                    continuation.resume(returning: collected.coordinates)
                }
            }
            store.execute(query)
        }
    }
}

/// Accumulates a route query's batches. `@unchecked Sendable`: HealthKit
/// calls the one query's handler serially, so there's no concurrent access.
nonisolated private final class CoordinateBox: @unchecked Sendable {
    var coordinates: [CLLocationCoordinate2D] = []
}

/// Fitbit's per-minute in-app rows inside an activity, read off the main
/// actor (a long session is hundreds of rows).
/// Not a `@ModelActor` (see `LocalRowSummarizer`).
nonisolated enum ActivityLocalSampleReader {
    /// The in-app types the detail plots and the metric each becomes.
    static let metrics: [(type: GoogleDataType, metric: ActivityMetric)] = [
        (.activeZoneMinutes, .activeZoneMinutes),
        (.activeMinutes, .activeMinutes),
    ]

    @concurrent
    static func samples(in container: ModelContainer, from start: Date, to end: Date) async throws -> [ActivitySample] {
        dispatchPrecondition(condition: .notOnQueue(.main)) // see `LocalKnowledgeReader`
        let modelContext = ModelContext(container)
        var samples: [ActivitySample] = []
        for (type, metric) in metrics {
            let key = type.rawValue
            let rows = try modelContext.fetch(FetchDescriptor<LocalSample>(
                predicate: #Predicate { $0.dataType == key && $0.start >= start && $0.start < end }
            ))
            samples.append(contentsOf: rows.compactMap { row in
                row.payloadValues[DataTrendText.minutesKey].map {
                    ActivitySample(metric: metric, start: row.start, end: row.end, value: $0, origin: .fitbit)
                }
            })
        }
        return samples
    }
}
