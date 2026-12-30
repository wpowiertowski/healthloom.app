// WorkoutCoreTests.swift (WP-155)

import CoreModel
import Foundation
import Testing
@testable import WorkoutCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let us = Locale(identifier: "en_US")

@Suite struct WorkoutClockTests {
    // catches: paused time counted into the workout, or time before a pause
    // lost on resume.
    @Test func pausesAreLeftOut() {
        var clock = WorkoutClock(startedAt: t0)
        clock.pause(at: t0 + 60)
        #expect(clock.elapsed(at: t0 + 500) == 60)
        clock.resume(at: t0 + 500)
        #expect(clock.elapsed(at: t0 + 530) == 90)
    }

    // catches: a repeated "paused" or "running" report losing or
    // double-counting time.
    @Test func repeatedReportsChangeNothing() {
        var clock = WorkoutClock(startedAt: t0)
        clock.resume(at: t0 + 30)
        #expect(clock.elapsed(at: t0 + 60) == 60)
        clock.pause(at: t0 + 60)
        clock.pause(at: t0 + 90)
        #expect(clock.elapsed(at: t0 + 120) == 60)
    }

    // catches: a frame drawn for just before the start showing "-0:01", or a
    // reading from two pauses ago timed by the later stretch.
    @Test func neverRunsBackwards() {
        var clock = WorkoutClock(startedAt: t0)
        #expect(clock.elapsed(at: t0 - 1) == 0)
        clock.pause(at: t0 + 60)
        clock.resume(at: t0 + 100)
        clock.pause(at: t0 + 110)
        #expect(clock.elapsed(at: t0 + 50) == 50)
        #expect(clock.elapsed(at: t0 + 80) == 60)
        #expect(clock.elapsed(at: t0 + 105) == 65)
    }

    // catches: a pause dated before the start making the time negative.
    @Test func aPauseBeforeTheStartCountsNothing() {
        var clock = WorkoutClock(startedAt: t0)
        clock.pause(at: t0 - 5)
        #expect(clock.elapsed(at: t0 + 10) == 0)
    }
}

@Suite struct WorkoutFormatTests {
    // catches: the hour missing or shown as 62 minutes, and a stopwatch
    // rounding up to a second that hasn't passed.
    @Test(arguments: [(0, "0:00"), (5.9, "0:05"), (754, "12:34"), (3599.9, "59:59"), (3723, "1:02:03")])
    func elapsed(seconds: TimeInterval, expected: String) {
        #expect(WorkoutFormat.elapsed(seconds, locale: us) == expected)
    }

    // catches: VoiceOver reading a missing figure as "dash dash kilometers".
    @Test func aMissingReadingIsSpokenInWords() {
        #expect(WorkoutFormat.spoken(WorkoutFormat.noReading, unit: "kilometers") == "No reading")
        #expect(WorkoutFormat.spoken("5.00", unit: "kilometers") == "5.00 kilometers")
        #expect(WorkoutFormat.spoken("12:34", unit: nil) == "12:34")
    }

    // catches: "0" shown as a heart rate before the first reading.
    @Test func noReadingYetIsADash() {
        #expect(WorkoutFormat.whole(nil, locale: us) == "--")
        #expect(WorkoutFormat.whole(141.6, locale: us) == "142")
    }
}

/// Behaves as HealthKit does: a request takes effect only when `report`
/// says so, and stopping reports `.stopped`.
private final class FakeRecorder: WorkoutRecorder {
    let summary = WorkoutSummary(sport: .running, duration: 90, averageHeartRate: 140, activeEnergy: 20, distance: 300)
    var startFailure: WorkoutFailure?
    var saveFailure: WorkoutFailure?
    /// Whether stopping is reported at once.
    var reportsStop = true
    private(set) var requests: [String] = []
    private(set) var savedEnd: Date?
    private(set) var savedSets: StrengthSets?
    private(set) var startedWith: RunGoals?
    private let stream: AsyncStream<WorkoutEvent>
    private let continuation: AsyncStream<WorkoutEvent>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream()
    }

    func report(_ event: WorkoutEvent) { continuation.yield(event) }
    func endStream() { continuation.finish() }

    func start(_ plan: WorkoutPlan, goals: RunGoals?) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> {
        requests.append("start")
        startedWith = goals
        if let startFailure { throw startFailure }
        return stream
    }

    func pause() { requests.append("pause") }
    func resume() { requests.append("resume") }
    func stop() {
        requests.append("stop")
        if reportsStop { report(.stopped(at: t0 + 90)) }
    }

    func save(endedAt end: Date, sets: StrengthSets?, gps: GPSFigures?, jumps: KiteJumps?) async throws(WorkoutFailure) -> WorkoutSummary {
        savedEnd = end
        savedSets = sets
        if let saveFailure { throw saveFailure }
        return summary
    }

    func discard() { requests.append("discard") }
}

// The limit turns a workout that never ends into a failure, not a hung job.
@Suite(.timeLimit(.minutes(1))) struct WorkoutModelTests {
    private let recorder = FakeRecorder()
    private let goals = RunGoals(pace: .init(320, 340), cadence: .init(165, 175))
    private let model: WorkoutModel

    init() {
        let recorder = recorder
        model = WorkoutModel(settings: WatchSettings(units: .metric, goals: goals)) { recorder }
    }

    /// Lets the model take in everything reported so far.
    private func settle(until condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition(), "phase is \(model.phase)", sourceLocation: sourceLocation)
    }

    private var live: LiveWorkout? {
        if case .active(let live) = model.phase { live } else { nil }
    }

    private func startRun() async -> Task<Void, Never> {
        let run = Task { await model.run(.running) }
        recorder.report(.running(at: t0))
        await settle { live != nil }
        return run
    }

    /// Waits for the workout to end. The suite's time limit cancels only the
    /// test, so pass that on: otherwise a stuck workout hangs the run.
    private func finish(_ run: Task<Void, Never>) async {
        await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
    }

    // catches: a session that fails as it starts being saved to Apple Health
    // as an empty workout, or being left open.
    @Test func aWorkoutThatNeverRanIsNotSaved() async {
        recorder.report(.stopped(at: t0))
        await model.run(.running)
        #expect(model.phase == .failed(.couldNotStart))
        #expect(recorder.savedEnd == nil)
        #expect(recorder.requests == ["start", "discard"])
    }

    // catches: the clock pausing on the tap rather than when the system
    // paused, or the wearer's own button press being ignored.
    @Test func theClockFollowsTheSystemNotTheTap() async {
        let run = await startRun()
        model.resume() // already running: nothing to ask for
        model.pause()
        #expect(live?.clock.isPaused == false)
        recorder.report(.paused(at: t0 + 10))
        await settle { live?.clock.isPaused == true }
        model.pause() // already paused
        #expect(live?.clock.elapsed(at: t0 + 50) == 10)
        model.resume()
        recorder.report(.running(at: t0 + 60))
        await settle { live?.clock.isPaused == false }
        #expect(live?.clock.elapsed(at: t0 + 65) == 15)
        #expect(recorder.requests == ["start", "pause", "resume"])
        model.end()
        model.save()
        await finish(run)
    }

    // catches (WP-175): the two buttons doing nothing, only ever pausing, or
    // bringing back a workout that was ended.
    @Test func theTwoButtonsPauseAndResume() async {
        let run = await startRun()
        recorder.report(.pauseOrResumeRequested)
        await settle { recorder.requests.last == "pause" }
        #expect(live?.clock.isPaused == false)
        recorder.report(.paused(at: t0 + 10))
        recorder.report(.pauseOrResumeRequested)
        await settle { recorder.requests.last == "resume" }
        recorder.report(.running(at: t0 + 20))
        await settle { live?.clock.isPaused == false }
        recorder.reportsStop = false
        model.end()
        recorder.report(.pauseOrResumeRequested)
        await pass() // still waiting for an answer when the press arrives
        recorder.report(.stopped(at: t0 + 30))
        model.save()
        await finish(run)
        #expect(recorder.requests == ["start", "pause", "resume", "stop"])
    }

    // catches: a pause, or one reading arriving, wiping another off the screen.
    @Test func readingsSurviveAPause() async {
        let run = await startRun()
        recorder.report(.reading(.heartRate(141), at: t0 + 5))
        recorder.report(.reading(.activeEnergy(12), at: t0 + 6))
        recorder.report(.paused(at: t0 + 10))
        await settle { live?.clock.isPaused == true }
        #expect(live?.heartRate(at: t0 + 11) == 141)
        #expect(live?.activeEnergy == 12)
        model.end()
        model.save()
        await finish(run)
    }

    // catches: a double tap on End stopping the session twice, or the
    // workout saved with the tap's time instead of the system's.
    @Test func endingSavesOnceAtTheSystemsEnd() async {
        let run = await startRun()
        model.done() // only leaves a finished or failed workout
        #expect(live != nil)
        model.end(at: t0 + 88)
        model.end(at: t0 + 89)
        guard case .ended(let ended) = model.phase else {
            Issue.record("phase is \(model.phase)")
            return
        }
        #expect(ended.summary(at: t0 + 500).duration == 88)
        #expect(recorder.savedEnd == nil)
        model.save()
        model.save()
        #expect(model.phase == .saving(ended))
        await finish(run)
        #expect(recorder.requests == ["start", "stop"])
        #expect(recorder.savedEnd == t0 + 90)
        #expect(model.phase == .finished(recorder.summary, .metric))
        model.done()
        #expect(model.phase == .choosing)
    }

    // catches: a discarded workout saved after all, the session left open so
    // that no other can start, or a stop that never comes leaving no way out.
    // The answer can fall anywhere around the stop being heard.
    @Test(arguments: [true, false], [0, 1, 2, 3, 4, 100])
    func aDiscardedWorkoutIsNotSaved(isStopReported: Bool, turns: Int) async {
        recorder.reportsStop = isStopReported
        let run = await startRun()
        model.end()
        await pass(turns)
        model.discard()
        model.save() // too late
        #expect(model.phase == .discarding(.running))
        await finish(run)
        #expect(model.phase == .choosing)
        #expect(recorder.savedEnd == nil)
        #expect(recorder.requests == ["start", "stop", "discard"])
    }

    // catches: an answer given before the system reports the stop saving the
    // workout without its end, or being lost.
    @Test func anAnswerBeforeTheStopWaitsForIt() async {
        recorder.reportsStop = false
        let run = await startRun()
        model.end()
        model.save()
        await pass()
        #expect(recorder.savedEnd == nil)
        recorder.report(.stopped(at: t0 + 91))
        await finish(run)
        #expect(recorder.savedEnd == t0 + 91)
    }

    // catches: a workout lost, or its question left up, when another app's
    // workout ends the session before the wearer answers.
    @Test func anEndedSessionIsSavedWithoutAnAnswer() async {
        let run = await startRun()
        model.end()
        await pass()
        #expect(recorder.savedEnd == nil)
        recorder.endStream()
        await finish(run)
        #expect(recorder.savedEnd == t0 + 90)
        #expect(model.phase == .finished(recorder.summary, .metric))
    }

    /// Gives the model time to do what it shouldn't.
    private func pass(_ turns: Int = 100) async {
        for _ in 0..<turns { await Task.yield() }
    }

    // catches: a workout lost because nobody answered, or saved before they
    // had the time to.
    @Test func anUnansweredWorkoutIsSaved() async {
        let recorder = FakeRecorder()
        let (timeUp, passTime) = AsyncStream.makeStream(of: Void.self)
        let model = WorkoutModel(settings: WatchSettings(units: .metric, goals: nil), untilSavedUnasked: { for await _ in timeUp { return } }) { recorder }
        let run = Task { await model.run(.running) }
        recorder.report(.running(at: t0))
        for _ in 0..<1000 { if case .active = model.phase { break }; await Task.yield() }
        model.end()
        await pass()
        guard case .ended = model.phase else {
            Issue.record("phase is \(model.phase)")
            return
        }
        #expect(recorder.savedEnd == nil)
        passTime.yield()
        await finish(run)
        #expect(recorder.savedEnd == t0 + 90)
        #expect(model.phase == .finished(recorder.summary, .metric))
    }

    // catches: a workout the system ends (battery, another workout app)
    // being lost instead of saved.
    @Test func aWorkoutTheSystemEndsIsSaved() async {
        let run = await startRun()
        recorder.report(.stopped(at: t0 + 40))
        await finish(run)
        #expect(recorder.savedEnd == t0 + 40)
        #expect(model.phase == .finished(recorder.summary, .metric))
    }

    // catches: a stream that ends with no stop leaving the workout unsaved.
    @Test func aLostSessionIsStillSaved() async {
        let run = await startRun()
        recorder.endStream()
        await finish(run)
        #expect(model.phase == .finished(recorder.summary, .metric))
    }

    // catches: goals or units changed on the iPhone mid-run moving the target
    // under the runner, or a run saved with goals it wasn't run against.
    @Test func aRunKeepsTheSettingsItStartedWith() async {
        let run = Task { await model.run(.running) }
        await settle { model.phase == .starting(.running) }
        model.receive(WatchSettings(units: .imperial, goals: nil))
        recorder.report(.running(at: t0))
        recorder.report(.reading(.heartRate(141), at: t0 + 5))
        await settle { live?.heartRate(at: t0 + 6) == 141 }
        #expect(live?.goals == goals)
        #expect(live?.units == .metric)
        #expect(recorder.startedWith == goals)
        model.end()
        model.save()
        await finish(run)
        #expect(model.phase == .finished(recorder.summary, .metric))
        #expect(model.settings.goals == nil)
    }

    // catches: a run's goals shown, and saved, with a strength session.
    @Test func onlyARunHasGoals() async {
        let session = Task { await model.run(.strength) }
        recorder.report(.running(at: t0))
        await settle { live != nil }
        #expect(live?.goals == nil)
        #expect(recorder.startedWith == nil)
        model.end()
        model.save()
        await finish(session)
    }

    // catches: a second tap starting a second workout over the first.
    @Test func aSecondStartIsIgnored() async {
        let run = await startRun()
        await model.run(.strength)
        #expect(live?.sport == .running)
        #expect(recorder.requests == ["start"])
        model.end()
        model.save()
        await finish(run)
    }

    // catches: a denied or failed workout stuck on the starting or saving
    // screen, with no way back to the sports.
    @Test func failuresShowAndCanBeLeft() async {
        recorder.startFailure = .healthAccessDenied
        await model.run(.running)
        #expect(model.phase == .failed(.healthAccessDenied))
        model.done()
        #expect(model.phase == .choosing)

        recorder.startFailure = nil
        recorder.saveFailure = .notSaved
        let run = await startRun()
        model.end()
        model.save()
        await finish(run)
        #expect(model.phase == .failed(.notSaved))
    }

    // catches: kilometre splits for someone who runs in miles.
    @Test func splitsFollowTheUnit() async {
        for (units, number) in [(UnitPreferences.metric, 2), (.imperial, 1)] {
            let recorder = FakeRecorder()
            let model = WorkoutModel(settings: WatchSettings(units: units, goals: nil)) { recorder }
            let run = Task { await model.run(.running) }
            recorder.report(.running(at: t0))
            recorder.report(.reading(.distance(1000), at: t0 + 300))
            recorder.report(.reading(.distance(1500), at: t0 + 400))
            var live: LiveWorkout?
            for _ in 0..<1000 where live?.distance != 1500 {
                if case .active(let now) = model.phase { live = now }
                await Task.yield()
            }
            #expect(live?.splits.number == number)
            if units == .metric { #expect(live?.splits.last == 300) } // timed by the reading's date
            model.end()
            model.save()
            await finish(run)
        }
    }
}
