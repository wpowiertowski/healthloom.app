// StrengthTests.swift (WP-158)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Suite struct SetLogTests {
    /// Exercises with this many sets each, a set every minute.
    private func done(_ sets: Int...) -> SetLog {
        var log = SetLog()
        var minute = 0.0
        for (index, count) in sets.enumerated() {
            if index > 0 { log.nextExercise() }
            for _ in 0..<count {
                minute += 1
                log.countSet(at: minute * 60)
            }
        }
        return log
    }

    // catches: sets carried into the next exercise, or lost from the last.
    @Test func theNextExerciseStartsAtZero() {
        var log = done(4)
        #expect(log.exercise == 1)
        #expect(log.setCount == 4)
        log.nextExercise()
        #expect(log.exercise == 2)
        #expect(log.setCount == 0)
        log.countSet(at: 300)
        #expect(log.totalSets == 5)
        #expect(log.sets == StrengthSets(sets: [4, 1]))
    }

    // catches: an exercise nobody did saved with 0 sets, whether tapped by
    // mistake in the middle or never started at the end.
    @Test func anExerciseWithoutSetsIsNotSaved() {
        #expect(SetLog().sets == nil)
        #expect(done(4, 0, 3, 0).sets == StrengthSets(sets: [4, 3]))
        #expect(done(0, 0).sets == nil)
    }

    // catches: a mis-tap that can't be taken back, or taking back too much.
    @Test func misTapsAreTakenBack() {
        var log = SetLog()
        log.uncountSet()
        log.previousExercise()
        #expect(log == SetLog())
        log = done(4)
        log.countSet(at: 241)
        log.uncountSet()
        #expect(log == done(4))
        log.nextExercise()
        log.uncountSet()
        #expect(log.setCount == 0)
        log.previousExercise()
        #expect(log == done(4))
    }

    // catches: a set done after a mistaken tap on Exercise lost when the tap
    // is taken back.
    @Test func goingBackKeepsSetsCountedSince() {
        var log = done(3, 1)
        log.previousExercise()
        #expect(log.exercise == 1)
        #expect(log.setCount == 4)
        #expect(log.sinceLastSet(at: 250) == 10)
    }

    // catches: the timer starting only with the next exercise, stopping when
    // it starts, or left at a set that was taken back.
    @Test func theTimerRunsFromTheLastSet() {
        var log = SetLog()
        #expect(log.sinceLastSet(at: 30) == nil)
        log.countSet(at: 60)
        #expect(log.sinceLastSet(at: 150) == 90)
        log.countSet(at: 200)
        #expect(log.sinceLastSet(at: 215) == 15)
        log.nextExercise()
        #expect(log.sinceLastSet(at: 230) == 30)
        log.previousExercise()
        log.uncountSet()
        #expect(log.sinceLastSet(at: 230) == 170)
    }
}

@Suite(.timeLimit(.minutes(1))) struct StrengthModelTests {
    /// Reports what it is told to; stopping reports `.stopped`.
    private final class Recorder: WorkoutRecorder {
        private let events = AsyncStream.makeStream(of: WorkoutEvent.self)
        private(set) var savedSets: StrengthSets?

        func report(_ event: WorkoutEvent) { events.continuation.yield(event) }
        func start(_ plan: WorkoutPlan, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> { events.stream }
        func pause() {}
        func resume() {}
        func stop() { report(.stopped(at: t0 + 600)) }
        func discard() {}
        func save(endedAt end: Date, sets: StrengthSets?, gps: GPSFigures?, jumps: KiteJumps?) async throws(WorkoutFailure) -> WorkoutSummary {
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
    private func workout(_ plan: WorkoutPlan, _ body: () -> Void) async {
        let run = Task { await model.run(plan) }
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
            for _ in 0..<3 { model.countSet(at: t0 + 60) }
            #expect(live?.sinceLastSet(at: t0 + 90) == 30)
            model.nextExercise()
            for _ in 0..<2 { model.countSet() }
            model.end()
            model.countSet()
            model.nextExercise()
            model.save()
        }
        #expect(recorder.savedSets == StrengthSets(sets: [3, 2]))
    }

    // catches: a pause counted into the time since the last set.
    @Test func aPauseStopsTheTimer() async {
        let run = Task { await model.run(.strength) }
        recorder.report(.running(at: t0))
        for _ in 0..<1000 where live == nil { await Task.yield() }
        model.countSet(at: t0 + 60)
        recorder.report(.paused(at: t0 + 100))
        for _ in 0..<1000 where live?.clock.isPaused != true { await Task.yield() }
        #expect(live?.sinceLastSet(at: t0 + 400) == 40)
        model.end()
        model.save()
        await run.value
    }

    // catches: sets lost when the system ends the workout, not the wearer.
    @Test func setsSurviveTheSystemEndingIt() async {
        await workout(.strength) {
            model.countSet(at: t0 + 60)
            recorder.stop()
        }
        #expect(recorder.savedSets == StrengthSets(sets: [1]))
    }

    // catches: sets counted in, and saved with, a run.
    @Test func aRunHasNoSets() async {
        await workout(.running) {
            model.countSet()
            model.nextExercise()
            #expect(live?.setLog == nil)
            model.end()
            model.save()
        }
        #expect(recorder.savedSets == nil)
    }
}
