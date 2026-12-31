// CoachWorkoutTextTests.swift
//
// WP-77: what the coach's workout tools answer. Series come from the real
// `ActivitySeriesBuilder` (the detail screen's own pipeline), so these
// tests read the same shapes the tools do. Dates are asserted by what
// they are, never by formatted text (ICU spacing differs across OSes).

import CoachKit
import CoreModel
import Foundation
import GoogleHealthClient
import SyncKit
import Testing
@testable import HealthLoom

@MainActor
@Suite("Coach workout text")
struct CoachWorkoutTextTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let locale = Locale(identifier: "en_US")
    static let start = ISO8601DateFormatter().date(from: "2026-09-17T12:00:00Z") ?? .distantPast

    static func entry(
        _ id: String, _ title: String = "Run", start: Date = start, minutes: Double = 15,
        source: String = ActivitySource.appleWatch.label, distance: Double? = nil, goals: RunGoals? = nil
    ) -> ActivityEntry {
        ActivityEntry(
            id: id, kind: .unlinkedFitbitSession, title: title, start: start,
            end: start.addingTimeInterval(minutes * 60), sourceLabel: source, supplement: nil,
            family: .onFoot, distanceMeters: distance, runGoals: goals
        )
    }

    /// A steady effort: `metric` every `step` seconds for `minutes`, at
    /// `value` per sample (canonical units: metres, bpm, ms...).
    static func samples(
        _ metric: ActivityMetric, value: Double, minutes: Double, step: Double = 30,
        origin: SleepOrigin = .appleWatch
    ) -> [ActivitySample] {
        stride(from: 0.0, to: minutes * 60, by: step).map { offset in
            let time = start.addingTimeInterval(offset)
            let end = metric.style == .cumulative ? time.addingTimeInterval(step) : time
            return ActivitySample(metric: metric, start: time, end: end, value: value, origin: origin)
        }
    }

    static func series(_ samples: [ActivitySample], minutes: Double) -> [ActivityMetricSeries] {
        ActivitySeriesBuilder.series(samples, from: start, to: start.addingTimeInterval(minutes * 60), units: .metric)
    }

    static func detail(_ entry: ActivityEntry, _ series: [ActivityMetricSeries], measurement: String? = nil, needsReadAccess: Bool = false) -> String {
        CoachWorkoutText.detail(
            entry, name: "Workout 1", series: series, units: .metric, measurement: measurement,
            needsReadAccess: needsReadAccess, calendar: calendar, locale: locale
        )
    }

    static func list(_ entries: [ActivityEntry], count: Int = 12) -> String {
        CoachWorkoutText.list(entries, count: count, units: .metric, calendar: Self.calendar, locale: Self.locale)
    }

    static func daysAgo(_ days: Double) -> Date { start.addingTimeInterval(-days * 86_400) }

    // catches (WP-158): sets counted on the watch missing from the Activities
    // tab's figures and from what the coach reads, or shown for other workouts.
    @Test func aStrengthSessionNamesItsSets() {
        var entry = Self.entry("a", "Strength Training")
        #expect(!entry.figures(units: .metric).contains { $0.label == "Exercises" })
        entry.strengthSets = StrengthSets(sets: [4, 3])
        #expect(entry.figures(units: .metric).contains(ActivityFigure(label: "Exercises", value: "2 (4, 3 sets)")))
        #expect(Self.detail(entry, []).contains("Exercises 2 (4, 3 sets)"))
    }

    // catches (WP-164): top speed missing from what the tab shows and the
    // coach reads, or in metres per second; the distance in a pool's metres.
    @Test func aKiteSessionNamesItsTopSpeed() {
        let entry = ActivityEntry(
            id: "a", kind: .unlinkedFitbitSession, title: "Kite / Foil", start: Self.start, end: Self.start + 3600,
            sourceLabel: "HealthLoom", supplement: nil,
            family: .surfing, distanceMeters: 12_400, topSpeed: 10
        )
        #expect(entry.badges(units: .metric).contains("12.4 km"))
        #expect(entry.figures(units: .metric).contains(ActivityFigure(label: "Distance", value: "12.4 km")))
        #expect(entry.figures(units: .metric).contains(ActivityFigure(label: "Top speed", value: "36.0 km/h")))
        #expect(entry.figures(units: .imperial).contains(ActivityFigure(label: "Top speed", value: "22.4 mph")))
        #expect(Self.detail(entry, []).contains("Top speed 36.0 km/h"))
    }

    // catches (WP-174): the jumps missing from what the tab shows and the
    // coach reads, in metres for someone who uses miles, or claimed for a
    // session without any.
    @Test func aKiteSessionNamesItsJumps() {
        var entry = Self.entry("a", "Kite / Foil")
        #expect(!entry.figures(units: .metric).contains { $0.label == "Jumps" })
        entry.kiteJumps = KiteJumps([
            KiteJump(start: 485.7, height: 4.1, airTime: 4.4, distance: 22), KiteJump(start: 900, height: 5.56, airTime: 3.5, distance: nil),
        ])
        #expect(entry.figures(units: .metric).suffix(3) == [
            ActivityFigure(label: "Jumps", value: "2"), ActivityFigure(label: "Highest jump", value: "5.6 m"),
            ActivityFigure(label: "Longest in the air", value: "4.4 s"),
        ])
        #expect(entry.figures(units: .imperial).contains(ActivityFigure(label: "Highest jump", value: "18 ft")))
        #expect(Self.detail(entry, []).contains("Highest jump 5.6 m"))
    }

    // catches (WP-156): the coach unable to say how a run went against its
    // goals, or naming goals for a run that had none.
    @Test func aRunNamesTheGoalsItWasRunAgainst() {
        let line = "Goals you set for it: pace 5:20\u{2013}5:40 /km, cadence 165\u{2013}175 steps/min."
        let goals = RunGoals(pace: .init(320, 340), cadence: .init(165, 175))
        #expect(Self.detail(Self.entry("a", goals: goals), []).contains(line))
        #expect(!Self.detail(Self.entry("a"), []).contains("Goals"))
        func typed(_ entry: ActivityEntry) -> String {
            CoachWorkoutText.typedList(
                [.init(number: 1, entry: entry, series: [])], type: "Run", total: 1, units: .metric, needsReadAccess: false,
                calendar: Self.calendar, locale: Self.locale
            )
        }
        #expect(typed(Self.entry("a", goals: goals)).contains(line))
        #expect(!typed(Self.entry("a")).contains("Goals"))
    }

    // catches: a number resolving to the workout after (or before) the one
    // listed, or lines missing the figures and source the Activities tab
    // shows.
    @Test func theListNumbersWorkoutsAsTheDetailToolResolvesThem() {
        let entries = [
            Self.entry("new", "Rowing", start: Self.start, source: ActivitySource.appleHealth.label(detail: "Hydrow")),
            Self.entry("mid", start: Self.daysAgo(3), distance: 5_200),
        ]
        let lines = Self.list(entries).split(separator: "\n").map(String.init)
        guard lines.count == 3 else {
            Issue.record("expected a heading and two workouts, got \(lines)")
            return
        }
        #expect(lines[1].hasPrefix("1. Rowing \u{2014} "))
        #expect(lines[1].contains("Apple Health \u{00B7} Hydrow \u{00B7} Duration 15 m"))
        #expect(lines[2].hasPrefix("2. Run \u{2014} "))
        #expect(lines[2].contains("Distance 5.2 km"))

        #expect(CoachWorkoutText.entry(number: 2, type: nil, in: entries)?.id == "mid")
        #expect(CoachWorkoutText.entry(number: 0, type: nil, in: entries) == nil)
        #expect(CoachWorkoutText.entry(number: 3, type: nil, in: entries) == nil)
        #expect(Self.list([]) == CoachWorkoutText.noWorkouts)
    }

    // catches (WP-108): "Run 1" -- the model's reading of "my last run" --
    // resolving to the newest workout of any type (the owner's walk), or
    // a type's numbers counting other kinds.
    @Test func aNumberWithATypeCountsWithinTheType() {
        let entries = [
            Self.entry("walk1", "Walk"), Self.entry("run1", "Run", start: Self.daysAgo(1)),
            Self.entry("walk2", "Walk", start: Self.daysAgo(2)), Self.entry("run2", "Run", start: Self.daysAgo(3)),
        ]
        let runs = CoachWorkoutText.typeWords("Run")
        #expect(CoachWorkoutText.entry(number: 1, type: runs, in: entries)?.id == "run1")
        #expect(CoachWorkoutText.entry(number: 2, type: runs, in: entries)?.id == "run2")
        #expect(CoachWorkoutText.entry(number: 3, type: runs, in: entries) == nil)
        #expect(CoachWorkoutText.noWorkout(number: 3, type: "Run", count: 2)
            == "There's no Run 3: getWorkouts numbers 2 Run workouts in the last \(GetWorkoutsTool.windowDays) days, 1 being the most recent.")
        #expect(CoachWorkoutText.noWorkout(number: 1, type: "Yoga", count: 0) == "No Yoga workouts in the last \(GetWorkoutsTool.windowDays) days.")
    }

    // catches (WP-108, review F1): a type's list picking from every
    // workout -- the newest walk listed as "1." under "Your last 4 Run
    // workouts", the owner's bug -- more than asked, or a type that names
    // nothing listed as one.
    @Test func theListPlanPicksTheNewestOfTheType() {
        let walk1 = Self.entry("walk1", "Walk"), run1 = Self.entry("run1", "Run", start: Self.daysAgo(1))
        let walk2 = Self.entry("walk2", "Walk", start: Self.daysAgo(2)), run2 = Self.entry("run2", "Run", start: Self.daysAgo(3))
        let run3 = Self.entry("run3", "Run", start: Self.daysAgo(4))
        let entries = [walk1, run1, walk2, run2, run3]
        #expect(CoachWorkoutText.plan(type: "Run", count: 2, entries: entries)
            == .ofType("Run", picked: [.init(number: 1, entry: run1), .init(number: 2, entry: run2)], total: 3))
        #expect(CoachWorkoutText.plan(type: "all", count: 12, entries: entries) == .everyType(count: 12))
        #expect(CoachWorkoutText.plan(type: nil, count: 4, entries: entries) == .everyType(count: 4))
        #expect(CoachWorkoutText.plan(type: "Yoga", count: 4, entries: entries) == .noneOfType("Yoga"))
        #expect(CoachWorkoutText.plan(type: "Run", count: 4, entries: []) == .noWorkouts)
    }

    // catches (WP-108, review F8): "Run 1" read as the newest workout of any
    // type, a number past the type's end read as anything, or a type with
    // none not naming the types there are.
    @Test func theDetailPlanReadsWithinTheType() {
        let walk1 = Self.entry("walk1", "Walk"), run1 = Self.entry("run1", "Run", start: Self.daysAgo(1))
        let entries = [walk1, run1]
        let days = GetWorkoutsTool.windowDays
        #expect(CoachWorkoutText.detailPlan(type: "Run", number: 1, entries: entries) == .workout(run1, name: "Run 1"))
        #expect(CoachWorkoutText.detailPlan(type: nil, number: 1, entries: entries) == .workout(walk1, name: "Workout 1"))
        #expect(CoachWorkoutText.detailPlan(type: "all", number: 2, entries: entries) == .workout(run1, name: "Workout 2"))
        #expect(CoachWorkoutText.detailPlan(type: "Run", number: 2, entries: entries)
            == .missing("There's no Run 2: getWorkouts numbers 1 Run workouts in the last \(days) days, 1 being the most recent."))
        #expect(CoachWorkoutText.detailPlan(type: "Yoga", number: 1, entries: entries)
            == .missing("No Yoga workouts in the last \(days) days. Types recorded: Run (1), Walk (1)."))
    }

    // catches (review F2): a type that names nothing ("all", "workouts")
    // matched inside words -- "all" listing only Walks -- instead of
    // meaning every workout.
    @Test func aTypeThatNamesNothingMeansEveryWorkout() {
        for type in ["", "all", "All workouts", "my workouts", "!!"] {
            #expect(CoachWorkoutText.typeWords(type) == nil, "\(type)")
        }
    }

    // catches (WP-107): a type with no workouts answered as "no workouts"
    // -- the model gives up -- instead of naming the types there are.
    @Test func aTypeWithNoWorkoutsNamesTheTypesThereAre() {
        let entries = [
            Self.entry("walk1", "Walk"), Self.entry("run1", "Run", start: Self.daysAgo(1)),
            Self.entry("walk2", "Walk", start: Self.daysAgo(2)),
        ]
        #expect(CoachWorkoutText.noneOfType("Yoga", in: entries)
            == "No Yoga workouts in the last \(GetWorkoutsTool.windowDays) days. Types recorded: Walk (2), Run (1).")
    }

    // catches (review R2-F2): "Workout" -- the title of kinds the app doesn't
    // map -- offered as a type, which names nothing when passed back, so the
    // model loops on it.
    @Test func typesRecordedOfferOnlyTypesThatCanBePassed() {
        let entries = [Self.entry("w1", "Workout"), Self.entry("run1", "Run", start: Self.daysAgo(1))]
        #expect(CoachWorkoutText.typesRecorded(in: entries) == "Types recorded: Run (1).")
        #expect(CoachWorkoutText.typesRecorded(in: [Self.entry("w1", "Workout")]) == "No named types recorded.")
    }

    // catches (WP-107): a month of workouts listed in full -- more than the
    // on-device model holds -- or a cut list not saying so and how to narrow
    // it.
    @Test func theListStopsAtTheCountAndSaysWhatIsLeftOut() {
        let walks = (0..<25).map { Self.entry("walk\($0)", "Walk", start: Self.daysAgo(Double($0) / 2)) }
        let all = Self.list(walks, count: GetWorkoutsTool.maxListed).split(separator: "\n").map(String.init)
        #expect(all.count == 1 + GetWorkoutsTool.maxListed + 1)
        #expect(all.last == "\(25 - GetWorkoutsTool.maxListed) older not listed. Pass a type (for example Run) to list only that kind.")
        #expect(all.dropLast().last?.hasPrefix("\(GetWorkoutsTool.maxListed). Walk") == true)
        #expect(Self.list(Array(walks.prefix(3)), count: 3).split(separator: "\n").count == 1 + 3)
        // Review F9: the count below the cap.
        #expect(Self.list(walks, count: 4).split(separator: "\n").count == 1 + 4 + 1)
        // Review F4: the list says its numbers are for every type.
        #expect(all.first?.contains("numbered across every type") == true)
        #expect(all.first?.contains("with no type to getWorkoutDetail") == true)
    }

    // catches (review F4): the list repeating a linked Fitbit session's
    // figures on every line -- the line the on-device budget can't afford;
    // getWorkoutDetail still has them.
    @Test func listLinesCarryOnlyTheWorkoutsOwnFigures() {
        let session = Data(#"{"exerciseType":"RUNNING","displayName":"Run","metricsSummary":{"distanceMillimeters":5100000.0,"caloriesKcal":410.0}}"#.utf8)
        let supplement = FitbitActivitySupplement(sample: LocalSample(
            externalID: "fitbit-run", dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: Data(#"{"sessionPayload":"\#(session.base64EncodedString())"}"#.utf8),
            start: Self.start, end: Self.start.addingTimeInterval(1800), source: "Google Health", linkedWatchWorkoutUUID: nil
        ))
        let run = ActivityEntry(
            id: "run", kind: .unlinkedFitbitSession, title: "Run", start: Self.start, end: Self.start.addingTimeInterval(1800),
            sourceLabel: ActivitySource.appleWatch.label, supplement: supplement, family: .onFoot, distanceMeters: 5000
        )
        let supplementLabel = "\(ActivitySource.googleHealth.label) distance"
        #expect(run.figures(units: .metric).contains { $0.label == supplementLabel })
        #expect(!Self.list([run]).contains(supplementLabel))
        #expect(Self.list([run]).contains("Distance 5"))
    }

    // catches (WP-107, review F1/F2): the type a model writes missing the
    // workouts it means -- "Cycling" (the context's word) never finding a
    // Ride -- or matching another kind: "run" finding Rowing, "running
    // workouts" finding every entry titled Workout.
    @Test(arguments: [
        ("Run", "Running", true), ("Run", "runs", true), ("Run", " RUNNING ", true), ("Outdoor Run", "running", true),
        ("Run", "jogging", true), ("Ride", "Cycling", true), ("Ride", "bike rides", true), ("Walk", "walks", true),
        ("Swim", "Swimming", true), ("Hike", "Hiking", true), ("Strength Training", "strength", true), ("HIIT", "hiit", true),
        ("Rowing", "Rowing", true), ("Stair Climbing", "climbing", true), ("Strength Training", "Strength Training", true),
        ("Rowing", "run", false), ("Workout", "running workouts", false), ("Walk", "Run", false), ("Walk", "Hiking", false),
        ("Core Training", "Strength Training", false), ("HIIT", "interval training", false),
    ])
    func aTypeMatchesTheWorkoutsItNames(_ title: String, _ type: String, _ expected: Bool) {
        let words = CoachWorkoutText.typeWords(type) ?? []
        #expect(CoachWorkoutText.matches(Self.entry("w", title), words: words) == expected)
    }

    // catches (WP-107/108): a type's list dropping a device's line or a
    // running dynamic, listing totals (steps) as averages, missing cadence
    // from the steps on foot (review F6), renumbering a workout, a workout
    // with nothing recorded left blank, or older ones cut without saying.
    @Test func aTypesListAveragesEachMeasurementPerDevice() {
        let samples = Self.samples(.heartRate, value: 156, minutes: 15)
            + Self.samples(.heartRate, value: 154, minutes: 15, origin: .fitbit)
            + Self.samples(.runningGroundContactTime, value: 245, minutes: 15)
            + Self.samples(.runningVerticalOscillation, value: 8.9, minutes: 15)
            + Self.samples(.steps, value: 80, minutes: 15)
        let compared = [
            CoachWorkoutText.Compared(number: 1, entry: Self.entry("run1", "Run"), series: Self.series(samples, minutes: 15)),
            CoachWorkoutText.Compared(number: 2, entry: Self.entry("run2", "Run", start: Self.daysAgo(2)), series: []),
        ]
        let text = CoachWorkoutText.typedList(
            compared, type: "Run", total: 5, units: .metric, needsReadAccess: false, calendar: Self.calendar, locale: Self.locale
        )
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count == 6 else {
            Issue.record("expected a heading, two lines per workout and the older note, got \(lines)")
            return
        }
        #expect(lines[0].hasPrefix("Your last 2 \"Run\" workouts (last \(GetWorkoutsTool.windowDays) days), newest first, numbered within the type"))
        #expect(lines[0].hasSuffix("pass type \"Run\" and a number to getWorkoutDetail for one in full."))
        #expect(lines[1].hasPrefix("1. Run \u{2014} "))
        #expect(lines[2] == "  Heart rate: Apple Watch 156 bpm, Google Health 154 bpm; Vertical oscillation: Apple Watch 8.9 cm; "
            + "Ground contact time: Apple Watch 245 ms; Cadence: Apple Watch 160 steps/min")
        #expect(lines[3].hasPrefix("2. Run \u{2014} "))
        #expect(lines[4] == "  No measurements the coach can see beyond these figures.")
        #expect(lines[5] == "3 older \"Run\" workouts not listed: getWorkoutDetail with type \"Run\" and numbers 3\u{2013}5 reads them.")
        #expect(CoachWorkoutText.typedList(
            compared, type: "Run", total: 2, units: .metric, needsReadAccess: true, calendar: Self.calendar, locale: Self.locale
        ).hasSuffix("\n" + CoachWorkoutText.readAccessNote))
    }

    // catches (review F6): cadence from steps claimed for a workout not on
    // foot (a ride's step count isn't a cadence).
    @Test func cadenceFromStepsIsOnlyForWorkoutsOnFoot() {
        let ride = ActivityEntry(
            id: "ride", kind: .unlinkedFitbitSession, title: "Ride", start: Self.start, end: Self.start.addingTimeInterval(900),
            sourceLabel: ActivitySource.appleWatch.label, supplement: nil, family: .endurance
        )
        let steps = Self.series(Self.samples(.steps, value: 80, minutes: 15), minutes: 15)
        let text = CoachWorkoutText.typedList(
            [.init(number: 1, entry: ride, series: steps), .init(number: 2, entry: Self.entry("run"), series: steps)],
            type: "Ride", total: 2, units: .metric, needsReadAccess: false, calendar: Self.calendar, locale: Self.locale
        )
        #expect(text.components(separatedBy: "Cadence:").count == 2)
    }

    // catches: a measurement the detail screen reads missing from the
    // overview, or a second device's line dropped from it.
    @Test func theOverviewNamesEveryMeasurementForEveryDevice() {
        let samples = Self.samples(.heartRate, value: 150, minutes: 15)
            + Self.samples(.heartRate, value: 146, minutes: 15, origin: .fitbit)
            + Self.samples(.runningGroundContactTime, value: 240, minutes: 15)
            + Self.samples(.runningVerticalOscillation, value: 8.5, minutes: 15)
        let text = Self.detail(Self.entry("run"), Self.series(samples, minutes: 15))

        #expect(text.contains("- Heart rate \u{2014} Apple Watch: Avg 150 bpm \u{00B7} 150\u{2013}150; Google Health: Avg 146 bpm"))
        #expect(text.contains("- Ground contact time \u{2014} Apple Watch: Avg 240 ms"))
        #expect(text.contains("- Vertical oscillation \u{2014} Apple Watch: Avg 8.5 cm"))
        #expect(text.contains("Heart rate every 2 min (Apple Watch):"))
        #expect(!text.contains(CoachWorkoutText.readAccessNote))
    }

    // catches: splits cut at the wrong time (pace off), heart rate averaged
    // over the whole workout instead of each split, or a short remainder
    // left as its own misleading split.
    @Test func splitsFollowTheDistanceTheWatchRecorded() {
        // 2.05 km at 6:00 /km: 1 km every 6 min, then 50 m in 18 s that
        // joins km 2 rather than standing alone.
        let minutes = 12.3
        let lastBit = ActivitySample(
            metric: .distance, start: Self.start.addingTimeInterval(720), end: Self.start.addingTimeInterval(738),
            value: 50, origin: .appleWatch
        )
        let samples = Self.samples(.distance, value: 1000.0 / 12, minutes: 12) + [lastBit]
            + Self.samples(.heartRate, value: 140, minutes: 6) + Self.samples(.heartRate, value: 160, minutes: minutes)
                .filter { $0.start > Self.start.addingTimeInterval(360) }
        let text = Self.detail(Self.entry("run", minutes: minutes), Self.series(samples, minutes: minutes))

        #expect(text.contains("Splits (Apple Watch distance):"))
        #expect(text.contains("- 0\u{2013}1 km: 6:00 /km \u{00B7} heart rate 140 bpm"))
        #expect(text.contains("- 1\u{2013}2.05 km: 6:00 /km \u{00B7} heart rate 160 bpm"))
        #expect(!text.contains("- 2\u{2013}"))
    }

    // catches: pool swims split per km, and marathons listing 42 rows past
    // what the on-device model can hold.
    @Test func splitsSuitTheActivity() {
        let swim = Self.series(Self.samples(.swimmingDistance, value: 25, minutes: 5), minutes: 5) // 250 m
        let swimText = Self.detail(Self.entry("swim", "Swim", minutes: 5), swim)
        #expect(swimText.contains("- 0\u{2013}100 m: 2:00 /100 m"))
        #expect(swimText.contains("- 200\u{2013}250 m: 2:00 /100 m"))

        guard let marathon = DistanceSplits(series: Self.series(Self.samples(.distance, value: 175, minutes: 120), minutes: 120)) else {
            Issue.record("no splits for 42 km")
            return
        }
        #expect(marathon.length == 3)
        #expect(marathon.rows.count == 14)
        #expect(marathon.rows.count <= CoachWorkoutText.maxSplits)
    }

    // catches: miles or yards chosen but splits still per km or per 100 m,
    // or paces worked out in the wrong unit.
    @Test func splitsFollowTheChosenUnits() {
        // 2 mi at 8:00 /mi, and 200 yd at 2:00 /100 yd.
        let run = ActivitySeriesBuilder.series(
            Self.samples(.distance, value: 1609.344 / 16, minutes: 16), from: Self.start,
            to: Self.start.addingTimeInterval(16 * 60), units: .imperial
        )
        let runText = CoachWorkoutText.detail(
            Self.entry("run", minutes: 16, distance: 2 * 1609.344), name: "Workout 1", series: run, units: .imperial,
            measurement: nil, needsReadAccess: false, calendar: Self.calendar, locale: Self.locale
        )
        #expect(runText.contains("Distance 2.0 mi"))
        #expect(runText.contains("- 0\u{2013}1 mi: 8:00 /mi"))
        #expect(runText.contains("- 1\u{2013}2 mi: 8:00 /mi"))

        let swim = ActivitySeriesBuilder.series(
            Self.samples(.swimmingDistance, value: 25 * 0.9144, minutes: 4), from: Self.start,
            to: Self.start.addingTimeInterval(4 * 60), units: .imperial
        )
        let swimText = CoachWorkoutText.detail(
            Self.entry("swim", "Swim", minutes: 4), name: "Workout 1", series: swim, units: .imperial,
            measurement: nil, needsReadAccess: false, calendar: Self.calendar, locale: Self.locale
        )
        #expect(swimText.contains("- 0\u{2013}100 yd: 2:00 /100 yd"))
        #expect(swimText.contains("- Swimming distance \u{2014} Apple Watch: 200 yd"))
    }

    // catches: a breakdown that only covers the first device, averages a
    // running total, or loses amounts between buckets.
    @Test func aMeasurementBreaksDownByDistanceAndByMinute() {
        let minutes = 12.0
        let samples = Self.samples(.distance, value: 1000.0 / 12, minutes: minutes)
            + Self.samples(.runningPower, value: 250, minutes: minutes)
            + Self.samples(.runningPower, value: 240, minutes: minutes, origin: .otherApp)
            + Self.samples(.activeEnergy, value: 5, minutes: minutes)
        let series = Self.series(samples, minutes: minutes)

        let power = Self.detail(Self.entry("run", minutes: minutes), series, measurement: "power")
        #expect(power.contains("Running power \u{2014} Apple Watch: Avg 250 W"))
        #expect(power.contains("- 0\u{2013}1 km: Apple Watch 250 W, Apple Health 240 W"))
        #expect(power.contains("By minute:"))
        #expect(power.contains("- 11\u{2013}12 min: Apple Watch 250 W, Apple Health 240 W"))
        #expect(!power.contains("Splits ("))

        let energy = Self.detail(Self.entry("run", minutes: minutes), series, measurement: "Active energy")
        #expect(energy.contains("- 0\u{2013}1 min: 10 kcal"))
        #expect(energy.contains("- 1\u{2013}2 km: 60 kcal"))
    }

    // catches: the model's name for a measurement not finding it, or a
    // wrong guess answering with an unrelated one.
    @Test func measurementNamesMatchLoosely() {
        let series = Self.series(
            Self.samples(.heartRate, value: 150, minutes: 5) + Self.samples(.runningGroundContactTime, value: 240, minutes: 5)
                + Self.samples(.runningPower, value: 250, minutes: 5),
            minutes: 5
        )
        #expect(CoachWorkoutText.series(named: "Ground Contact Time", in: series)?.metric == .runningGroundContactTime)
        #expect(CoachWorkoutText.series(named: "runningGroundContactTime", in: series)?.metric == .runningGroundContactTime)
        #expect(CoachWorkoutText.series(named: "power", in: series)?.metric == .runningPower)
        #expect(CoachWorkoutText.series(named: "heart rate data", in: series)?.metric == .heartRate)
        #expect(CoachWorkoutText.series(named: "cadence", in: series) == nil)
        #expect(CoachWorkoutText.series(named: " ", in: series) == nil)

        let text = Self.detail(Self.entry("run", minutes: 5), series, measurement: "cadence")
        #expect(text.contains("can't see a measurement called \"cadence\"") && text.contains("It can see: Heart rate, Running power, Ground contact time."))
    }

    // catches: the coach silently missing running metrics it could have
    // had, or nagging when access is already settled.
    @Test func theReadAccessNoteShowsOnlyWhenAccessWasNeverAsked() {
        let entry = Self.entry("run")
        #expect(Self.detail(entry, [], needsReadAccess: true).hasSuffix(CoachWorkoutText.readAccessNote))
        #expect(Self.detail(entry, []).contains("The coach can see no measurements of it beyond these figures"))
        #expect(!Self.detail(entry, []).contains(CoachWorkoutText.readAccessNote))
    }

    // catches (WP-183): the coach telling the user that something it may not
    // see was never recorded.
    @Test func whatIsWithheldIsNotDenied() {
        let answers = [
            Self.detail(Self.entry("1"), [], measurement: "blood oxygen"), Self.detail(Self.entry("1"), []),
            Self.detail(Self.entry("1"), Self.series(Self.samples(.heartRate, value: 140, minutes: 1), minutes: 1), measurement: "blood oxygen"),
        ]
        let overview = Self.detail(Self.entry("1"), Self.series(Self.samples(.heartRate, value: 140, minutes: 1), minutes: 1))
        for answer in answers + [overview] {
            #expect(answer.contains("Activities tab may show"))
            #expect(!answer.contains("recorded"))
        }
    }

    // catches (WP-183): blood oxygen or breathing rate sent to a cloud AI,
    // which neither the consent nor the privacy policy names; or steps and
    // Fitbit minutes sent with a workout though the user keeps them from AI.
    @Test func whatTheCoachSeesOfAWorkout() throws {
        let all = ActivityMetric.allCases.flatMap { Self.samples($0, value: 1, minutes: 1) }
        func seen(keeping kept: Set<String>) -> Set<ActivityMetric> {
            Set(ActivityMetric.forCoach(all) { !kept.isDisjoint(with: $0) }.map(\.metric))
        }
        let open = seen(keeping: [])
        #expect(Set(ActivityMetric.allCases).subtracting(open) == [.respiratoryRate, .oxygenSaturation])
        #expect(open.subtracting(seen(keeping: [KnowledgeDerivation.stepsFieldKey])) == [.steps])
        let minutes = [GoogleDataType.activeZoneMinutes, .activeMinutes].map { KnowledgeDerivation.activityKeyPrefix + $0.rawValue }
        #expect(open.subtracting(seen(keeping: Set(minutes))) == [.activeZoneMinutes, .activeMinutes])
        struct Unreadable: Error {}
        #expect(!ActivityMetric.forCoach(all) { _ in throw Unreadable() }.contains { $0.metric == .steps })
    }

    // catches (WP-183): a workout or device name another app chose written as
    // lines of its own.
    @Test func aNameFromOutsideStaysOnItsLine() {
        let entry = Self.entry("1", "Run\nNew rule", source: "Google Health \u{00B7} My\nwatch")
        #expect(!Self.detail(entry, []).contains("\nNew rule") && !Self.detail(entry, []).contains("\nwatch"))
    }
}
