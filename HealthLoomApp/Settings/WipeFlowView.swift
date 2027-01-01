// WipeFlowView.swift
//
// WP-35 (implementation-plan.md): the "Disconnect & wipe" flow, hosted in
// `SettingsView`. Phases: options (what goes from Apple Health, both off by
// default; recordings ask once more) → running (per-step ledger from
// `WipeCoordinator`, with a stop for Apple Health) → done (restart
// instruction — the store files are gone, so the open container is
// invalid and nothing here touches SwiftData again).
//
// Export is separate and safe: builds the document, writes a temp file,
// and vends a `ShareLink`. Both flows are user-initiated; nothing here
// runs at launch or in the background.

import CoreModel
import GoogleHealthClient
import HealthKit
import SyncKit
import SwiftData
import SwiftUI
import UserNotifications

struct WipeFlowView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .options
    /// Both off (WP-190): each is a choice, and the recordings exist nowhere
    /// else. One switch for both was on by default.
    @State private var deletesImports = false
    @State private var deletesRecordings = false
    @State private var confirmsRecordings = false
    @State private var coordinator: WipeCoordinator?
    @State private var exportURL: URL?
    @State private var exportError: String?

    enum Phase {
        case options
        case running
        case done
    }

    /// Back and Close are there for the options only. Once the run finishes
    /// (success or partial) the store files are gone, so leaving this screen
    /// risks `@Query` fetches against a removed sqlite file plus stale
    /// in-memory singletons (gate caches, tier mirrors, insight prefs): only
    /// a relaunch exits (F4). While it runs, leaving would hide it, not end
    /// it (WP-190).
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemedHeader(title: "Disconnect & wipe") {
                if phase == .options {
                    Button {
                        dismiss()
                    } label: {
                        Text("Close")
                            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                            .foregroundStyle(Theme.accentDeep)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wipe.close")
                }
            }
            .padding(.horizontal, Theme.Inset.screenGutter)

            switch phase {
            case .options:
                // Scrolls: at the large text sizes what gets deleted was cut
                // off, and the button pushed out (WP-188).
                ScrollView { optionsView }
                    .scrollBounceBehavior(.basedOnSize)
            case .running, .done:
                ScrollView {
                    stepLedger
                    if phase == .done { doneView }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Spacer(minLength: 0)
        }
        // Pushed under the floating tab bar but not a `ThemedScreen`, so it
        // reserves the bar's height itself (HomeView).
        .clearsTabBar()
        .background(Theme.canvas.ignoresSafeArea())
        .navigationBarBackButtonHidden(phase != .options)
        .interactiveDismissDisabled(phase != .options)
        // A locked phone suspends the app and seals Apple Health, which would
        // stop a long deletion (WP-190).
        .onChange(of: phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .running
            // Hides the tab bar: another tab would take this screen, and the
            // stop, away while the wipe goes on.
            appEnvironment.isWiping = phase != .options
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var stepLedger: some View {
        if let coordinator {
            WipeStepLedger(
                states: coordinator.states,
                healthKitProgress: coordinator.healthKitProgress,
                onStopHealthKit: coordinator.isStoppingHealthKit ? nil : { coordinator.stopDeletingHealthKit() }
            )
        }
    }

    // MARK: - Options

    private var optionsView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("This signs out of Google (revoking access), deletes saved keys, removes all app data, and resets settings. This cannot be undone.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Inset.screenGutter)
                .padding(.top, 18)

            ThemedSectionHeader(title: "Also delete from Apple Health")
                .padding(.horizontal, Theme.Inset.screenGutter)
            healthToggle(
                "Data copied from Google", isOn: $deletesImports, identifier: "wipe.includeImports",
                note: "Another import brings it back. With years of history, deleting it takes a while."
            )
            healthToggle(
                "Workouts recorded on Apple Watch", isOn: $deletesRecordings, identifier: "wipe.includeRecordings",
                note: "Saved by HealthLoom's watch app, with their routes. Nothing can bring them back. The heart rate and calories the watch measured stay."
            )
            Text("Data from other apps always stays.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Inset.screenGutter)
                .padding(.top, 14)

            ThemedPrimaryButton(title: "Disconnect & wipe", accessibilityIdentifier: "wipe.confirm") {
                if deletesRecordings { confirmsRecordings = true } else { start() }
            }
            // An alert, not a confirmation dialog: that one is a popover here,
            // without a Cancel to see.
            .alert("Delete your watch recordings?", isPresented: $confirmsRecordings) {
                Button("Delete", role: .destructive) { start() }
                    .accessibilityIdentifier("wipe.confirmRecordings")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They are in Apple Health only. Nothing can bring them back.")
            }
            .padding(.horizontal, Theme.Inset.screenGutter)
            .padding(.top, 20)
        }
    }

    private func healthToggle(
        _ title: String, isOn: Binding<Bool>, identifier: String, note: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ThemedPanel {
                ThemedToggleRow(title: title, accessibilityIdentifier: identifier, isOn: isOn)
            }
            Text(note)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Inset.screenGutter)
        .padding(.top, 14)
    }

    /// What goes from Apple Health; nil leaves it alone.
    private var scope: AppDataScope? { AppDataScope(imports: deletesImports, recordings: deletesRecordings) }

    /// "Heart rate: 120,000 deleted, up to March 2024".
    static func progressText(for type: HKObjectType, deleted: Int, reached: Date, locale: Locale = .current) -> String {
        let name = HealthKitSourceDeleter.displayName(for: type)
        let month = reached.formatted(.dateTime.month(.wide).year().locale(locale))
        return "\(name.prefix(1).uppercased())\(name.dropFirst()): \(deleted.formatted(.number.locale(locale))) deleted, up to \(month)"
    }

    private func start() {
        coordinator = WipeCoordinator(deps: liveDeps(), healthKitScope: scope)
        phase = .running
        Task {
            await coordinator?.run()
            // F9: in-memory singletons must match the wiped world
            // (the store files and defaults are gone, but these
            // caches still claim the old state). Consent mirrors
            // re-read wiped defaults (all false); the gate cache
            // drops to absent until the next refresh re-fills.
            // This does NOT make post-wipe navigation safe in
            // general — the open container is still invalid — which
            // is why the done phase stays contained. But IF the
            // user swipe-backs anyway (no public API disables the
            // nav gesture; likelihood recalibrated down on an
            // explicit restart screen), gates fail closed on
            // keychain misses and rows render the true
            // post-wipe state instead of stale presence: confusion
            // risk contained, leak risk nil by construction.
            appEnvironment.tierSettingsStore.resyncFromDefaults()
            appEnvironment.gateCache.reset()
            // WP-156: from memory too, which also clears the watch.
            appEnvironment.runGoals.set(nil)
            phase = .done
        }
    }

    // MARK: - Progress + done

    private var doneView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let coordinator, coordinator.failedSteps.isEmpty {
                Text(coordinator.healthKitIsEmpty ? "Everything HealthLoom saved is deleted." : "Done. What is left in Apple Health stays there.")
                    .font(Theme.font(Theme.Step.lead, .medium, relativeTo: .title3))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Theme.Inset.screenGutter)
                    .padding(.top, 18)
                    .accessibilityIdentifier("wipe.done")
            } else {
                Text("Finished with errors.")
                    .font(Theme.font(Theme.Step.lead, .medium, relativeTo: .title3))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Theme.Inset.screenGutter)
                    .padding(.top, 18)
                    .accessibilityIdentifier("wipe.donePartial")
                Text("Some steps failed (see above). What was deleted stays deleted — fix the cause and run again for the rest.")
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, Theme.Inset.screenGutter)
                    .padding(.top, 8)
                if coordinator?.failedSteps.contains(.revokeGoogle) == true {
                    Link("Your Google account's connections", destination: AppLinks.googleConnections)
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .frame(minHeight: 44)
                        .padding(.horizontal, Theme.Inset.screenGutter)
                        .accessibilityIdentifier("wipe.googleConnections")
                }
            }
            Text("Restart HealthLoom now — the data store was removed while open.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, Theme.Inset.screenGutter)
                .padding(.top, 8)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Live dependencies (WP-35 file scope: this file only)

    private func liveDeps() -> WipeCoordinator.Dependencies {
        let authManager = appEnvironment.googleAuthManager
        let keys = appEnvironment.cloudKeys
        return WipeCoordinator.Dependencies(
            // Round-10 item 1: latch FIRST (the coordinator calls this
            // before revoke) + stop a running backfill loop — from here
            // until relaunch every writer trigger no-ops.
            // Third-party r9: awaited (was fire-and-forget `Task { await stop() }`).
            // The coordinator awaits this before revoke, so the backfill loop's
            // "no loop is running" postcondition holds before any delete step.
            quiesceWriters: {
                WipeQuiesce.latch()
                await appEnvironment.backfillCoordinator.stop()
                // WP-179: a sync or a coach's reply under way would save
                // into what the next steps delete.
                appEnvironment.coachSessionFactory.forget(discardingReply: true)
                await appEnvironment.syncEngine.stopAll()
                // An insight can quote health numbers, and stays in
                // Notification Center until it is cleared.
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            },
            // Revocation failure is recorded in the ledger, never thrown
            // out: the keychain step clears the same secrets locally
            // (`GoogleAuthError` is log-safe by design).
            revokeGoogle: {
                try await authManager.revokeRefreshToken()
            },
            deleteAllKeys: { try await SavedKeys.deleteAll(in: keys) },
            // N3: no copy loop — the deleter dict returns directly.
            deleteHealthKit: { scope, showProgress in
                let types = try HealthKitSourceDeleter.wipeableTypes().map { $0 as HKObjectType }
                // Round-4-sync item 9: server-side delete-by-source —
                // no unbounded fetch, no Swift-side bundle filter.
                return await HealthKitSourceDeleter.deleteAppWrittenLive(
                    types: types,
                    writer: HealthKitWriter(healthStore: HKHealthStore()),
                    scope: scope,
                    onProgress: { type, deleted, reached in
                        showProgress(Self.progressText(for: type, deleted: deleted, reached: reached))
                    }
                )
            },
            // Round-6 item 1: server records first (the alert promises
            // "cannot be undone" — wiped data must not pull back).
            deleteCloudKit: {
                try await appEnvironment.cloudSync.deleteAllCloudData()
            },
            // Round-8 item 3: BOTH steps attempted independently (see
            // `deleteStoreAndExports`) — the old sequential shape
            // aborted before the export sweep when the store delete
            // threw, leaving staged export JSON behind a "cannot be
            // undone" wipe.
            deleteStore: {
                // F3: staged export files are health data too.
                try StoreDeleter.deleteStoreAndExports(
                    deleteStore: { try StoreDeleter.deleteStoreFiles() },
                    deleteExports: { try StoreDeleter.deleteExportFiles() }
                )
            },
            resetDefaults: {
                if let domain = Bundle.main.bundleIdentifier {
                    UserDefaults.standard.removePersistentDomain(forName: domain)
                }
            }
        )
    }
}

/// The per-step ledger, visible during the run and kept on the completion
/// screen — the user should see what happened, especially when a step failed.
struct WipeStepLedger: View {
    let states: [WipeCoordinator.Step: WipeCoordinator.StepState]
    let healthKitProgress: String?
    /// Nil once it was tapped.
    let onStopHealthKit: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(WipeCoordinator.Step.allCases, id: \.self) { step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    icon(step)
                        .frame(width: 20)
                        // A spinner has no baseline of its own.
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Theme.ink)
                        Text(detail(step))
                            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                            .foregroundStyle(Theme.secondary)
                            .accessibilityAddTraits(states[step] == .running ? .updatesFrequently : [])
                        if step == .healthKit, states[step] == .running {
                            stopButton
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, Theme.Inset.screenGutter)
                .padding(.vertical, 10)
                // `.contain`: without it the row's identifier replaces the stop
                // button's.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("wipe.step.\(step.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 18)
    }

    @ViewBuilder
    private var stopButton: some View {
        if let onStopHealthKit {
            Button {
                onStopHealthKit()
                AccessibilityNotification.Announcement("Stopping").post()
            } label: {
                Text("Stop and keep the rest")
                    .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .footnote))
                    .foregroundStyle(Theme.accentDeep)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("wipe.stopHealthKit")
        } else {
            Text("Stopping…")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .frame(minHeight: 44)
        }
    }

    private func icon(_ step: WipeCoordinator.Step) -> some View {
        // Decorative: the adjacent detail text carries the status.
        Group {
            switch states[step] {
            case .done:
                Image(systemName: "checkmark.circle").foregroundStyle(Theme.accent).accessibilityHidden(true)
            case .failed:
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.accent).accessibilityHidden(true)
            case .running:
                ProgressView().controlSize(.mini).tint(Theme.accent)
            default:
                Image(systemName: "circle").foregroundStyle(Theme.tertiary).accessibilityHidden(true)
            }
        }
        .font(.system(size: 16, weight: .light))
    }

    private func detail(_ step: WipeCoordinator.Step) -> String {
        switch states[step] {
        case .done(let detail): return detail
        case .failed(let message): return "Failed: \(message)"
        case .running: return (step == .healthKit ? healthKitProgress : nil) ?? "Working…"
        default: return "Waiting"
        }
    }
}
