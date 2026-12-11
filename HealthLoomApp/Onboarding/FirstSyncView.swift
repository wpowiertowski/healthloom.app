// FirstSyncView.swift
//
// WP-10 (implementation-plan.md): onboarding step 4 of 4 -- calls
// `SyncEngine.syncAll(types:)` for the four P0 types once, on appearance,
// and reports the per-type outcome before handing off to the dashboard.
//
// Real API discovered here (progress.md's WP-09 entry, `SyncEngine.swift`):
// `syncAll(types:)` runs every type *sequentially* and never throws --
// `sync(type:)` always resolves to a `SyncOutcome` (see `FirstSyncRowState`), so a
// single failing type (e.g. Google 401/429 -- architecture.md §6) never
// blocks the other three or crashes onboarding; the failure just renders as
// an error line here, and again later as the dashboard's per-type error
// state (architecture.md's "errors render rather than vanish").

import SwiftUI
import SyncKit

struct FirstSyncView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    /// Onboarding-skip-Google: when true the view renders the Google-less state
    /// (honest copy, per-type rows replaced by the not-connected state) and NEVER
    /// calls `syncAll` — without credentials it would only mint per-type error rows
    /// and lie with "Pulling ... from Google" copy. Carried by `OnboardingStep.
    /// firstSync(googleSkipped:)`; no other value is representable.
    var googleSkipped: Bool = false
    var onFinished: () -> Void

    @State private var isSyncing = true
    @State private var outcomes: [SyncOutcome] = []

    var body: some View {
        OnboardingScaffold(
            step: .firstSync,
            symbol: googleSkipped ? "checkmark.circle" : (isSyncing ? nil : "checkmark.circle"),
            title: googleSkipped ? "You're Set Up" : (isSyncing ? "First Sync" : "First Sync Complete"),
            message: googleSkipped
                ? "Google isn't connected, so there's nothing to pull yet. Health data you record on this iPhone still appears on your dashboard, and you can connect Google any time from Settings."
                : (isSyncing
                    ? "Pulling your steps, heart rate, weight, and sleep from Google."
                    : "Here's what came across. Any type that failed keeps its place and retries on the next sync.")
        ) {
            if googleSkipped {
                // No spinner, no per-type rows: nothing was pulled and nothing
                // failed. The title/message above carry the state; the skip-path
                // UI test pins this screen by its "You're Set Up" title.
                EmptyView()
            } else if isSyncing {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.accent)
                    Text("Syncing your data from Google...")
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.top, 20)
                .accessibilityIdentifier("onboarding.firstSync.progress")
            } else {
                // `InstrumentPanel`'s form (TodayComponents.swift): hairline-
                // separated rows on a square surface, stroked in border.
                VStack(spacing: 0) {
                    ForEach(Array(outcomes.enumerated()), id: \.element.dataType) { index, outcome in
                        if index > 0 { Rectangle().fill(Theme.border).frame(height: 1) }
                        FirstSyncOutcomeRow(outcome: outcome)
                    }
                }
                .background(Rectangle().fill(Theme.surface))
                .overlay(Rectangle().stroke(Theme.border))
                .padding(.top, 20)
                .accessibilityIdentifier("onboarding.firstSync.summary")
                // Once, under the rows: the step that unblocks every
                // needs-permission row.
                if outcomes.contains(where: { FirstSyncRowState($0.status) == .needsPermission }) {
                    Text(SyncStatus.needsPermissionText)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 10)
                        .accessibilityIdentifier("onboarding.firstSync.needsPermission")
                }
            }
        } actions: {
            if googleSkipped || !isSyncing {
                OnboardingPrimaryButton(
                    title: "Continue to Dashboard",
                    accessibilityIdentifier: "onboarding.firstSync.continue",
                    action: onFinished
                )
            }
        }
        // No container-level identifier -- see WelcomeView.swift's note: it
        // would override the more specific `onboarding.firstSync.progress`/
        // `.summary`/`.continue` identifiers set on the children above.
        .task {
            // Skipped leg: no credentials, no sync — the task is a no-op so the
            // screen cannot flash "Pulling ... from Google" or mint error rows.
            guard !googleSkipped else { return }
            outcomes = await appEnvironment.syncEngine.syncAll(types: AppEnvironment.p0Types)
            isSyncing = false
        }
    }
}

/// How a first-sync row reads, from its outcome's status. Exhaustive, so
/// a new `SyncStatus` is a compile error here, not a row labeled "Failed".
enum FirstSyncRowState: Equatable {
    case synced
    /// HealthKit refused for authorization: a step for the user, not a fault.
    case needsPermission
    case failed

    init(_ status: SyncStatus) {
        switch status {
        case .ok: self = .synced
        case .needsPermission: self = .needsPermission
        // Cancelled reads as failed here: onboarding never cancels the
        // first sync, so a stop means it did not finish.
        case .error, .cancelled: self = .failed
        }
    }
}

/// One per-type result row, shaped like `TodayMetricRowView`: name on the
/// left, value on the right, and a failed type marked with that view's own
/// 2 pt rust attention bar rather than a system `.red` icon -- the palette
/// has no red (see OnboardingScaffold.swift's error-panel note). A type
/// waiting on Health access gets no bar: the guidance under the rows says
/// what to do.
private struct FirstSyncOutcomeRow: View {
    let outcome: SyncOutcome

    private var state: FirstSyncRowState { FirstSyncRowState(outcome.status) }

    private var valueText: String {
        switch state {
        // Plain `String` (not an inline string-interpolation literal):
        // `Text(LocalizedStringKey)` applies locale-aware grouping to
        // interpolated numbers by default (see SyncTypeRow.swift's note on
        // the same gotcha, found via a real simulator run).
        case .synced: return String(outcome.itemCount) + " item(s)"
        case .needsPermission: return SyncStatus.needsPermissionLabel
        case .failed: return "Failed"
        }
    }

    private var accessibilityText: String {
        switch state {
        case .synced: return "\(outcome.dataType.rawValue): \(outcome.itemCount) items"
        case .needsPermission: return "\(outcome.dataType.rawValue): \(SyncStatus.needsPermissionLabel)"
        case .failed: return "\(outcome.dataType.rawValue): failed"
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if state == .failed {
                Rectangle().fill(Theme.accent).frame(width: 2).frame(maxHeight: .infinity)
            }
            HStack {
                Text(outcome.dataType.rawValue)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(valueText)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(state == .failed ? Theme.accentDeep : Theme.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}
