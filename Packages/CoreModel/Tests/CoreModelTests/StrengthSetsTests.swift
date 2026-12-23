// StrengthSetsTests.swift (WP-158)

import Foundation
import Testing
@testable import CoreModel

@Suite struct StrengthSetsTests {
    // catches: sets lost or reordered between the watch saving them and the
    // iPhone reading them, or a broken value read as fewer sets.
    @Test func surviveTheWorkout() throws {
        for reps in [[8, 8, 6], [12], [0, 0]] {
            let sets = try #require(StrengthSets(reps: reps))
            #expect(StrengthSets(workoutMetadata: sets.workoutMetadata) == sets)
        }
        // The key and form in workouts already saved: changing either loses them.
        #expect(StrengthSets(reps: [8, 8, 6])?.workoutMetadata == ["app.healthloom.strength.reps": "8,8,6"])
        for text in ["", "8,,6", "8,x", "8,-1"] {
            #expect(StrengthSets(workoutMetadata: ["app.healthloom.strength.reps": text]) == nil)
        }
        #expect(StrengthSets(workoutMetadata: nil) == nil)
        #expect(StrengthSets(reps: []) == nil)
    }

    // catches: "0, 0 reps" for someone who only counts sets.
    @Test func wording() {
        #expect(StrengthSets(reps: [8, 8, 6])?.summary == "3 (8, 8, 6 reps)")
        #expect(StrengthSets(reps: [1])?.summary == "1 (1 rep)")
        #expect(StrengthSets(reps: [0, 0])?.summary == "2")
        #expect(StrengthSets(reps: [8, 8, 6])?.totalReps == 22)
    }
}
