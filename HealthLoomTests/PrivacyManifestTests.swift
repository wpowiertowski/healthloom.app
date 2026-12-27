// PrivacyManifestTests.swift
//
// WP-92: the shipped app carries its privacy manifest, and the in-app
// privacy policy link points at the policy. Read from the app bundle the
// tests are hosted in, so a manifest left out of the build fails here.

import Foundation
import Testing
@testable import HealthLoom

@Suite struct PrivacyManifestTests {
    // catches: PrivacyInfo.xcprivacy missing from the built app (dropped
    // from the target, or renamed) -- App Store Connect rejects the upload
    // (ITMS-91053) -- or shipping without the UserDefaults reason.
    @Test func theAppShipsItsPrivacyManifest() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        // catches (WP-171): a manifest App Store Connect can't parse. The
        // property list reader below accepts one.
        #expect(XMLParser(data: data).parse())
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["NSPrivacyTracking"] as? Bool == false)
        let apis = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let userDefaults = try #require(apis.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" })
        #expect(userDefaults["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["CA92.1"])
    }

    // catches: the in-app privacy policy link pointing somewhere other than
    // the policy (a typo, plain http, a different host).
    @Test func thePrivacyPolicyLinkIsTheHTTPSPolicyPage() {
        #expect(AppLinks.privacyPolicy.scheme == "https")
        #expect(AppLinks.privacyPolicy.host() == "healthloom.app")
        #expect(AppLinks.privacyPolicy.path().hasPrefix("/privacy"))
    }
}
