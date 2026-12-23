// RunGoalsTests.swift (WP-156)

import Foundation
import Testing
@testable import CoreModel

private let us = Locale(identifier: "en_US")

@Suite struct RunGoalsTests {
    private let both = RunGoals(pace: .init(340, 320), cadence: .init(165, 175))

    // catches: a model's slip -- hours for minutes, a cadence per leg --
    // becoming a goal the runner is judged against.
    @Test func aSlipIsNotAGoal() {
        #expect(RunGoals(pace: .init(320, 9000), cadence: nil) == nil)
        #expect(RunGoals(pace: .init(5, 6), cadence: nil) == nil)
        #expect(RunGoals(pace: nil, cadence: .init(82, 88)) == nil)
        #expect(RunGoals(pace: nil, cadence: nil) == nil)
        #expect(RunGoals(pace: .init(150, 900), cadence: .init(120, 220)) != nil)
        #expect(RunGoals(pace: .init(149, 300), cadence: nil) == nil)
        #expect(RunGoals(pace: .init(300, 901), cadence: nil) == nil)
        #expect(RunGoals(pace: nil, cadence: .init(119, 170)) == nil)
        #expect(RunGoals(pace: nil, cadence: .init(170, 221)) == nil)
        #expect(RunGoals(pace: .init(320, 340), cadence: nil) != nil)
    }

    // catches: ends given the wrong way round shown backwards, or a mile
    // pace shown as the kilometre one.
    @Test func wording() throws {
        let goals = try #require(both)
        #expect(goals.summary(unit: .kilometers, locale: us) == "pace 5:20\u{2013}5:40 /km, cadence 165\u{2013}175 steps/min")
        #expect(goals.paceRange(unit: .miles, locale: us) == "8:35\u{2013}9:07")
        let one = try #require(RunGoals(pace: nil, cadence: .init(170, 170)))
        #expect(one.summary(unit: .kilometers, locale: us) == "cadence 170 steps/min")
    }

    // catches: the marker drawn on target when it isn't, or off the track.
    @Test(arguments: [(170.0, 0.5), (165.0, 1.0 / 3), (175.0, 2.0 / 3), (100.0, 0.0), (260.0, 1.0)])
    func markerPosition(cadence: Double, position: Double) {
        #expect(abs(RunGoals.Band(165, 175).position(of: cadence) - position) < 0.0001)
    }

    // catches: a single-figure goal dividing by zero.
    @Test func aGoalWithNoWidthStillHasSides() {
        let band = RunGoals.Band(170, 170)
        #expect(band.position(of: 170) == 0.5)
        #expect(band.position(of: 172) > 0.6)
        #expect(band.position(of: 168) < 0.4)
    }

    // catches: goals lost, or half read, between the watch saving them with
    // a workout and the coach reading them back.
    @Test func survivesTheWorkout() throws {
        let goals = try #require(both)
        #expect(RunGoals(workoutMetadata: goals.workoutMetadata) == goals)
        let paceOnly = try #require(RunGoals(pace: .init(320, 340), cadence: nil))
        #expect(RunGoals(workoutMetadata: paceOnly.workoutMetadata) == paceOnly)
        #expect(RunGoals(workoutMetadata: ["HKIndoorWorkout": 1]) == nil)
        #expect(RunGoals(workoutMetadata: nil) == nil)
    }
}

@Suite struct WatchSettingsTests {
    // catches: units or goals lost on the way to the watch, cleared goals
    // coming back, or an unreadable message wiping what the watch has.
    @Test func reachesTheWatch() throws {
        for goals in [RunGoals(pace: .init(320, 340), cadence: .init(165, 175)), nil] {
            let sent = WatchSettings(units: .imperial, goals: goals)
            #expect(WatchSettings(applicationContext: try sent.applicationContext()) == sent)
        }
        #expect(WatchSettings(applicationContext: [:]) == nil)
        #expect(WatchSettings(applicationContext: ["settings": Data("later version".utf8)]) == nil)
    }
}
