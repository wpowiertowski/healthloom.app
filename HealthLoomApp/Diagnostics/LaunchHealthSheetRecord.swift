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

    /// Saved instead of a report when this build's last attempt never finished.
    static let skippedText = "Skipped: the check before the last permission sheet didn't finish on this build, so it isn't run at launch again until the next one."

    private let defaults: UserDefaults
    /// The app build (`CFBundleVersion`) an unfinished attempt is pinned to.
    private let build: String

    init(
        defaults: UserDefaults = .standard,
        build: String = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
    ) {
        self.defaults = defaults
        self.build = build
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

    /// Marks a launch report as under way; false when this build's last one
    /// never finished (review N2). HealthKit refuses some requests with an
    /// Objective-C exception that `try?` can't catch, and the report runs
    /// before the sheet that would settle things: one such crash would
    /// otherwise repeat at every launch. The mark is the build, so a new
    /// build tries again (review round 3): the sheet comes back after new
    /// builds, so that report matters most, and an attempt cut short by
    /// the app being swiped away mustn't switch it off for good. A real
    /// exception costs at most one crashed launch per build; the Sync Log's
    /// Check still runs the report by hand.
    func beginAttempt() -> Bool {
        guard defaults.string(forKey: Self.attemptKey) != build else { return false }
        defaults.set(build, forKey: Self.attemptKey)
        return true
    }

    /// The attempt finished.
    func endAttempt() {
        defaults.removeObject(forKey: Self.attemptKey)
    }
}
