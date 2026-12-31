// CoachSnapshotTests.swift
//
// WP-78: the coach's typing indicator -- named while the model thinks or a
// tool runs, bare dots under a streaming reply. The bubble is drawn at
// fixed frames (all dots even, as under Reduce Motion, and one lit), so
// the image doesn't depend on the clock.

import SwiftUI
import Testing
@testable import HealthLoom

@Suite("Coach snapshots")
struct CoachSnapshotTests {
    @Test("typing indicator across appearance and content size")
    @MainActor
    func activityIndicator() {
        let configs: [(String, ColorScheme, ContentSizeCategory)] = [
            ("light-XL", .light, .extraLarge),
            ("dark-XL", .dark, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
        ]
        let subject = VStack(alignment: .leading, spacing: 12) {
            CoachActivityBubble(label: "Thinking\u{2026}", lit: nil)
            CoachActivityBubble(label: "Reading workout 2 (ground contact time)\u{2026}", lit: 1)
            CoachActivityBubble(label: nil, lit: 2)
        }
        .frame(width: 360, alignment: .leading)
        .padding()
        .background(Theme.canvas)
        for (configName, scheme, size) in configs {
            SnapshotAssert.assert(subject, named: "activity-\(configName)", colorScheme: scheme, sizeCategory: size)
        }
    }

    // catches (WP-156): goals cut off, or the Clear button pushed out, at
    // large text sizes.
    @Test("run goals panel across appearance and content size")
    @MainActor
    func runGoalsPanel() {
        let configs: [(String, ColorScheme, ContentSizeCategory)] = [
            ("light-XL", .light, .extraLarge),
            ("dark-XL", .dark, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
        ]
        let subject = RunGoalsPanel(goals: ["pace 5:20\u{2013}5:40 /km", "cadence 165\u{2013}175 steps/min"]) {}
            .frame(width: 360)
            .padding()
            .background(Theme.canvas)
        for (configName, scheme, size) in configs {
            SnapshotAssert.assert(subject, named: "runGoals-\(configName)", colorScheme: scheme, sizeCategory: size)
        }
        // catches (WP-183): the suggestion's figures or buttons cut off.
        let suggestion = RunGoalsSuggestionPanel(goals: ["pace 5:20\u{2013}5:40 /km", "cadence 165\u{2013}175 steps/min"]) { _ in }
            .frame(width: 360)
            .padding()
            .background(Theme.canvas)
        for (configName, scheme, size) in configs {
            SnapshotAssert.assert(suggestion, named: "runGoalsSuggestion-\(configName)", colorScheme: scheme, sizeCategory: size)
        }
    }
}
