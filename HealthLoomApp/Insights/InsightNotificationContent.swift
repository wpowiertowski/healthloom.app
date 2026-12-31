// InsightNotificationContent.swift
//
// WP-34: what the morning insight's notification says. Decided here, not in
// the notifier, which can only post what this built.
//
// - Default: that the insight is ready, nothing else. A headline without its
//   numbers was shown until WP-179; "Your resting heart rate is up" still
//   tells anyone who sees the lock screen something about the user's health.
// - "Show details on lock screen" on: headline and suggestions verbatim.

import Foundation

enum InsightNotificationContent {
    struct Built: Equatable {
        var title: String
        var body: String
    }

    static func make(headline: String, suggestions: [String], fullText: Bool) -> Built {
        guard fullText else {
            return Built(title: "Your morning insight is ready", body: "Open HealthLoom to read it.")
        }
        return Built(title: "Your morning insight", body: ([headline] + suggestions).joined(separator: "\n"))
    }
}
