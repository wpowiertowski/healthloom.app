// AppIconTests.swift
//
// WP-134: HealthLoom ships with one icon, Knotted Heart (`AppIcon`). The
// Woven and Classic alternates and the Settings picker were removed; this
// reads the real app bundle the tests are hosted in.

import Foundation
import Testing

@Suite struct AppIconTests {
    // catches: an alternate icon still declared to iOS (a stale
    // ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES in project.yml, or an
    // alternate `.icon` added back without a way to choose it), or the
    // primary icon not being Knotted Heart's `AppIcon`.
    @Test func theAppShipsOnlyTheKnottedHeart() throws {
        let icons = try #require(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(primary["CFBundleIconName"] as? String == "AppIcon")
        #expect(icons["CFBundleAlternateIcons"] == nil)
    }
}
