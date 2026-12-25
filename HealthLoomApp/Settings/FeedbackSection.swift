// FeedbackSection.swift
//
// WP-166 (owner): "file a bug and request a feature", each opening its form
// on GitHub. HealthLoom sends nothing itself: the versions are in the link,
// and the person sees them in the form before they submit it.

import SwiftUI
import UIKit

struct FeedbackSection: View {
    private static let hint = "Opens a form on GitHub"
    private static let footnote = "\(hint), which needs a GitHub account. Anyone can read what you post there, so leave out health data."

    var body: some View {
        ThemedSectionHeader(title: "Feedback")
        ThemedPanel {
            ForEach(AppLinks.IssueForm.allCases, id: \.self) { form in
                if form != AppLinks.IssueForm.allCases.first { ThemedRowDivider() }
                ThemedLinkRow(
                    title: form.title,
                    destination: form.url(app: Bundle.main.versionAndBuild, system: "iOS \(UIDevice.current.systemVersion)"),
                    hint: Self.hint,
                    accessibilityIdentifier: "settings.feedback.\(form)"
                )
            }
        }
        Text(Self.footnote)
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
    }
}
