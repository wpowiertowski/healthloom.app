// DataTabValuesTests.swift
//
// WP-81: the Data tab opens on its last known numbers, and a wipe keeps
// them from coming back.

import CoreModel
import Foundation
import Testing
@testable import HealthLoom

@MainActor
@Suite("Data tab values")
struct DataTabValuesTests {
    private static let sample = DataTabSnapshot(
        trends: [.heartRate: RollingTrend(weekAverage: 61.4, monthAverage: 63)],
        localSummaries: [.electrocardiogram: LocalRowSummary(trend: nil, recentCount: 2, lastSample: Date(timeIntervalSince1970: 1_790_000_000))],
        latestReadings: [.steps: Date(timeIntervalSince1970: 1_790_000_600)]
    )

    // catches: the tab opening on "No recent data" every launch -- values
    // shown but never kept, or kept in a shape the next launch can't read.
    @Test func lastValuesOpenTheNextLaunch() throws {
        let file = temporaryKeptFile()
        defer { try? FileManager.default.removeItem(at: file.url) }

        #expect(DataTabValues(file: file, isQuiesced: { false }).snapshot == .empty)
        DataTabValues(file: file, isQuiesced: { false }).update(Self.sample, isSyncing: false)
        #expect(DataTabValues(file: file, isQuiesced: { false }).snapshot == Self.sample)

        try Data("not json".utf8).write(to: file.url)
        #expect(DataTabValues(file: file, isQuiesced: { false }).snapshot == .empty)
    }

    // catches: a refresh landing after "Delete all data" writing health
    // numbers back after the wipe erased them.
    @Test func nothingIsKeptOnceAWipeLatched() throws {
        let file = temporaryKeptFile()
        defer { try? FileManager.default.removeItem(at: file.url) }

        DataTabValues(file: file, isQuiesced: { true }).update(Self.sample, isSyncing: false)
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    // catches (WP-89): the values a build before latest readings kept
    // failing to decode -- every row opening on "No recent data" after the
    // update until the queries came back.
    @Test func valuesKeptBeforeLatestReadingsStillOpen() throws {
        let file = temporaryKeptFile()
        defer { try? FileManager.default.removeItem(at: file.url) }
        var older = Self.sample
        older.latestReadings = [:]
        let encoded = try JSONEncoder().encode(older)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json.removeValue(forKey: "latestReadings") != nil)
        try JSONSerialization.data(withJSONObject: json).write(to: file.url)

        #expect(DataTabValues(file: file, isQuiesced: { false }).snapshot == older)
    }

    // catches (WP-187): every save of a sync reading all rows' 30 days
    // again, or a wait where the tab should move at once: its first
    // refresh, and Sync Now starting or ending.
    @Test func refreshesDuringASyncKeepTheirDistance() {
        let values = DataTabValues(file: nil, isQuiesced: { false })
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let interval = DataTabValues.refreshInterval
        #expect(values.refreshDelay(isSyncing: true, now: start) == 0)
        values.update(Self.sample, isSyncing: true, now: start)
        #expect(values.refreshDelay(isSyncing: true, now: start.addingTimeInterval(2)) == interval - 2)
        // A change during the wait waits for the rest, not from the start:
        // a steady stream of saves must not hold the refresh off for good.
        #expect(values.refreshDelay(isSyncing: true, now: start.addingTimeInterval(9)) == interval - 9)
        #expect(values.refreshDelay(isSyncing: true, now: start.addingTimeInterval(60)) == 0)
        #expect(values.refreshDelay(isSyncing: false, now: start.addingTimeInterval(2)) == 0)
        // The clock set back: never longer than one interval.
        #expect(values.refreshDelay(isSyncing: true, now: start.addingTimeInterval(-3600)) == interval)
        // Unchanged values are a refresh too.
        values.update(Self.sample, isSyncing: true, now: start.addingTimeInterval(60))
        #expect(values.refreshDelay(isSyncing: true, now: start.addingTimeInterval(61)) == interval - 1)
    }
}
