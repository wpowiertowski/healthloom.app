// DataTrendProvider.swift
//
// WP-56: the HealthKit side of the Data tab's 7-day vs 30-day trends -- one
// day-keyed series per Apple Health-backed row, handed to the pure
// `RollingTrend` (DataTrend.swift). Reads Apple Health, not the Google
// feed: HealthKit's statistics merge sources honestly (watch-recorded
// workout segments plus the Fitbit baseline, architecture.md D13.3), so
// the average describes the person, not one device.
//
// Thin adapter, same posture as `TodayMetricsProvider`: a failed or
// unauthorized query yields an empty series, and the row shows "No recent
// data" -- the screen never errors. Not unit-tested (the simulator store
// holds no data a test could rely on); the averaging it feeds is.

import CoreModel
import Foundation
import HealthKit
import SyncKit

/// `nonisolated` and `Sendable` (WP-59): it holds only the store and a
/// calendar, both `Sendable`, so the four queries run side by side and the
/// sleep math runs where HealthKit calls back. (WP-57 had turned the query
/// shapes into statics that took both as parameters, on the mistaken
/// belief that a handler closure formed in a MainActor class inherits its
/// isolation. The SDK marks HealthKit's handlers `NS_SWIFT_SENDABLE`, so
/// they never did; the crash was the MainActor sleep helper they called.)
nonisolated final class DataTrendProvider: Sendable {
    private let healthStore: HKHealthStore
    private let calendar: Calendar

    init(healthStore: HKHealthStore = HKHealthStore(), calendar: Calendar = .current) {
        self.healthStore = healthStore
        self.calendar = calendar
    }

    /// Trends for every type in `types` that has one and has data. The
    /// queries run concurrently: the rows wait on the slowest, not the sum.
    func trends(for types: [GoogleDataType], now: Date = Date()) async -> [GoogleDataType: RollingTrend] {
        guard HKHealthStore.isHealthDataAvailable() else { return [:] }
        return await withTaskGroup(of: (GoogleDataType, RollingTrend?).self) { group in
            for type in types {
                group.addTask {
                    let daily = await self.dailyValues(for: type, now: now)
                    return (type, RollingTrend.from(daily: daily, now: now, calendar: self.calendar))
                }
            }
            var trends: [GoogleDataType: RollingTrend] = [:]
            for await (type, trend) in group {
                trends[type] = trend
            }
            return trends
        }
    }

    /// WP-89: when the newest sample HealthLoom wrote for each type ends --
    /// the Data tab's "Latest 12 min. ago". HealthLoom's own samples only:
    /// the row is about what arrives from Google, and another source (the
    /// iPhone's own steps) would read fresh while the Google feed stalled.
    /// The type -> sample-type mapping is the writer's
    /// (`writability` + `HealthKitObjectTypeResolver`). A type with no
    /// mapping, no samples or no read access is left out.
    func latestReadings(for types: [GoogleDataType]) async -> [GoogleDataType: Date] {
        guard HKHealthStore.isHealthDataAvailable() else { return [:] }
        let sampleTypes: [(GoogleDataType, HKSampleType)] = await MainActor.run {
            types.compactMap { type in
                guard case .healthKit(let identifier) = type.writability,
                      let sampleType = try? HealthKitObjectTypeResolver.sampleType(for: identifier)
                else { return nil }
                return (type, sampleType)
            }
        }
        return await withTaskGroup(of: (GoogleDataType, Date?).self) { group in
            for (type, sampleType) in sampleTypes {
                group.addTask { (type, await self.latestOwnSampleEnd(of: sampleType)) }
            }
            var latest: [GoogleDataType: Date] = [:]
            for await (type, end) in group {
                latest[type] = end
            }
            return latest
        }
    }

    /// The Data tab's "Latest" (WP-112): the later of HealthLoom's newest
    /// written sample and the newest point its Google feed delivered
    /// (`SyncState.latestPointEnd`, still minutes included). Still minutes
    /// write nothing, so the sample alone read "7 hr. ago" after a quiet
    /// night on a current feed -- what WP-89's "Latest" exists to tell apart.
    nonisolated static func latest(ownSampleEnd: Date?, feedPointEnd: Date?) -> Date? {
        switch (ownSampleEnd, feedPointEnd) {
        case let (sample?, feed?): max(sample, feed)
        case let (sample?, nil): sample
        case let (nil, feed?): feed
        case (nil, nil): nil
        }
    }

    /// The end of the newest `sampleType` sample this app wrote, or nil.
    private func latestOwnSampleEnd(of sampleType: HKSampleType) async -> Date? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Date?, Never>) in
            let query = HKSampleQuery(
                sampleType: sampleType,
                predicate: HKQuery.predicateForObjects(from: HKSource.default()),
                limit: 1,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { _, samples, _ in
                continuation.resume(returning: samples?.first?.endDate)
            }
            healthStore.execute(query)
        }
    }

    private func dailyValues(for type: GoogleDataType, now: Date) async -> [Date: Double] {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -RollingTrend.monthDays, to: today) else { return [:] }
        switch type {
        case .steps:
            return await daily(.stepCount, unit: .count(), options: .cumulativeSum, from: start, to: today)
        case .heartRate:
            return await daily(
                .heartRate, unit: HKUnit.count().unitDivided(by: .minute()), options: .discreteAverage,
                from: start, to: today
            )
        case .weight:
            return await daily(.bodyMass, unit: .gramUnit(with: .kilo), options: .discreteAverage, from: start, to: today)
        case .sleep:
            return await nightlyAsleep(from: start, to: now)
        default:
            return [:]
        }
    }

    /// One statistic per calendar day in `start ..< end`, days without
    /// samples left out.
    private func daily(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        options: HKStatisticsOptions,
        from start: Date,
        to end: Date
    ) async -> [Date: Double] {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let calendar = calendar
        return await withCheckedContinuation { (continuation: CheckedContinuation<[Date: Double], Never>) in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: options,
                anchorDate: start,
                intervalComponents: DateComponents(day: 1)
            )
            query.initialResultsHandler = { _, collection, _ in
                var values: [Date: Double] = [:]
                collection?.enumerateStatistics(from: start, to: end) { statistics, _ in
                    let quantity = options.contains(.cumulativeSum)
                        ? statistics.sumQuantity()
                        : statistics.averageQuantity()
                    if let quantity {
                        values[calendar.startOfDay(for: statistics.startDate)] = quantity.doubleValue(for: unit)
                    }
                }
                continuation.resume(returning: values)
            }
            healthStore.execute(query)
        }
    }

    /// Asleep seconds per night (`RollingTrend.nightlyAsleep`).
    private func nightlyAsleep(from start: Date, to end: Date) async -> [Date: Double] {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let calendar = calendar
        let preference = SleepSourcePreference.current()
        return await withCheckedContinuation { (continuation: CheckedContinuation<[Date: Double], Never>) in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                // WP-60: each night's preferred source, then its asleep time.
                let asleep = SleepSourceSelection.winningSources(
                    of: SleepStageSample.from(samples), preference: preference, calendar: calendar,
                    start: \.interval.start, origin: \.origin, isAsleep: \.isAsleep
                )
                .filter(\.isAsleep)
                .map(\.interval)
                continuation.resume(returning: RollingTrend.nightlyAsleep(asleep, calendar: calendar))
            }
            healthStore.execute(query)
        }
    }
}
