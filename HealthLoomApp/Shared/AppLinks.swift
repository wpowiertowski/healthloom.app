// AppLinks.swift
//
// WP-92: the app's outbound links, one definition each. The privacy policy
// is required inside the app (App Store Guideline 5.1.1(i)) and in App Store
// Connect; Settings, onboarding and the cloud-AI consent sheet all link to
// this one URL.

import Foundation

enum AppLinks {
    /// healthloom.app's privacy policy page (served as a directory, so the
    /// trailing slash avoids a redirect).
    static let privacyPolicy = URL(string: "https://healthloom.app/privacy/")!
    static let privacyPolicyTitle = "Privacy Policy"
}
