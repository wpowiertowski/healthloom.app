// ActivitiesSnapshotTests.swift
//
// WP-46 / D16.8: pins the Activities detailing from the locked mockup --
// summary line, date rules, duration fields in each family's colour, and
// badges -- across the same appearance × Dynamic Type matrix as Today
// (WP-37: layouts must not clip at AXXXL, where the badges stack).
//
// Locale, time zone and "now" are fixed, so start times, day labels and
// the day span render identically on every machine.

import CoreModel
import Foundation
import SwiftUI
import Testing
@testable import HealthLoom

@MainActor
private enum ActivitiesSnapshotSubject {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        return calendar
    }()

    static func at(day: Int, hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    static func entry(
        _ id: String, _ title: String, _ family: ActivityFamily, day: Int, hour: Int, minute: Int, minutes: Double,
        source: String = ActivitySource.appleWatch.label, distance: Double? = nil, heartRate: Double? = nil,
        swim: SwimLocation? = nil, supplement: FitbitActivitySupplement? = nil
    ) -> ActivityEntry {
        let start = at(day: day, hour: hour, minute: minute)
        return ActivityEntry(
            id: id, kind: .unlinkedFitbitSession, title: title, start: start,
            end: start.addingTimeInterval(minutes * 60), sourceLabel: source, supplement: supplement,
            family: family, distanceMeters: distance, averageHeartRate: heartRate, swimLocation: swim
        )
    }

    /// A Fitbit session linked to the watch run: its fields render as the
    /// D13.2 supplement line, never as the run's own badges.
    static var runSupplement: FitbitActivitySupplement {
        let session = Data(#"{"exerciseType":"RUNNING","displayName":"Run","metricsSummary":{"distanceMillimeters":6300000.0,"caloriesKcal":410.0}}"#.utf8)
        let start = at(day: 18, hour: 11, minute: 48)
        return FitbitActivitySupplement(sample: LocalSample(
            externalID: "fitbit-run",
            dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: Data(#"{"sessionPayload":"\#(session.base64EncodedString())"}"#.utf8),
            start: start, end: start.addingTimeInterval(37 * 60),
            source: "Google Health", linkedWatchWorkoutUUID: nil
        ))
    }

    /// The mockup's week, plus one entry per remaining family and a linked
    /// Fitbit supplement, so every field colour and the supplement line show.
    static var entries: [ActivityEntry] { [
        entry("swim-pool", "Swim", .water, day: 20, hour: 9, minute: 31, minutes: 20, swim: .pool),
        entry("run", "Run", .onFoot, day: 18, hour: 11, minute: 48, minutes: 37, distance: 6200, heartRate: 148,
              supplement: runSupplement),
        entry("swim-open", "Swim", .water, day: 18, hour: 7, minute: 7, minutes: 71, swim: .openWater),
        entry("strength", "Strength Training", .training, day: 15, hour: 18, minute: 2, minutes: 45),
        entry("rowing", "Rowing", .endurance, day: 12, hour: 22, minute: 46, minutes: 20,
              source: ActivitySource.appleHealth.label(detail: "Hydrow"), distance: 4180),
    ] }

    static var list: some View {
        let summary = ActivitySummary(entries: entries, now: at(day: 21, hour: 10, minute: 58), calendar: calendar)
        return VStack(alignment: .leading, spacing: 0) {
            ActivitySummaryLine(summary: summary)
            ForEach(ActivityConsolidator.groupedByDay(entries, calendar: calendar), id: \.day) { group in
                ActivityDayRule(day: group.day, count: group.entries.count)
                ThemedPanel {
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { ThemedRowDivider() }
                        ActivityRow(
                            entry: entry,
                            durationFraction: ActivitySummary.durationFraction(of: entry, in: entries)
                        )
                    }
                }
            }
        }
        .environment(\.locale, Locale(identifier: "en_GB"))
        .environment(\.unitPreferences, .metric)
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.calendar, calendar)
    }
}

/// WP-73: the detail screen below its title -- summary figures and a
/// chart per metric, one with two devices' lines. No route: MapKit draws
/// nothing off-screen, so the map is left to the device check. WP-99: the
/// Fitbit's heart rate is the comparison line read from Google (kept out
/// of Apple Health during a watch workout), drawn lighter and underneath.
@MainActor
private enum ActivityDetailSnapshotSubject {
    static var detail: some View {
        let calendar = ActivitiesSnapshotSubject.calendar
        let start = ActivitiesSnapshotSubject.at(day: 18, hour: 11, minute: 48)
        let entry = ActivitiesSnapshotSubject.entry(
            "run", "Run", .onFoot, day: 18, hour: 11, minute: 48, minutes: 37, distance: 6200, heartRate: 148,
            supplement: ActivitiesSnapshotSubject.runSupplement
        )
        var samples: [ActivitySample] = []
        for second in stride(from: 0.0, to: 37 * 60, by: 20) {
            let time = start.addingTimeInterval(second)
            let effort = 120 + 45 * sin(second / 400)
            samples.append(ActivitySample(metric: .heartRate, start: time, end: time, value: effort, origin: .appleWatch))
            samples.append(ActivitySample(
                metric: .heartRate, start: time, end: time, value: effort - 4, origin: .fitbit, keptOutOfAppleHealth: true
            ))
            samples.append(ActivitySample(metric: .activeEnergy, start: time, end: time.addingTimeInterval(20), value: 3.6, origin: .appleWatch))
        }
        let detail = ActivityDetail(samples: samples, route: nil)
        return ActivityDetailContent(entry: entry, detail: detail)
            .environment(\.locale, Locale(identifier: "en_GB"))
            .environment(\.unitPreferences, .metric)
            .environment(\.timeZone, calendar.timeZone)
            .environment(\.calendar, calendar)
    }
}

@Suite("Activities snapshots")
struct ActivitiesSnapshotTests {
    @Test("activity list across appearance and content size")
    @MainActor
    func list() {
        let configs: [(String, ColorScheme, ContentSizeCategory)] = [
            ("light-XS", .light, .extraSmall),
            ("light-XL", .light, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
            ("dark-XS", .dark, .extraSmall),
            ("dark-XL", .dark, .extraLarge),
            ("dark-AXXXL", .dark, .accessibilityExtraExtraExtraLarge),
        ]
        for (configName, scheme, size) in configs {
            SnapshotAssert.assert(
                ActivitiesSnapshotSubject.list.padding().background(Theme.canvas),
                named: "list-\(configName)",
                colorScheme: scheme,
                sizeCategory: size
            )
        }
    }

    // WP-173: the explanation of the bars.
    @Test("what the bars mean") @MainActor func bars() {
        for (name, scheme, size) in [
            ("light-XL", ColorScheme.light, ContentSizeCategory.extraLarge),
            ("dark-XL", .dark, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            SnapshotAssert.assert(
                ActivityBarsLegend(longest: "73 min").padding().background(Theme.canvas), named: "bars-\(name)",
                colorScheme: scheme, sizeCategory: size
            )
        }
    }

    // catches (WP-173): two kinds of activity drawn in one colour but
    // explained as one of them, or a kind left out.
    @Test("every bar colour is explained") @MainActor func everyBarColourIsExplained() {
        for family in ActivityFamily.allCases {
            let row = ActivityBarColor.all.first { $0.field == ActivityRow.field(family) }
            #expect(row?.kind == family.kind, "\(family)")
            #expect(row?.examples.localizedCaseInsensitiveContains(family.examples) == true, "\(family)")
        }
    }

    // WP-168: the detail screen's last box.
    @Test("removing an activity") @MainActor func removal() {
        let box = ActivityRemovalSection(removal: .deletesSession) {}
        for (name, scheme, size) in [
            ("light-XL", ColorScheme.light, ContentSizeCategory.extraLarge),
            ("dark-AXXXL", .dark, .accessibilityExtraExtraExtraLarge),
        ] {
            SnapshotAssert.assert(
                box.padding().background(Theme.canvas), named: "removal-\(name)", colorScheme: scheme, sizeCategory: size
            )
        }
    }

    // WP-174: every jump of a kite session, one of them without GPS.
    @Test("a kite session's jumps") @MainActor func jumps() throws {
        let jumps = try #require(KiteJumps([
            KiteJump(start: 485.7, height: 4.1, airTime: 3.5, distance: 22),
            KiteJump(start: 511.5, height: 3.2, airTime: 2.6, distance: nil),
            KiteJump(start: 1472.6, height: 5.6, airTime: 4.4, distance: 27),
            KiteJump(start: 1909.7, height: 2.5, airTime: 2.6, distance: 16),
        ]))
        let start = ActivitiesSnapshotSubject.at(day: 18, hour: 11, minute: 48)
        for (name, scheme, size, units) in [
            ("light-XL", ColorScheme.light, ContentSizeCategory.extraLarge, UnitPreferences.metric),
            ("dark-XL", .dark, .extraLarge, .imperial),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge, .metric),
        ] {
            SnapshotAssert.assert(
                ActivityJumpList(jumps: jumps, start: start)
                    .environment(\.locale, Locale(identifier: "en_GB"))
                    .environment(\.unitPreferences, units)
                    .environment(\.timeZone, ActivitiesSnapshotSubject.calendar.timeZone)
                    .padding().background(Theme.canvas),
                named: "jumps-\(name)", colorScheme: scheme, sizeCategory: size
            )
        }
    }

    @Test("activity detail across appearance and content size")
    @MainActor
    func detail() {
        let configs: [(String, ColorScheme, ContentSizeCategory)] = [
            ("light-XL", .light, .extraLarge),
            ("dark-XL", .dark, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
        ]
        for (configName, scheme, size) in configs {
            SnapshotAssert.assert(
                ActivityDetailSnapshotSubject.detail.padding().background(Theme.canvas),
                named: "detail-\(configName)",
                colorScheme: scheme,
                sizeCategory: size
            )
        }
    }
}
