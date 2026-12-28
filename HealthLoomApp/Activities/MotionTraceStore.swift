// MotionTraceStore.swift
//
// `motion-recording` branch only: the watch's motion recordings on the iPhone,
// until shared or deleted. In the app's Documents, which this branch shows in
// the Files app (HealthLoom > Motion), so one without an activity can be
// reached too. Out of backups.

import CoreModel
import Foundation

nonisolated struct MotionTraceStore: Sendable {
    var folder = URL.documentsDirectory.appending(path: "Motion", directoryHint: .isDirectory)

    /// Moves a received file in; another kind of file is left for the system
    /// to remove. At once: that happens when the call that delivered it
    /// returns.
    func keep(_ file: URL) throws {
        guard MotionTraceFile.workoutStart(of: file) != nil else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let kept = folder.appending(path: file.lastPathComponent)
        if FileManager.default.fileExists(atPath: kept.path) {
            // Sent again: the same recording.
            _ = try FileManager.default.replaceItemAt(kept, withItemAt: file)
        } else {
            try FileManager.default.moveItem(at: file, to: kept)
        }
    }

    /// A session's parts, in order. Within a second: Apple Health may round
    /// the start it keeps.
    func parts(forWorkoutStarting start: Date) -> [URL] {
        files.filter { abs((MotionTraceFile.workoutStart(of: $0) ?? .distantPast).timeIntervalSince(start)) < 1 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func delete(forWorkoutStarting start: Date) throws {
        for part in parts(forWorkoutStarting: start) { try FileManager.default.removeItem(at: part) }
    }

    private var files: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }
}
