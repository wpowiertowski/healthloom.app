// GoogleConnectionSetting.swift
//
// Onboarding-skip-Google: the single source of truth for the user's explicit
// "Continue without Google" choice. A plain value type over `UserDefaults` (the
// `SyncPreferences` persistence precedent): no observation, no caching — every read
// hits defaults, so a flag set by onboarding is visible to Dashboard/Settings/
// background sync through fresh instances with no reload protocol to forget.
//
// This flag records EXPLICIT skip only. "Connected" is Keychain token presence
// (`GoogleAuthManager.hasStoredRefreshToken()`), never this flag's absence — a fresh
// install that never reached consent has neither, and must not read as either.
// The flag is set in exactly one place (`OnboardingFlowView`'s skip leg) and cleared
// in exactly two: a successful Google consent and the wipe's `resetDefaults`
// (whole-domain removal). WP-117: the consent clear lives in the consent coordinators
// (`record(_:)`), which every connect path goes through -- onboarding's own consent
// used to be the one path that forgot it, so a skip from an abandoned first
// onboarding gated the first sync after Google was connected. Anything else that
// needs "should we touch Google" branches on token presence, not this flag.

import Foundation

struct GoogleConnectionSetting {
    nonisolated private static let skippedKey = "com.healthloom.settings.googleSkipped"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether the user explicitly skipped Google connection during onboarding.
    var isSkipped: Bool {
        defaults.bool(forKey: Self.skippedKey)
    }

    /// `isSkipped` in the app's own settings, for code off the main actor.
    nonisolated static var isSkippedNow: Bool {
        UserDefaults.standard.bool(forKey: skippedKey)
    }

    /// WP-178: whether a stored sign-in may be used in the background. Only
    /// for someone who set this install up and connected Google.
    static func allowsBackgroundSync(defaults: UserDefaults = .standard) -> Bool {
        OnboardingCompletion(defaults: defaults).isCompleted && !GoogleConnectionSetting(defaults: defaults).isSkipped
    }

    /// Records the explicit skip (onboarding only).
    func setSkipped() {
        defaults.set(true, forKey: Self.skippedKey)
    }

    /// Clears the skip: a successful Google consent (`record(_:)`) or a UI-test reset.
    func clearSkipped() {
        defaults.removeObject(forKey: Self.skippedKey)
    }

    /// What a Google consent's result means for the skip: a success connects
    /// Google, so the skip no longer describes this device; anything else
    /// leaves it as it was. The consent coordinators call this for every
    /// request, so no connect path can forget it.
    func record(_ result: OnboardingConsentResult) {
        if result == .success { clearSkipped() }
    }
}
