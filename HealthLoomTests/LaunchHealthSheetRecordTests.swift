// LaunchHealthSheetRecordTests.swift
//
// WP-119 review F1: the Apple Health access report the launch catch-up saves
// before it shows the permission sheet, for the Sync Log to show.

import Foundation
import Testing
@testable import HealthLoom

@Suite("Launch Health sheet record")
struct LaunchHealthSheetRecordTests {
    // catches: the saved report not coming back (a key or type mismatch), a
    // newer report not replacing the older one, or a fresh install showing
    // a report that was never saved.
    @Test func theLastSavedReportComesBackWithItsTime() throws {
        let ephemeral = try EphemeralDefaults(prefix: "launchsheet")
        let record = LaunchHealthSheetRecord(defaults: ephemeral.defaults)
        #expect(record.last == nil)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        record.save("first", at: first)
        let second = first.addingTimeInterval(60)
        record.save("second", at: second)
        let last = try #require(record.last)
        #expect(last.text == "second")
        #expect(last.at == second)
    }

    // catches (WP-119 review N2): a launch report that crashed (a HealthKit
    // exception `try?` can't catch) running again at the next launch -- it
    // would crash at every launch, before the sheet -- or a finished one
    // blocking the next.
    @Test func anUnfinishedAttemptIsNotRetried() throws {
        let ephemeral = try EphemeralDefaults(prefix: "launchsheet")
        let record = LaunchHealthSheetRecord(defaults: ephemeral.defaults)
        #expect(record.beginAttempt())
        record.endAttempt()
        #expect(record.beginAttempt())
        // No `endAttempt`: the app died mid-report.
        #expect(!record.beginAttempt())
        #expect(!record.beginAttempt())
    }
}
