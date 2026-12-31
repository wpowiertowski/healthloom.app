// JumpTests.swift (WP-174)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// The recorded kite session (Recordings/README.md).
nonisolated private enum Recording {
    /// Readings a second: 50 were asked for.
    static let rate = 50.232
    /// When the first came.
    static let start = 0.11

    static func values(_ name: String) throws -> [Double] {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "i16", subdirectory: "Recordings"))
        let data = try Data(contentsOf: url)
        return stride(from: 0, to: data.count - 1, by: 2).map {
            Double(Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8)) / 100
        }
    }
}

nonisolated private func jumps(in upward: [Double], rate: Double = 50, from start: TimeInterval = 0) -> [JumpCandidate] {
    var detector = JumpDetector()
    return upward.enumerated().flatMap { detector.add(at: start + Double($0) / rate, upward: $1) }
}

/// Upward for 0.3 s, changing the speed by so many m/s.
nonisolated private func push(_ change: Double, rate: Double = 50) -> [Double] {
    let count = Int(0.3 * rate)
    return (0..<count).map { change / (0.3 * 2 / .pi) * sin(.pi * Double($0) / Double(count)) }
}

/// Made-up motion on still water: a pull, a float of 2 m/s² under the kite, with a
/// tug in it if there is one, and the landing that brings the fall to rest.
nonisolated private func jump(float seconds: [Double], tug: Double = 0, rate: Double = 50) -> [Double] {
    let still = [Double](repeating: 0, count: Int(10 * rate))
    let fall = 2 * seconds.reduce(0, +) - tug
    let floats = seconds.map { [Double](repeating: -2, count: Int($0 * rate)) }
    return still + push(fall / 2, rate: rate) + Array(floats.joined(separator: push(tug, rate: rate)))
        + push(fall / 2, rate: rate) + still
}

@Suite nonisolated struct JumpDetectorTests {
    // catches: a real jump missed or cut short at a tug in mid-air (13:52), a
    // wave or the walk ashore counted, a jump counted twice.
    @Test func theRecordedSession() throws {
        let found = jumps(in: try Recording.values("kite-upward"), rate: Recording.rate, from: Recording.start)
        // Seconds into the workout.
        let expected = [
            485.7, 511.5, 645.3, 728.2, 742.1, 832.1, 936.0, 955.4, 1044.3, 1164.8, 1188.1, 1211.9,
            1329.0, 1353.6, 1472.6, 1496.3, 1523.9, 1603.4, 1626.0, 1717.5, 1740.4, 1760.7, 1787.7, 1909.7,
        ]
        // Metres: too low where the rider was still falling after a tug.
        let heights = [
            4.1, 3.2, 4.4, 4.1, 3.4, 4.2, 4.2, 4.2, 5.5, 3.2, 4.4, 4.1, 3.8, 3.7, 5.6, 3.8, 3.6, 3.5, 5.4, 4.4, 4.8, 3.6, 4.4, 2.5,
        ]
        #expect(found.count == expected.count)
        for (jump, (second, height)) in zip(found, zip(expected, heights)) {
            #expect(abs(jump.takeOff - second) < 0.3)
            #expect(abs(jump.height - height) < 0.2, "\(second)")
        }
        let highest = try #require(found.max { $0.height < $1.height })
        #expect(abs(highest.takeOff - 1472.6) < 0.3)
        #expect(abs(highest.height - 5.6) < 0.1)
        #expect(abs(highest.airTime - 4.4) < 0.1)
        #expect(found.allSatisfy { (2.5...4.7).contains($0.airTime) })
        // Clear of the threshold: a decision, not a toss-up.
        #expect(found.allSatisfy { $0.score > 0.75 })
    }

    // catches: readings lost now and then costing most of the jumps: here a
    // fifth of a second, every three.
    @Test func dropOutsAreBridged() throws {
        var detector = JumpDetector()
        var count = 0
        for (index, value) in try Recording.values("kite-upward").enumerated() where index % 150 >= 10 {
            count += detector.add(at: Recording.start + Double(index) / Recording.rate, upward: value).count
        }
        #expect((18...24).contains(count))
    }

    // catches: a crash, or a foil's glide, counted. The owner's session had
    // no jumps and plenty of crashes.
    @Test(arguments: ["foil-upward-1", "foil-upward-2"]) func crashesAreNoJumps(name: String) throws {
        #expect(jumps(in: try Recording.values(name), rate: Recording.rate).isEmpty)
    }

    // catches: a height that isn't the physics' own (g·t²/8), or a
    // time in the air off by the pull or the landing.
    @Test func heightAndAirTime() throws {
        let found = jumps(in: jump(float: [3.5]))
        let only = try #require(found.first)
        #expect(found.count == 1)
        // 2 m/s² for 3.5 s is 3.1 m, and some more during the pull and the landing.
        #expect((3.1...4.2).contains(only.height))
        #expect((3.5...3.9).contains(only.airTime))
    }

    // catches: the 2 m limit gone, or a hop let through by its other marks.
    @Test func aLowHopIsNoJump() {
        #expect(jumps(in: jump(float: [2.2])).isEmpty)
        #expect(!jumps(in: jump(float: [3.5])).isEmpty)
    }

    // catches: a tug in mid-air taken for the landing because the real one
    // wasn't over yet when the detector looked, which it does once a second.
    @Test func aTugIsNotTheLanding() throws {
        let motion = jump(float: [3, 2.6], tug: 3)
        for late in 0..<10 {
            let found = jumps(in: Array(motion.dropFirst(late * 5)))
            #expect(found.count == 1)
            let only = try #require(found.first)
            #expect(abs(only.height - 5.1) < 0.2, "\(late)")
            #expect(abs(only.airTime - 6) < 0.2, "\(late)")
        }
    }

    // catches: what was before a silence joined to what came after it, a
    // short drop-out costing the jump, or the detector stuck after a clock that went back.
    @Test func silence() {
        let motion = jump(float: [4.5])
        /// The jumps with that many readings lost in mid-air.
        func found(without lost: Int) -> Int {
            var detector = JumpDetector()
            var count = 0
            for (index, value) in motion.enumerated() where !(600..<600 + lost).contains(index) {
                count += detector.add(at: Double(index) / 50, upward: value).count
            }
            return count
        }
        #expect(found(without: 0) == 1)
        #expect(found(without: 8) == 1)
        #expect(found(without: 15) == 0)

        var detector = JumpDetector()
        var count = 0
        for start in [1000.0, 0] {
            for (index, value) in motion.enumerated() { count += detector.add(at: start + Double(index) / 50, upward: value).count }
        }
        #expect(count == 2)
    }
}

@Suite struct JumpLogTests {
    private func fix(_ second: Double, speed: Double, north: Double = 0) -> GPSFix {
        GPSFix(date: t0 + second, latitude: 20 + north / 111_195, longitude: -70, horizontalAccuracy: 5, speed: speed, speedAccuracy: 0.5)
    }

    private func proposed(at second: Double = 100, air: Double = 3, score: Double = 0.9) -> WorkoutReading {
        .jump(DatedJump(JumpCandidate(takeOff: second, landing: second + air, height: 4, score: score), clockStart: t0))
    }

    private func session(speed: Double?) -> LiveWorkout {
        var live = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
        guard let speed else { return live }
        for second in 90...106 { live.take(.fix(fix(Double(second), speed: speed, north: Double(second) * speed)), at: t0 + Double(second)) }
        return live
    }

    // catches: hopping about on the beach counted, or GPS lost, now or a
    // while ago, costing the jump.
    @Test func onlyWhileRiding() throws {
        for (speed, expected) in [(8.0, 1), (4.5, 1), (3.9, 0), (0.5, 0), (nil, 1)] as [(Double?, Int)] {
            var live = session(speed: speed)
            live.take(proposed(), at: t0 + 107)
            #expect(live.jumps?.count == expected, "\(String(describing: speed))")
        }
        var lost = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
        lost.take(.fix(fix(90, speed: 0.5)), at: t0 + 90)
        lost.take(proposed(), at: t0 + 107)
        #expect(lost.jumps?.count == 1)
    }

    // catches: a recorded jump lost for the speed it was taken off at.
    @Test func theRecordedSpeedsCount() throws {
        var live = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
        let speeds = try Recording.values("kite-speed")
        // Take-offs of the first, the slowest and the last (JumpDetectorTests).
        for takeOff in [485.7, 1329.0, 1909.7] {
            for second in Int(takeOff) - 8...Int(takeOff) + 6 {
                live.take(.fix(fix(Double(second), speed: speeds[second])), at: t0 + Double(second))
            }
            live.take(proposed(at: takeOff, score: 0.78), at: t0 + takeOff + 8)
        }
        #expect(live.jumps?.count == 3)
    }

    // catches: the distance flown measured from the wrong moments, a jump
    // dated on the sensors' clock.
    @Test func whatIsKept() throws {
        var live = session(speed: 8)
        live.take(proposed(at: 100.5, air: 2.8), at: t0 + 107)
        let kept = try #require(live.jumps?.last)
        #expect(abs((kept.distance ?? 0) - 22.4) < 0.1)
        #expect(abs(kept.start - 100.5) < 0.001)
        #expect(live.jumps?.highest == 4)
        #expect(live.summary(at: t0 + 110).jumps?.count == 1)

        var blind = session(speed: nil)
        blind.take(proposed(), at: t0 + 107)
        #expect(blind.jumps?.last?.distance == nil)
        #expect(LiveWorkout(.running, startedAt: t0, units: .metric).jumps == nil)
    }

    // catches: a wrong fix, or none for a while, made into a distance.
    @Test func noDistanceOnAGuess() {
        for (second, north) in [(103.0, 1100.0), (104, 1100), (100, 500)] {
            var live = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
            for at in 90...106 {
                live.take(.fix(fix(Double(at), speed: 8, north: Double(at) == second ? north : Double(at) * 8)), at: t0 + Double(at))
            }
            live.take(proposed(at: 100.5, air: 2.8), at: t0 + 107)
            #expect(live.jumps?.count == 1)
            #expect(live.jumps?.last?.distance == nil, "\(second)")
        }
        var gap = LiveWorkout(.kiteFoil, startedAt: t0, units: .metric)
        for at in [99, 100, 105, 106] { gap.take(.fix(fix(Double(at), speed: 8, north: Double(at) * 8)), at: t0 + Double(at)) }
        gap.take(proposed(), at: t0 + 107)
        #expect(gap.jumps?.count == 1)
        #expect(gap.jumps?.last?.distance == nil)
    }

    // catches: a jump of a paused session counted, or one from just before
    // the pause lost.
    @Test func aPauseIsNotJumped() {
        var live = session(speed: 8)
        live.pause(at: t0 + 104)
        live.take(proposed(), at: t0 + 107)
        #expect(live.jumps?.count == 1)
        live.take(proposed(at: 102), at: t0 + 109)
        live.take(proposed(at: 105), at: t0 + 112)
        #expect(live.jumps?.count == 1)
    }
}
