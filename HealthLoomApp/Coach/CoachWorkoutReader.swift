// CoachWorkoutReader.swift
//
// WP-77: the app side of the coach's workout tools (`CoachWorkoutQueries`,
// CoachKit). Thin adapter: it reads the same consolidated entries the
// Activities tab lists and the same series its detail screen plots, then
// hands them to `CoachWorkoutText`, where the answers are built and tested.
// Never asks for HealthKit access mid-chat -- it says when opening an
// activity would grant more -- and never reads routes.

import CoachKit
import CoreModel
import Foundation
import HealthKit
import SwiftData
import SyncKit

@MainActor
final class CoachWorkoutReader {
    private let workouts: ActivitiesProvider
    private let details: ActivityDetailProvider
    private let modelContainer: ModelContainer
    private let healthStore: HKHealthStore
    /// Read at each call, so answers follow a units change mid-chat (WP-79).
    private let units: @MainActor () -> UnitPreferences
    /// Whether the user keeps any of these profile facts from AI.
    private let isKeptFromAI: @MainActor ([String]) throws -> Bool

    init(
        healthKitAuth: HealthKitAuth,
        modelContainer: ModelContainer,
        units: @escaping @MainActor () -> UnitPreferences,
        isKeptFromAI: @escaping @MainActor ([String]) throws -> Bool,
        healthStore: HKHealthStore = HKHealthStore()
    ) {
        self.workouts = ActivitiesProvider(healthStore: healthStore)
        self.details = ActivityDetailProvider(
            healthKitAuth: healthKitAuth,
            modelContainer: modelContainer,
            requestsAuthorization: false,
            healthStore: healthStore
        )
        self.modelContainer = modelContainer
        self.healthStore = healthStore
        self.units = units
        self.isKeptFromAI = isKeptFromAI
    }

    /// The tools' reads. The closures hold the reader (nothing else does),
    /// and the reader holds no closure, so there's no cycle.
    var queries: CoachWorkoutQueries {
        CoachWorkoutQueries(
            list: { type, count in await self.list(type: type, count: count) },
            detail: { type, number, measurement in await self.detail(type: type, number: number, measurement: measurement) }
        )
    }

    /// The `count` most recent workouts -- with a type, only those, each
    /// read as its detail screen reads it for its measurements (WP-108).
    /// What's listed is `CoachWorkoutText.plan`'s choice; this only reads.
    func list(type: String?, count: Int, now: Date = Date()) async -> String {
        let entries = await entries(now: now)
        let units = units()
        switch CoachWorkoutText.plan(type: type, count: count, entries: entries) {
        case .noWorkouts:
            return CoachWorkoutText.noWorkouts
        case .everyType(let count):
            return CoachWorkoutText.list(entries, count: count, units: units, calendar: .autoupdatingCurrent, locale: .current)
        case .noneOfType(let type):
            return CoachWorkoutText.noneOfType(type, in: entries)
        case .ofType(let type, let picked, let total):
            var listed: [CoachWorkoutText.Compared] = []
            for pick in picked {
                let samples = await samples(of: pick.entry)
                listed.append(.init(
                    number: pick.number, entry: pick.entry,
                    series: ActivitySeriesBuilder.series(samples, from: pick.entry.start, to: pick.entry.end, units: units)
                ))
            }
            return CoachWorkoutText.typedList(
                listed, type: type, total: total, units: units, needsReadAccess: await needsReadAccess(),
                calendar: .autoupdatingCurrent, locale: .current
            )
        }
    }

    /// One workout by number, within `type` when it names one
    /// (`CoachWorkoutText.detailPlan`).
    func detail(type: String?, number: Int, measurement: String?, now: Date = Date()) async -> String {
        let entries = await entries(now: now)
        switch CoachWorkoutText.detailPlan(type: type, number: number, entries: entries) {
        case .missing(let text):
            return text
        case .workout(let entry, let name):
            let samples = await samples(of: entry)
            let units = units()
            let series = ActivitySeriesBuilder.series(samples, from: entry.start, to: entry.end, units: units)
            return CoachWorkoutText.detail(
                entry, name: name, series: series, units: units, measurement: measurement,
                needsReadAccess: await needsReadAccess(), calendar: .autoupdatingCurrent, locale: .current
            )
        }
    }

    private func samples(of entry: ActivityEntry) async -> [ActivitySample] {
        ActivityMetric.forCoach(await details.detail(for: entry, includingRoute: false).samples, isKeptFromAI: isKeptFromAI)
    }

    /// The Activities tab's list for the coach's window: HealthKit workouts
    /// with their Google sessions folded in, newest first.
    private func entries(now: Date) async -> [ActivityEntry] {
        // The list's own window (WP-139 review F6), so the coach sees the
        // oldest row the tab shows.
        let since = ActivitiesProvider.windowStart(now: now)
        let workouts = await workouts.recentWorkouts(since: since, now: now)
        let sessions = (try? ModelContext(modelContainer).fetch(ActivitiesView.exerciseSessions(since: since))) ?? []
        let supplements = sessions.map(FitbitActivitySupplement.init(sample:))
        return ActivityConsolidator.consolidate(
            workouts: workouts,
            supplements: supplements,
            removed: StoredRemovedActivities().removedActivities(),
            foldsByCoverage: UserDefaultsWatchPriorityPreference().isWatchPriorityEnabled()
        )
    }

    /// Whether the detail screen's extra read types were never asked for,
    /// so running power, stride and the rest can't be read yet.
    private func needsReadAccess() async -> Bool {
        let status = try? await healthStore.statusForAuthorizationRequest(toShare: [], read: Set(ActivityDetailProvider.readTypes.map { $0 as HKObjectType }))
        return status == .shouldRequest
    }
}

extension ActivityMetric {
    /// The measurements of a workout the coach may see (WP-183).
    static func forCoach(_ samples: [ActivitySample], isKeptFromAI: ([String]) throws -> Bool) -> [ActivitySample] {
        let allowed = allCases.filter { metric in
            switch metric.coachAccess {
            case .always: true
            case .never: false
            // Kept when it can't be told.
            case .unlessKept(let fact): ((try? isKeptFromAI([fact])) ?? true) == false
            }
        }
        return samples.filter { allowed.contains($0.metric) }
    }

    private enum CoachAccess {
        case always
        /// Not named in the consent for cloud AI, nor in the privacy policy.
        case never
        /// Only while the profile fact on the same thing isn't kept from AI.
        case unlessKept(String)
    }

    /// Exhaustive, so a new measurement can't reach the coach undecided.
    private var coachAccess: CoachAccess {
        switch self {
        case .respiratoryRate, .oxygenSaturation: .never
        case .steps: .unlessKept(KnowledgeDerivation.stepsFieldKey)
        case .activeZoneMinutes: .unlessKept(KnowledgeDerivation.activityKeyPrefix + GoogleDataType.activeZoneMinutes.rawValue)
        case .activeMinutes: .unlessKept(KnowledgeDerivation.activityKeyPrefix + GoogleDataType.activeMinutes.rawValue)
        case .heartRate, .activeEnergy, .distance, .cyclingDistance, .swimmingDistance, .runningSpeed, .runningPower,
             .runningStrideLength, .runningVerticalOscillation, .runningGroundContactTime, .cyclingSpeed, .cyclingPower,
             .cyclingCadence, .swimmingStrokes, .flightsClimbed:
            .always
        }
    }
}
