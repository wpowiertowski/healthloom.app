// SyncRunProgressView.swift
//
// WP-89's sync progress -- the types in flight with their percentages, over
// a bar for the whole run -- as one view. WP-117: the Data tab and
// onboarding's first sync show the same run (`ForegroundSync.progress`), so
// they draw it the same way.

import SwiftUI

struct SyncRunProgressView: View {
    let run: SyncRunProgress
    /// Prefix for the accessibility identifiers: "<prefix>.syncProgress"
    /// (the line) and "<prefix>.syncProgressBar" (the bar).
    let identifierPrefix: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = Self.text(run) {
                Text(text)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(Theme.secondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("\(identifierPrefix).syncProgress")
            }
            ProgressView(value: run.overall)
                .tint(Theme.accent)
                .accessibilityLabel("Sync progress")
                .accessibilityValue(SyncRunProgress.percentText(run.overall))
                .accessibilityIdentifier("\(identifierPrefix).syncProgressBar")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Syncing Heart Rate 42% and Steps 90%…" -- several types run at
    /// once since WP-63; nil when none is in flight.
    static func text(_ run: SyncRunProgress) -> String? {
        run.inFlightSummary.map { "Syncing \($0)…" }
    }
}
