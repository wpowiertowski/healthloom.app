// StrengthTests.swift (WP-158)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Suite struct SetLogTests {
    // catches: reps carried into the next set, or a set's reps lost.
    @Test func finishingASetStartsTheNextAtZero() {
        var log = SetLog()
        for _ in 0..<8 { log.countRep() }
        log.finishSet(at: 60)
        #expect(log.reps == 0)
        #expect(log.setCount == 1)
        for _ in 0..<6 { log.countRep() }
        #expect(log.totalReps == 14)
        log.finishSet(at: 180)
        #expect(log.sets == StrengthSets(reps: [8, 6]))
    }

    // catches: the last set lost because the workout was ended without a tap
    // on Sets, or an empty one added when it wasn't.
    @Test func theSetUnderWayIsSaved() {
        var log = SetLog()
        #expect(log.sets == nil)
        log.countRep()
        #expect(log.sets == StrengthSets(reps: [1]))
        log.finishSet(at: 10)
        #expect(log.sets == StrengthSets(reps: [1]))
    }

    // catches: sets impossible to count without counting reps.
    @Test func setsCountWithoutReps() {
        var log = SetLog()
        log.finishSet(at: 10)
        log.finishSet(at: 20)
        #expect(log.sets == StrengthSets(reps: [0, 0]))
    }

    // catches: a mis-tap that can't be taken back, or taking back too much.
    @Test func misTapsAreTakenBack() {
        var log = SetLog()
        log.uncountRep()
        log.reopenSet()
        #expect(log == SetLog())
        for _ in 0..<8 { log.countRep() }
        log.finishSet(at: 60)
        log.countRep()
        log.uncountRep()
        #expect(log.reps == 0)
        log.reopenSet()
        #expect(log.reps == 8)
        #expect(log.setCount == 0)
        #expect(log.rest(at: 90) == nil)
    }

    // catches: the rest timer gone after a second tap on Sets is taken back.
    @Test func takingBackAnEmptySetGoesOnResting() {
        var log = SetLog()
        for _ in 0..<8 { log.countRep() }
        log.finishSet(at: 60)
        log.finishSet(at: 65)
        #expect(log.rest(at: 90) == 25)
        log.reopenSet()
        #expect(log.sets == StrengthSets(reps: [8]))
        #expect(log.rest(at: 90) == 30)
    }

    // catches: a rep counted after a mistaken tap on Sets lost when the tap
    // is taken back.
    @Test func takingBackASetKeepsRepsCountedSince() {
        var log = SetLog()
        for _ in 0..<8 { log.countRep() }
        log.finishSet(at: 60)
        log.countRep()
        log.reopenSet()
        #expect(log.reps == 9)
    }

    // catches: rest shown before any set or while lifting.
    @Test func restRunsBetweenSets() {
        var log = SetLog()
        #expect(log.rest(at: 30) == nil)
        log.countRep()
        log.finishSet(at: 60)
        #expect(log.rest(at: 150) == 90)
        log.countRep()
        #expect(log.rest(at: 160) == nil)
        log.finishSet(at: 200)
        #expect(log.rest(at: 215) == 15)
    }
}

@Suite(.timeLimit(.minutes(1))) struct StrengthModelTests {
    /// Reports what it is told to; stopping reports `.stopped`.
    private final class Recorder: WorkoutRecorder {
        private let events = AsyncStream.makeStream(of: WorkoutEvent.self)
        private(set) var savedSets: StrengthSets?

        func report(_ event: WorkoutEvent) { events.continuation.yield(event) }
        func start(_ sport: WorkoutSport, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> { events.stream }
        func pause() {}
        func resume() {}
        func stop() { report(.stopped(at: t0 + 600)) }
        func discard() {}
        func save(endedAt end: Date, sets: StrengthSets?) async throws(WorkoutFailure) -> WorkoutSummary {
            savedSets = sets
            return WorkoutSummary(sport: .strength, duration: 600, averageHeartRate: nil, activeEnergy: nil, distance: nil, sets: sets)
        }
    }

    private let recorder = Recorder()
    private let model: WorkoutModel

    init() {
        let recorder = recorder
        model = WorkoutModel(settings: WatchSettings(units: .metric, goals: nil)) { recorder }
    }

    private var live: LiveWorkout? {
        if case .active(let live) = model.phase { live } else { nil }
    }

    /// Starts a workout, does `body` once it is under way, and waits for it
    /// to be saved.
    private func workout(_ sport: WorkoutSport, _ body: () -> Void) async {
        let run = Task { await model.run(sport) }
        recorder.report(.running(at: t0))
        for _ in 0..<1000 where live == nil { await Task.yield() }
        #expect(live != nil)
        body()
        await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
    }

    // catches: taps that never reach the saved workout, or taps after End
    // changing it.
    @Test func whatIsTappedIsSaved() async {
        await workout(.strength) {
            for _ in 0..<3 { model.countRep() }
            model.finishSet(at: t0 + 60)
            #expect(live?.rest(at: t0 + 90) == 30)
            for _ in 0..<2 { model.countRep() }
            model.end()
            model.countRep()
            model.finishSet()
        }
        #expect(recorder.savedSets == StrengthSets(reps: [3, 2]))
    }

    // catches: a paused workout counted as rest.
    @Test func aPauseIsNotRest() async {
        let run = Task { await model.run(.strength) }
        recorder.report(.running(at: t0))
        for _ in 0..<1000 where live == nil { await Task.yield() }
        model.finishSet(at: t0 + 60)
        recorder.report(.paused(at: t0 + 100))
        for _ in 0..<1000 where live?.clock.isPaused != true { await Task.yield() }
        #expect(live?.rest(at: t0 + 400) == 40)
        model.end()
        await run.value
    }

    // catches: sets lost when the system ends the workout, not the wearer.
    @Test func setsSurviveTheSystemEndingIt() async {
        await workout(.strength) {
            model.finishSet(at: t0 + 60)
            recorder.stop()
        }
        #expect(recorder.savedSets == StrengthSets(reps: [0]))
    }

    // catches: sets counted in, and saved with, a run.
    @Test func aRunHasNoSets() async {
        await workout(.running) {
            model.countRep()
            model.finishSet()
            #expect(live?.setLog == nil)
            model.end()
        }
        #expect(recorder.savedSets == nil)
    }
}
