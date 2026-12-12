// SyncRunProgressTests.swift
//
// WP-89: one Sync Now run's progress -- per type and overall -- and the
// Data tab's "Latest … ago" line.

import CoreModel
import Foundation
import SyncKit
import Testing
@testable import HealthLoom

@MainActor
@Suite struct SyncRunProgressTests {
    static func run(_ types: [GoogleDataType]) -> SyncRunProgress {
        SyncRunProgress(types: types)
    }

    // catches: the overall bar counting only types in flight (it jumped
    // back as a type finished), weighting a finished type below 100%, or
    // counting an unstarted type as done.
    @Test func overallWeighsEveryTypeTheSame() {
        var run = Self.run([.steps, .heartRate, .weight, .sleep])
        #expect(run.overall == 0)
        run.start(.steps)
        run.start(.heartRate)
        run.report(SyncProgress(completedSpans: 1, totalSpans: 4), for: .heartRate)
        run.finish(.steps)
        #expect(run.fraction(of: .steps) == 1)
        #expect(run.fraction(of: .heartRate) == 0.25)
        #expect(run.fraction(of: .weight) == 0)
        #expect(run.overall == (1 + 0.25) / 4)
        #expect(Self.run([]).overall == 1)
    }

    // catches: a report for a type that hasn't started, or one already
    // finished, moving it -- a late report dragged a done type below 100%.
    @Test func onlyATypeInFlightTakesAReport() {
        var run = Self.run([.steps, .heartRate])
        run.report(SyncProgress(completedSpans: 1, totalSpans: 2), for: .steps)
        #expect(run.fraction(of: .steps) == 0)
        run.start(.steps)
        run.finish(.steps)
        run.report(SyncProgress(completedSpans: 0, totalSpans: 2), for: .steps)
        #expect(run.fraction(of: .steps) == 1)
        run.start(.steps)
        #expect(run.inFlight.isEmpty, "a finished type doesn't start again")
    }

    // catches: a type reading 100% while its last span is still walking
    // (rounded to nearest), or a percentage outside 0...100.
    @Test func percentagesRoundDownAndStayInRange() {
        #expect(SyncRunProgress.percentText(0.999) == "99%")
        #expect(SyncRunProgress.percentText(1) == "100%")
        #expect(SyncRunProgress.percentText(0.425) == "42%")
        #expect(SyncRunProgress.percentText(1.7) == "100%")
        #expect(SyncRunProgress.percentText(-0.2) == "0%")
    }

    // catches: the summary leaving out a type in flight or its
    // percentage, naming a finished type, or the banner and the tab
    // wording a run differently.
    @Test func theSummaryNamesEachTypeInFlightWithItsPercentage() throws {
        var run = Self.run([.steps, .heartRate, .weight])
        #expect(run.inFlightSummary == nil)
        run.start(.steps)
        run.start(.heartRate)
        run.report(SyncProgress(completedSpans: 9, totalSpans: 10), for: .steps)
        run.report(SyncProgress(completedSpans: 2, totalSpans: 5), for: .heartRate)
        let summary = try #require(run.inFlightSummary)
        #expect(summary.contains("\(GoogleDataType.steps.displayName) 90%"))
        #expect(summary.contains("\(GoogleDataType.heartRate.displayName) 40%"))
        #expect(!summary.contains(GoogleDataType.weight.displayName))
        #expect(run.backgroundProgress == BackgroundProgress(fraction: run.overall, detail: summary))

        run.finish(.steps)
        #expect(run.inFlightSummary?.contains(GoogleDataType.steps.displayName) == false)
    }

    // MARK: - "Latest … ago" (SyncTypeRow)

    static let now = Date(timeIntervalSince1970: 1_790_000_000)
    static let english = Locale(identifier: "en_US")

    // catches: the row still timing the last sync instead of the newest
    // reading -- a stalled watch upload reading fresh after every sync.
    @Test func theRowTimesTheNewestReadingNotTheSync() {
        func text(synced: TimeInterval, reading: TimeInterval) -> String {
            SyncTypeRow.freshnessText(
                lastSyncedAt: Self.now.addingTimeInterval(-synced),
                latestReading: Self.now.addingTimeInterval(-reading),
                now: Self.now, locale: Self.english
            )
        }
        let sixHoursOld = text(synced: 60, reading: 6 * 3600)
        #expect(sixHoursOld.hasPrefix(SyncTypeRow.latestPrefix + " "))
        #expect(sixHoursOld == text(synced: 3 * 86_400, reading: 6 * 3600), "the sync time doesn't move it")
        #expect(sixHoursOld != text(synced: 60, reading: 60), "the reading's time does")
    }

    // catches: a synced type with nothing from Google reading "Never
    // synced", a never-synced one reading as synced, or a reading dated
    // ahead of the clock shown as "in 5 min.".
    @Test func withoutAReadingTheRowSaysWhy() {
        #expect(SyncTypeRow.freshnessText(lastSyncedAt: nil, latestReading: nil, now: Self.now) == SyncTypeRow.neverSyncedText)
        #expect(SyncTypeRow.freshnessText(lastSyncedAt: Self.now, latestReading: nil, now: Self.now) == SyncTypeRow.noReadingsText)
        func text(reading: Date) -> String {
            SyncTypeRow.freshnessText(lastSyncedAt: Self.now, latestReading: reading, now: Self.now, locale: Self.english)
        }
        #expect(text(reading: Self.now.addingTimeInterval(300)) == text(reading: Self.now))
    }
}
