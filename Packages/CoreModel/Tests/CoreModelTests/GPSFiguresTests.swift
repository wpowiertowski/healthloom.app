// GPSFiguresTests.swift (WP-164)

import Foundation
import Testing
@testable import CoreModel

@Suite struct GPSFiguresTests {
    // catches: distance and top speed lost, or swapped, between the watch
    // saving them and the iPhone reading them.
    @Test func surviveTheWorkout() {
        for figures in [GPSFigures(distance: 12_400, topSpeed: 13.9), GPSFigures(distance: 800, topSpeed: nil)] {
            #expect(GPSFigures(workoutMetadata: figures.workoutMetadata) == figures)
        }
        // The keys in workouts already saved: changing either loses them.
        #expect(GPSFigures(distance: 12_400, topSpeed: 13.9).workoutMetadata
            == ["app.healthloom.gps.distance": 12_400, "app.healthloom.gps.topSpeed": 13.9])
        #expect(GPSFigures(workoutMetadata: nil) == nil)
        #expect(GPSFigures(workoutMetadata: ["app.healthloom.gps.topSpeed": 13.9]) == nil)
        #expect(GPSFigures(workoutMetadata: ["app.healthloom.gps.distance": 0.0]) == nil)
    }
}
