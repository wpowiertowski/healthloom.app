// WorkoutCoreTests.swift (WP-155)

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

    // catches: a repeated "paused" or "running" report (HealthKit sends one
    // for the watch's own buttons too) losing or double-counting time.
    @Test func repeatedReportsChangeNothing() {
        var clock = WorkoutClock(startedAt: t0)
        clock.resume(at: t0 + 30)
        #expect(clock.elapsed(at: t0 + 60) == 60)
        clock.pause(at: t0 + 60)
        clock.pause(at: t0 + 90)
        #expect(clock.elapsed(at: t0 + 120) == 60)
    }

    // catches: a frame drawn for just before the start showing "-0:01".
    @Test func neverRunsBackwards() {
        #expect(WorkoutClock(startedAt: t0).elapsed(at: t0 - 1) == 0)
    }
}

@Suite struct WorkoutFormatTests {
    // catches: the hour missing or shown as 62 minutes, and a stopwatch
    // rounding up to a second that hasn't passed.
    @Test(arguments: [(0, "0:00"), (5.9, "0:05"), (754, "12:34"), (3599.9, "59:59"), (3723, "1:02:03")])
    func elapsed(seconds: TimeInterval, expected: String) {
        #expect(WorkoutFormat.elapsed(seconds, locale: us) == expected)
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
    let summary = WorkoutSummary(sport: .running, duration: 90, averageHeartRate: 140, activeEnergy: 20)
    var startFailure: WorkoutFailure?
    var saveFailure: WorkoutFailure?
    private(set) var requests: [String] = []
    private(set) var savedEnd: Date?
    private let stream: AsyncStream<WorkoutEvent>
    private let continuation: AsyncStream<WorkoutEvent>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream()
    }

    func report(_ event: WorkoutEvent) { continuation.yield(event) }
    func endStream() { continuation.finish() }

    func start(_ sport: WorkoutSport) async throws(WorkoutFailure) -> AsyncStream<WorkoutEvent> {
        requests.append("start")
        if let startFailure { throw startFailure }
        return stream
    }

    func pause() { requests.append("pause") }
    func resume() { requests.append("resume") }
    func stop() {
        requests.append("stop")
        report(.stopped(at: t0 + 90))
    }

    func save(endedAt end: Date) async throws(WorkoutFailure) -> WorkoutSummary {
        savedEnd = end
        if let saveFailure { throw saveFailure }
        return summary
    }
}

@Suite struct WorkoutModelTests {
    private let recorder = FakeRecorder()
    private let model: WorkoutModel

    init() {
        let recorder = recorder
        model = WorkoutModel { recorder }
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

    // catches: the clock pausing on the tap rather than when the system
    // paused, or the wearer's own button press being ignored.
    @Test func theClockFollowsTheSystemNotTheTap() async {
        let run = await startRun()
        model.pause()
        #expect(live?.clock.isPaused == false)
        recorder.report(.paused(at: t0 + 10))
        await settle { live?.clock.isPaused == true }
        #expect(live?.clock.elapsed(at: t0 + 50) == 10)
        model.resume()
        recorder.report(.running(at: t0 + 60))
        await settle { live?.clock.isPaused == false }
        #expect(live?.clock.elapsed(at: t0 + 65) == 15)
        #expect(recorder.requests == ["start", "pause", "resume"])
        model.end()
        await run.value
    }

    // catches: a pause, or one reading arriving, wiping another off the screen.
    @Test func readingsSurviveAPause() async {
        let run = await startRun()
        recorder.report(.heartRate(141))
        recorder.report(.activeEnergy(12))
        recorder.report(.paused(at: t0 + 10))
        await settle { live?.clock.isPaused == true }
        #expect(live?.heartRate == 141)
        #expect(live?.activeEnergy == 12)
        model.end()
        await run.value
    }

    // catches: a double tap on End stopping the session twice, or the
    // workout saved with the tap's time instead of the system's.
    @Test func endingSavesOnceAtTheSystemsEnd() async {
        let run = await startRun()
        model.end()
        model.end()
        #expect(model.phase == .saving(.running))
        await run.value
        #expect(recorder.requests == ["start", "stop"])
        #expect(recorder.savedEnd == t0 + 90)
        #expect(model.phase == .finished(recorder.summary))
    }

    // catches: a workout the system ends (battery, another workout app)
    // being lost instead of saved.
    @Test func aWorkoutTheSystemEndsIsSaved() async {
        let run = await startRun()
        recorder.report(.stopped(at: t0 + 40))
        await run.value
        #expect(recorder.savedEnd == t0 + 40)
        #expect(model.phase == .finished(recorder.summary))
    }

    // catches: a stream that ends with no stop leaving the workout unsaved.
    @Test func aLostSessionIsStillSaved() async {
        let run = await startRun()
        recorder.endStream()
        await run.value
        #expect(model.phase == .finished(recorder.summary))
    }

    // catches: a second tap starting a second workout over the first.
    @Test func aSecondStartIsIgnored() async {
        let run = await startRun()
        await model.run(.strength)
        #expect(live?.sport == .running)
        #expect(recorder.requests == ["start"])
        model.end()
        await run.value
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
        await run.value
        #expect(model.phase == .failed(.notSaved))
    }
}
