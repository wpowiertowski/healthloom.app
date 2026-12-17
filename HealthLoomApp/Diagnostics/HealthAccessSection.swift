// HealthAccessSection.swift
//
// WP-119: the Sync Log's Apple Health access check. Asks HealthKit, per type,
// about the exact sets HealthLoom's permission sheet requests
// (`SyncPreferences.healthAccessReport`), without showing a sheet. It names
// the types that would bring the launch catch-up's sheet back -- on the
// owner's phone, Flights Climbed and Respiratory Rate kept reappearing while
// Settings showed both allowed. Runs only when tapped: a type's request
// status costs one HealthKit call, about forty per check.

import SwiftUI
import SyncKit

struct HealthAccessSection: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @State private var report: HealthAccessReport?
    @State private var isChecking = false
    @State private var failure: String?

    static let note = "Asks Apple Health, without showing a permission sheet, which data types it would still ask you about."
    static let checkTitle = "Check Apple Health Access"
    static let allSettled = "Apple Health has an answer for every type. No permission sheet should appear."

    var body: some View {
        ThemedSectionHeader(title: "Apple Health Access", note: Self.note, noteAccessibilityIdentifier: "synclog.healthAccess.note")
        ThemedPanel {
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
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.wholeRequestLine(report))
                        .foregroundStyle(Theme.ink)
                    if report.needingAttention.isEmpty {
                        Text(Self.allSettled)
                    } else {
                        ForEach(report.needingAttention) { entry in
                            Text(entry.summary)
                        }
                        Text("\(report.settledCount) other type(s) answered.")
                    }
                }
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("synclog.healthAccess.report")
            }
        }
    }

    static func wholeRequestLine(_ report: HealthAccessReport) -> String {
        switch report.wholeRequestWouldAsk {
        case .yes: return "At launch, HealthLoom would show the permission sheet."
        case .no: return "At launch, HealthLoom would not show the permission sheet."
        case .unknown: return "Apple Health couldn't say whether the permission sheet would show."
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
