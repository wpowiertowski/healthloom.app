// FirstSyncView.swift
//
// WP-10 (implementation-plan.md): onboarding step 4 of 4 -- the first sync.
//
// WP-117 (owner feedback): the step used to call `SyncEngine.syncAll` for
// the four P0 types and hold the user on a spinner until every type
// finished, with no sense of how long. It now starts the first sync as
// the app's own Sync Now run (`ForegroundSync.startManualSync`): every
// type Sync Now walks, a progress bar with the types in flight
// (`SyncRunProgressView`, the Data tab's), and Continue from the start. The
// run belongs to `AppEnvironment`, not this view, so leaving onboarding
// mid-sync doesn't stop it: it keeps its background time and the Data tab
// picks up its progress.

import CoreModel
import SwiftData
import SwiftUI
import SyncKit

struct FirstSyncView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    /// Onboarding-skip-Google: when true the view renders the Google-less state
    /// (honest copy, no progress) and NEVER starts a sync -- without
    /// credentials it would only mint per-type error rows and lie with
    /// "Pulling ... from Google" copy. Carried by `OnboardingStep.
    /// firstSync(googleSkipped:)`; no other value is representable.
    var googleSkipped: Bool = false
    var onFinished: () -> Void

    /// Whether this step has asked for the sync. Until then it reads as
    /// syncing, so the first frame never says "complete".
    @State private var hasStarted = false
    @Query private var syncStates: [SyncState]

    private var run: SyncRunProgress? { appEnvironment.foregroundSync.progress }
    private var isSyncing: Bool { !hasStarted || run != nil }

    var body: some View {
        OnboardingScaffold(
            step: .firstSync,
            symbol: googleSkipped || !isSyncing ? "checkmark.circle" : nil,
            title: googleSkipped ? "You're Set Up" : (isSyncing ? "First Sync" : "First Sync Complete"),
            message: googleSkipped
                ? "Google isn't connected, so there's nothing to pull yet. Health data you record on this iPhone still appears on your dashboard, and you can connect Google any time from Settings."
                : (isSyncing ? Self.syncingMessage : Self.completeMessage)
        ) {
            if googleSkipped {
                // No progress, nothing pulled, nothing failed. The title and
                // message carry the state; the skip-path UI test pins this
                // screen by its "You're Set Up" title.
                EmptyView()
            } else if isSyncing {
                Group {
                    if let run {
                        SyncRunProgressView(run: run, identifierPrefix: "onboarding.firstSync")
                    } else {
                        // The first frame, before the task starts the run.
                        ProgressView().tint(Theme.accent)
                    }
                }
                .padding(.top, 20)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("onboarding.firstSync.progress")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    // A type that didn't finish (an error, or iOS stopping the
                    // run) retries on the next sync; say so rather than let
                    // "done" read as "all in" (WP-117 review F2).
                    if Self.anyDidntFinish(syncStates) {
                        Text(Self.didntFinishNote)
                            .accessibilityIdentifier("onboarding.firstSync.didntFinish")
                    }
                    // The step that unblocks every needs-permission type.
                    if Self.anyNeedsPermission(syncStates) {
                        Text(SyncStatus.needsPermissionText)
                            .accessibilityIdentifier("onboarding.firstSync.needsPermission")
                    }
                }
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .padding(.top, 20)
            }
        } actions: {
            OnboardingPrimaryButton(
                title: googleSkipped || !isSyncing ? "Continue to Dashboard" : Self.continueWhileSyncingTitle,
                accessibilityIdentifier: "onboarding.firstSync.continue",
                action: onFinished
            )
        }
        // No container-level identifier -- see WelcomeView.swift's note: it
        // would override the more specific `onboarding.firstSync.progress`/
        // `.needsPermission`/`.continue` identifiers set on the children above.
        .task {
            // Skipped leg: no credentials, no sync -- the task is a no-op so the
            // screen cannot flash "Pulling ... from Google".
            guard !googleSkipped, !hasStarted else { return }
            // `.skip`: a run already under way (a Health grant at launch) is
            // this sync; the progress shows it. A gate that holds the run
            // back starts nothing, and the step reads as complete.
            appEnvironment.foregroundSync.startManualSync(whileRunning: .skip)
            hasStarted = true
        }
    }

    static let syncingMessage = "Pulling your data from Google. The first sync can take a few minutes. You can start using HealthLoom now: the sync keeps going in the background, and the Data tab shows how far it has got."
    static let completeMessage = "The first sync is done. The Data tab shows each type's latest sync, and HealthLoom keeps it up to date."
    static let continueWhileSyncingTitle = "Continue While It Syncs"
    static let didntFinishNote = "Some types didn't finish. They try again on the next sync; the Data tab shows which."

    /// Whether any type's last sync stopped on Apple Health access.
    static func anyNeedsPermission(_ states: [SyncState]) -> Bool {
        states.contains { $0.lastStatus == SyncStatus.needsPermission.rawValue }
    }

    /// Whether any type's last sync failed or was stopped before it finished.
    static func anyDidntFinish(_ states: [SyncState]) -> Bool {
        states.contains {
            $0.lastStatus == SyncStatus.error.rawValue || $0.lastStatus == SyncStatus.cancelled.rawValue
        }
    }
}
