// YouSnapshotTests.swift (WP-165)

import CoachKit
import CoreModel
import Foundation
import SwiftUI
import Testing
@testable import HealthLoom

@MainActor
@Suite("You snapshots")
struct YouSnapshotTests {
    // catches: a box per fact, each with its own rounded corners, where the
    // list is one box.
    @Test("the coach's facts are rows of one panel")
    func facts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let asOf = Date(timeIntervalSince1970: 1_798_113_600)
        let fields = [
            ProfileField(key: "steps", displayText: "~11,497 steps/day (30-day avg)", source: "HealthKit", asOf: asOf),
            ProfileField(
                key: "goal", displayText: "Training for a half marathon in May, three runs a week.",
                source: KnowledgeStore.correctionSourceLabel, asOf: asOf
            ),
            ProfileField(key: "ecg", displayText: "2 ECG recordings", source: "HealthKit", asOf: asOf, isClinical: true),
        ]
        for (name, scheme, size) in [
            ("light-XL", ColorScheme.light, ContentSizeCategory.extraLarge),
            ("dark-XL", .dark, .extraLarge),
            ("light-AXXXL", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            // Hosted: the switches are UIKit's, which `ImageRenderer` can't draw.
            SnapshotAssert.assertHosted(
                ProfileFactsPanel(
                    fields: fields, keptWithoutData: [("vitals.heartRateVariability", "Heart rate variability")], setExcluded: { _, _ in }, edit: { _ in }
                )
                    .padding().background(Theme.canvas).tint(Theme.accent)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone),
                named: "facts-\(name)", colorScheme: scheme, sizeCategory: size
            )
        }
    }
}
