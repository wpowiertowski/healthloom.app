// IssueFormTests.swift (WP-166)

import Foundation
import Testing
@testable import HealthLoom

@Suite struct IssueFormTests {
    /// The form as committed, which is what GitHub serves.
    private func form(_ form: AppLinks.IssueForm) throws -> String {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appending(path: ".github/ISSUE_TEMPLATE/\(form.rawValue)"), encoding: .utf8)
    }

    private func query(_ url: URL) throws -> [String: String] {
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    // catches: a button opening a form that isn't in the repository, or one
    // that files a bug as a feature.
    @Test func eachLinkOpensItsForm() throws {
        for (link, label) in [(AppLinks.IssueForm.bug, "bug"), (.feature, "enhancement")] {
            let url = link.url(app: "1.2 (345)", system: "iOS 27.0")
            #expect(url.host() == "github.com")
            #expect(url.path() == "/wpowiertowski/healthloom.app/issues/new")
            #expect(try query(url)["template"] == link.rawValue)
            #expect(try form(link).contains("labels: [\(label)]"))
        }
    }

    // catches: versions lost because the form's fields are named otherwise,
    // or garbled in the link; a `labels` parameter, which is a 404 for
    // everyone who can't label issues.
    @Test func aBugNamesItsVersions() throws {
        let query = try query(AppLinks.IssueForm.bug.url(app: "1.2 (345)", system: "iOS 27.0"))
        #expect(query == ["template": "bug_report.yml", "version": "1.2 (345)", "system": "iOS 27.0"])
        let form = try form(.bug)
        for field in query.keys where field != "template" { #expect(form.contains("id: \(field)\n")) }
        #expect(Bundle.main.versionAndBuild.contains(/^\d.* \(\d+\)$/))
    }
}
