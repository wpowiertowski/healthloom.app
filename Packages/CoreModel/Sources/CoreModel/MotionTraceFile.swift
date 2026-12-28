// MotionTraceFile.swift
//
// `motion-recording` branch only: the file a workout's raw motion is kept in, on the watch and on the
// iPhone. Its name carries the workout's start, which Apple Health knows the
// workout by too, so nothing has to travel beside the file.

import Foundation

nonisolated public enum MotionTraceFile {
    public static let pathExtension = "hlmotion"
    private static let prefix = "motion-"

    /// A long session is kept in parts, counted from 1: small files are sent
    /// more reliably.
    public static func name(forWorkoutStarting start: Date, part: Int) -> String {
        let number = part < 10 ? "0\(part)" : "\(part)"
        return "\(prefix)\(Int64((start.timeIntervalSince1970 * 1000).rounded()))-\(number).\(pathExtension)"
    }

    /// Nil for any other file.
    public static func workoutStart(of url: URL) -> Date? {
        let name = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == pathExtension, name.hasPrefix(prefix) else { return nil }
        let numbers = name.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard numbers.count == 2, let milliseconds = Int64(numbers[0]), Int(numbers[1]) != nil else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}
