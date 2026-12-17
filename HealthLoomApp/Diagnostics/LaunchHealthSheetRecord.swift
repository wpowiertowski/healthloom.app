// LaunchHealthSheetRecord.swift
//
// WP-119 review F1: the launch catch-up (RootView) shows Apple Health's
// permission sheet before anyone can open the Sync Log, and answering it
// settles every type -- so a check run afterwards can't see what raised it.
// The catch-up saves the Apple Health access report here the moment it
// decides to show the sheet; the Sync Log shows the last one. Type names
// and statuses only, never health data (the Sync Log's own promise).

import Foundation

struct LaunchHealthSheetRecord {
    private static let textKey = "com.healthloom.diagnostics.launchHealthSheet.text"
    private static let dateKey = "com.healthloom.diagnostics.launchHealthSheet.date"
    private static let attemptKey = "com.healthloom.diagnostics.launchHealthSheet.attempting"

    /// Saved instead of a report when the last attempt never finished.
    static let skippedText = "Skipped: the check before the last permission sheet didn't finish, so it isn't run at launch again."

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The last report saved, with when.
    var last: (text: String, at: Date)? {
        guard let text = defaults.string(forKey: Self.textKey),
              let at = defaults.object(forKey: Self.dateKey) as? Date else { return nil }
        return (text, at)
    }

    /// Replaces the saved report.
    func save(_ text: String, at date: Date) {
        defaults.set(text, forKey: Self.textKey)
        defaults.set(date, forKey: Self.dateKey)
    }

    /// Marks a launch report as under way; false when the last one never
    /// finished (review N2). HealthKit refuses some requests with an
    /// Objective-C exception that `try?` can't catch, and the report runs
    /// before the sheet that would settle things: one such crash would
    /// otherwise repeat at every launch. A false answer leaves the mark set,
    /// so the report stays off at launch for good on this install; the Sync
    /// Log's Check still runs it by hand.
    func beginAttempt() -> Bool {
        guard !defaults.bool(forKey: Self.attemptKey) else { return false }
        defaults.set(true, forKey: Self.attemptKey)
        return true
    }

    /// The attempt finished.
    func endAttempt() {
        defaults.removeObject(forKey: Self.attemptKey)
    }
}
