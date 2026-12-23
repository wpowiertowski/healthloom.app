// RunFiguresTests.swift (WP-157)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let us = Locale(identifier: "en_US")

@Suite struct SplitTrackerTests {
    // catches: the split timed from the report after the line instead of
    // from the line, which adds seconds to every split.
    @Test func aSplitEndsWhereItWasCrossed() {
        var splits = SplitTracker(length: 1000)
        splits.update(distance: 990, at: 297)
        #expect(splits.number == 1)
        #expect(splits.last == nil)
        splits.update(distance: 1010, at: 303)
        #expect(splits.number == 2)
        #expect(splits.last == 300)
        #expect(splits.current(at: 310) == 10)
    }

    // catches: a gap in the reports that spans several splits counting one.
    @Test func aLongGapCountsEverySplit() {
        var splits = SplitTracker(length: 1000)
        splits.update(distance: 3500, at: 1050)
        #expect(splits.number == 4)
        #expect(splits.last == 300)
        #expect(splits.current(at: 1050) == 150)
    }

    // catches: a corrected, lower total running a split backwards or
    // dividing by zero.
    @Test func aTotalThatDoesNotGrowChangesNothing() {
        var splits = SplitTracker(length: 1000)
        splits.update(distance: 1200, at: 360)
        let before = splits
        splits.update(distance: 1200, at: 365)
        splits.update(distance: 1100, at: 370)
        #expect(splits == before)
    }
}

@Suite struct ClimbTrackerTests {
    /// Feeds one altitude a second, as the barometer does; returns the end.
    @discardableResult
    private func feed(_ climb: inout ClimbTracker, from start: Date, seconds: Int, _ altitude: (Int) -> Double) -> Date {
        for second in 0..<seconds { climb.update(altitude: altitude(second), at: start + Double(second)) }
        return start + Double(seconds)
    }

    // catches: barometer noise on flat ground adding up to a hill.
    @Test func flatGroundIsFlat() {
        var climb = ClimbTracker()
        feed(&climb, from: t0, seconds: 3600) { $0.isMultiple(of: 2) ? 1.5 : -1.5 }
        #expect(climb.climbed == 0)
    }

    // catches: descents subtracted from the climb, a second hill lost, or
    // small rises never counted.
    @Test func onlyRisesCount() {
        var climb = ClimbTracker()
        var now = t0
        for altitude in [0.0, 10, 20, 5, 0, 15, 18] { now = feed(&climb, from: now, seconds: 20) { _ in altitude } }
        #expect(abs(climb.climbed - 38) < 2)
    }

    // catches: a threshold raised until a footbridge no longer counts.
    @Test func aSmallRiseCounts() {
        var climb = ClimbTracker()
        let foot = feed(&climb, from: t0, seconds: 20) { _ in 0 }
        feed(&climb, from: foot, seconds: 20) { _ in 3 }
        #expect(climb.climbed > 2)
    }

    // catches: the top of every hill lost, which read twenty 5 m hills as 82 m.
    @Test func rollingGroundAddsUp() {
        var climb = ClimbTracker()
        var now = t0
        for _ in 0..<20 {
            now = feed(&climb, from: now, seconds: 50) { Double($0) * 0.1 }
            now = feed(&climb, from: now, seconds: 50) { 5 - Double($0) * 0.1 }
        }
        #expect((90...100).contains(climb.climbed))
    }

    /// The slow waver of air pressure on flat ground, within a metre.
    private func waver(_ second: Int) -> Double { 0.9 * sin(Double(second) * 2 * .pi / 70) }

    // catches: pressure drift counted as climbing on a flat run, from the
    // start or once a real rise has been counted, with stops on the way.
    @Test func flatGroundStaysFlatAfterAHillAndStops() {
        var flat = ClimbTracker()
        feed(&flat, from: t0, seconds: 3600, waver)
        #expect(flat.climbed == 0)

        var climb = ClimbTracker()
        var now = feed(&climb, from: t0, seconds: 60) { Double($0) * 0.05 }
        now = feed(&climb, from: now, seconds: 3600) { 3 + waver($0) }
        #expect(climb.climbed < 5)
        for _ in 0..<20 {
            climb.rebase()
            now = feed(&climb, from: now, seconds: 120) { 3 + waver($0) }
        }
        #expect(climb.climbed < 5)
    }

    // catches: a small dip on the way up ending the climb, which costs the
    // next two metres.
    @Test func aDipDoesNotEndAClimb() {
        var climb = ClimbTracker()
        var now = t0
        for altitude in [0.0, 5, 4, 6.5] { now = feed(&climb, from: now, seconds: 20) { _ in altitude } }
        #expect(abs(climb.climbed - 6.5) < 0.3)
    }

    // catches: a lift taken during a pause on a hill counted as climbing.
    @Test func aLiftDuringAPauseOnAHillIsLeftOut() {
        var climb = ClimbTracker()
        let paused = feed(&climb, from: t0, seconds: 100) { Double($0) * 0.1 }
        let before = climb.climbed
        climb.rebase()
        feed(&climb, from: paused, seconds: 60) { _ in 50 }
        #expect(climb.climbed == before)
    }

    // catches: a climb during a pause counted as part of the run, directly
    // or through the altitudes averaged from before it.
    @Test func heightGainedWhileAwayIsLeftOut() {
        var climb = ClimbTracker()
        let paused = feed(&climb, from: t0, seconds: 20) { _ in 0 }
        climb.rebase()
        feed(&climb, from: paused + 3, seconds: 20) { _ in 40 }
        #expect(climb.climbed == 0)
    }
}

@Suite struct LiveRunTests {
    private func run(goals: RunGoals? = nil) -> LiveWorkout {
        LiveWorkout(sport: .running, startedAt: t0, units: .metric, goals: goals)
    }

    // catches: the last pace staying on the screen after the runner stops.
    @Test func aCurrentReadingGoesOutOfDate() {
        var live = run()
        live.take(.speed(3), at: t0 + 20)
        live.take(.speed(4), at: t0 + 24)
        #expect(live.speed.value(at: t0 + 25) == 3.5)
        #expect(live.speed.value(at: t0 + 32) == 4)
        #expect(live.speed.value(at: t0 + 34) == nil)
    }

    // catches: the pace marker running the wrong way (speed for pace), or a
    // marker left on the track once the runner stands still.
    @Test func goalMarkers() {
        var live = run(goals: RunGoals(pace: .init(320, 340), cadence: .init(165, 175)))
        #expect(live.pacePosition(at: t0) == nil)
        live.take(.speed(1000.0 / 330), at: t0 + 1)
        live.take(.cadence(160), at: t0 + 1)
        #expect(live.pacePosition(at: t0 + 2).map { ($0 * 100).rounded() } == 50)
        #expect(live.cadencePosition(at: t0 + 2).map { $0 < 1.0 / 3 } == true)
        #expect(live.pacePosition(at: t0 + 20) == nil)
        live.take(.speed(1000.0 / 300), at: t0 + 30)
        #expect(live.pacePosition(at: t0 + 31).map { $0 < 1.0 / 3 } == true)
        live.take(.speed(0.1), at: t0 + 60)
        #expect(live.pacePosition(at: t0 + 61) == nil)
    }

    // catches: every reading of a long run kept in memory and copied with
    // each new one.
    @Test func oldReadingsAreLetGo() {
        var live = run()
        for second in 0..<3600 { live.take(.speed(3), at: t0 + Double(second)) }
        #expect(live.speed.samples.count == 10)
    }

    // catches: "141 Z3" left on screen as if live once the watch loses the
    // wrist.
    @Test func aHeartRateGoesOutOfDateWithItsZone() {
        var live = run()
        live.take(.heartRateZone(3), at: t0 + 1)
        live.take(.heartRate(141), at: t0 + 5)
        #expect(live.heartRate(at: t0 + 34) == 141)
        #expect(live.heartRateZone(at: t0 + 34) == 3)
        #expect(live.heartRate(at: t0 + 35) == nil)
        #expect(live.heartRateZone(at: t0 + 35) == nil)
    }

    // catches: a reading shown under another's label.
    @Test func eachReadingReachesItsOwnFigure() {
        var live = run()
        let readings: [WorkoutReading] = [
            .heartRate(1), .averageHeartRate(2), .heartRateZone(3), .activeEnergy(4), .distance(5),
            .speed(6), .cadence(7), .strideLength(8), .power(9),
        ]
        for reading in readings { live.take(reading, at: t0 + 1) }
        let now = t0 + 2
        #expect(live.heartRate(at: now) == 1)
        #expect(live.averageHeartRate == 2)
        #expect(live.heartRateZone(at: now) == 3)
        #expect(live.activeEnergy == 4)
        #expect(live.distance == 5)
        #expect(live.speed.value(at: now) == 6)
        #expect(live.cadence.value(at: now) == 7)
        #expect(live.strideLength.value(at: now) == 8)
        #expect(live.power.value(at: now) == 9)
    }

    // catches: paused time in the average pace or in the split.
    @Test func aPauseSlowsNothing() {
        var live = run()
        live.take(.distance(300), at: t0 + 100)
        live.pause(at: t0 + 100)
        #expect(live.averageSpeed == 3)
        live.resume(at: t0 + 500)
        live.take(.distance(1200), at: t0 + 800)
        #expect(live.averageSpeed == 3)
        #expect(live.splits.last.map { ($0 * 1000).rounded() / 1000 } == 333.333)
        #expect(live.currentSplit(at: t0 + 900).rounded() == 167)
    }

    // catches: a wild average pace from the first metres.
    @Test func noAveragePaceForTheFirstMetres() {
        var live = run()
        #expect(live.averageSpeed == nil)
        live.take(.distance(12), at: t0 + 5)
        #expect(live.averageSpeed == nil)
        live.take(.distance(60), at: t0 + 20)
        #expect(live.averageSpeed == 3)
    }

    // catches: the summary giving a pace the live screen wouldn't.
    @Test func theSummaryHasTheSameRule() {
        func summary(_ distance: Double?) -> WorkoutSummary {
            WorkoutSummary(sport: .running, duration: 20, averageHeartRate: nil, activeEnergy: nil, distance: distance)
        }
        #expect(summary(nil).averageSpeed == nil)
        #expect(summary(30).averageSpeed == nil)
        #expect(summary(60).averageSpeed == 3)
    }

    // catches: a distance sample that arrives after the pause (or the
    // resume) that followed it being given the pause's time, which lengthens
    // the split.
    @Test(arguments: [false, true]) func aLateSampleKeepsItsOwnTime(resumed: Bool) {
        var live = run()
        live.take(.distance(990), at: t0 + 297)
        live.pause(at: t0 + 320)
        if resumed { live.resume(at: t0 + 400) }
        live.take(.distance(1010), at: t0 + 303)
        #expect(live.splits.last == 300)
    }

    // catches: height change during a pause counted, whether the barometer
    // reports before or after the resume; or "0 m" shown with no barometer.
    @Test func climbIgnoresAPause() {
        var live = run()
        #expect(live.climbed == nil)
        for second in 1...20 { live.take(.altitude(0), at: t0 + Double(second)) }
        live.pause(at: t0 + 20)
        for second in 21...40 { live.take(.altitude(30), at: t0 + Double(second)) }
        live.resume(at: t0 + 40)
        for second in 41...60 { live.take(.altitude(40), at: t0 + Double(second)) }
        #expect(live.climbed == 0)
    }
}

@Suite struct RoutePointTests {
    /// Ran from 0 to 100 s, paused, ran from 200 to 300 s, ended.
    private var periods: RunningPeriods {
        var periods = RunningPeriods()
        periods.run(from: t0)
        periods.stop(at: t0 + 100)
        periods.run(from: t0 + 200)
        periods.stop(at: t0 + 300)
        return periods
    }

    // catches: a route that opens with a line from wherever the watch last
    // had a fix, takes in the walk during a pause or the way home, or loses
    // the stretch before a pause -- fixes can arrive after any of these.
    @Test(arguments: [
        (-1.0, false), (0, true), (99, true), (150, false), (200, true), (299, true), (301, false),
    ]) func aFixIsJudgedByItsOwnTime(offset: TimeInterval, belongs: Bool) {
        #expect(RoutePoint(date: t0 + offset, horizontalAccuracy: 5).belongs(to: periods) == belongs)
    }

    // catches: fixes from a pause that arrive after the resume, or from before
    // the start, let into a run still under way; or a stop dated before its
    // start crashing.
    @Test func aRunUnderWayLeavesOutItsPauses() {
        var periods = RunningPeriods()
        periods.run(from: t0)
        #expect(!RoutePoint(date: t0 - 1, horizontalAccuracy: 5).belongs(to: periods))
        periods.stop(at: t0 + 100)
        periods.run(from: t0 + 200)
        #expect(!RoutePoint(date: t0 + 150, horizontalAccuracy: 5).belongs(to: periods))
        #expect(RoutePoint(date: t0 + 99, horizontalAccuracy: 5).belongs(to: periods))
        periods.stop(at: t0 + 190)
        #expect(!RoutePoint(date: t0 + 195, horizontalAccuracy: 5).belongs(to: periods))
    }

    // catches: a route that zigzags on fixes good to a kilometre.
    @Test(arguments: [(0.0, true), (50, true), (50.1, false), (-1, false)])
    func roughFixesAreLeftOut(accuracy: Double, belongs: Bool) {
        #expect(RoutePoint(date: t0 + 10, horizontalAccuracy: accuracy).belongs(to: periods) == belongs)
    }

    // catches: no route at all until the first pause, or a repeated "running"
    // report cutting off the route's start.
    @Test func aRunUnderWayTakesFixes() {
        var periods = RunningPeriods()
        #expect(!RoutePoint(date: t0, horizontalAccuracy: 5).belongs(to: periods))
        periods.run(from: t0)
        periods.run(from: t0 + 50)
        #expect(RoutePoint(date: t0 + 10, horizontalAccuracy: 5).belongs(to: periods))
    }
}

@Suite struct RunFormatTests {
    // catches: pace per kilometre shown to someone who runs in miles, and a
    // standing runner shown an hour-long pace.
    @Test func pace() {
        #expect(WorkoutFormat.pace(metersPerSecond: 1000.0 / 331, unit: .kilometers, locale: us) == "5:31")
        #expect(WorkoutFormat.pace(metersPerSecond: 1000.0 / 331, unit: .miles, locale: us) == "8:53")
        #expect(WorkoutFormat.pace(metersPerSecond: 0.1, unit: .kilometers, locale: us) == "--")
        #expect(WorkoutFormat.pace(metersPerSecond: nil, unit: .kilometers, locale: us) == "--")
    }

    // catches: a slow jog shown as standing still.
    @Test func aSlowPaceIsStillAPace() {
        #expect(WorkoutFormat.pace(metersPerSecond: 1, unit: .kilometers, locale: us) == "16:40")
    }

    // catches: "5.00 km" five metres early, or an exact distance shown one
    // hundredth short.
    @Test func distanceRoundsDown() {
        #expect(WorkoutFormat.distance(meters: 4995, unit: .kilometers, locale: us) == "4.99")
        #expect(WorkoutFormat.distance(meters: 5000, unit: .kilometers, locale: us) == "5.00")
        #expect(WorkoutFormat.distance(meters: 4350, unit: .kilometers, locale: us) == "4.35")
        #expect(WorkoutFormat.distance(meters: 1609.344, unit: .miles, locale: us) == "1.00")
        #expect(WorkoutFormat.distance(meters: nil, unit: .miles, locale: us) == "--")
    }

    // catches: stride or climb in the wrong unit or precision.
    @Test func strideAndClimb() {
        #expect(WorkoutFormat.hundredths(1.114, locale: us) == "1.11")
        #expect(WorkoutFormat.whole(DistanceUnit.miles.climb(meters: 100), locale: us) == "328")
        #expect(DistanceUnit.kilometers.climb(meters: 100) == 100)
    }
}
