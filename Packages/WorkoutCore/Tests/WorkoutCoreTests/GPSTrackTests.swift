// GPSTrackTests.swift (WP-164)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// A fix this far north and east of a beach at 52 degrees north, in metres.
private func fix(
    at second: Double, north: Double = 0, east: Double = 0, speed: Double = 0, accuracy: Double = 5, speedAccuracy: Double = 0.5
) -> GPSFix {
    GPSFix(
        date: t0 + second, latitude: 52 + north / 111_195, longitude: 4 + east / 111_195 / cos(52 * .pi / 180),
        horizontalAccuracy: accuracy, speed: speed, speedAccuracy: speedAccuracy
    )
}

@Suite struct GPSTrackTests {
    private func track(_ fixes: [GPSFix]) -> GPSTrack {
        var track = GPSTrack()
        for fix in fixes { track.add(fix) { _ in false } }
        return track
    }

    // catches: distance as the crow flies instead of along the way, or
    // longitude counted as if at the equator, which adds 60% here.
    @Test func distanceFollowsTheWay() {
        let out = (0...60).map { fix(at: Double($0), east: Double($0) * 10, speed: 10) }
        let back = (1...60).map { fix(at: 60 + Double($0), east: 600 - Double($0) * 10, speed: 10) }
        #expect(abs(track(out + back).distance - 1200) < 2)
    }

    // catches: metres added up while the rider floats and the fix wanders,
    // which it does by more than the accuracy it claims.
    @Test func wanderingIsNotDistance() {
        let still = (0..<1800).map { second -> GPSFix in
            let angle = Double(second) / 10
            return fix(at: Double(second), north: 15 * sin(angle), east: 15 * cos(angle * 0.7), speed: 0.2)
        }
        #expect(track(still).distance == 0)
        // Nor with the wrist mostly under water, and a fix now and then.
        #expect(track(stride(from: 0, to: still.count, by: 5).map { still[$0] }).distance == 0)
        // Without the receiver's speed, steps within the accuracy still don't count.
        let quiet = (0..<600).map { fix(at: Double($0), north: 3 * sin(Double($0)), speed: -1, accuracy: 8, speedAccuracy: -1) }
        #expect(track(quiet).distance == 0)
        let jitter = (0..<600).map { fix(at: Double($0), north: 2 * sin(Double($0)), speed: -1, accuracy: 1, speedAccuracy: -1) }
        #expect(track(jitter).distance == 0)
    }

    // catches: slow drifting lost because each second's step is too short.
    @Test func slowMovementStillCounts() {
        let drift = (0...300).map { fix(at: Double($0), north: Double($0) * 0.7, speed: 0.7) }
        #expect(abs(track(drift).distance - 210) <= 6)
    }

    // catches: a kilometre added by one wrong fix, there and back.
    @Test func aWrongFixIsLeftOut() {
        var fixes = (0...20).map { fix(at: Double($0), north: Double($0) * 10, speed: 10) }
        fixes[10] = fix(at: 10, north: 100, east: 900, speed: 10)
        #expect(abs(track(fixes).distance - 200) < 1)
    }

    // catches: a wrong fix after a long float, when the last step was so long
    // ago that two kilometres look possible, or a wrong first fix.
    @Test func aWrongFixAfterFloatingIsLeftOut() {
        for speedAccuracy in [0.5, -1] {
            var fixes = (0...120).map { fix(at: Double($0), speedAccuracy: speedAccuracy) }
            fixes[60] = fix(at: 60, east: 2000, speedAccuracy: speedAccuracy)
            #expect(track(fixes).distance == 0)
        }
        let ride = [fix(at: 0, east: 900, speed: 10)] + (1...60).map { fix(at: Double($0), north: Double($0) * 10, speed: 10) }
        #expect(abs(track(ride).distance - 580) <= 11)
    }

    // catches: no distance after the watch was under water for a while.
    @Test func aGapIsBridged() {
        let fixes = [fix(at: 0, speed: 10), fix(at: 1, north: 10, speed: 10), fix(at: 61, north: 400), fix(at: 62, north: 410, speed: 10)]
        #expect(abs(track(fixes).distance - 410) < 1)
    }

    // catches: a top speed from one jumpy fix, or from one the receiver
    // itself wasn't sure of.
    @Test func topSpeedIsKeptUp() {
        #expect(track([fix(at: 0, speed: 9), fix(at: 1, speed: 9)]).topSpeed == nil)
        let speeds: [Double] = [8, 9, 10, 25, 10, 11, 12, 11, 8]
        #expect(track(speeds.enumerated().map { fix(at: Double($0.offset), speed: $0.element) }).topSpeed == 11)
        #expect(track((0..<9).map { fix(at: Double($0), speed: 30, speedAccuracy: 3) }).topSpeed == nil)
        #expect(track((0..<9).map { fix(at: Double($0), speed: 60) }).topSpeed == nil)
        #expect(track((0..<9).map { fix(at: Double($0) * 4, speed: 12) }).topSpeed == nil)
    }

    // catches: a blank speed all session on a receiver that gives only
    // positions, or a top speed made from them.
    @Test func speedCanComeFromPositions() throws {
        let track = track((0...10).map { fix(at: Double($0), north: Double($0) * 8, speed: -1, speedAccuracy: -1) })
        let speed = try #require(track.speed.value(at: t0 + 10))
        #expect(abs(speed - 8) < 0.1)
        #expect(track.topSpeed == nil)
    }

    // catches: metres added by a fix that arrives late and out of order.
    @Test func aFixFromBeforeTheLastIsLeftOut() {
        let fixes = (0...10).map { fix(at: Double($0), north: Double($0) * 10, speed: 10) }
        #expect(abs(track(fixes + [fix(at: 3, north: 30, speed: 10), fix(at: 11, north: 110, speed: 10), fix(at: 12, north: 120, speed: 10)]).distance - 120) < 1)
    }

    // catches: speed in the wrong unit, the largest figure on the screen.
    @Test func speedIsInTheUnit() {
        let us = Locale(identifier: "en_US")
        #expect(WorkoutFormat.speed(metersPerSecond: 10, unit: .kilometers, locale: us) == "36.0")
        #expect(WorkoutFormat.speed(metersPerSecond: 10, unit: .miles, locale: us) == "22.4")
        #expect(WorkoutFormat.speed(metersPerSecond: nil, unit: .miles, locale: us) == "--")
    }

    // catches: Core Location's -1 for "no speed" shown as a speed.
    @Test func anInvalidSpeedIsNone() {
        #expect(fix(at: 0, speed: -1, speedAccuracy: -1).speed == nil)
        #expect(fix(at: 0, speed: 5, speedAccuracy: -1).speed == nil)
        #expect(fix(at: 0, speed: 0).speed == 0)
    }
}

@Suite struct LiveKiteTests {
    // catches: the walk along the beach during a pause counted, or the
    // current speed staying on screen once the fixes stop.
    @Test func aPauseIsNotRidden() {
        var live = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
        #expect(live.sport.isInWater)
        #expect(WorkoutPlan.kiteFoil.usesGPS)
        for second in 0...30 { live.take(.fix(fix(at: Double(second), north: Double(second) * 10, speed: 10)), at: t0 + Double(second)) }
        #expect(live.track?.speed.value(at: t0 + 30) == 10)
        #expect(live.track?.speed.value(at: t0 + 34) == nil)
        live.pause(at: t0 + 31)
        live.resume(at: t0 + 331)
        for second in 332...342 { live.take(.fix(fix(at: Double(second), north: 900 + Double(second) * 10, speed: 10)), at: t0 + Double(second)) }
        #expect(abs((live.distance ?? 0) - 400) < 2)
        #expect(abs((live.averageSpeed ?? 0) - 400.0 / 42) < 0.1)
        #expect(live.track?.figures?.topSpeed == 10)

        var run = LiveWorkout(.running, startedAt: t0, units: .metric)
        run.take(.fix(fix(at: 1, speed: 10)), at: t0 + 1)
        #expect(run.track == nil)
        #expect(run.distance == nil)
    }

    // catches: the distance or the jumps shown on the watch missing from what is saved.
    @Test(.timeLimit(.minutes(1))) func whatIsShownIsSaved() async {
        final class Recorder: WorkoutRecorder {
            private let events = AsyncStream.makeStream(of: WorkoutEvent.self)
            private(set) var saved: GPSFigures?
            private(set) var savedJumps: KiteJumps?
            func report(_ event: WorkoutEvent) { events.continuation.yield(event) }
            func start(_ plan: WorkoutPlan, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> { events.stream }
            func pause() {}
            func resume() {}
            func stop() { report(.stopped(at: t0 + 60)) }
            func discard() {}
            func save(endedAt end: Date, sets: StrengthSets?, gps: GPSFigures?, jumps: KiteJumps?) async throws(WorkoutFailure) -> WorkoutSummary {
                saved = gps
                savedJumps = jumps
                return WorkoutSummary(sport: .kiteFoil, duration: 60, averageHeartRate: nil, activeEnergy: nil, distance: gps?.distance, topSpeed: gps?.topSpeed)
            }
        }
        let recorder = Recorder()
        let model = WorkoutModel(settings: WatchSettings(units: .metric, goals: nil)) { recorder }
        recorder.report(.running(at: t0))
        for second in 0...30 { recorder.report(.reading(.fix(fix(at: Double(second), north: Double(second) * 10, speed: 10)), at: t0 + Double(second))) }
        let jump = JumpCandidate(takeOff: 20, landing: 23, height: 4, score: 1)
        recorder.report(.reading(.jump(DatedJump(jump, clockStart: t0)), at: t0 + 28))
        recorder.stop()
        await model.run(.kiteFoil)
        #expect(abs((recorder.saved?.distance ?? 0) - 300) < 1)
        #expect(recorder.saved?.topSpeed == 10)
        #expect(recorder.savedJumps?.jumps.map(\.height) == [4])
    }
}
