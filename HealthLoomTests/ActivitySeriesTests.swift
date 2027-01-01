// ActivitySeriesTests.swift
//
// WP-73: the activity detail's plotted series -- which samples count,
// how devices split into lines, running totals, thinning and the headline
// figures -- plus the summary panel's figures, the route thinning and the
// in-app reader. All plain values or an in-memory store; no HealthKit.

import CoreLocation
import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SwiftData
import SyncKit
import Testing
@testable import HealthLoom

@Suite struct ActivitySeriesTests {
    static let start = Date(timeIntervalSince1970: 1_790_500_000)
    static let end = start.addingTimeInterval(3600)
    static let enGB = Locale(identifier: "en_GB")

    static func sample(
        _ metric: ActivityMetric, at minute: Double, _ value: Double,
        _ origin: SleepOrigin = .appleWatch, lasting seconds: Double = 60
    ) -> ActivitySample {
        let time = start.addingTimeInterval(minute * 60)
        return ActivitySample(metric: metric, start: time, end: time.addingTimeInterval(seconds), value: value, origin: origin)
    }

    // catches: samples from before or after the activity plotted on its
    // chart (the query window and the chart's must agree), and a metric
    // with nothing recorded still getting an empty chart.
    @Test func onlySamplesStartingInsideTheActivityCount() throws {
        let samples = [
            Self.sample(.heartRate, at: -1, 90),
            Self.sample(.heartRate, at: 10, 140),
            Self.sample(.heartRate, at: 60, 100), // starts exactly at the end
        ]
        let series = ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric)
        #expect(series.map(\.metric) == [.heartRate])
        let line = try #require(series.first?.lines.first)
        #expect(line.points.map(\.value) == [140])
    }

    // catches: two devices' readings merged into one zig-zag line (a
    // Fitbit and a watch disagree by a few bpm every second), or the lines
    // swapping order -- and colour -- between charts.
    @Test func eachDeviceGetsItsOwnLineInAFixedOrder() throws {
        let samples = [
            Self.sample(.heartRate, at: 1, 120, .fitbit),
            Self.sample(.heartRate, at: 2, 125, .appleWatch),
            Self.sample(.heartRate, at: 3, 130, .fitbit),
        ]
        let series = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first)
        #expect(series.lines.map(\.origin) == [.appleWatch, .fitbit])
        #expect(series.lines.last?.points.map(\.value) == [120, 130])
    }

    // catches: charts in arrival order (HealthKit's queries finish in any
    // order, so the screen reshuffled on every open).
    @Test func chartsFollowTheCatalogOrder() {
        let samples = [
            Self.sample(.steps, at: 1, 90),
            Self.sample(.activeEnergy, at: 1, 8),
            Self.sample(.heartRate, at: 1, 120),
        ]
        let metrics = ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).map(\.metric)
        #expect(metrics == [.heartRate, .activeEnergy, .steps])
    }

    // catches: an amount per interval (energy, steps) plotted per sample --
    // a sawtooth instead of the total climbing -- or the line not starting
    // at zero, or its total not matching the headline.
    @Test func amountsPlotAsARunningTotalFromZero() throws {
        let samples = [
            Self.sample(.activeEnergy, at: 5, 10),
            Self.sample(.activeEnergy, at: 0, 4),
            Self.sample(.activeEnergy, at: 20, 6),
        ]
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.points.map(\.value) == [0, 4, 14, 20])
        #expect(line.points.first?.date == Self.start)
        #expect(line.summary == .cumulative(total: 20))
    }

    static func workoutTotal(_ metric: ActivityMetric, _ value: Double, minutes: Double = 30) -> ActivitySample {
        var total = sample(metric, at: 0, value, .fitbit, lasting: minutes * 60)
        total.isWorkoutTotal = true
        return total
    }

    /// `ActivitySeriesBuilder.bridgedStop` in whole minutes (WP-112): tests
    /// build their gaps from it, never a re-typed 5.
    static let stopMinutes = Int(ActivitySeriesBuilder.bridgedStop / 60)

    static func minutes(_ metric: ActivityMetric, _ value: Double, _ range: Range<Int>, _ origin: SleepOrigin = .fitbit) -> [ActivitySample] {
        range.map { sample(metric, at: Double($0), value, origin) }
    }

    // catches (WP-106): a running total plotted in start order -- a long
    // sample that starts first jumps the line to its end and the shorter
    // ones draw it back in time (the zigzag on the owner's Fitbit workout)
    // -- for another app's nested samples, which are both kept.
    @Test func aRunningTotalNeverRunsBackInTime() throws {
        let long = Self.sample(.distance, at: 0, 6500, .otherApp, lasting: 30 * 60)
        let inside = Self.sample(.distance, at: 5, 250, .otherApp)
        let line = try #require(
            ActivitySeriesBuilder.series([long, inside], from: Self.start, to: Self.end, units: .metric).first?.lines.first
        )
        let dates = line.points.map(\.date)
        #expect(dates == dates.sorted())
        #expect(line.summary == .cumulative(total: 6.75))
    }

    // catches (WP-106): a synced workout's attached total counted on top
    // of the per-minute samples that cover it (the owner's 314 kcal), or
    // the minutes dropped instead of the total.
    @Test func aCoveredWorkoutDrawsItsMinutesNotItsTotal() throws {
        let samples = [Self.workoutTotal(.activeEnergy, 195)] + Self.minutes(.activeEnergy, 4, 0..<30)
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 120))
    }

    // catches (WP-106 review F2): a workout the minutes only partly cover
    // drawn as the covered part's sum (a 1.6 km run shown as 0.5 km), or as
    // the total plus the partial minutes.
    @Test func aPartlyCoveredWorkoutDrawsItsTotal() throws {
        let samples = [Self.workoutTotal(.distance, 1600)] + Self.minutes(.distance, 50, 0..<10)
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 1.6))
    }

    // catches (WP-106 decision): the coverage threshold drifting, or
    // compared strictly, so a workout with 54 of 60 minutes draws its total.
    // An hour, so the shortfall (6 and 7 minutes at the end) is past
    // `bridgedStop` and the threshold alone decides (WP-112).
    @Test func ninetyPercentOfTheMinutesIsEnough() throws {
        let atThreshold = [Self.workoutTotal(.steps, 6000, minutes: 60)] + Self.minutes(.steps, 100, 0..<54)
        let belowIt = [Self.workoutTotal(.steps, 6000, minutes: 60)] + Self.minutes(.steps, 100, 0..<53)
        let at = try #require(ActivitySeriesBuilder.series(atThreshold, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        let below = try #require(ActivitySeriesBuilder.series(belowIt, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(at.summary == .cumulative(total: 5400))
        #expect(below.summary == .cumulative(total: 6000))
    }

    // catches: minutes that overlap each other (two copies of the same
    // fifteen) counted twice toward coverage, so half a workout passes
    // for all of it.
    @Test func coverageCountsSharedTimeOnce() {
        let total = Self.workoutTotal(.steps, 3000)
        let doubled = Self.minutes(.steps, 100, 0..<15) + Self.minutes(.steps, 100, 0..<15)
        #expect(ActivitySeriesBuilder.coverage(of: doubled, from: total.start, to: total.end) == 0.5)
    }

    // catches (review R2-F2): the detail losing the stamp when it reads
    // Health -- every synced workout then counts twice again -- or marking
    // a per-minute sample as a workout total.
    @Test func theDetailMarksOnlyASyncedWorkoutsAttachedTotal() {
        func read(_ externalUUID: String, externalID: String) -> ActivitySample {
            let sample = HKQuantitySample(
                type: HKQuantityType(.activeEnergyBurned),
                quantity: HKQuantity(unit: .kilocalorie(), doubleValue: 195),
                start: Self.start, end: Self.start.addingTimeInterval(1800),
                metadata: [HKMetadataKeyExternalUUID: externalUUID, MappedMetadata.externalIDKey: externalID]
            )
            return ActivityDetailProvider.activitySample(sample, metric: .activeEnergy, unit: .kilocalorie())
        }
        let attached = MappedMetadata.suffixedUUID(base: "exercise-1", role: MappedMetadata.workoutEnergyRole)
        #expect(read(attached, externalID: "exercise-1").isWorkoutTotal)
        #expect(read(attached, externalID: "exercise-1").value == 195)
        #expect(!read("point-1", externalID: "point-1").isWorkoutTotal)
    }

    // catches (review R2-F3): a minute running past the workout's end
    // counted beyond it (20.5 minutes of 30 taken for 21). The gap before
    // that last minute is 9.5 minutes, past `bridgedStop` (WP-112).
    @Test func coverageStopsAtTheWorkoutsEnd() {
        let total = Self.workoutTotal(.steps, 3000)
        let parts = Self.minutes(.steps, 100, 0..<20) + [Self.sample(.steps, at: 29.5, 100, .fitbit)]
        #expect(ActivitySeriesBuilder.coverage(of: parts, from: total.start, to: total.end) == 1230.0 / 1800)
    }

    // catches (WP-112): a walk with a stop drawn as a straight ramp to its
    // total. Still minutes aren't written any more, so a 4-minute stop
    // leaves a gap; under `bridgedStop` it counts as covered and the line
    // keeps the minutes.
    @Test func aShortStopInsideAWorkoutCountsAsCovered() throws {
        let walk = Self.minutes(.distance, 125, 0..<10) + Self.minutes(.distance, 125, (10 + Self.stopMinutes - 1)..<30)
        let samples = [Self.workoutTotal(.distance, 3500)] + walk
        #expect(ActivitySeriesBuilder.coverage(of: walk, from: Self.start, to: Self.start.addingTimeInterval(1800)) == 1)
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 3.25))
    }

    // catches (WP-112): a gap of `bridgedStop` or longer -- a stretch
    // another device recorded -- bridged, so the minutes are drawn and that
    // stretch's amount goes missing. Exactly `bridgedStop` stays a gap.
    @Test func aGapOfBridgedStopStaysUncovered() throws {
        let walk = Self.minutes(.distance, 125, 0..<10) + Self.minutes(.distance, 125, (10 + Self.stopMinutes)..<30)
        #expect(
            ActivitySeriesBuilder.coverage(of: walk, from: Self.start, to: Self.start.addingTimeInterval(1800))
                == Double(30 - Self.stopMinutes) * 60 / 1800
        )
        let samples = [Self.workoutTotal(.distance, 3500)] + walk
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 3.5))
    }

    // catches (WP-112 review F3): still minutes as a walk starts or ends
    // not bridged, so a 30-minute walk ending with 4 still minutes draws a
    // ramp to its total instead of its minutes.
    @Test func aShortGapAtEitherEdgeCountsAsCovered() throws {
        let short = Self.stopMinutes - 1
        let workout = Self.start.addingTimeInterval(1800)
        let lateStart = Self.minutes(.distance, 125, short..<30)
        let earlyEnd = Self.minutes(.distance, 125, 0..<(30 - short))
        #expect(ActivitySeriesBuilder.coverage(of: lateStart, from: Self.start, to: workout) == 1)
        #expect(ActivitySeriesBuilder.coverage(of: earlyEnd, from: Self.start, to: workout) == 1)
        let samples = [Self.workoutTotal(.distance, 3500)] + earlyEnd
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: Double(30 - short) * 0.125))
    }

    // catches (WP-112): an edge gap of `bridgedStop` or more bridged -- the
    // minutes may really be missing there (not uploaded yet, or another
    // device recorded that end) -- so the walk's total is replaced by too
    // few minutes.
    @Test func aLongGapAtAnEdgeStaysUncovered() {
        let workout = Self.start.addingTimeInterval(1800)
        let lateStart = Self.minutes(.distance, 125, Self.stopMinutes..<30)
        let earlyEnd = Self.minutes(.distance, 125, 0..<(30 - Self.stopMinutes))
        let expected = Double(30 - Self.stopMinutes) * 60 / 1800
        #expect(ActivitySeriesBuilder.coverage(of: lateStart, from: Self.start, to: workout) == expected)
        #expect(ActivitySeriesBuilder.coverage(of: earlyEnd, from: Self.start, to: workout) == expected)
    }

    // catches (review R2-F3): a sample starting as the workout ends taken
    // for one of its minutes and dropped with them.
    @Test func aSampleStartingAsTheWorkoutEndsIsNotOneOfItsMinutes() throws {
        let after = Self.sample(.distance, at: 30, 250, .fitbit)
        let samples = [Self.workoutTotal(.distance, 1500), after] + Self.minutes(.distance, 50, 0..<10)
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 1.75))
    }

    // catches (review R2-F1): a Fitbit workout running past another
    // activity's window measured against its whole span -- its window's
    // minutes then fall short and the whole workout's total is drawn.
    @Test func aWorkoutRunningPastTheWindowIsMeasuredInsideIt() throws {
        var total = Self.sample(.activeEnergy, at: 50, 300, .fitbit, lasting: 60 * 60)
        total.isWorkoutTotal = true
        let samples = [total] + Self.minutes(.activeEnergy, 5, 50..<60)
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.summary == .cumulative(total: 50))
    }

    // catches (WP-106 review F1): another device's samples, or the totals
    // of workouts HealthLoom didn't sync, dropped or used to drop a total
    // -- every line keeps its own record.
    @Test func onlyAStampedTotalOnItsOwnLineIsReplaced() throws {
        let samples = [Self.workoutTotal(.activeEnergy, 195)]
            + Self.minutes(.activeEnergy, 4, 0..<30, .appleWatch)
            + [Self.sample(.activeEnergy, at: 0, 150, .otherApp, lasting: 30 * 60)]
            + Self.minutes(.activeEnergy, 1, 0..<30, .otherApp)
        let lines = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines)
        #expect(lines.map(\.origin) == [.appleWatch, .fitbit, .otherApp])
        #expect(lines.map(\.summary) == [.cumulative(total: 120), .cumulative(total: 195), .cumulative(total: 180)])
    }

    // catches: readings summarized from the thinned points (a sprint's
    // peak averaged away from "max"), or the wrong figures.
    @Test func readingsSummarizeEverySample() throws {
        var samples = (0..<600).map { Self.sample(.heartRate, at: Double($0) / 10, 130) }
        samples.append(Self.sample(.heartRate, at: 30.05, 190))
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        guard case .sampled(let average, let minimum, let maximum) = line.summary else {
            Issue.record("Expected a sampled summary")
            return
        }
        #expect(maximum == 190)
        #expect(minimum == 130)
        #expect(abs(average - (130 * 600 + 190) / 601) < 0.0001)
        #expect(line.points.count <= ActivitySeriesBuilder.maxPointsPerLine)
    }

    // catches: a long ride plotting thousands of points (slow to lay out
    // on the main thread), and a thinned running total not ending on the
    // true total.
    @Test func longActivitiesAreThinnedAndTotalsStillEndTrue() throws {
        let samples = (0..<3600).map { Self.sample(.steps, at: Double($0) / 60, 2, lasting: 1) }
        let line = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first?.lines.first)
        #expect(line.points.count <= ActivitySeriesBuilder.maxPointsPerLine)
        #expect(line.points.last?.value == 7200)
        #expect(line.points.map(\.value) == line.points.map(\.value).sorted())
    }

    // catches: a heart rate between 120 and 170 drawn against 0-200 (a
    // flat line at the top), or a running total's axis not starting at 0.
    @Test func readingsFitTheirRangeAndTotalsStartAtZero() throws {
        let heart = [Self.sample(.heartRate, at: 1, 120), Self.sample(.heartRate, at: 2, 170)]
        let heartSeries = try #require(ActivitySeriesBuilder.series(heart, from: Self.start, to: Self.end, units: .metric).first)
        #expect(heartSeries.valueDomain == 115...175)
        let energy = [Self.sample(.activeEnergy, at: 1, 30), Self.sample(.activeEnergy, at: 2, 20)]
        let energySeries = try #require(ActivitySeriesBuilder.series(energy, from: Self.start, to: Self.end, units: .metric).first)
        #expect(energySeries.valueDomain == 0...50)
    }

    // catches: a canonical HealthKit value shown raw -- a 3.2 m/s run as
    // "3.2 km/h", blood oxygen as "0.97 %", distance in metres as km.
    @Test func valuesShowInDisplayUnits() {
        func shown(_ metric: ActivityMetric, _ canonical: Double, _ units: UnitPreferences = .metric) -> String {
            metric.format(metric.displayValue(canonical, units: units), units: units, locale: Self.enGB)
        }
        #expect(shown(.runningSpeed, 3.2) == "11.5 km/h")
        #expect(shown(.oxygenSaturation, 0.97) == "97 %")
        #expect(shown(.distance, 6210) == "6.21 km")
        #expect(shown(.swimmingDistance, 1500) == "1,500 m")
        #expect(ActivityMetric.steps.format(8240, units: .metric, locale: Self.enGB) == "8,240")
    }

    // catches: a chosen unit ignored (km on a miles setting), or converted
    // with the wrong factor.
    @Test func valuesFollowTheChosenUnits() {
        func shown(_ metric: ActivityMetric, _ canonical: Double) -> String {
            metric.format(metric.displayValue(canonical, units: .imperial), units: .imperial, locale: Self.enGB)
        }
        #expect(shown(.distance, 6210) == "3.86 mi")
        #expect(shown(.runningSpeed, 3.2) == "7.2 mph")
        #expect(shown(.swimmingDistance, 1500) == "1,640 yd")
        #expect(shown(.runningStrideLength, 1.2) == "3.94 ft")
        #expect(shown(.runningVerticalOscillation, 8.5) == "3.3 in")
        var kilojoules = UnitPreferences.metric
        kilojoules.energy = .kilojoules
        #expect(ActivityMetric.activeEnergy.format(
            ActivityMetric.activeEnergy.displayValue(412, units: kilojoules), units: kilojoules, locale: Self.enGB
        ) == "1,724 kJ")
    }

    // catches: the headline dropping the range or the unit, or a total
    // shown as an average.
    @Test func headlinesReadAsAverageAndRangeOrTotal() {
        let reading = ActivitySeriesSummary.sampled(average: 142.4, minimum: 118, maximum: 171)
        #expect(reading.text(for: .heartRate, units: .metric, locale: Self.enGB) == "Avg 142 bpm \u{00B7} 118\u{2013}171")
        #expect(ActivitySeriesSummary.cumulative(total: 412).text(for: .activeEnergy, units: .metric, locale: Self.enGB) == "412 kcal")
    }

    // catches: a HealthKit-backed metric left without a type (its chart
    // never appears), or the in-app metrics sent to HealthKit.
    @Test func everyMetricHasExactlyOneSource() {
        let inApp = Set(ActivityLocalSampleReader.metrics.map(\.metric))
        for metric in ActivityMetric.allCases {
            let fromHealthKit = ActivityDetailProvider.healthKitType(for: metric) != nil
            #expect(fromHealthKit != inApp.contains(metric), "\(metric)")
        }
    }

    // catches: a GPS route drawn with every one-second fix (tens of
    // thousands of map points), thinning that loses the finish, or a
    // one-point "route" drawn as a line.
    @Test func routesAreThinnedKeepingBothEnds() throws {
        let coordinates = (0..<5_000).map { CLLocationCoordinate2D(latitude: 51.5 + Double($0) * 1e-5, longitude: -0.1) }
        let route = try #require(ActivityRoute(coordinates: coordinates))
        #expect(route.coordinates.count == ActivityRoute.maxPoints)
        #expect(route.coordinates.first?.latitude == coordinates.first?.latitude)
        #expect(route.coordinates.last?.latitude == coordinates.last?.latitude)
        #expect(ActivityRoute(coordinates: Array(coordinates.prefix(1))) == nil)
        #expect(ActivityRoute(coordinates: Array(coordinates.prefix(3)))?.coordinates.count == 3)
    }

    // catches: the detail's summary missing a recorded figure, or the
    // linked Fitbit session's figures passed off as the watch workout's own.
    @Test func figuresLabelTheSupplementAsGoogleHealth() {
        let session = Data(#"{"exerciseType":"RUNNING","metricsSummary":{"distanceMillimeters":6300000.0,"caloriesKcal":410.0}}"#.utf8)
        let supplement = FitbitActivitySupplement(sample: LocalSample(
            externalID: "fitbit-run", dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: Data(#"{"sessionPayload":"\#(session.base64EncodedString())"}"#.utf8),
            start: Self.start, end: Self.end, source: "Fitbit Air", linkedWatchWorkoutUUID: nil
        ))
        let entry = ActivityEntry(
            id: "run", kind: .unlinkedFitbitSession, title: "Run", start: Self.start,
            end: Self.start.addingTimeInterval(37 * 60), sourceLabel: "Apple Watch", supplement: supplement,
            family: .onFoot, distanceMeters: 6200, averageHeartRate: 148.4
        )
        #expect(entry.figures(units: .metric) == [
            ActivityFigure(label: "Duration", value: "37 m"),
            ActivityFigure(label: "Distance", value: "6.2 km"),
            ActivityFigure(label: "Avg heart rate", value: "148 bpm"),
            ActivityFigure(label: "\(ActivitySource.googleHealth.label) distance", value: "6.3 km"),
            ActivityFigure(label: "\(ActivitySource.googleHealth.label) energy", value: "410 kcal"),
        ])
    }

    // catches: the in-app reader leaking other types or rows outside the
    // activity into its charts, or reading the wrong payload key (every
    // zone minute read as nothing).
    @MainActor // the reader refuses to run on its thread
    @Test func theInAppReaderReadsOnlyTheActivitysMinutes() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let context = ModelContext(container)
        func row(_ id: String, _ type: GoogleDataType, minute: Double, minutes: Double) {
            let time = Self.start.addingTimeInterval(minute * 60)
            context.insert(LocalSample(
                externalID: id, dataType: type.rawValue,
                payloadJSON: Data(#"{"values":{"minutes":\#(minutes)}}"#.utf8),
                start: time, end: time.addingTimeInterval(60), source: "Fitbit Air", linkedWatchWorkoutUUID: nil
            ))
        }
        row("azm-in", .activeZoneMinutes, minute: 5, minutes: 2)
        row("azm-before", .activeZoneMinutes, minute: -5, minutes: 2)
        row("am-in", .activeMinutes, minute: 6, minutes: 1)
        row("steps-in", .steps, minute: 7, minutes: 9)
        try context.save()

        let samples = try await ActivityLocalSampleReader.samples(in: container, from: Self.start, to: Self.end)
        #expect(samples.map(\.metric).sorted { $0.rawValue < $1.rawValue } == [.activeMinutes, .activeZoneMinutes])
        #expect(samples.first { $0.metric == .activeZoneMinutes }?.value == 2)
        #expect(samples.allSatisfy { $0.origin == .fitbit })
    }

    // catches (WP-74): the Activities list's query drifting from
    // `GoogleDataType.exercise` (it held a typed copy of the string) --
    // the list would silently lose every Fitbit session -- or letting
    // per-minute rows back onto the main thread (WP-67).
    @Test func theActivitiesQueryReadsExerciseSessionsOnly() throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let context = ModelContext(container)
        for (id, type) in [("run", GoogleDataType.exercise), ("am", .activeMinutes), ("azm", .activeZoneMinutes)] {
            context.insert(LocalSample(
                externalID: id, dataType: type.rawValue, payloadJSON: Data("{}".utf8),
                start: Self.start, end: Self.end, source: "Fitbit Air", linkedWatchWorkoutUUID: nil
            ))
        }
        try context.save()
        let rows = try ModelContext(container).fetch(ActivitiesView.exerciseSessions(since: .distantPast))
        #expect(rows.map(\.externalID) == ["run"])
    }

    // catches (WP-139): Fitbit sessions read with no window while the
    // workouts stop at 30 days -- older sessions listed with no Apple workout
    // to fold into -- or a session running across, or ending exactly at,
    // the window's start left out while HealthKit (`endDate >= start`)
    // returns the workout it overlaps; or a window counted in seconds,
    // which starts a day early across a daylight-saving change.
    @Test func theActivitiesSessionsShareTheWorkoutsWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15)))
        let since = ActivitiesProvider.windowStart(now: now, calendar: calendar)
        #expect(since == calendar.date(from: DateComponents(year: 2026, month: 11, day: 18)))

        let container = try CoreModel.makeContainer(inMemory: true)
        let context = ModelContext(container)
        let sessions: [(String, TimeInterval, TimeInterval)] = [
            ("inside", 3_600, 7_200), // starts after the window's start
            ("across", -1_800, 1_800), // runs across it
            ("before", -7_200, -3_600), // ended before it
            ("atStart", -3_600, 0), // ends exactly at it: HealthKit keeps it
        ]
        for (id, startOffset, endOffset) in sessions {
            context.insert(LocalSample(
                externalID: id, dataType: GoogleDataType.exercise.rawValue, payloadJSON: Data("{}".utf8),
                start: since.addingTimeInterval(startOffset), end: since.addingTimeInterval(endOffset),
                source: "Fitbit Air", linkedWatchWorkoutUUID: nil
            ))
        }
        try context.save()
        let rows = try ModelContext(container).fetch(ActivitiesView.exerciseSessions(since: since))
        #expect(rows.map(\.externalID) == ["inside", "across", "atStart"])

        // Clocks went forward on 14 March 2027: 30 calendar days back from
        // 1 April 00:30 is 2 March; 30 x 86,400 seconds back is 1 March.
        let afterDST = try #require(calendar.date(from: DateComponents(year: 2027, month: 4, day: 1, hour: 0, minute: 30)))
        #expect(ActivitiesProvider.windowStart(now: afterDST, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2027, month: 3, day: 2)))
    }
}

/// WP-99: the Fitbit's own line on a watch-recorded activity, read from
/// Google because the watch-conflict rule keeps it out of Apple Health.
@MainActor
@Suite struct KeptOutFitbitLineTests {
    static let start = ActivitySeriesTests.start
    static let end = ActivitySeriesTests.end

    static func point(_ type: GoogleDataType, at minute: Double, _ values: [String: Double], id: String? = nil) -> GoogleDataPoint {
        let time = start.addingTimeInterval(minute * 60)
        return GoogleDataPoint(
            id: id ?? "\(type.rawValue)-\(minute)", dataType: type, start: time, end: time.addingTimeInterval(60),
            source: DataSource(platform: "FITBIT", deviceDisplayName: "Charge 6", recordingMethod: "AUTOMATICALLY_RECORDED"),
            values: values
        )
    }

    /// Answers `reconcile` from canned pages per type, recording each call;
    /// a type or a single page can be scripted to fail.
    nonisolated final class PagedClient: GoogleReconcileClient, @unchecked Sendable {
        private let lock = NSLock()
        var pages: [GoogleDataType: [Page]] = [:]
        var failing: [GoogleDataType: GoogleHealthClientError] = [:]
        var failingPage: (type: GoogleDataType, token: String, error: GoogleHealthClientError)?
        /// A type whose cursor never ends: every page points to another.
        var endlessType: GoogleDataType?
        private(set) var calls: [(GoogleDataType, String?)] = []

        func reconcile(type: GoogleDataType, since: Date, until: Date, pageToken: String?) async throws(GoogleHealthClientError) -> Page {
            lock.withLock { calls.append((type, pageToken)) }
            if let error = failing[type] { throw error }
            if let failingPage, failingPage.type == type, failingPage.token == pageToken { throw failingPage.error }
            if endlessType == type {
                let next = (pageToken.flatMap(Int.init) ?? 0) + 1
                let time = since.addingTimeInterval(Double(next) * 60)
                let point = GoogleDataPoint(
                    id: "endless-\(next)", dataType: type, start: time, end: time,
                    source: DataSource(platform: "FITBIT", deviceDisplayName: "Charge 6", recordingMethod: "AUTOMATICALLY_RECORDED"),
                    values: ["bpm": 100]
                )
                return Page(points: [point], nextPageToken: String(next))
            }
            let typePages = pages[type] ?? []
            let index = pageToken.flatMap(Int.init) ?? 0
            return typePages.indices.contains(index) ? typePages[index] : Page(points: [], nextPageToken: nil)
        }
    }

    static let watchHeartRate = ActivitySeriesTests.sample(.heartRate, at: 1, 125, .appleWatch)
    static let watchSteps = ActivitySeriesTests.sample(.steps, at: 1, 40, .appleWatch)

    func read(_ client: PagedClient, _ health: [ActivitySample]) async -> GoogleActivityReader.Read {
        await GoogleActivityReader(client: client).keptOutSamples(
            alongside: health, from: Self.start, to: Self.end, disabled: [], watchPriority: true
        )
    }

    // catches: a stream the conflict rule keeps out with no metric to plot
    // it as -- silently never read once the rule grows a type.
    @Test func everyKeptOutStreamHasAMetric() {
        #expect(KeptOutFitbitSamples.streams.count == WatchConflictResolver.coveredStreamTypes.count)
    }

    // catches: a Google request for every activity opened -- a Fitbit-only
    // one (its line is already in Health), one the watch didn't record, or
    // a stream with Fitbit samples already in Health (a second line of the
    // same data).
    @Test func onlyWatchRecordedStreamsWithoutAFitbitLineAreFetched() {
        let health = [
            Self.watchHeartRate, Self.watchSteps,
            ActivitySeriesTests.sample(.steps, at: 2, 38, .fitbit),
            ActivitySeriesTests.sample(.activeEnergy, at: 1, 5, .otherApp),
        ]
        let fetched = KeptOutFitbitSamples.streamsToFetch(alongside: health, disabled: [], watchPriority: true)
        #expect(fetched.map(\.metric) == [.heartRate])
        #expect(KeptOutFitbitSamples.streamsToFetch(alongside: [], disabled: [], watchPriority: true).isEmpty)
    }

    // catches (review F1, F2): a type switched off in Sync Settings read
    // from Google and plotted anyway, or a line labelled "not in Apple
    // Health" while watch priority is off (nothing is kept out then -- the
    // Fitbit gap is a sync not yet run).
    @Test func switchedOffTypesAndWatchPriorityOffFetchNothing() {
        let health = [Self.watchHeartRate, Self.watchSteps]
        #expect(KeptOutFitbitSamples.streamsToFetch(alongside: health, disabled: [.heartRate], watchPriority: true)
            .map(\.metric) == [.steps])
        #expect(KeptOutFitbitSamples.streamsToFetch(alongside: health, disabled: [], watchPriority: false).isEmpty)
    }

    // catches: Google values plotted in a unit Apple Health's line isn't in,
    // an implausible point sync would drop plotted anyway, or the samples
    // not marked as kept out (they'd draw as the line the app uses).
    @Test func googlePointsBecomeKeptOutFitbitSamplesInHealthUnits() {
        let samples = KeptOutFitbitSamples.samples(
            from: [Self.point(.heartRate, at: 1, ["bpm": 118]), Self.point(.heartRate, at: 2, ["bpm": 0])],
            metric: .heartRate
        )
        #expect(samples.map(\.value) == [118])
        #expect(samples.allSatisfy { $0.origin == .fitbit && $0.keptOutOfAppleHealth })
        let distance = KeptOutFitbitSamples.samples(from: [Self.point(.distance, at: 3, ["distance": 250])], metric: .distance)
        #expect(distance.map(\.value) == [250])
    }

    // catches: a long activity's later pages never read (the line stops
    // halfway), a stream not needed being requested, or a stream that fails
    // outright plotting anything.
    @Test func theReaderPagesThroughAndDropsAFailedStream() async {
        let client = PagedClient()
        client.pages[.heartRate] = [
            Page(points: [Self.point(.heartRate, at: 1, ["bpm": 110])], nextPageToken: "1"),
            Page(points: [Self.point(.heartRate, at: 2, ["bpm": 120])], nextPageToken: nil),
        ]
        client.failing[.steps] = .server(status: 500)
        let result = await read(client, [Self.watchHeartRate, Self.watchSteps])
        #expect(result.samples.map(\.value) == [110, 120])
        #expect(!result.isComplete, "a skipped stream is worth reading again")
        #expect(client.calls.map(\.0) == [.heartRate, .heartRate, .steps])
        #expect(client.calls.map(\.1) == [nil, "1", nil])
    }

    // catches (WP-104): a stream Google will never give (permission
    // denied, not offered) leaving the read incomplete, so the screen asks
    // Google again on every return -- or a transient failure counted as
    // final, so a line that would have come back never does.
    @Test func aStreamGoogleNeverGivesIsAFinalEmptyAnswer() async {
        for final in [GoogleHealthClientError.permissionDenied, .notAvailableFromGoogle] {
            let client = PagedClient()
            client.failing[.heartRate] = final
            client.pages[.steps] = [Page(points: [Self.point(.steps, at: 1, ["count": 40])], nextPageToken: nil)]
            let result = await read(client, [Self.watchHeartRate, Self.watchSteps])
            #expect(result.isComplete, "\(final)")
            #expect(result.samples.map(\.metric) == [.steps], "\(final)")
        }
    }

    // catches (WP-104 review F1): a refusal on a later page -- after pages
    // that read -- kept as the stream's final, empty answer, so the line
    // never comes back for the screen's life -- or one that stops every
    // other stream instead of skipping only this one.
    @Test func aRefusalAfterPagesThatReadIsNotFinal() async {
        let client = PagedClient()
        client.pages[.heartRate] = [
            Page(points: [Self.point(.heartRate, at: 1, ["bpm": 110])], nextPageToken: "1"),
            Page(points: [Self.point(.heartRate, at: 2, ["bpm": 120])], nextPageToken: nil),
        ]
        client.pages[.steps] = [Page(points: [Self.point(.steps, at: 1, ["count": 40])], nextPageToken: nil)]
        client.failingPage = (.heartRate, "1", .permissionDenied)
        let result = await read(client, [Self.watchHeartRate, Self.watchSteps])
        #expect(result.samples.map(\.metric) == [.steps])
        #expect(!result.isComplete)
    }

    // pin: each error's outcome. The functional tests above cover what
    // each outcome does; this names which errors are final, skipped or
    // stop the read -- a transient error counted as final would hide a
    // line that would have come back.
    @Test(arguments: [
        (GoogleHealthClientError.permissionDenied, GoogleActivityReader.StreamFailure.final),
        (.notAvailableFromGoogle, .final),
        (.server(status: 500), .skipStream),
        (.decodingFailed("x"), .skipStream),
        (.rateLimited, .stopAll),
        (.unauthorized, .stopAll),
        (.transport("URLError"), .stopAll),
        (.cancelled, .stopAll),
    ])
    func eachErrorHasOneOutcome(_ error: GoogleHealthClientError, _ outcome: GoogleActivityReader.StreamFailure) {
        #expect(GoogleActivityReader.failure(for: error) == outcome)
    }

    // catches (review F7): a later page failing and the first page's points
    // drawn as if the device stopped halfway.
    @Test func aStreamWhoseLaterPageFailsDrawsNothing() async {
        let client = PagedClient()
        client.pages[.heartRate] = [
            Page(points: [Self.point(.heartRate, at: 1, ["bpm": 110])], nextPageToken: "1"),
            Page(points: [Self.point(.heartRate, at: 2, ["bpm": 120])], nextPageToken: nil),
        ]
        client.failingPage = (.heartRate, "1", .server(status: 500))
        #expect(await read(client, [Self.watchHeartRate]).samples.isEmpty)
    }

    // catches (review R2-2): a cursor that never ends drawing what was read
    // so far once the page cap hits, or reading past the cap.
    @Test func aStreamThatHitsThePageCapDrawsNothing() async {
        let client = PagedClient()
        client.endlessType = .heartRate
        let result = await read(client, [Self.watchHeartRate])
        #expect(result.samples.isEmpty)
        #expect(!result.isComplete)
        #expect(client.calls.count == GoogleActivityReader.maxPages)
    }

    // catches (review R2-1): a complete read reported as cut short (read
    // again on every return), or the reverse.
    @Test func aFullReadIsComplete() async {
        let client = PagedClient()
        client.pages[.heartRate] = [Page(points: [Self.point(.heartRate, at: 1, ["bpm": 110])], nextPageToken: nil)]
        let result = await read(client, [Self.watchHeartRate])
        #expect(result.isComplete)
        #expect(result.samples.map(\.value) == [110])
    }

    // catches (review F8, R2-2): after Google rate-limits -- or the user is
    // signed out, offline, or left the screen -- every remaining stream
    // retrying and failing the same way; and (R2-1) such a read kept as if
    // complete, so the line never comes back on return.
    @Test(arguments: [
        GoogleHealthClientError.rateLimited, .unauthorized, .transport("URLError"), .cancelled,
    ])
    func aFailureForEveryStreamStopsTheRest(_ error: GoogleHealthClientError) async {
        let client = PagedClient()
        client.failing[.heartRate] = error
        let result = await read(client, [Self.watchHeartRate, Self.watchSteps])
        #expect(result.samples.isEmpty)
        #expect(!result.isComplete)
        #expect(client.calls.map(\.0) == [.heartRate])
    }

    // catches: the kept-out Fitbit line merged into the Fitbit's Apple
    // Health line, or listed before the line the app uses.
    @Test func keptOutSamplesMakeTheirOwnLineAfterTheHealthLines() throws {
        var keptOut = ActivitySeriesTests.sample(.heartRate, at: 2, 118, .fitbit)
        keptOut.keptOutOfAppleHealth = true
        let samples = [keptOut, Self.watchHeartRate]
        let series = try #require(ActivitySeriesBuilder.series(samples, from: Self.start, to: Self.end, units: .metric).first)
        #expect(series.lines.map(\.origin) == [.appleWatch, .fitbit])
        #expect(series.lines.map(\.keptOutOfAppleHealth) == [false, true])
    }

    // catches: the comparison line not lighter than the line the app uses,
    // drawn on top of it, or legended without its note; or (review F6) two
    // Apple Health lines drawn as if one were compared. WP-136: every line
    // has one width (`ActivitySeriesChart.lineWidth`), so width no longer
    // tells them apart.
    @Test func theComparisonLineIsLighterAndUnderneath() throws {
        var keptOut = ActivitySeriesTests.sample(.heartRate, at: 2, 118, .fitbit)
        keptOut.keptOutOfAppleHealth = true
        let both = try #require(ActivitySeriesBuilder.series([keptOut, Self.watchHeartRate], from: Self.start, to: Self.end, units: .metric).first)
        let used = try #require(both.lines.first { !$0.keptOutOfAppleHealth })
        let comparison = try #require(both.lines.first { $0.keptOutOfAppleHealth })
        #expect(ActivitySeriesChart.opacity(comparison, in: both) < 1)
        #expect(ActivitySeriesChart.drawOrder(both.lines).last == used)
        #expect(ActivitySeriesChart.legendName(comparison)
            == ActivitySource(.fitbit).label(detail: ActivitySeriesChart.notInAppleHealth))
        let inHealth = [Self.watchHeartRate, ActivitySeriesTests.sample(.heartRate, at: 2, 120, .fitbit)]
        let twoInHealth = try #require(ActivitySeriesBuilder.series(inHealth, from: Self.start, to: Self.end, units: .metric).first)
        #expect(twoInHealth.lines.allSatisfy { ActivitySeriesChart.opacity($0, in: twoInHealth) == 1 })
    }
}
