// JumpDetector.swift
//
// WP-174: finds kite jumps in the wrist's upward acceleration. Worked out from
// a recorded session of 24 jumps among waves (progress.md WP-174).
//
// A kite jump is a sharp pull at the take-off, some seconds of sinking gently
// under the kite, and a landing. Waves and arm swings do one or two of these.
// None decides alone: each adds to a score. The height is the acceleration
// added up twice, between two moments when the rider moves neither up nor
// down: before the pull, and after the landing.

import Foundation

/// A stretch the motion sensors take for a jump, on the sensors' clock.
nonisolated public struct JumpCandidate: Equatable, Sendable {
    public let takeOff: TimeInterval
    public let landing: TimeInterval
    /// Metres above the water it took off from, taking the water to be as
    /// high where it landed. A landing 2 m lower makes this 1 m too much.
    public let height: Double
    /// 0...1, how much it looks like a kite jump.
    public let score: Double

    public var airTime: TimeInterval { landing - takeOff }

    public init(takeOff: TimeInterval, landing: TimeInterval, height: Double, score: Double) {
        self.takeOff = takeOff
        self.landing = landing
        self.height = height
        self.score = score
    }
}

/// Fed reading by reading; tells of a jump some seconds after its landing,
/// once a later, better landing is ruled out.
nonisolated public struct JumpDetector: Sendable {
    /// Metres; the owner's limit.
    static let lowestJump = 2.0
    /// The score it takes to be a jump.
    static let threshold = 0.6

    private static let gravity = 9.81
    /// Hz. Slower than an arm's shake, faster than a take-off.
    private static let cutoff = 3.0
    /// m/s²: a push up, against the ripple of riding.
    private static let pushStart = 1.0
    /// m/s: how much a push has to change the speed.
    private static let leastImpulse = 0.35
    /// g, at the push's peak, to be looked at as a take-off. The recorded
    /// jumps' weakest was 1.2.
    private static let leastPull = 0.8
    /// Seconds in the air.
    private static let possibleAirTime = 0.8...9.0
    /// (m/s)²: vertical speeds before and after a jump, squared and added.
    /// Both are near 0 when the take-off and landing are the right ones.
    private static let mostUnrest = 4.0
    /// m/s: still falling faster than this after a push, the rider hasn't landed.
    private static let fallAfterLanding = -1.5
    /// Seconds in which a better landing may follow: the first can be a tug in
    /// mid-air.
    private static let landingDoubt = 3.0
    /// Seconds the filter needs around what it smooths.
    private static let margin = 1.0
    /// Seconds from a landing until no better one can turn up: it may start at
    /// the last moment, has to end, and counts only once the margin is past.
    private static let settled = landingDoubt + 2 * margin
    /// Seconds kept: the longest jump and all the above.
    private static let window = 18.0
    /// Seconds without a reading that are bridged, in steps of `bridgeStep`.
    /// After a longer gap what came before is useless.
    private static let longestGap = 0.25
    private static let bridgeStep = 0.02

    private var times: [TimeInterval] = []
    private var upward: [Double] = []
    /// `upward`, filtered once, forwards.
    private var filtered: [Double] = []
    private var filter = LowPass(cutoff: cutoff)
    private var lastLook = -TimeInterval.infinity
    /// When something last came near a take-off's pull: with nothing since,
    /// there is nothing to work out.
    private var lastPull = -TimeInterval.infinity
    /// Take-offs up to here are decided.
    private var decided = -TimeInterval.infinity

    public init() {}

    /// Takes the next reading: seconds on any steady clock, and the upward
    /// acceleration in m/s² without gravity. Gives the jumps it settles.
    public mutating func add(at time: TimeInterval, upward acceleration: Double) -> [JumpCandidate] {
        if let last = times.last, !(0..<Self.longestGap).contains(time - last) {
            times.removeAll()
            upward.removeAll()
            filtered.removeAll()
            filter = LowPass(cutoff: Self.cutoff)
            // A clock that went back starts anew.
            if time < last { decided = -.infinity }
            lastLook = time
            lastPull = -.infinity
        }
        // Not a reading that is only late: one between would count for too much.
        if let last = times.last, let before = upward.last, time - last > 1.9 * Self.bridgeStep {
            let steps = ((time - last) / Self.bridgeStep).rounded()
            for step in stride(from: 1, to: steps, by: 1) {
                let share = step / steps
                store(before + (acceleration - before) * share, at: last + (time - last) * share)
            }
        }
        store(acceleration, at: time)
        // Once a second is soon enough, and cheap.
        guard time - lastLook >= 1 else { return [] }
        lastLook = time
        let first = times.firstIndex { $0 >= time - Self.window } ?? 0
        times.removeFirst(first)
        upward.removeFirst(first)
        filtered.removeFirst(first)
        return time - lastPull < Self.window ? look(upTo: time) : []
    }

    private mutating func store(_ acceleration: Double, at time: TimeInterval) {
        let value = filter.next(acceleration, step: time - (times.last ?? time))
        if value > Self.leastPull * Self.gravity / 2 { lastPull = time }
        filtered.append(value)
        times.append(time)
        upward.append(acceleration)
    }

    private mutating func look(upTo now: TimeInterval) -> [JumpCandidate] {
        guard let start = times.first, now - start > 2 * Self.margin else { return [] }
        let curve = MotionCurve(times: times, upward: upward, filtered: filtered, cutoff: Self.cutoff)
        let pushes = curve.pushes(above: Self.pushStart, impulse: Self.leastImpulse)
            .filter { times[$0.range.lowerBound] - start > Self.margin && now - times[$0.range.upperBound - 1] > Self.margin }
        var found: [JumpCandidate] = []
        for (index, push) in pushes.enumerated() {
            let takeOff = times[push.peak]
            guard takeOff > decided else { continue }
            // Too recent to have all its possible landings.
            guard now - takeOff > Self.possibleAirTime.lowerBound + Self.landingDoubt + Self.margin else { break }
            guard let jump = Self.jump(from: push, landings: pushes[(index + 1)...], on: curve) else { continue }
            guard now - jump.landing > Self.settled else { break }
            found.append(jump)
            decided = jump.landing
        }
        return found
    }

    /// The jump that starts with this push; nil if there is none.
    private static func jump(from push: MotionCurve.Push, landings: ArraySlice<MotionCurve.Push>, on curve: MotionCurve) -> JumpCandidate? {
        guard push.strength / gravity >= leastPull else { return nil }
        let times = curve.times
        let takeOff = times[push.peak]
        let start = curve.start(of: push)
        var best: (flight: MotionCurve.Flight, landing: MotionCurve.Push)?
        for landing in landings {
            let airTime = times[landing.range.lowerBound] - takeOff
            if airTime < possibleAirTime.lowerBound { continue }
            if airTime > possibleAirTime.upperBound { break }
            let flight = curve.flight(from: start, to: curve.end(of: landing))
            guard flight.unrest <= mostUnrest, flight.endSpeed >= fallAfterLanding else { continue }
            guard let current = best else {
                best = (flight, landing)
                continue
            }
            // Only for a jump clearly higher: after a true landing, riding on
            // adds little.
            if times[landing.range.lowerBound] - times[current.landing.range.lowerBound] < landingDoubt,
               flight.unrest < current.flight.unrest,
               flight.height > max(current.flight.height * 1.4, current.flight.height + 0.5) {
                best = (flight, landing)
            }
        }
        guard let best, best.flight.height >= lowestJump else { return nil }
        let landing = times[best.landing.range.lowerBound]
        guard let float = curve.float(from: takeOff + 0.3, to: landing - 0.2) else { return nil }
        let score = 0.35 * ramp(push.strength / gravity, from: leastPull, to: 1.8)
            + 0.27 * ramp(-float.mean / gravity, from: 0.08, to: 0.2)
            + 0.19 * ramp(float.deviation / gravity, from: 0.35, to: 0.15)
            + 0.19 * ramp(landing - takeOff, from: 1.2, to: 2.5)
        guard score >= threshold else { return nil }
        return JumpCandidate(takeOff: takeOff, landing: landing, height: best.flight.height, score: score)
    }

    /// 0 up to one end, 1 from the other, and in between in between.
    static func ramp(_ value: Double, from none: Double, to full: Double) -> Double {
        min(max((value - none) / (full - none), 0), 1)
    }
}

/// Upward acceleration over time, as it came and smoothed.
nonisolated private struct MotionCurve {
    /// A stretch of pushing up.
    struct Push {
        let range: Range<Int>
        let peak: Int
        /// m/s², at the peak.
        let strength: Double
    }

    struct Flight {
        /// Metres.
        let height: Double
        /// m/s upwards, before and after it.
        let startSpeed: Double
        let endSpeed: Double
        var unrest: Double { startSpeed * startSpeed + endSpeed * endSpeed }
    }

    let times: [TimeInterval]
    private let upward: [Double]
    private let smooth: [Double]
    /// Seconds from one reading to the next.
    private let step: TimeInterval

    init(times: [TimeInterval], upward: [Double], filtered: [Double], cutoff: Double) {
        self.times = times
        self.upward = upward
        let step = (times[times.count - 1] - times[0]) / Double(max(times.count - 1, 1))
        self.step = step
        // Filtered backwards as well, so nothing is shifted in time.
        var filter = LowPass(cutoff: cutoff)
        var smooth = filtered
        var index = smooth.count - 1
        while index >= 0 {
            smooth[index] = filter.next(smooth[index], step: step)
            index -= 1
        }
        self.smooth = smooth
    }

    func pushes(above level: Double, impulse: Double) -> [Push] {
        var pushes: [Push] = []
        var index = 0
        while index < smooth.count {
            guard smooth[index] > level else { index += 1; continue }
            let first = index
            var peak = index
            var sum = 0.0
            while index < smooth.count, smooth[index] > level {
                if smooth[index] > smooth[peak] { peak = index }
                sum += smooth[index]
                index += 1
            }
            if sum * step > impulse { pushes.append(Push(range: first..<index, peak: peak, strength: smooth[peak])) }
        }
        return pushes
    }

    /// Where the acceleration first turned upwards.
    func start(of push: Push) -> Int {
        smooth[..<push.range.lowerBound].lastIndex { $0 <= 0 } ?? 0
    }

    /// Where it stopped being upwards.
    func end(of push: Push) -> Int {
        smooth[push.range.upperBound...].firstIndex { $0 <= 0 } ?? smooth.count
    }

    /// The way up and down between two moments at the same height.
    func flight(from start: Int, to end: Int) -> Flight {
        var speed = 0.0
        var height = 0.0
        for index in start..<end {
            speed += upward[index] * step
            height += speed * step
        }
        // The speed it must have started with to come back to that height.
        let startSpeed = -height / (Double(end - start) * step)
        let endSpeed = startSpeed + speed
        (speed, height) = (startSpeed, 0)
        var highest = 0.0
        for index in start..<end {
            speed += upward[index] * step
            height += speed * step
            if height > highest { highest = height }
        }
        return Flight(height: highest, startSpeed: startSpeed, endSpeed: endSpeed)
    }

    /// Mean and standard deviation between two times; nil when that's no time.
    func float(from start: TimeInterval, to end: TimeInterval) -> (mean: Double, deviation: Double)? {
        guard let first = times.firstIndex(where: { $0 >= start }), let last = times.lastIndex(where: { $0 < end }), last > first else { return nil }
        let values = smooth[first...last]
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return (mean, variance.squareRoot())
    }
}

/// A second-order Butterworth low-pass filter, a value at a time.
nonisolated private struct LowPass: Sendable {
    private let cutoff: Double
    private var step = 0.0
    private var gain = 1.0, a1 = 0.0, a2 = 0.0
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    private var hasStarted = false

    init(cutoff: Double) { self.cutoff = cutoff }

    /// `step`: seconds since the value before.
    mutating func next(_ x: Double, step: Double) -> Double {
        guard hasStarted else {
            // As if the first value had been there all along.
            (x1, x2, y1, y2) = (x, x, x, x)
            hasStarted = true
            return x
        }
        tune(to: step)
        let y = gain * (x + 2 * x1 + x2) - a1 * y1 - a2 * y2
        (x2, x1, y2, y1) = (x1, x, y1, y)
        return y
    }

    /// The sensor's rate isn't the one asked for, and is known from its
    /// readings; a small wobble in it changes nothing.
    private mutating func tune(to newStep: Double) {
        guard newStep > 0, abs(newStep - step) > step * 0.05 else { return }
        step = newStep
        let k = tan(.pi * cutoff * step)
        let norm = 1 / (1 + 2.0.squareRoot() * k + k * k)
        gain = k * k * norm
        a1 = 2 * (k * k - 1) * norm
        a2 = (1 - 2.0.squareRoot() * k + k * k) * norm
    }
}
