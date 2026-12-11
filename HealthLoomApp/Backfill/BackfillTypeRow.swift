// BackfillTypeRow.swift
//
// WP-15 (implementation-plan.md) step 3: "progress per type ('Mar 2026 …
// done' style)." One row per type `BackfillView` walks, driven entirely by
// a `BackfillTypeStatus` snapshot (SyncKit, `Backfill/BackfillTypes.swift`)
// -- this view never talks to `BackfillCoordinator` directly, matching
// `SyncTypeRow`/`LocalOnlyTypeRow`'s own "dumb row, smart container" split
// (`Dashboard/SyncTypeRow.swift`, `Dashboard/LocalOnlyTypeRow.swift`).
//
// Same "identifiers only on leaves" rule those two files' own progress.md
// notes established (a container-level `.accessibilityIdentifier` was
// observed, via a real `xcodebuild test` accessibility snapshot, to
// clobber its children's more specific ones) -- every sub-value below
// carries its own `backfill.row.<type>.*` identifier, a namespace distinct
// from both `dashboard.row.*` and `dashboard.localRow.*`.

import CoreModel
import SwiftUI
import SyncKit

struct BackfillTypeRow: View {
    let status: BackfillTypeStatus

    // WP-33 follow-on (Shared/ThemedChrome.swift): Yacht club presentation --
    // rust/gray status dot instead of the green/red SF Symbol, plus the 2 pt
    // rust attention bar on errored rows. Copy and identifiers unchanged.
    var body: some View {
        ZStack(alignment: .leading) {
            if status.lastError != nil { ThemedAttentionBar() }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                        .accessibilityIdentifier("backfill.row.\(status.dataType.rawValue).statusIcon")
                    Text(displayName)
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("backfill.row.\(status.dataType.rawValue).name")
                    Spacer()
                }
                // Progress reading (D16.3), tabular so it does not jitter
                // as the numbers tick up.
                Text(progressText)
                    .font(Theme.mono(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("backfill.row.\(status.dataType.rawValue).progress")
                switch status.issue {
                case .error(let message):
                    ThemedErrorText(
                        message: message,
                        accessibilityIdentifier: "backfill.row.\(status.dataType.rawValue).error"
                    )
                // A step for the user, not a fault: plain secondary text and
                // no attention bar, the Data tab's `SyncTypeRow` treatment.
                case .needsPermission:
                    Text(SyncStatus.needsPermissionText)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption2))
                        .foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("backfill.row.\(status.dataType.rawValue).needsPermission")
                case nil:
                    EmptyView()
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
        }
    }

    private var displayName: String {
        switch status.dataType {
        case .steps: return "Steps"
        case .heartRate: return "Heart Rate"
        case .weight: return "Weight"
        case .sleep: return "Sleep"
        case .distance: return "Distance"
        case .floors: return "Floors"
        case .activeEnergyBurned: return "Active Energy"
        case .dailyRestingHeartRate: return "Resting Heart Rate"
        case .exercise: return "Exercise"
        case .nutritionLog: return "Nutrition"
        // Every other syncable type falls through to here, and this list has
        // grown well past the hand-written cases above -- rendering the raw
        // `active_minutes`/`blood_glucose` identifiers next to properly
        // titled rows looked like a bug. `GoogleDataType.displayName` applies
        // the same title-casing `SettingsView.displayName(_:)` and
        // `SyncLogRow.displayName` use for the same enum.
        default:
            return status.dataType.displayName
        }
    }

    /// Rust once the walk is complete, gray while it is still running or
    /// errored -- an errored row is additionally marked by the 2 pt bar and
    /// `Theme.accentDeep` error text, never by dot color alone. See
    /// ThemedChrome.swift's "Status colors".
    private var statusDotColor: Color {
        status.issue == nil && status.isComplete ? Theme.accent : Theme.gray
    }

    /// WP-15 step 3's own illustrative style: "Mar 2026 … done" once the
    /// horizon is reached; "Reached Mar 2026" mid-walk; "Not started yet"
    /// before the very first chunk.
    private var progressText: String {
        guard let reached = status.reachedDate else { return "Not started yet" }
        let label = Self.monthYearFormatter.string(from: reached)
        return status.isComplete ? "\(label) … done" : "Reached \(label)"
    }

    private static let monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return formatter
    }()
}

#Preview {
    List {
        BackfillTypeRow(status: BackfillTypeStatus(
            dataType: .steps,
            reachedDate: Date().addingTimeInterval(-200 * 24 * 3600),
            horizonDate: Date().addingTimeInterval(-365 * 24 * 3600),
            isComplete: false,
            issue: nil
        ))
        BackfillTypeRow(status: BackfillTypeStatus(
            dataType: .weight,
            reachedDate: Date().addingTimeInterval(-90 * 24 * 3600),
            horizonDate: Date().addingTimeInterval(-90 * 24 * 3600),
            isComplete: true,
            issue: nil
        ))
        BackfillTypeRow(status: BackfillTypeStatus(
            dataType: .sleep,
            reachedDate: nil,
            horizonDate: Date().addingTimeInterval(-90 * 24 * 3600),
            isComplete: false,
            issue: nil
        ))
        BackfillTypeRow(status: BackfillTypeStatus(
            dataType: .heartRate,
            reachedDate: Date().addingTimeInterval(-30 * 24 * 3600),
            horizonDate: Date().addingTimeInterval(-365 * 24 * 3600),
            isComplete: false,
            issue: .error("Google 429: rate limited - will retry automatically")
        ))
        BackfillTypeRow(status: BackfillTypeStatus(
            dataType: .exercise,
            reachedDate: nil,
            horizonDate: Date().addingTimeInterval(-365 * 24 * 3600),
            isComplete: false,
            issue: .needsPermission
        ))
    }
}
