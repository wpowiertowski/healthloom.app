// MotionTraceRecorder.swift
//
// Only on the `motion-recording` branch, never in a release: records every
// kite session's raw motion, air pressure, altitude and GPS to a file, to find
// out how jumps can be counted and measured. An extra: nothing here may cost
// or hold up the workout, so a failure only ends the recording.
//
// A session is written in parts, each with an ending of its own
// (`recording`) while written, so that what is sent is always whole. Sent files stay on the watch, in `Sent`: a session
// can't be repeated, and the picker can send them again.

import CoreLocation
import CoreModel
import CoreMotion
import Foundation
import Observation
import os
import Synchronization
import WorkoutCore

/// What the watch shows of the recording under way.
@Observable
final class MotionTraceStatus {
    static let shared = MotionTraceStatus()

    private(set) var text = "Motion: not recording"

    func show(bytes: Int) { text = "Motion: \(bytes.formatted(.byteCount(style: .file)))" }
    func stopped() { text = "Motion: not recording" }
}

final class MotionTraceRecorder {
    /// 100 Hz, reading by reading: enough for jumps, and long established.
    private let standard = CMMotionManager()
    /// 200 Hz, in batches of a second. On the owner's Ultra 2 it
    /// went quiet and stayed so (2026-12-28), so it is only what's tried when the
    /// standard one is quiet, a new one each time.
    private var fast: CMBatchedSensorManager?
    private let altimeter = CMAltimeter()
    /// Stopping motion cancels everything on its queue, so it has its own.
    private let motionQueue = OperationQueue()
    private let altitudeQueue = OperationQueue()
    private let file: MotionTraceWriter
    private var sessionState: () -> Int = { 0 }
    /// Goes over to the other source while one is quiet.
    private var watchdog: Task<Void, Never>?
    private static let quietLimit: Duration = .seconds(5)

    /// Nil when the file can't be made.
    init?(workoutStart: Date) {
        guard let file = MotionTraceWriter(workoutStart: workoutStart) else { return nil }
        self.file = file
        motionQueue.maxConcurrentOperationCount = 1
        standard.deviceMotionUpdateInterval = 1.0 / 100
    }

    /// Once the workout session runs: the fast sensors need one.
    func start(sessionState: @escaping () -> Int) {
        self.sessionState = sessionState
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        file.note("""
        \(model), \(ProcessInfo.processInfo.operatingSystemVersionString); standard: available \(standard.isDeviceMotionAvailable); \
        fast: supported \(CMBatchedSensorManager.isDeviceMotionSupported), access \(CMBatchedSensorManager.authorizationStatus.rawValue); \
        altimeter: access \(CMAltimeter.authorizationStatus().rawValue)
        """)
        startStandard()
        watchdog = Task { [weak self] in
            while (try? await Task.sleep(for: Self.quietLimit)) != nil {
                guard let self, !Task.isCancelled else { return }
                guard isQuiet else { continue }
                // With the wrist down readings can come in bursts, and stopping
                // drops those on their way: give them a moment.
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard isQuiet else { continue }
                note("quiet")
                MotionTraceStatus.shared.stopped()
                let wasFast = fast != nil
                stopMotion()
                if wasFast { startStandard() } else { startFast() }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: altitudeQueue, withHandler: Self.pressureHandler(file))
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: altitudeQueue, withHandler: Self.altitudeHandler(file))
        }
    }

    private var isQuiet: Bool { file.secondsSinceMotion >= Self.quietLimit.components.seconds }

    // The wait for a reading starts anew each time, so a slow start isn't
    // cut off again.

    private func startStandard() {
        file.awaitMotion()
        standard.startDeviceMotionUpdates(to: motionQueue, withHandler: Self.readingHandler(file))
        note("standard: started")
    }

    private func startFast() {
        file.awaitMotion()
        let sensors = CMBatchedSensorManager()
        fast = sensors
        sensors.startDeviceMotionUpdates(handler: Self.batchHandler(file))
        note("fast: started")
    }

    private func stopMotion() {
        standard.stopDeviceMotionUpdates()
        fast?.stopDeviceMotionUpdates()
        fast = nil
        // The reading being taken in; no handler waits for the main actor.
        motionQueue.waitUntilAllOperationsAreFinished()
        file.flushReadings()
    }

    /// With all that could keep the sensors quiet.
    private func note(_ text: String) {
        let process = ProcessInfo.processInfo
        let fastState = fast.map { "active \($0.isDeviceMotionActive), \($0.deviceMotionDataFrequency) Hz, batch of \($0.deviceMotionBatch?.count ?? 0)" }
        file.note("""
        \(text); session \(sessionState()); standard: active \(standard.isDeviceMotionActive); fast: \(fastState ?? "off"); \
        low power \(process.isLowPowerModeEnabled), heat \(process.thermalState.rawValue)
        """)
    }

    /// Every fix as it comes, also those the route leaves out.
    func add(_ locations: [CLLocation]) {
        for location in locations { file.write(MotionTrace.chunk(MotionTrace.Location(location))) }
    }

    /// The sensors go off and the file is closed.
    func stop() {
        watchdog?.cancel()
        stopMotion()
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        file.close()
        MotionTraceStatus.shared.stopped()
    }

    /// The finished parts, under the names they are sent by.
    func finish() -> [URL] {
        stop()
        return file.parts.compactMap(MotionTraceFolder.finish)
    }

    func discard() {
        stop()
        for part in file.parts { try? FileManager.default.removeItem(at: part) }
    }

    // Built in nonisolated functions, as in `MotionSensors`: Core Motion
    // calls them on a queue of its own.

    nonisolated private static func readingHandler(_ file: MotionTraceWriter) -> CMDeviceMotionHandler {
        { motion, error in
            if let error { file.note("standard: \(describe(error))") }
            guard let motion else { return }
            if file.collect(MotionTrace.Motion(motion)) { showSize(of: file) }
        }
    }

    nonisolated private static func batchHandler(_ file: MotionTraceWriter) -> ([CMDeviceMotion]?, (any Error)?) -> Void {
        { batch, error in
            if let error { file.note("fast: \(describe(error))") }
            guard let batch, !batch.isEmpty else {
                file.note("fast: \(batch == nil ? "no batch" : "an empty batch")")
                return
            }
            file.writeMotion(batch.map(MotionTrace.Motion.init))
            showSize(of: file)
        }
    }

    /// Only motion counts as recording: it is what this is for.
    nonisolated private static func showSize(of file: MotionTraceWriter) {
        let bytes = file.size
        Task { @MainActor in
            if let bytes { MotionTraceStatus.shared.show(bytes: bytes) } else { MotionTraceStatus.shared.stopped() }
        }
    }

    nonisolated private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    nonisolated private static func altitudeHandler(_ file: MotionTraceWriter) -> CMAbsoluteAltitudeHandler {
        { data, error in
            if let error { file.note("altitude: \(describe(error))") }
            guard let data else { return }
            file.write(MotionTrace.chunk(
                absoluteAltitude: data.altitude, accuracy: data.accuracy, precision: data.precision,
                time: data.timestamp, receivedAt: .now
            ))
        }
    }

    nonisolated private static func pressureHandler(_ file: MotionTraceWriter) -> CMAltitudeHandler {
        { data, error in
            if let error { file.note("pressure: \(describe(error))") }
            guard let data else { return }
            file.write(MotionTrace.chunk(
                pressure: data.pressure.doubleValue, relativeAltitude: data.relativeAltitude.doubleValue,
                time: data.timestamp, receivedAt: .now
            ))
        }
    }
}

/// The files themselves, written on whichever queue a reading arrives.
nonisolated final class MotionTraceWriter: Sendable {
    private static let log = Logger(subsystem: "app.healthloom", category: "motion-trace")
    /// A quarter of an hour or so.
    private static let partLimit = 5_000_000

    private struct State {
        /// Nil once closed, or once a write failed: a full watch, say.
        var handle: FileHandle?
        var parts: [URL]
        var bytesInPart: Int
        var bytes: Int
        var lastMotion = ContinuousClock.now
        /// Single readings, until there is a batch of them.
        var readings: [MotionTrace.Motion] = []
    }

    private let workoutStart: Date
    private let state: Mutex<State>

    init?(workoutStart: Date) {
        do {
            let (url, handle, bytes) = try Self.newPart(1, workoutStart)
            self.workoutStart = workoutStart
            state = Mutex(State(handle: handle, parts: [url], bytesInPart: bytes, bytes: bytes))
        } catch {
            Self.log.error("no file: \(error, privacy: .private)")
            return nil
        }
    }

    private static func newPart(_ number: Int, _ workoutStart: Date) throws -> (URL, FileHandle, Int) {
        let url = try MotionTraceFolder.newFile(forWorkoutStarting: workoutStart, part: number)
        let header = MotionTrace.header(workoutStart: workoutStart)
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        return (url, handle, header.count)
    }

    var parts: [URL] { state.withLock { $0.parts } }

    /// Bytes so far; nil once closed.
    var size: Int? { state.withLock { $0.handle == nil ? nil : $0.bytes } }

    var secondsSinceMotion: Int64 { state.withLock { (ContinuousClock.now - $0.lastMotion).components.seconds } }

    func note(_ text: String) {
        Self.log.notice("\(text, privacy: .public)")
        write(MotionTrace.chunk(note: text, at: .now))
    }

    func awaitMotion() { state.withLock { $0.lastMotion = .now } }

    /// Takes in one reading; true when that completed a batch.
    func collect(_ reading: MotionTrace.Motion) -> Bool {
        let batch = state.withLock { state -> [MotionTrace.Motion] in
            state.lastMotion = .now
            state.readings.append(reading)
            guard state.readings.count >= 100 else { return [] }
            defer { state.readings = [] }
            return state.readings
        }
        writeMotion(batch)
        return !batch.isEmpty
    }

    /// The readings short of a batch.
    func flushReadings() {
        writeMotion(state.withLock { state in
            defer { state.readings = [] }
            return state.readings
        })
    }

    /// With the clocks beside it.
    func writeMotion(_ batch: [MotionTrace.Motion]) {
        guard !batch.isEmpty else { return }
        state.withLock { $0.lastMotion = .now }
        write(MotionTrace.chunk(batch, receivedAt: .now) + MotionTrace.chunk(
            clocksAt: .now,
            awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9,
            sinceStartUp: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
        ))
    }

    func write(_ data: Data) {
        state.withLock { state in
            guard let handle = state.handle else { return }
            do {
                try handle.write(contentsOf: data)
                state.bytesInPart += data.count
                state.bytes += data.count
                // No next part: this one goes on.
                guard state.bytesInPart >= Self.partLimit,
                      let (url, next, bytes) = try? Self.newPart(state.parts.count + 1, workoutStart)
                else { return }
                try? handle.close()
                state.handle = next
                state.parts.append(url)
                state.bytesInPart = bytes
            } catch {
                Self.log.error("recording ended early: \(error, privacy: .private)")
                try? state.handle?.close()
                state.handle = nil
            }
        }
    }

    func close() {
        state.withLock { state in
            try? state.handle?.close()
            state.handle = nil
        }
    }
}

/// Where recordings wait on the watch until the iPhone has them.
nonisolated enum MotionTraceFolder {
    private static let recordingExtension = "recording"

    private static func url() throws -> URL {
        var folder = URL.applicationSupportDirectory.appending(path: "MotionTraces", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder
    }

    static func newFile(forWorkoutStarting start: Date, part: Int) throws -> URL {
        try url().appending(path: MotionTraceFile.name(forWorkoutStarting: start, part: part)).appendingPathExtension(recordingExtension)
    }

    /// Takes the "being written" ending off.
    static func finish(_ recording: URL) -> URL? {
        let finished = recording.deletingPathExtension()
        do {
            try FileManager.default.moveItem(at: recording, to: finished)
            return finished
        } catch {
            return nil
        }
    }

    /// What an app that ended mid-workout left: the system saves the workout,
    /// so the recording goes along. Only before a new one can have started.
    static func finishInterrupted() {
        for file in files(withExtension: recordingExtension) { _ = finish(file) }
    }

    static var unsent: [URL] { files(withExtension: MotionTraceFile.pathExtension) }

    static var all: [URL] { unsent + files(withExtension: MotionTraceFile.pathExtension, in: sentFolder) }

    /// By name: an update of the app moves the folder.
    static func markSent(named name: String) {
        guard let file = unsent.first(where: { $0.lastPathComponent == name }) else { return }
        try? FileManager.default.createDirectory(at: sentFolder, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: file, to: sentFolder.appending(path: file.lastPathComponent))
    }

    private static var sentFolder: URL {
        URL.applicationSupportDirectory.appending(path: "MotionTraces/Sent", directoryHint: .isDirectory)
    }

    private static func files(withExtension wanted: String, in folder: URL? = try? url()) -> [URL] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == wanted }
    }
}

nonisolated private extension MotionTrace.Motion {
    init(_ motion: CMDeviceMotion) {
        let attitude = motion.attitude.quaternion
        self.init(
            time: motion.timestamp,
            attitude: SIMD4(attitude.x, attitude.y, attitude.z, attitude.w),
            acceleration: SIMD3(motion.userAcceleration.x, motion.userAcceleration.y, motion.userAcceleration.z),
            rotation: SIMD3(motion.rotationRate.x, motion.rotationRate.y, motion.rotationRate.z)
        )
    }
}

nonisolated private extension MotionTrace.Location {
    init(_ location: CLLocation) {
        self.init(
            date: location.timestamp, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            altitude: location.altitude, ellipsoidalAltitude: location.ellipsoidalAltitude,
            horizontalAccuracy: location.horizontalAccuracy, verticalAccuracy: location.verticalAccuracy,
            speedAccuracy: location.speedAccuracy, courseAccuracy: location.courseAccuracy,
            speed: location.speed, course: location.course
        )
    }
}
