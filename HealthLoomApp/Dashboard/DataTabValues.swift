// DataTabValues.swift
//
// WP-81: the Data tab's last known numbers, kept across launches. The rows'
// 7-day averages come from Apple Health queries (and a local-sample fetch)
// that take a few seconds, and the tab opened on "No recent data" in every
// row until they returned. Now the last values computed show at once, and
// fresh ones replace them when the queries finish.
//
// Raw averages and counts, not display strings: a unit or locale change
// reformats them like fresh values. Kept in a file beside the store
// (`KeptFile`, WP-179), which the wipe deletes with it, and never written
// once a wipe has latched -- a refresh landing after the wipe must not put
// them back.

import CoreModel
import Foundation
import Observation

/// What the Data tab's rows show, as plain values.
nonisolated struct DataTabSnapshot: Codable, Equatable, Sendable {
    /// Apple Health trends, per P0 row (`DataTrendProvider`).
    var trends: [GoogleDataType: RollingTrend]
    /// The in-app rows' summaries (`LocalRowSummarizer`).
    var localSummaries: [GoogleDataType: LocalRowSummary]
    /// WP-89: when each P0 row's newest synced reading was taken
    /// (`DataTrendProvider.latestReadings`).
    var latestReadings: [GoogleDataType: Date] = [:]

    static let empty = DataTabSnapshot(trends: [:], localSummaries: [:])
}

nonisolated extension DataTabSnapshot {
    private enum CodingKeys: String, CodingKey {
        case trends, localSummaries, latestReadings
    }

    /// A snapshot kept by a build before WP-89 has no `latestReadings`;
    /// it still opens (with none), rather than failing to decode and
    /// opening every row empty.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trends = try container.decode([GoogleDataType: RollingTrend].self, forKey: .trends)
        localSummaries = try container.decode([GoogleDataType: LocalRowSummary].self, forKey: .localSummaries)
        latestReadings = try container.decodeIfPresent([GoogleDataType: Date].self, forKey: .latestReadings) ?? [:]
    }
}

/// The values the Data tab shows: the last known ones until a refresh
/// lands, then that refresh's.
@MainActor
@Observable
final class DataTabValues {
    /// Where they were before WP-179; removed once at launch.
    static let retiredDefaultsKey = "dataTab.lastKnown"

    private let file: KeptFile?
    private let isQuiesced: () -> Bool
    private(set) var snapshot: DataTabSnapshot
    /// When the last refresh landed, and whether Sync Now was running then
    /// (`refreshDelay`).
    @ObservationIgnored private var lastRefresh: (date: Date, isSyncing: Bool)?

    /// `file` nil keeps the values in memory only: UI-test launches
    /// must not open on the numbers an earlier launch left behind.
    init(file: KeptFile? = .dataTab, isQuiesced: @escaping () -> Bool = { WipeQuiesce.isLatched }) {
        self.file = file
        self.isQuiesced = isQuiesced
        self.snapshot = file?.read(DataTabSnapshot.self) ?? .empty
    }

    /// The shortest time between two refreshes while data is landing.
    static let refreshInterval: TimeInterval = 10

    /// How long a refresh waits (WP-187). A sync or backfill saves after
    /// every few pages, and each save read every row's 30 days again. Not
    /// at all for the first one, or when Sync Now has started or ended.
    func refreshDelay(isSyncing: Bool, now: Date) -> TimeInterval {
        guard let lastRefresh, lastRefresh.isSyncing == isSyncing else { return 0 }
        return min(max(lastRefresh.date.addingTimeInterval(Self.refreshInterval).timeIntervalSince(now), 0), Self.refreshInterval)
    }

    /// Shows `fresh` and keeps it for the next launch.
    func update(_ fresh: DataTabSnapshot, isSyncing: Bool, now: Date = Date()) {
        lastRefresh = (now, isSyncing)
        guard !isQuiesced(), fresh != snapshot else { return }
        snapshot = fresh
        try? file?.write(fresh)
    }
}
