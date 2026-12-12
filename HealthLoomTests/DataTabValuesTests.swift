// DataTabValuesTests.swift
//
// WP-81: the Data tab opens on its last known numbers, and a wipe keeps
// them from coming back.

import CoreModel
import Foundation
import Testing
@testable import HealthLoom

@MainActor
@Suite("Data tab values", .serialized)
struct DataTabValuesTests {
    private static let suite = "data-tab-values-tests"

    private static let sample = DataTabSnapshot(
        trends: [.heartRate: RollingTrend(weekAverage: 61.4, monthAverage: 63)],
        localSummaries: [.electrocardiogram: LocalRowSummary(trend: nil, recentCount: 2, lastSample: Date(timeIntervalSince1970: 1_790_000_000))],
        latestReadings: [.steps: Date(timeIntervalSince1970: 1_790_000_600)]
    )

    private func freshDefaults() throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        return defaults
    }

    // catches: the tab opening on "No recent data" every launch -- values
    // shown but never kept, or kept in a shape the next launch can't read.
    @Test func lastValuesOpenTheNextLaunch() throws {
        let defaults = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: Self.suite) }

        #expect(DataTabValues(defaults: defaults, isQuiesced: { false }).snapshot == .empty)
        DataTabValues(defaults: defaults, isQuiesced: { false }).update(Self.sample)
        #expect(DataTabValues(defaults: defaults, isQuiesced: { false }).snapshot == Self.sample)

        defaults.set(Data("not json".utf8), forKey: DataTabValues.defaultsKey)
        #expect(DataTabValues(defaults: defaults, isQuiesced: { false }).snapshot == .empty)
    }

    // catches: a refresh landing after "Delete all data" writing health
    // numbers back into the defaults the wipe just erased.
    @Test func nothingIsKeptOnceAWipeLatched() throws {
        let defaults = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: Self.suite) }

        DataTabValues(defaults: defaults, isQuiesced: { true }).update(Self.sample)
        #expect(defaults.data(forKey: DataTabValues.defaultsKey) == nil)
    }

    // catches (WP-89): the values a build before latest readings kept
    // failing to decode -- every row opening on "No recent data" after the
    // update until the queries came back.
    @Test func valuesKeptBeforeLatestReadingsStillOpen() throws {
        let defaults = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        var older = Self.sample
        older.latestReadings = [:]
        let encoded = try JSONEncoder().encode(older)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json.removeValue(forKey: "latestReadings") != nil)
        defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: DataTabValues.defaultsKey)

        #expect(DataTabValues(defaults: defaults, isQuiesced: { false }).snapshot == older)
    }
}
