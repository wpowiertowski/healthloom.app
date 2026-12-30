// GPSTrack.swift
//
// WP-164: distance and speed from GPS fixes, for a sport whose distance
// HealthKit doesn't measure. Speed is the receiver's own (from the signals'
// Doppler shift), which is steadier than positions a second apart.

import CoreModel
import Foundation

/// One GPS fix.
nonisolated public struct GPSFix: Equatable, Sendable {
    public let date: Date
    /// Degrees.
    public let latitude: Double
    public let longitude: Double
    /// Metres, for the position.
    public let horizontalAccuracy: Double
    /// Metres per second; nil when the receiver couldn't say, or not to
    /// within `worstSpeedAccuracy`.
    public let speed: Double?

    static let worstSpeedAccuracy = 2.0

    /// As Core Location reports it, where a negative speed or accuracy means
    /// not valid.
    public init(date: Date, latitude: Double, longitude: Double, horizontalAccuracy: Double, speed: Double, speedAccuracy: Double) {
        self.date = date
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed >= 0 && (0...Self.worstSpeedAccuracy).contains(speedAccuracy) ? speed : nil
    }

    /// A place between two fixes, a fraction of the way from this one.
    func position(towards other: GPSFix, fraction: Double) -> GPSFix {
        GPSFix(
            date: date + other.date.timeIntervalSince(date) * fraction,
            latitude: latitude + (other.latitude - latitude) * fraction,
            longitude: longitude + (other.longitude - longitude) * fraction,
            horizontalAccuracy: max(horizontalAccuracy, other.horizontalAccuracy), speed: -1, speedAccuracy: -1
        )
    }

    /// Whether a rider can have got from here to a later fix.
    func canReach(_ later: GPSFix) -> Bool {
        distance(to: later) <= later.date.timeIntervalSince(date) * GPSTrack.fastestPossible
    }

    /// Metres between two fixes. Over the few hundred metres between them a
    /// flat map is exact to far less than the fixes are.
    func distance(to other: GPSFix) -> Double {
        let metersPerDegree = 111_195.0
        let north = (other.latitude - latitude) * metersPerDegree
        let east = (other.longitude - longitude) * metersPerDegree * cos((latitude + other.latitude) / 2 * .pi / 180)
        return (north * north + east * east).squareRoot()
    }
}

nonisolated public struct GPSTrack: Equatable, Sendable {
    /// Faster than anyone kites: a fix that far from the last is a wrong one,
    /// or the last was.
    static let fastestPossible = 45.0
    /// Slower than this, by the receiver's own speed, is floating.
    static let floatingSpeed = 0.5
    /// A smaller step waits for the next fix.
    static let shortestStep = 5.0
    /// Fixes come every second; past this, the watch was under water.
    static let longestGap = 3.0
    /// Fixes in a row that a top speed has to last.
    static let topSpeedFixes = 3

    /// Metres.
    public private(set) var distance = 0.0
    /// Metres per second, kept up for `topSpeedFixes`; nil before then.
    public private(set) var topSpeed: Double?
    /// Over a few seconds only: at speed, a run's ten are a long way.
    public private(set) var speed = RollingReading(window: 3)
    /// Where the distance so far ends.
    private var anchor: GPSFix?
    /// The last fix, wrong or not.
    private var previous: GPSFix?
    private var recentSpeeds: [RollingReading.Sample] = []

    init() {}

    /// Takes the next fix. After a pause the track starts again where the
    /// rider is: `isAfterPause` says whether one came since the last.
    mutating func add(_ fix: GPSFix, isAfterPause: (_ since: Date) -> Bool) {
        if let value = fix.speed, value <= Self.fastestPossible {
            speed.add(value, at: fix.date)
            // Three fixes over ten seconds, one a wave threw off, are not
            // three in a row.
            recentSpeeds.removeAll { fix.date.timeIntervalSince($0.date) > Double(Self.topSpeedFixes) + 1 }
            recentSpeeds.append(.init(date: fix.date, value: value))
            if recentSpeeds.count >= Self.topSpeedFixes {
                let kept = recentSpeeds.suffix(Self.topSpeedFixes).map(\.value).min() ?? 0
                topSpeed = max(topSpeed ?? 0, kept)
            }
        }
        defer { previous = fix }
        guard let anchor, let previous, !isAfterPause(anchor.date) else {
            self.anchor = fix
            return
        }
        guard previous.canReach(fix) else { return }
        // A position wanders by more than its accuracy says, so floating is
        // told by the receiver's speed. A possible fix out of the anchor's
        // reach means the anchor was the wrong one.
        // After a gap, only if they floated before it too: they may have
        // ridden through it and stopped.
        let isFloating = Self.isSlow(fix)
            && (fix.date.timeIntervalSince(previous.date) <= Self.longestGap || Self.isSlow(previous))
        guard !isFloating, anchor.canReach(fix) else {
            self.anchor = fix
            return
        }
        let step = anchor.distance(to: fix)
        guard step >= max(Self.shortestStep, fix.horizontalAccuracy) else { return }
        distance += step
        self.anchor = fix
        // Second best to the receiver's, and too rough for a top speed.
        if fix.speed == nil { speed.add(step / fix.date.timeIntervalSince(anchor.date), at: fix.date) }
    }

    private static func isSlow(_ fix: GPSFix) -> Bool {
        fix.speed.map { $0 < floatingSpeed } ?? false
    }

    /// What is saved with the workout; nil without a distance.
    var figures: GPSFigures? {
        distance > 0 ? GPSFigures(distance: distance, topSpeed: topSpeed) : nil
    }
}
