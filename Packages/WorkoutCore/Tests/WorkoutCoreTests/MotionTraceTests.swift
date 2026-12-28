// MotionTraceTests.swift
//
// A motion recording read back as a reader would, from the layout
// written in MotionTrace.swift.

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

@Suite struct MotionTraceTests {
    /// Reads little-endian values in order, wherever they are aligned.
    private struct Reader {
        let data: Data
        var offset = 0

        mutating func integer<Value: FixedWidthInteger>(_ type: Value.Type = Value.self) -> Value {
            let size = MemoryLayout<Value>.size
            var value = Value.zero
            for index in 0..<size { value |= Value(truncatingIfNeeded: UInt64(data[data.startIndex + offset + index]) << (8 * index)) }
            offset += size
            return value
        }
        mutating func double() -> Double { Double(bitPattern: integer()) }
        mutating func single() -> Double { Double(Float32(bitPattern: integer())) }
        mutating func singles(_ count: Int) -> [Double] { (0..<count).map { _ in single() } }
    }

    private let start = Date(timeIntervalSince1970: 1_798_300_000.25)

    // catches: a field written in another order, size or precision than the
    // layout says, which would only show once a session can't be repeated.
    @Test func aRecordingReadsBackAsWritten() {
        let samples = (0..<200).map { index in
            MotionTrace.Motion(
                time: 86_400.5 + Double(index) / 200, attitude: SIMD4(0.1, 0.2, 0.3, 0.9),
                acceleration: SIMD3(Double(index) / 100, -8.5, 0.25), rotation: SIMD3(1, 2, 3)
            )
        }
        var data = MotionTrace.header(workoutStart: start)
        data.append(MotionTrace.chunk(samples, receivedAt: start + 1))
        data.append(MotionTrace.chunk(pressure: 101.325, relativeAltitude: -1.5, time: 86_401, receivedAt: start + 2))
        data.append(MotionTrace.chunk(MotionTrace.Location(
            date: start + 3, latitude: 36.0131, longitude: -5.6123, altitude: 2, ellipsoidalAltitude: 45,
            horizontalAccuracy: 3, verticalAccuracy: 4, speedAccuracy: 0.5, courseAccuracy: 8, speed: 9.5, course: 270
        )))
        data.append(MotionTrace.chunk(absoluteAltitude: 1.5, accuracy: 2, precision: 0.25, time: 86_403, receivedAt: start + 4))
        data.append(MotionTrace.chunk(clocksAt: start + 5, awake: 86_405, sinceStartUp: 90_000))
        data.append(MotionTrace.chunk(note: "fast sensor: quiet", at: start + 6))

        var reader = Reader(data: data, offset: 4)
        #expect(data.prefix(4) == Data("HLMT".utf8))
        #expect(reader.integer(UInt16.self) == MotionTrace.version)
        #expect(reader.double() == start.timeIntervalSince1970)

        #expect(reader.integer(UInt8.self) == 1)
        #expect(reader.integer(UInt32.self) == 16 + 200 * 44)
        #expect(reader.double() == (start + 1).timeIntervalSince1970)
        #expect(reader.double() == 86_400.5)
        for index in 0..<200 {
            let sample = reader.singles(11)
            #expect(abs(sample[0] - Double(index) / 200) < 1e-6)
            #expect(sample[1...4].map { ($0 * 10).rounded() } == [1, 2, 3, 9])
            #expect(abs(sample[5] - Double(index) / 100) < 1e-6)
            #expect(Array(sample[6...]) == [-8.5, 0.25, 1, 2, 3])
        }

        #expect(reader.integer(UInt8.self) == 2)
        #expect(reader.integer(UInt32.self) == 24)
        #expect(reader.double() == (start + 2).timeIntervalSince1970)
        #expect(reader.double() == 86_401)
        // A metre of height is about 0.012 kPa.
        #expect(abs(reader.single() - 101.325) < 0.0001)
        #expect(reader.single() == -1.5)

        #expect(reader.integer(UInt8.self) == 3)
        #expect(reader.integer(UInt32.self) == 56)
        #expect(reader.double() == (start + 3).timeIntervalSince1970)
        #expect([reader.double(), reader.double()] == [36.0131, -5.6123])
        #expect(reader.singles(8) == [2, 45, 3, 4, 0.5, 8, 9.5, 270])

        #expect(reader.integer(UInt8.self) == 4)
        #expect(reader.integer(UInt32.self) == 28)
        #expect([reader.double(), reader.double()] == [(start + 4).timeIntervalSince1970, 86_403])
        #expect(reader.singles(3) == [1.5, 2, 0.25])

        #expect(reader.integer(UInt8.self) == 5)
        #expect(reader.integer(UInt32.self) == 24)
        #expect([reader.double(), reader.double(), reader.double()] == [(start + 5).timeIntervalSince1970, 86_405, 90_000])

        #expect(reader.integer(UInt8.self) == 6)
        #expect(reader.integer(UInt32.self) == 8 + 18)
        #expect(reader.double() == (start + 6).timeIntervalSince1970)
        #expect(data.dropFirst(reader.offset).prefix(18) == Data("fast sensor: quiet".utf8))
        reader.offset += 18
        #expect(reader.offset == data.count)
    }

    // catches: an empty batch written as a chunk no reader expects.
    @Test func anEmptyBatchWritesNothing() {
        #expect(MotionTrace.chunk([], receivedAt: start).isEmpty)
    }

    // catches: a run or swim recorded, or the kite session not.
    @Test func onlyAKiteSessionHasOne() {
        #expect(WorkoutPlan.kiteFoil.hasMotionTrace)
        for plan in [WorkoutPlan.running, .strength, .poolSwim(PoolSwim(poolLength: 25, target: nil))] {
            #expect(!plan.hasMotionTrace)
        }
    }
}
