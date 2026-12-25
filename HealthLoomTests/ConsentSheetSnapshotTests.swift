// ConsentSheetSnapshotTests.swift
//
// WP-143: the consent sheets on `ThemedSheet`. The tier consent pins its
// buttons at the bottom at a regular text size and lets them follow the
// content at an accessibility size; the Google disclosure always puts
// Agree after its text. Pixel references pin both placements, in light
// and dark, at a phone's height.

import CoreModel
import SwiftUI
import Testing
@testable import HealthLoom

@MainActor
@Suite("Consent sheet snapshots (WP-143)")
struct ConsentSheetSnapshotTests {
    private let sizes: [(String, ContentSizeCategory)] = [
        ("XL", .extraExtraLarge),
        ("AXXXL", .accessibilityExtraExtraExtraLarge),
    ]

    private func assertSheet(_ sheet: some View, named name: String) {
        for scheme in [ColorScheme.light, .dark] {
            for (label, size) in sizes {
                SnapshotAssert.assertHosted(
                    sheet.frame(height: 844),
                    named: "\(name)-\(scheme == .light ? "light" : "dark")-\(label)",
                    colorScheme: scheme,
                    sizeCategory: size
                )
            }
        }
    }

    @Test("an AI tier's consent: pinned buttons, which follow the text at AXXXL")
    func tierConsent() {
        assertSheet(
            TierConsentSheet(tier: .privateCloudCompute, onAccept: {}, onDecline: {}),
            named: "tierConsent"
        )
    }

    // catches: the panel still cut where it was before scrolling (WP-163).
    @Test("an AI tier's consent, scrolled to its end: the panel is whole")
    func tierConsentScrolled() {
        SnapshotAssert.assertHosted(
            TierConsentSheet(tier: .privateCloudCompute, onAccept: {}, onDecline: {}).frame(height: 844),
            named: "tierConsentScrolled-light-XL",
            colorScheme: .light,
            sizeCategory: .extraExtraLarge,
            scrolledToEnd: true
        )
    }

    @Test("the Google disclosure: Agree after the text")
    func googleDisclosure() {
        assertSheet(
            GoogleDisclosureSheet(
                request: GoogleDisclosurePresenter.Request(
                    scopes: [.activityAndFitness, .healthMetrics, .sleep, .nutrition]
                ),
                presenter: GoogleDisclosurePresenter()
            ),
            named: "googleDisclosure"
        )
    }
}
