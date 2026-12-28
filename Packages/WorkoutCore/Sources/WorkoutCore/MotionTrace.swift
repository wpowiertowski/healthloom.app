// MotionTrace.swift
//
// The raw recording of a kite session, to find out from it how jumps can be
// counted and measured (`motion-recording` branch only). Written as it comes in, in chunks, so a file
// cut short is good up to its last whole chunk.
//
// Little-endian throughout. Header: "HLMT", version (UInt16), workout start
// (Float64, Unix seconds). Then chunks, each a kind (UInt8) and a byte count
// (UInt32), so a reader can skip a kind it doesn't know:
//
//   1 motion    received (Float64, Unix), first sample (Float64, sensor
//               clock), then per sample 11 Float32: seconds since the first;
//               attitude quaternion x, y, z, w; acceleration without gravity
//               x, y, z in g; rotation x, y, z in rad/s
//   2 pressure  received (Float64, Unix), sensor clock (Float64), kPa and
//               relative altitude in m (Float32)
//   3 location  its time (Float64, Unix), latitude and longitude (Float64),
//               altitude above sea level and above the ellipsoid,
//               horizontal, vertical, speed and course accuracy, speed and
//               course (Float32; an accuracy is negative where Core Location
//               has no value)
//   4 altitude  received (Float64, Unix), sensor clock (Float64), metres above
//               sea level, accuracy and precision (Float32)
//
//   5 clocks    the wall clock (Float64, Unix), and at that moment the seconds
//               since start-up without and with the time asleep (Float64)
//   6 note      the wall clock (Float64, Unix), then UTF-8: which sensors were
//               started, and what they answered
//
// Which clock a sensor's readings carry isn't documented for all of them, so
// the reader works it out from `received`, then places them by the clocks.

import Foundation

nonisolated public enum MotionTrace {
    public static let version: UInt16 = 1

    public struct Motion: Equatable, Sendable {
        /// Seconds on the sensor clock.
        public let time: TimeInterval
        /// x, y, z, w.
        public let attitude: SIMD4<Double>
        /// In g, without gravity.
        public let acceleration: SIMD3<Double>
        /// Radians per second.
        public let rotation: SIMD3<Double>

        public init(time: TimeInterval, attitude: SIMD4<Double>, acceleration: SIMD3<Double>, rotation: SIMD3<Double>) {
            self.time = time
            self.attitude = attitude
            self.acceleration = acceleration
            self.rotation = rotation
        }
    }

    public struct Location: Equatable, Sendable {
        public let date: Date
        public let latitude, longitude: Double
        public let altitude, ellipsoidalAltitude, horizontalAccuracy, verticalAccuracy, speedAccuracy, courseAccuracy, speed, course: Double

        public init(
            date: Date, latitude: Double, longitude: Double, altitude: Double, ellipsoidalAltitude: Double,
            horizontalAccuracy: Double, verticalAccuracy: Double, speedAccuracy: Double, courseAccuracy: Double,
            speed: Double, course: Double
        ) {
            self.date = date
            self.latitude = latitude
            self.longitude = longitude
            self.altitude = altitude
            self.ellipsoidalAltitude = ellipsoidalAltitude
            self.horizontalAccuracy = horizontalAccuracy
            self.verticalAccuracy = verticalAccuracy
            self.speedAccuracy = speedAccuracy
            self.courseAccuracy = courseAccuracy
            self.speed = speed
            self.course = course
        }
    }

    public static func header(workoutStart: Date) -> Data {
        var data = Data("HLMT".utf8)
        data.append(littleEndian: version)
        data.append(workoutStart.timeIntervalSince1970)
        return data
    }

    /// Empty for no samples.
    public static func chunk(_ samples: [Motion], receivedAt date: Date) -> Data {
        guard let first = samples.first else { return Data() }
        var body = Data(capacity: 16 + samples.count * 44)
        body.append(date.timeIntervalSince1970)
        body.append(first.time)
        for sample in samples {
            body.append(single: sample.time - first.time)
            for index in 0..<4 { body.append(single: sample.attitude[index]) }
            for index in 0..<3 { body.append(single: sample.acceleration[index]) }
            for index in 0..<3 { body.append(single: sample.rotation[index]) }
        }
        return chunk(kind: 1, body)
    }

    public static func chunk(pressure: Double, relativeAltitude: Double, time: TimeInterval, receivedAt date: Date) -> Data {
        var body = Data()
        body.append(date.timeIntervalSince1970)
        body.append(time)
        body.append(single: pressure)
        body.append(single: relativeAltitude)
        return chunk(kind: 2, body)
    }

    public static func chunk(
        absoluteAltitude: Double, accuracy: Double, precision: Double, time: TimeInterval, receivedAt date: Date
    ) -> Data {
        var body = Data()
        body.append(date.timeIntervalSince1970)
        body.append(time)
        for value in [absoluteAltitude, accuracy, precision] { body.append(single: value) }
        return chunk(kind: 4, body)
    }

    public static func chunk(_ location: Location) -> Data {
        var body = Data()
        body.append(location.date.timeIntervalSince1970)
        body.append(location.latitude)
        body.append(location.longitude)
        for value in [
            location.altitude, location.ellipsoidalAltitude, location.horizontalAccuracy, location.verticalAccuracy,
            location.speedAccuracy, location.courseAccuracy, location.speed, location.course,
        ] { body.append(single: value) }
        return chunk(kind: 3, body)
    }

    public static func chunk(clocksAt date: Date, awake: TimeInterval, sinceStartUp: TimeInterval) -> Data {
        var body = Data()
        for value in [date.timeIntervalSince1970, awake, sinceStartUp] { body.append(value) }
        return chunk(kind: 5, body)
    }

    public static func chunk(note: String, at date: Date) -> Data {
        var body = Data()
        body.append(date.timeIntervalSince1970)
        body.append(contentsOf: note.utf8)
        return chunk(kind: 6, body)
    }

    private static func chunk(kind: UInt8, _ body: Data) -> Data {
        var data = Data([kind])
        data.append(littleEndian: UInt32(body.count))
        data.append(body)
        return data
    }
}

nonisolated private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
    mutating func append(_ value: Double) { append(littleEndian: value.bitPattern) }
    mutating func append(single value: Double) { append(littleEndian: Float32(value).bitPattern) }
}
