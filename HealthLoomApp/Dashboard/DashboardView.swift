// DashboardView.swift
//
// WP-10 (implementation-plan.md step 2): "Dashboard list: 4 types x
// (last-sync time, item count, status icon, error text) driven by
// SyncState; a 'Sync now' button calling syncAll; a data-freshness header
// ('data reaches Google ~15 min after device sync' -- set expectations,
// D-context §1)."
//
// Driven by `@Query` over CoreModel's `SyncState` (SwiftData), reading from
// whichever `ModelContainer` `HealthLoomApp` put in the environment via
// `.modelContainer(_:)` -- production, or an in-memory one seeded by
// `AppEnvironment.seedDashboardFixtures` under `-UITestSeedData`. "Sync now"
// starts `AppEnvironment.foregroundSync` (WP-53) -- the same run onboarding's
// `FirstSyncView` starts (WP-117), owned outside this view so it survives
// tab switches and leaving onboarding; `@Query` picks up whatever
// that run persists to `SyncState` without this view re-fetching manually.
//
// WP-14 (implementation-plan.md): a second `@Query`, over CoreModel's
// `LocalSample`, drives a second section for the four `.localOnly`-writability
// types (architecture.md D2) -- these don't have a `SyncState` row of their
// own to key off of (they never touch HealthKit), so they're grouped
// client-side by `LocalSample.dataType` instead and rendered via
// `LocalOnlyTypeRow`, not `SyncTypeRow`. `syncNow()` walks every syncable
// type (round-6 item 9), local-only ones included, and every connect path
// asks for `SyncPreferences.consentScopes()` -- the scopes of exactly those
// types (WP-52; asking only for P0's scopes left the rest 403ing against a
// real account), after Google's data disclosure for them (WP-115).

import CoachKit
import CoreModel
import SwiftData
import SwiftUI
import UIKit

struct DashboardView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Query(sort: \SyncState.dataType) private var syncStates: [SyncState]
    @State private var isConnectingGoogle = false
    @Environment(\.locale) private var locale
    @Environment(\.unitPreferences) private var units
    @State private var connectError: String?

    /// Onboarding-skip-Google: read live from defaults every render (no cached copy
    /// to go stale across the Settings connect flow).
    private var googleSkipped: Bool { GoogleConnectionSetting().isSkipped }

    /// WP-53: the run lives in `AppEnvironment`, not this view's `@State`,
    /// so leaving the tab mid-sync doesn't reset the spinner.
    private var isSyncing: Bool { appEnvironment.foregroundSync.isRunning }

    /// How to read the "Your Data" rows (WP-80).
    static let yourDataNote = "Values are 7-day averages of full days.\nToday page shows the latest readings."

    private var orderedRows: [(GoogleDataType, SyncState?)] {
        AppEnvironment.p0Types.map { type in
            (type, syncStates.first { $0.dataType == type.rawValue })
        }
    }

    @State private var pacedRefresh = PacedRefresh()

    /// WP-56: 7-day vs 30-day trends from Apple Health, per P0 row, and
    /// WP-67's in-app summaries -- the last known ones until a refresh
    /// lands (WP-81), so the rows never open empty.
    private var values: DataTabSnapshot { appEnvironment.dataTabValues.snapshot }

    private var localOnlyRows: [(GoogleDataType, LocalRowSummary)] {
        AppEnvironment.p1LocalOnlyTypes.map { type in (type, values.localSummaries[type] ?? .empty) }
    }

    // WP-33 follow-on: the stock `List` this screen shipped with is replaced
    // by the Yacht club panel layout (`Shared/ThemedChrome.swift`) so the
    // Data tab matches Today. Structure, data flow, copy and every
    // accessibility identifier are unchanged -- only the presentation.
    var body: some View {
        ThemedScreen(title: "HealthLoom") {
            // The toolbar's two items, redrawn as themed header actions
            // (the system navigation bar is hidden for tab roots -- see
            // ThemedChrome.swift's "Navigation chrome" note).
            NavigationLink(destination: SettingsView(chrome: .pushed)) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 24, height: 24)
                    // WP-37: 44pt touch target (the 24pt glyph alone
                    // fails the hit-region audit).
                    .padding(10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("dashboard.settings")

            ThemedIconButton(
                systemImage: "arrow.triangle.2.circlepath",
                accessibilityLabel: "Sync Now",
                accessibilityIdentifier: "dashboard.syncNow",
                isBusy: isSyncing,
                action: syncNow
            )
            .disabled(isSyncing)
        } content: {
            ephemeralStoreWarning
                .padding(.top, 18)
            googleConnectPanel
            freshnessHeader
                .padding(.top, 18)
            syncProgress

            // WP-80: how to read the rows' numbers -- averages, not latest
            // readings (Today shows those), and today isn't in them yet.
            ThemedSectionHeader(
                title: "Your Data",
                note: DashboardView.yourDataNote,
                noteAccessibilityIdentifier: "dashboard.yourData.note"
            )
            ThemedPanel {
                ForEach(Array(orderedRows.enumerated()), id: \.element.0) { index, row in
                    if index > 0 { ThemedRowDivider() }
                    SyncTypeRow(
                        type: row.0, state: row.1, trend: trendText(for: row.0),
                        latestReading: DataTrendProvider.latest(
                            ownSampleEnd: values.latestReadings[row.0], feedPointEnd: row.1?.latestPointEnd
                        )
                    )
                }
            }

            ThemedSectionHeader(title: "Not in Apple Health")
            ThemedPanel {
                ForEach(Array(localOnlyRows.enumerated()), id: \.element.0) { index, row in
                    if index > 0 { ThemedRowDivider() }
                    LocalOnlyTypeRow(type: row.0, summary: row.1)
                }
            }

            // WP-15 / WP-12b nav links, unchanged in behavior -- now one
            // panel of themed rows rather than two bare `List` sections.
            ThemedSectionHeader(title: "More")
            ThemedPanel {
                ThemedNavRow(
                    title: "Historical Backfill",
                    accessibilityIdentifier: "dashboard.backfill.link"
                ) {
                    BackfillView()
                }
                ThemedRowDivider()
                ThemedNavRow(
                    title: "Activities",
                    accessibilityIdentifier: "dashboard.activities.link"
                ) {
                    ActivitiesView(chrome: .pushed)
                }
            }
        }
        // WP-56: trends load on appear and again whenever a Sync Now starts
        // or finishes (the run's end brings new days into Apple Health).
        // WP-74: and whenever any sync lands data -- background syncs and
        // backfill never flip `isRunning`, so the rows went stale.
        // WP-81: the two sources load side by side.
        // WP-187: one refresh at a time, and while a sync lands data at most
        // one every few seconds (`PacedRefresh`). Sync Now's start and end
        // don't wait.
        .onChange(of: Self.refreshKey(syncStates, isSyncing: appEnvironment.foregroundSync.isRunning)) { old, new in
            pacedRefresh.changed(urgently: old.isSyncing != new.isSyncing)
        }
        .task {
            await pacedRefresh.run { await refreshRows() }
        }
    }

    /// Reads every row's numbers again; false when that wasn't possible.
    private func refreshRows() async -> Bool {
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        let summarizer = LocalRowSummarizer(modelContainer: appEnvironment.modelContainer)
        let p0Types = AppEnvironment.p0Types
        let localTypes = AppEnvironment.p1LocalOnlyTypes
        let provider = DataTrendProvider()
        async let trends = provider.trends(for: p0Types)
        async let latestReadings = provider.latestReadings(for: p0Types)
        async let localSummaries = summarizer.summaries(for: localTypes, now: Date(), calendar: .current)
        let fresh = await DataTabSnapshot(
            trends: trends, localSummaries: localSummaries, latestReadings: latestReadings
        )
        // A refresh while the phone is locked (a Sync Now run ending
        // on the lock) reads a sealed Apple Health: every query comes
        // back empty, and keeping that would open the tab on "No recent
        // data" after the unlock (WP-89 review F5).
        guard !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable else { return false }
        appEnvironment.dataTabValues.update(fresh)
        return true
    }

    /// What the trends and in-app rows depend on: whether Sync Now is
    /// running, and per type its last sync, backfill progress and item
    /// count -- every sync path (Sync Now, background, backfill) writes
    /// these, and `syncStates` is a live query (WP-74).
    struct RefreshKey: Hashable {
        struct Row: Hashable {
            let dataType: String
            let lastSyncedAt: Date?
            let backfillCursor: Date?
            let itemCount: Int
        }
        let rows: [Row]
        let isSyncing: Bool
    }

    static func refreshKey(_ states: [SyncState], isSyncing: Bool) -> RefreshKey {
        RefreshKey(
            rows: states.map {
                RefreshKey.Row(dataType: $0.dataType, lastSyncedAt: $0.lastSyncedAt, backfillCursor: $0.backfillCursor, itemCount: $0.itemCount)
            }.sorted { $0.dataType < $1.dataType },
            isSyncing: isSyncing
        )
    }

    /// Names the types in flight during Sync Now (WP-53): a first heart-rate
    /// sync runs for minutes and logs nothing until it finishes, so without
    /// this the tab looks done while it's still working. WP-89: with each
    /// type's percentage, over a bar for the whole run. WP-117: the view is
    /// shared with onboarding's first sync.
    @ViewBuilder
    private var syncProgress: some View {
        if let run = appEnvironment.foregroundSync.progress {
            SyncRunProgressView(run: run, identifierPrefix: "dashboard")
                .padding(.top, 12)
        }
    }

    private func trendText(for type: GoogleDataType) -> DataTrendText {
        guard let metric = DataTrendMetric(type) else { return .empty }
        return DataTrendText.make(
            values.trends[type],
            metric: metric,
            locale: locale,
            units: units
        )
    }

    private var freshnessHeader: some View {
        ThemedCallout(
            title: "About data freshness",
            message: "Your Fitbit or Pixel Watch reaches Google roughly every 15 minutes while the Google Health app is open. HealthLoom then pulls from Google each time you sync below -- this isn't a live feed.",
            accessibilityIdentifier: "dashboard.freshnessHeader"
        )
    }

    /// Loud ephemeral-store banner (round-6 item 3): when the on-disk
    /// store failed to open, the session runs on a throwaway memory
    /// store — say so up front instead of reporting success while
    /// discarding everything at relaunch.
    @ViewBuilder
    private var ephemeralStoreWarning: some View {
        if appEnvironment.isStoreEphemeral {
            ThemedCallout(
                title: "Temporary data mode",
                message: "HealthLoom couldn't open its saved data. Everything works, but nothing will persist until you restart the app.",
                accessibilityIdentifier: "dashboard.ephemeralStoreWarning"
            )
        }
    }

    /// Google-not-connected panel (onboarding-skip-Google): an inline Connect
    /// affordance INSTEAD of red per-type errors. Per-type rows below stay in their
    /// never-synced idle state (no `syncAll` ever runs while skipped, so no error
    /// rows can mint); this panel is the honest state + the way back.
    @ViewBuilder
    private var googleConnectPanel: some View {
        if googleSkipped {
            ThemedPanel {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Google isn't connected")
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Theme.ink)
                    Text("Your daily activity lives in Google — connect the account linked to your Fitbit or Pixel Watch to start syncing.")
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let connectError {
                        Text(connectError)
                            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                            .foregroundStyle(Theme.accentDeep)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ThemedPrimaryButton(
                        title: "Connect Google",
                        isLoading: isConnectingGoogle,
                        accessibilityIdentifier: "dashboard.connectGoogle",
                        action: connectGoogle
                    )
                    .disabled(isConnectingGoogle || isSyncing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .padding(.top, 18)
            // A container, so the panel's identifier doesn't replace its
            // Connect Google button's (WP-115's UI test taps that button).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dashboard.googleConnectPanel")
        }
    }

    private func connectGoogle() {
        isConnectingGoogle = true
        connectError = nil
        let scopes = SyncPreferences.consentScopes()
        Task {
            // WP-115: Google's data disclosure first, then Google's full
            // consent for the same scopes.
            let result = await appEnvironment.googleDisclosure.requestFullConsent(
                to: scopes, via: appEnvironment.consentCoordinator
            )
            isConnectingGoogle = false
            // A success clears the onboarding skip in the coordinator (WP-117).
            if result == .success {
                syncNow()
            } else {
                connectError = result.problem
            }
        }
    }

    private func syncNow() {
        // Gates (wipe latched → never dispatch, third-party r9; Google
        // skipped → the panel above owns that state) and the type list
        // (round-6 item 9: every syncable type minus disabled) live in
        // `startManualSync`, shared with the launch Health grant.
        appEnvironment.foregroundSync.startManualSync(whileRunning: .skip)
    }
}

#Preview {
    // The app shell (HomeView) supplies the stack in the running app.
    NavigationStack { DashboardView() }
        .environment(AppEnvironment())
}
