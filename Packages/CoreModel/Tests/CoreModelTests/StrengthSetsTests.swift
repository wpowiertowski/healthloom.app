// StrengthSetsTests.swift (WP-158)

import Foundation
import Testing
@testable import CoreModel

@Suite struct StrengthSetsTests {
    // catches: sets lost or reordered between the watch saving them and the
    // iPhone reading them, or a broken value read as fewer exercises.
    @Test func surviveTheWorkout() throws {
        for sets in [[4, 3, 5], [12]] {
            let sets = try #require(StrengthSets(sets: sets))
            #expect(StrengthSets(workoutMetadata: sets.workoutMetadata) == sets)
        }
        // The key and form in workouts already saved: changing either loses them.
        #expect(StrengthSets(sets: [4, 3])?.workoutMetadata == ["app.healthloom.strength.sets": "4,3"])
        for text in ["", "4,,3", "4,x", "4,-1", "4,0"] {
            #expect(StrengthSets(workoutMetadata: ["app.healthloom.strength.sets": text]) == nil)
        }
        #expect(StrengthSets(workoutMetadata: nil) == nil)
        #expect(StrengthSets(sets: []) == nil)
    }

    // catches: exercises and sets mixed up in what the iPhone and coach say.
    @Test func wording() {
        #expect(StrengthSets(sets: [4, 3])?.summary == "2 (4, 3 sets)")
        #expect(StrengthSets(sets: [1])?.summary == "1 (1 set)")
        #expect(StrengthSets(sets: [4, 3])?.exercises == 2)
        #expect(StrengthSets(sets: [4, 3])?.totalSets == 7)
    }
}
