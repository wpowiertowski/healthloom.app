// MotionTraceFileTests.swift
//
// A motion recording's name.

import Foundation
import Testing
@testable import CoreModel

@Suite struct MotionTraceFileTests {
    // catches: a recording that can't be matched to its workout again, or
    // another file taken for one.
    @Test func theNameCarriesTheWorkoutsStart() throws {
        let start = Date(timeIntervalSince1970: 1_798_300_000.1234)
        let url = URL(filePath: "/x").appending(path: MotionTraceFile.name(forWorkoutStarting: start, part: 12))
        #expect(abs(try #require(MotionTraceFile.workoutStart(of: url)).timeIntervalSince(start)) < 0.001)
        for other in ["motion-12-01.hlmotion.recording", "motion-12.hlmotion", "motion--01.hlmotion", "12-01.hlmotion", "motion-12-01.json"] {
            #expect(MotionTraceFile.workoutStart(of: URL(filePath: "/x/\(other)")) == nil, "\(other)")
        }
    }
}
