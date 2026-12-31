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

    /// Where a Google account lists, and removes, the apps connected to it.
    static let googleConnections = URL(string: "https://myaccount.google.com/connections")!

    /// WP-166: the repository's two issue forms (`.github/ISSUE_TEMPLATE`).
    /// A form adds its own label, so an issue arrives as a bug or as a
    /// feature. A `labels` parameter in the link would be simpler, but GitHub
    /// answers it with a 404 for anyone who can't label issues.
    enum IssueForm: String, CaseIterable {
        case bug = "bug_report.yml"
        case feature = "feature_request.yml"

        var title: String {
            switch self {
            case .bug: "File a Bug"
            case .feature: "Request a Feature"
            }
        }

        /// The form, a bug's with these versions filled in.
        func url(app: String, system: String) -> URL {
            var items = [URLQueryItem(name: "template", value: rawValue)]
            if self == .bug {
                items += [URLQueryItem(name: "version", value: app), URLQueryItem(name: "system", value: system)]
            }
            return AppLinks.newIssue.appending(queryItems: items)
        }
    }

    private static let newIssue = URL(string: "https://github.com/wpowiertowski/healthloom.app/issues/new")!
}

extension Bundle {
    /// "1.2 (345)", as TestFlight and the App Store name a build.
    var versionAndBuild: String {
        let info = infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
