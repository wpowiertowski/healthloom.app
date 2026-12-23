// SwimTests.swift (WP-159)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let us = Locale(identifier: "en_US")

@Suite struct SwimProgressTests {
    /// `laps` lengths, 30 s each.
    private func swum(_ laps: Int, target: Double? = 1000, poolLength: Double = 25) -> SwimProgress {
        SwimProgress(PoolSwim(poolLength: poolLength, target: target), walls: (0..<laps).map { Double($0 + 1) * 30 })
    }

    // catches: the finish worked out from the distance swum rather than the
    // distance left, or shown without a target or before there is a pace.
    @Test func theFinishFollowsTheAverage() {
        let swim = swum(10)
        #expect(swim.distance == 250)
        #expect(swim.averageSpeed == 250.0 / 300)
        #expect(swim.remaining == 750)
        #expect(swim.finish(at: 300) == .predicted(1200))
        #expect(swum(1).finish(at: 30) == .predicted(1200))
        #expect(swum(0).finish(at: 20) == nil)
        #expect(swum(10, target: nil).finish(at: 300) == nil)
        #expect(swum(10, target: nil).remaining == nil)
    }

    // catches: a finish promised between two walls, which stands still and
    // then jumps by most of a lap at the end.
    @Test func theFinishIsAtAWall() {
        #expect(swum(3, target: 100, poolLength: 30).finish(at: 90) == .predicted(120))
        #expect(swum(3, target: 100, poolLength: 30).finish(at: 119) == .predicted(120))
        #expect(swum(4, target: 100, poolLength: 30).finish(at: 120) == .reached(120))
    }

    // catches: a target reached a lap late, or early, because a pool's lengths
    // add up to it only roughly.
    @Test(arguments: [PoolDistanceUnit.meters, .yards]) func everyPoolReachesEveryTarget(unit: PoolDistanceUnit) {
        for length in PoolSwim.poolLengths(in: unit) {
            // Exact in thirds, which every pool's length is a whole number of.
            let thirds = Int((length * 3).rounded())
            for target in PoolSwim.targets {
                let laps = (Int(target) * 3 + thirds - 1) / thirds
                let swim = PoolSwim(poolLength: length * unit.meters, target: target * unit.meters)
                #expect(swim.targetLaps == laps, "\(target) in a pool of \(length)")
            }
        }
    }

    // catches: a finish that stands still while the swimmer rests, or slides
    // during an ordinary lap.
    @Test func restingMovesTheFinishBack() {
        let swim = swum(10)
        #expect(swim.finish(at: 315) == .predicted(1200))
        #expect(swim.finish(at: 330) == .predicted(1200))
        #expect(swim.finish(at: 390) == .predicted(1260))
    }

    // catches: a rest left out of the average, promising a finish that can't
    // be met, or counted into the lap's own time.
    @Test func aRestCountsInTheAverageNotTheLap() {
        var swim = SwimProgress(PoolSwim(poolLength: 25, target: nil))
        swim.update(walls: [30, 121], lastLap: 31)
        #expect(swim.lastLap == 31)
        #expect(swim.averageSpeed == 50.0 / 121)
    }

    // catches: the finish time still moving after the target.
    @Test func theTargetIsReachedOnce() {
        #expect(swum(40).finish(at: 1300) == .reached(1200))
        #expect(swum(40).remaining == 0)
        #expect(swum(41).finish(at: 1300) == .reached(1200))
    }

    // catches: laps reported together dating the target by the last of them,
    // or laps reported again counted twice.
    @Test func lapsComeInBatches() {
        var swim = SwimProgress(PoolSwim(poolLength: 50, target: 100))
        swim.update(walls: [55, 110, 170], lastLap: 55)
        #expect(swim.finish(at: 200) == .reached(110))
        let before = swim
        swim.update(walls: [55, 110, 170], lastLap: 10)
        swim.update(walls: [55, 110], lastLap: 10)
        #expect(swim == before)
        #expect(swim.distance == 150)
    }

    // catches: a summary whose pace is slower than the live screen's, for the
    // time it took to get out and press End.
    @Test func theSummaryKeepsTheSwimsPace() {
        let swim = swum(40)
        let summary = WorkoutSummary(
            sport: .poolSwimming, duration: 1245, averageHeartRate: nil, activeEnergy: nil, distance: nil, swim: swim
        )
        #expect(summary.distance == 1000)
        #expect(summary.averageSpeed == swim.averageSpeed)
    }
}

@Suite struct LiveSwimTests {
    private func laps(_ ends: [TimeInterval]) -> [SwimLap] {
        ends.map { SwimLap(end: t0 + $0, duration: 30) }
    }

    // catches: a pause counted into the swim's pace, or laps and strokes
    // shown out of the pool.
    @Test func lapsAreTimedByTheWorkout() {
        var live = LiveWorkout(.poolSwim(PoolSwim(poolLength: 25, target: 200)), startedAt: t0, units: .metric)
        #expect(live.sport == .poolSwimming)
        live.take(.strokes(72), at: t0 + 119)
        live.take(.laps(laps([30, 60, 90, 120])), at: t0 + 120)
        live.pause(at: t0 + 120)
        live.resume(at: t0 + 300)
        #expect(live.swimFinish(at: t0 + 300) == .predicted(240))
        #expect(live.strokesPerLap == 18)
        // A lap under way isn't one yet, nor are its strokes.
        live.take(.strokes(80), at: t0 + 310)
        live.take(.laps(laps([30, 60, 90, 120])), at: t0 + 311)
        #expect(live.strokesPerLap == 18)
        live.take(.laps(laps([30, 60, 90, 120, 330, 360, 390, 420])), at: t0 + 420)
        #expect(live.swimFinish(at: t0 + 430) == .reached(240))

        var run = LiveWorkout(.running, startedAt: t0, units: .metric)
        run.take(.laps(laps([30, 60])), at: t0 + 120)
        run.take(.strokes(72), at: t0 + 120)
        #expect(run.swim == nil)
        #expect(run.strokesPerLap == nil)
    }

    // catches: laps swum before earlier pauses timed again, wrongly, with
    // every new one, so that the time the target was reached in changes.
    @Test func laterPausesLeaveEarlierLapsAlone() {
        var live = LiveWorkout(.poolSwim(PoolSwim(poolLength: 25, target: 100)), startedAt: t0, units: .metric)
        var ends: [TimeInterval] = [30, 60, 90, 120]
        live.take(.laps(laps(ends)), at: t0 + 120)
        for (pause, resume) in [(200.0, 300.0), (340, 400)] {
            live.pause(at: t0 + pause)
            live.resume(at: t0 + resume)
            ends.append(resume + 30)
            live.take(.laps(laps(ends)), at: t0 + resume + 30)
        }
        #expect(live.swimFinish(at: t0 + 440) == .reached(120))
        #expect(live.swim?.averageSpeed == 150.0 / 270)
    }

    // catches: a lap's strokes left out of the average because their report
    // came after the lap's.
    @Test func strokesMayComeAfterTheirLap() {
        var live = LiveWorkout(.poolSwim(PoolSwim(poolLength: 25, target: nil)), startedAt: t0, units: .metric)
        live.take(.laps(laps([30])), at: t0 + 30)
        #expect(live.strokesPerLap == nil)
        live.take(.strokes(18), at: t0 + 29)
        #expect(live.strokesPerLap == 18)
    }

    // catches: pace per 100 metres shown to someone who swims yards, or a
    // third-of-a-hundred pool shown as 33 or 33.333.
    @Test func formats() {
        #expect(WorkoutFormat.swimPace(metersPerSecond: 100.0 / 112, unit: .meters, locale: us) == "1:52")
        #expect(WorkoutFormat.swimPace(metersPerSecond: 91.44 / 112, unit: .yards, locale: us) == "1:52")
        #expect(WorkoutFormat.swimPace(metersPerSecond: nil, unit: .meters, locale: us) == "--")
        #expect(WorkoutFormat.poolDistance(meters: 100.0 / 3, unit: .meters, locale: us) == "33.3")
        #expect(WorkoutFormat.poolDistance(meters: 25 * 0.9144, unit: .yards, locale: us) == "25")
        #expect(WorkoutFormat.poolDistance(meters: 44 * 100.0 / 3, unit: .meters, locale: us) == "1,467")
    }
}
