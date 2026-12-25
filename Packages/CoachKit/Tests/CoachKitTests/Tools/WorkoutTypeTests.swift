// WorkoutTypeTests.swift
//
// WP-108 review R2-N3: the one type check the workout tools and the app
// share, tested where it lives (the app's CoachWorkoutTextTests cover
// matching against real titles through its forwarders).

import Testing
@testable import CoachKit

@Suite("WorkoutType")
struct WorkoutTypeTests {
    // catches: a type naming nothing ("all", "my workouts", blank) passed on
    // as one -- clamped to six and listed as a kind -- or a named type
    // dropped, or passed on with its blanks.
    @Test func onlyATypeThatNamesAKindIsPassedOn() {
        #expect(WorkoutType.named(" Run ") == "Run")
        #expect(WorkoutType.named("Strength Training") == "Strength Training")
        for nothing in [nil, "", "  ", "all", "All workouts", "my workouts", "!!"] {
            #expect(WorkoutType.named(nothing) == nil, "\(String(describing: nothing))")
        }
    }

    // catches: the context's "Cycling" never finding a Ride, or "Strength
    // Training" finding Core Training.
    @Test func matchingFoldsSynonymsAndNeedsEveryWord() {
        #expect(WorkoutType.matches(title: "Ride", words: WorkoutType.words("Cycling") ?? []))
        #expect(!WorkoutType.matches(title: "Core Training", words: WorkoutType.words("Strength Training") ?? []))
    }

    // catches (WP-164): "how was my kite session" finding nothing, or every
    // workout.
    @Test(arguments: ["kite", "kiting", "foil", "kite surfing", "foiling", "Kitesurfing", "surfing", "kiteboarding", "wingfoiling", "hydrofoil"])
    func kiteAndFoilAreFound(type: String) throws {
        let words = try #require(WorkoutType.words(type))
        #expect(WorkoutType.matches(title: "Kite / Foil", words: words))
        #expect(WorkoutType.matches(title: "Surfing", words: words))
        #expect(!WorkoutType.matches(title: "Swim", words: words))
    }
}
