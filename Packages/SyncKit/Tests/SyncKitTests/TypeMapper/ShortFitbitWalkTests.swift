// ShortFitbitWalkTests.swift
//
// WP-113: a Fitbit walk under 10 minutes is dropped altogether (owner
// decision) -- the rule, and the mapper that applies it to new syncs.

import CoreModel
import Foundation
import GoogleHealthClient
import Testing
@testable import SyncKit

@Suite struct ShortFitbitWalkTests {
    static let start = TypeMapperFixtures.date("2026-07-01T17:00:00Z")
    static func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    static let limit = ShortFitbitWalk.minimumDuration

    // catches: the 10-minute line drifting or compared the wrong way (a
    // 10-minute walk dropped, a 9-minute one kept), or a short run, ride or
    // unclassified session dropped as if it were a walk.
    @Test func onlyAWalkShorterThanTheLimitIsDropped() {
        #expect(ShortFitbitWalk.isDropped(.walking, start: Self.start, end: Self.after(Self.limit - 1)))
        #expect(!ShortFitbitWalk.isDropped(.walking, start: Self.start, end: Self.after(Self.limit)))
        #expect(!ShortFitbitWalk.isDropped(.running, start: Self.start, end: Self.after(5 * 60)))
        #expect(!ShortFitbitWalk.isDropped(.other, start: Self.start, end: Self.after(5 * 60)))
        #expect(ShortFitbitWalk.isDropped(walking: true, start: Self.start, end: Self.after(5 * 60)))
        #expect(!ShortFitbitWalk.isDropped(walking: false, start: Self.start, end: Self.after(5 * 60)))
    }

    // catches (WP-113 review F1, F4): a watch's or another app's short walk
    // (no HealthLoom `externalID`) hidden as if HealthLoom had imported it,
    // or an import's short walk counted -- readiness, the Activities list and
    // the coach all ask this one question.
    @Test func onlyAShortWalkHealthLoomImportedIsHidden() {
        let short = Self.after(5 * 60)
        #expect(ShortFitbitWalk.isDroppedImport(externalID: "fitbit-1", walking: true, start: Self.start, end: short))
        #expect(!ShortFitbitWalk.isDroppedImport(externalID: nil, walking: true, start: Self.start, end: short))
        #expect(!ShortFitbitWalk.isDroppedImport(externalID: "fitbit-1", walking: false, start: Self.start, end: short))
        #expect(!ShortFitbitWalk.isDroppedImport(externalID: "fitbit-1", walking: true, start: Self.start, end: Self.after(Self.limit)))
    }

    // catches: a stored session classified apart from the mapper -- a
    // walking variant (treadmill, Nordic) kept, or an unknown type dropped.
    @Test func aStoredSessionIsClassifiedByTheMappersTable() {
        let short = Self.after(5 * 60)
        for walk in ["WALKING", "TREADMILL_WALK", "NORDIC_WALKING"] {
            #expect(ShortFitbitWalk.isDropped(googleExerciseType: walk, start: Self.start, end: short))
        }
        #expect(!ShortFitbitWalk.isDropped(googleExerciseType: "RUNNING", start: Self.start, end: short))
        #expect(!ShortFitbitWalk.isDropped(googleExerciseType: "HIKING", start: Self.start, end: short))
        #expect(!ShortFitbitWalk.isDropped(googleExerciseType: nil, start: Self.start, end: short))
    }

    // catches: a short Fitbit walk written to Apple Health as a workout, or
    // reported as skipped (bad data) rather than empty; a walk at the limit
    // or a short run dropped with it.
    @Test func theMapperDropsAShortWalkAsEmpty() {
        let shortWalk = TypeMapperFixtures.exercisePoint(start: Self.start, end: Self.after(9 * 60), wireActivityType: "WALKING")
        let fullWalk = TypeMapperFixtures.exercisePoint(start: Self.start, end: Self.after(Self.limit), wireActivityType: "WALKING")
        let shortRun = TypeMapperFixtures.exercisePoint(start: Self.start, end: Self.after(5 * 60), wireActivityType: "RUNNING")
        #expect(TypeMapper.decide(shortWalk) == .empty)
        guard case .workout = TypeMapper.decide(fullWalk) else {
            Issue.record("a walk at the limit should be kept")
            return
        }
        guard case .workout = TypeMapper.decide(shortRun) else {
            Issue.record("a short run should be kept")
            return
        }
    }
}
