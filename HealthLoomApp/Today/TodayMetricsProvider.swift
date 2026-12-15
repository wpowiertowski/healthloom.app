// TodayMetricsProvider.swift
//
// WP-33 (implementation-plan.md) step 1: "metric rows <- HealthKit ...
// today-values." The one HealthKit-touching piece of the Today screen --
// KnowledgeStore (WP-19, P2) will later own richer derivations; this
// provider reads only the simple per-kind "today" facts the instrument
// panel renders:
//   - cumulative sums since local midnight (steps, distance, active
//     energy) via `HKStatisticsQuery(.cumulativeSum)` -- which merges
//     sources honestly, so watch-recorded workout segments and
//     Fitbit-imported baseline compose per architecture.md D13.3;
//   - the latest sample (heart rate, blood oxygen, weight) via a
//     limit-1 descending `HKSampleQuery`;
//   - last night's asleep total (sleep) -- `LastNightSleep`, the readiness
//     score's night: the preferred source's asleep stages (unspecified/
//     core/deep/REM, never inBed/awake) between 6 pm yesterday and noon.
//
// Error/empty posture, same as `ActivitiesProvider`: any per-kind query
// failure (including read authorization never granted -- reads never
// reveal denial, WP-06's rule) yields no reading for that kind, and the
// row renders its "No data yet" empty state (WP-33 step 4) -- the screen
// never errors.

import CoreModel
import Foundation
import HealthKit
import SyncKit

@MainActor
final class TodayMetricsProvider {
    private let healthStore: HKHealthStore
    private let calendar: Calendar

    /// `autoupdatingCurrent`, not `current`: Today keeps one provider for
    /// the life of the process (WP-69), and `current` is a snapshot that
    /// would keep the old zone's days and nights after a flight (WP-74).
    init(healthStore: HKHealthStore = HKHealthStore(), calendar: Calendar = .autoupdatingCurrent) {
        self.healthStore = healthStore
        self.calendar = calendar
    }

    /// Last night's HRV for both the HRV row and readiness (WP-74: they
    /// fetched and averaged the same readings separately), off the main
    /// actor. Nil without data or HealthKit.
    func nightlyHRV(now: Date = Date()) async -> NightlyHRV.Snapshot? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        return await NightlyHRV.fetchSnapshot(
            from: healthStore, preference: SleepSourcePreference.current(), timeZone: calendar.timeZone, now: now
        )
    }

    /// `nightlyHRV` is `nightlyHRV(now:)`'s result, shared with readiness.
    /// `feedEnds`: each type's `SyncState.latestPointEnd` -- when its Google
    /// feed last delivered a point, still minutes included (WP-112).
    func readings(
        for kinds: [TodayMetricKind],
        nightlyHRV: NightlyHRV.Snapshot?,
        feedEnds: [GoogleDataType: Date] = [:],
        now: Date = Date()
    ) async -> [TodayMetricKind: TodayMetricReading] {
        guard HKHealthStore.isHealthDataAvailable() else { return [:] }
        let reached = Self.feedsReached(since: calendar.startOfDay(for: now), feedEnds: feedEnds)
        var readings: [TodayMetricKind: TodayMetricReading] = [:]
        for kind in kinds {
            if let reading = await reading(for: kind, nightlyHRV: nightlyHRV, feedReachedToday: reached.contains(kind), now: now) {
                readings[kind] = reading
            }
        }
        return readings
    }

    /// The Google feed a running-total row's zero rests on (WP-112).
    nonisolated static func feedType(for kind: TodayMetricKind) -> GoogleDataType? {
        switch kind {
        case .steps: .steps
        case .distance: .distance
        case .activeEnergy: .activeEnergyBurned
        case .heart, .hrv, .bloodOxygen, .weight, .sleep: nil
        }
    }

    /// The running-total rows whose feed has delivered a point since
    /// `startOfDay` (WP-112).
    nonisolated static func feedsReached(since startOfDay: Date, feedEnds: [GoogleDataType: Date]) -> Set<TodayMetricKind> {
        Set(TodayMetricKind.allCases.filter { kind in
            guard let type = feedType(for: kind), let end = feedEnds[type] else { return false }
            return end > startOfDay
        })
    }

    /// A running total's row (WP-112): Apple Health's sum since midnight;
    /// with none, 0 once the row's feed has delivered today's data AND Apple
    /// Health returns samples of the type at all, else no reading ("No data
    /// yet"). Still minutes write nothing to Apple Health, so an empty sum
    /// alone can't tell a still morning from a stalled feed. And HealthKit
    /// hides a denied read as an empty one: with write allowed and read
    /// denied, sync still delivers, and the row would read 0 all day after
    /// 10,000 real steps (review F6).
    nonisolated static func cumulativeReading(
        sum: TodayMetricReading?, feedReachedToday: Bool, healthReadable: Bool, now: Date
    ) -> TodayMetricReading? {
        if let sum { return sum }
        return feedReachedToday && healthReadable ? TodayMetricReading(value: 0, date: now) : nil
    }

    /// `cumulativeReading` for one running-total type: the readability probe
    /// runs only when it can change the answer.
    private func cumulativeReading(
        _ identifier: HKQuantityTypeIdentifier, unit: HKUnit, feedReachedToday: Bool, now: Date
    ) async -> TodayMetricReading? {
        let sum = await todaySum(identifier, unit: unit, from: calendar.startOfDay(for: now), to: now)
        guard sum == nil, feedReachedToday, let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return Self.cumulativeReading(sum: sum, feedReachedToday: feedReachedToday, healthReadable: false, now: now)
        }
        let readable = await recentSamplesExist(of: type, now: now) == true
        return Self.cumulativeReading(sum: nil, feedReachedToday: true, healthReadable: readable, now: now)
    }

    private func reading(
        for kind: TodayMetricKind, nightlyHRV: NightlyHRV.Snapshot?, feedReachedToday: Bool, now: Date
    ) async -> TodayMetricReading? {
        switch kind {
        case .steps:
            return await cumulativeReading(.stepCount, unit: .count(), feedReachedToday: feedReachedToday, now: now)
        case .distance:
            return await cumulativeReading(.distanceWalkingRunning, unit: .meter(), feedReachedToday: feedReachedToday, now: now)
        case .activeEnergy:
            return await cumulativeReading(.activeEnergyBurned, unit: .kilocalorie(), feedReachedToday: feedReachedToday, now: now)
        case .heart:
            return await latestSample(.heartRate, unit: HKUnit.count().unitDivided(by: .minute()), now: now)
        case .hrv:
            // WP-65: last night's average (8 pm-6 am, `NightlyHRV`) -- the
            // number the readiness score uses, not the latest single reading.
            return nightlyHRV.map { Self.hrvReading($0, calendar: calendar) }
        case .bloodOxygen:
            return await latestSample(.oxygenSaturation, unit: .percent(), now: now)
        case .weight:
            return await latestSample(.bodyMass, unit: .gramUnit(with: .kilo), now: now)
        case .sleep:
            return await lastNightAsleepSeconds(now: now)
        }
    }

    /// Which of `kinds` have **no** sample at all in the trailing
    /// `TodayMetricKind.availabilityWindowDays`, and so should not render a
    /// row (`TodayMetricKind.hidesWhenUnavailable`).
    ///
    /// Deliberately a different question from `readings(for:)`, which asks
    /// whether a *fresh* reading exists. A month of total silence means the
    /// person does not record this metric; a quiet week just means the row
    /// shows its empty state.
    ///
    /// Same fail-open posture as every other query here: a failure (denied
    /// authorization included — reads never reveal denial, WP-06) reports
    /// the kind as available, so the row appears with its empty state
    /// rather than vanishing on an error. Hiding is for the case we
    /// positively established, never for the case we could not check.
    func unavailableKinds(
        among kinds: [TodayMetricKind],
        now: Date = Date()
    ) async -> Set<TodayMetricKind> {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        var unavailable: Set<TodayMetricKind> = []
        for kind in kinds where TodayMetricKind.hidesWhenUnavailable.contains(kind) {
            if await hasNoSamples(for: kind, now: now) {
                unavailable.insert(kind)
            }
        }
        return unavailable
    }

    private func hasNoSamples(for kind: TodayMetricKind, now: Date) async -> Bool {
        let types = availabilityTypes(for: kind)
        guard !types.isEmpty else { return false }
        for type in types {
            if await !hasNoSamples(of: type, now: now) { return false }
        }
        return true
    }

    /// Fails open: an error means "could not establish absence".
    private func hasNoSamples(of type: HKQuantityType, now: Date) async -> Bool {
        await recentSamplesExist(of: type, now: now) == false
    }

    /// Whether Apple Health returns any `type` sample in the availability
    /// window: true or false, or nil when the query failed. Each caller
    /// decides which way a failure leans -- hiding a row fails open, a
    /// inferred zero fails closed (WP-112).
    private func recentSamplesExist(of type: HKQuantityType, now: Date) async -> Bool? {
        guard let start = calendar.date(
            byAdding: .day, value: -TodayMetricKind.availabilityWindowDays, to: now
        ) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: [])
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                guard error == nil, let samples else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: !samples.isEmpty)
            }
            healthStore.execute(query)
        }
    }

    /// Only the hiding kinds need one; the switch is exhaustive so a new
    /// member of `hidesWhenUnavailable` cannot be added without deciding
    /// what it queries.
    /// HRV: both statistics -- HealthLoom's RMSSD and Apple Watch's SDNN
    /// (WP-95); the row hides only when neither has a sample.
    private func availabilityTypes(for kind: TodayMetricKind) -> [HKQuantityType] {
        switch kind {
        case .hrv: return NightlyHRV.sampleTypes.map(\.type)
        case .heart, .steps, .sleep, .bloodOxygen, .weight, .distance, .activeEnergy:
            return []
        }
    }

    // MARK: - Query shapes

    private func todaySum(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async -> TodayMetricReading? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return await withCheckedContinuation { (continuation: CheckedContinuation<TodayMetricReading?, Never>) in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, _ in
                guard let sum = statistics?.sumQuantity() else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: TodayMetricReading(value: sum.doubleValue(for: unit), date: end))
            }
            healthStore.execute(query)
        }
    }

    /// A reading counts as current only inside this window (round-10
    /// item 4): without a bound, a months-old HR/SpO2/weight sample
    /// renders as a fresh "Latest" reading. Older samples yield no
    /// reading, so the row shows its "No data yet" empty state — a
    /// stale UI state, never a fresh-looking number. The shared
    /// freshness doctrine (round-10 fix N2), not a second 7.
    nonisolated static let latestSampleRecency: TimeInterval =
        TimeInterval(CoreModel.healthFactsFreshDays) * 24 * 3600

    /// Testable recency rule (the query predicate below enforces the
    /// same bound — HealthKit predicates aren't unit-observable without
    /// a store, so the Swift-side check carries the pin).
    nonisolated static func isFresh(_ reading: TodayMetricReading, now: Date) -> Bool {
        guard let date = reading.date else { return false }
        return now.timeIntervalSince(date) <= latestSampleRecency
    }

    private func latestSample(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, now: Date) async -> TodayMetricReading? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: now.addingTimeInterval(-Self.latestSampleRecency),
            end: now,
            options: []
        )
        return await withCheckedContinuation { (continuation: CheckedContinuation<TodayMetricReading?, Never>) in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { _, samples, _ in
                guard let sample = samples?.first as? HKQuantitySample else {
                    continuation.resume(returning: nil)
                    return
                }
                let reading = TodayMetricReading(
                    value: sample.quantity.doubleValue(for: unit),
                    date: sample.endDate
                )
                continuation.resume(returning: Self.isFresh(reading, now: now) ? reading : nil)
            }
            healthStore.execute(query)
        }
    }

    /// The HRV row's reading: the night's average dated by its evening,
    /// and (WP-72) the newest single reading from the same device.
    private static func hrvReading(_ snapshot: NightlyHRV.Snapshot, calendar: Calendar) -> TodayMetricReading {
        TodayMetricReading(
            value: snapshot.average.milliseconds,
            date: snapshot.night.startOfEveningDate(in: calendar),
            latest: snapshot.latest.map { TodayLatestReading(value: $0.milliseconds, date: $0.time) }
        )
    }

    private func lastNightAsleepSeconds(now: Date) async -> TodayMetricReading? {
        // WP-59: the readiness score's night, not a copy of it
        // (`LastNightSleep`): 6 pm yesterday to noon, overlaps counted once.
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let window = LastNightSleep.window(now: now, calendar: calendar)
        else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        let preference = SleepSourcePreference.current()
        return await withCheckedContinuation { (continuation: CheckedContinuation<TodayMetricReading?, Never>) in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                let night = LastNightSleep.summary(of: SleepStageSample.from(samples), in: window, preference: preference)
                continuation.resume(returning: night.map { TodayMetricReading(value: $0.asleep, date: $0.wokeAt) })
            }
            healthStore.execute(query)
        }
    }
}
