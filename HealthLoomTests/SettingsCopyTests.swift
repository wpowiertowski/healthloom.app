// SettingsCopyTests.swift
//
// WP-94 (review F6): Settings copy that described features that don't
// exist yet -- deletion "in a future release", insights "via Apple cloud"
// before Apple cloud (PCC) is live.

import Testing
@testable import HealthLoom

@MainActor
@Suite struct SettingsCopyTests {
    // catches: the footnote promising deletion in a future release when
    // Disconnect & wipe already deletes the data.
    @Test func turningATypeOffPointsAtTheWipe() {
        #expect(!SettingsView.syncTypesFootnote.contains("future release"))
        #expect(SettingsView.syncTypesFootnote.contains("Disconnect & wipe"))
    }

    // catches: the insights footnote telling users to enable Apple cloud
    // while it isn't live (and no toggle for it is shown), or dropping it
    // once it is.
    @Test func insightsMentionAppleCloudOnlyOnceLive() {
        #expect(!SettingsView.insightsFootnote(pccLive: false).contains("Apple cloud"))
        #expect(SettingsView.insightsFootnote(pccLive: false).contains("on your iPhone"))
        #expect(SettingsView.insightsFootnote(pccLive: true).contains("Apple cloud"))
        #expect(!SettingsView.insightsFootnote(pccLive: false).contains("headline"))
    }
}
