// HealthAccessSection.swift
//
// WP-119: the Sync Log's Apple Health access check. Asks HealthKit, per type,
// about the exact sets HealthLoom's one permission request asks for
// (`SyncPreferences.healthAccessReport`), without showing a sheet. It names
// the types that would bring the launch catch-up's sheet back -- on the
// owner's phone it found Flights Climbed and Respiratory Rate, whose write
// permission the activity detail's separate read request kept undoing
// (fixed by WP-122's single request).
// Runs only when tapped: a type's status costs one HealthKit call, about
// fifty per check. Above it, the report the launch catch-up saved the last
// time it showed the sheet (`LaunchHealthSheetRecord`, review F1).

import SwiftUI
import SyncKit

struct HealthAccessSection: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @State private var report: HealthAccessReport?
    @State private var isChecking = false
    @State private var failure: String?

    static let note = "Asks Apple Health, without showing a permission sheet, which data types it would still ask you about."
    static let checkTitle = "Check Apple Health Access"
    static let lastLaunchTitle = "Before the last permission sheet at launch"

    var body: some View {
        ThemedSectionHeader(title: "Apple Health Access", note: Self.note, noteAccessibilityIdentifier: "synclog.healthAccess.note")
        ThemedPanel {
            if let last = LaunchHealthSheetRecord().last {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Self.lastLaunchTitle), \(last.at.formatted(date: .abbreviated, time: .shortened)):")
                        .foregroundStyle(Theme.ink)
                    Text(last.text)
                }
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("synclog.healthAccess.lastLaunch")
                ThemedRowDivider()
            }

            Button(action: check) {
                HStack {
                    Text(Self.checkTitle)
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    if isChecking { ProgressView() }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isChecking)
            .accessibilityIdentifier("synclog.healthAccess.check")

            if let failure {
                ThemedRowDivider()
                ThemedErrorText(message: failure, accessibilityIdentifier: "synclog.healthAccess.error")
                    .padding(.horizontal, 16).padding(.vertical, 11)
            } else if let report {
                ThemedRowDivider()
                Text(report.text)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(Theme.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .accessibilityIdentifier("synclog.healthAccess.report")
            }
        }
    }

    private func check() {
        isChecking = true
        failure = nil
        Task {
            defer { isChecking = false }
            do {
                report = try await SyncPreferences.healthAccessReport(appEnvironment.healthKitAuth)
            } catch {
                report = nil
                failure = "Couldn't check Apple Health access: \(SyncLogRedactor.redact(String(describing: error)))"
            }
        }
    }
}
