// SettingsView.swift
//
// WP-17 (implementation-plan.md): "Settings screen: per-type sync toggles
// (grouped by Google scope); enabling a type whose scope isn't granted
// triggers `ensure(scopes:)` incremental consent; disabling stops sync but
// keeps written data (deletion is WP-35's wipe)."
//
// Grouping: one `List` section per `GoogleDataType.Scope`
// (`.activityAndFitness`/`.healthMetrics`/`.sleep`/`.nutrition`/`.ecg`/`.irn`,
// CoreModel), over `SyncPreferences.syncableTypes` -- every non-`.skip`
// `GoogleDataType`, per that file's header note.
//
// **`ensure(scopes:)` already existed** -- this WP did not need to add
// anything to `GoogleAuthManager` (GoogleHealthClient, WP-04): read
// `GoogleAuthManager+Consent.swift` before assuming otherwise, and found
// `public func ensure(scopes: [GoogleDataType.Scope], presentationContextProvider:)
// async throws(GoogleAuthError) -> Bool`, which already computes the missing
// subset via `missingHealthScopes(from:)` and only presents consent for that
// subset (returns `true`/no UI if nothing was missing) -- exactly WP-17's
// "incremental consent" ask, word for word. `IncrementalConsentPresenter`
// (this folder) supplies the one thing `ensure` needs beyond scopes: an
// `ASWebAuthenticationPresentationContextProviding`.
//
// Toggling a type OFF does not touch HealthKit/`LocalSample` data already
// written (WP-35's wipe flow is separate, out of scope here) -- it only
// updates `SyncPreferences`, which callers of `syncAll(types:)` are expected
// to consult (see that file's header note on the two known call sites).
//
// WP-18 (implementation-plan.md) addendum: one additive `Section` below adds
// a `NavigationLink` to the new "Sync Log" viewer (`HealthLoomApp/Diagnostics/
// SyncLogView.swift`) -- this is the one small nav-link edit that WP's scope
// fence explicitly allows in this file; nothing above this comment block
// changed.

import Combine
import CoreModel
import GoogleHealthClient
import SwiftData
import SwiftUI
import SyncKit

struct SettingsView: View {
    /// Reachable both as a tab root (`HomeView`) and pushed from the Data
    /// dashboard's gear -- see ThemedChrome.swift's "Navigation chrome".
    var chrome: ScreenChrome = .tabRoot

    @Environment(AppEnvironment.self) private var appEnvironment
    @State private var preferences = SyncPreferences()
    // WP-12b: the watch-priority toggle (architecture.md D13.5), titled
    // "Prefer workouts already in Apple Health" since WP-55 widened it.
    @State private var watchPriority = WatchPriorityPreferences()
    // WP-60: which device's sleep wins a night both recorded.
    @State private var sleepSource = SleepSourcePreferences()
    // WP-34: morning-insight toggles + live notification posture.
    @State private var insightPrefs = InsightPreferences()
    @State private var insightAuthStatus: InsightAuthStatus = .notDetermined
    @Environment(\.scenePhase) private var scenePhase
    // WP-35: export file state.
    @State private var exportURL: URL?
    @State private var isExporting = false
    @State private var exportError: String?
    private let consentPresenter = IncrementalConsentPresenter()

    @State private var pendingTypes: Set<GoogleDataType> = []
    @State private var scopeErrors: [GoogleDataType: String] = [:]
    /// Newest consent attempt per type. A toggle flip invalidates any
    /// earlier attempt's token, so a late failure from a stalled attempt
    /// can't revert a newer attempt that already succeeded (or a newer
    /// explicit OFF).
    @State private var consentAttempts: [GoogleDataType: UUID] = [:]
    /// One-shot HealthKit re-request state (existing installs, see below).
    @State private var isRefreshingHealthSharing = false
    @State private var healthSharingMessage: String? = nil
    @State private var isRefreshingGoogleAccess = false
    @State private var googleAccessMessage: String? = nil
    @State private var isConnectingGoogle = false
    @State private var googleConnectMessage: String? = nil

    /// Onboarding-skip-Google: read live every render (the Dashboard connect flow
    /// and this screen's own toggle successes clear it mid-session).
    private var googleSkipped: Bool { GoogleConnectionSetting().isSkipped }

    private var groupedByScope: [(scope: GoogleDataType.Scope, types: [GoogleDataType])] {
        let grouped = Dictionary(grouping: SyncPreferences.syncableTypes, by: \.scope)
        return GoogleDataType.Scope.allCases
            .compactMap { scope in grouped[scope].map { (scope, $0) } }
    }

    // WP-33 follow-on (Shared/ThemedChrome.swift): Yacht club presentation --
    // `List` sections become tracked headers over surface panels, the section
    // footer becomes a rust-tint callout, and toggles carry the accent tint
    // instead of the system green. Behavior, copy and every accessibility
    // identifier are unchanged.
    /// WP-94 (review F6): what Sync Settings says about turning a type off
    /// (it said deleting came "in a future release"; Disconnect & wipe does it).
    static let syncTypesFootnote =
        "Turn off a type to stop syncing it. Data already in Apple Health or saved on this iPhone stays; Disconnect & wipe below deletes it."

    /// Morning insights' footnote. Apple cloud (PCC) is mentioned only once
    /// it is live -- until then insights are always generated on the iPhone.
    static func insightsFootnote(pccLive: Bool) -> String {
        let source = pccLive
            ? "on-device unless Apple cloud (PCC) is enabled in AI Models and generation via Apple cloud is on above"
            : "on your iPhone"
        return "After the first sync past 5am, HealthLoom generates one insight \(source). The lock-screen notification shows the headline only (numbers removed) unless details are on."
    }

    private var pccLive: Bool { appEnvironment.modelCatalog.isLive(.privateCloudCompute) }

    var body: some View {
        ThemedScreen(title: "Sync Settings", chrome: chrome) {
            Text(Self.syncTypesFootnote)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 18)
                .accessibilityIdentifier("settings.disclaimer")

            if googleSkipped {
                // Onboarding-skip-Google: the way back. Per-type toggles below stay
                // as-is (enabling one also triggers consent via `toggle(type:)` and
                // clears the skip on success); this row is the explicit Connect
                // action for users who skipped onboarding consent outright.
                ThemedPanel {
                    Button {
                        connectGoogle()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Connect Google")
                                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                                    .foregroundStyle(Theme.ink)
                                Text("Sync steps, heart rate, weight, and sleep from Fitbit or Pixel Watch.")
                                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                                    .foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            if isConnectingGoogle {
                                ProgressView()
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("settings.google.connect")
                    .disabled(isConnectingGoogle)

                    if let message = googleConnectMessage {
                        ThemedErrorText(
                            message: message,
                            accessibilityIdentifier: "settings.google.message"
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }
                .padding(.top, 20)
            }

            ThemedPanel {
                ThemedNavRow(
                    title: "Sync Log",
                    accessibilityIdentifier: "settings.synclog.link"
                ) {
                    SyncLogView()
                }
            }
            .padding(.top, 20)

            // WP-29 (implementation-plan.md): per-tier status, consent
            // flows, key entry/validation, quota state, model picker.
            ThemedPanel {
                ThemedNavRow(
                    title: "AI Models",
                    accessibilityIdentifier: "settings.aimodels.link"
                ) {
                    AIModelsView(viewModel: appEnvironment.aiModelsViewModel())
                }
            }
            .padding(.top, 20)

            // WP-34 (implementation-plan.md): morning insights. Enabling
            // the toggle is the in-context notification-permission moment
            // (never at launch): a `.notDetermined` status triggers the
            // system request right here; a denial flips the toggle back
            // off and the guidance line below points at Settings.
            ThemedPanel {
                ThemedToggleRow(
                    title: "Morning insights",
                    accessibilityIdentifier: "settings.insights.toggle",
                    isOn: Binding(
                        get: { insightPrefs.morningInsightsEnabled },
                        set: { toggleInsights(isOn: $0) }
                    )
                )
                ThemedRowDivider()
                ThemedToggleRow(
                    title: "Show details on lock screen",
                    accessibilityIdentifier: "settings.insights.fullText",
                    isOn: $insightPrefs.lockScreenDetails
                )
                // WP-94 (review F6): only once Apple cloud (PCC) is live --
                // before that the toggle would do nothing.
                if pccLive {
                    ThemedRowDivider()
                    ThemedToggleRow(
                        title: "Generate via Apple cloud",
                        accessibilityIdentifier: "settings.insights.viaCloud",
                        isOn: $insightPrefs.insightsViaCloud
                    )
                }
                if insightAuthStatus == .denied {
                    Text("Notifications are off for HealthLoom — enable them in Settings to receive morning insights.")
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                        .foregroundStyle(Theme.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .accessibilityIdentifier("settings.insights.deniedHint")
                }
            }
            .padding(.top, 20)

            Text(Self.insightsFootnote(pccLive: pccLive))
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
                .task {
                    await refreshInsightAuthStatus()
                }
                // N5: the denied hint goes stale if the user grants in
                // Settings.app — re-read on every foreground return.
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task {
                        await refreshInsightAuthStatus()
                    }
                }

            // iCloud sync (private DB: settings and insight prefs only --
            // never HealthKit values or coach chats, WP-91). Status-first surface:
            // local-only is silent-by-design at the engine, but Settings
            // names it so "why isn't my other device updated" has an
            // answer; failures show their message; nothing is ever lost
            // (local store stays the source of truth, intent queues).
            ThemedSectionHeader(title: "iCloud Sync")
            ThemedPanel {
                HStack {
                    Text(cloudSyncStatusText)
                        .font(Theme.font(Theme.Step.body, .regular, relativeTo: .subheadline))
                        .foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("settings.icloud.status")
                    Spacer()
                    Button("Sync Now") {
                        Task {
                            await appEnvironment.cloudSync.syncNow()
                        }
                    }
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .accessibilityIdentifier("settings.icloud.syncNow")
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                if case .failed(let message) = appEnvironment.cloudSync.status {
                    ThemedRowDivider()
                    Text(message)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                        .foregroundStyle(Theme.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .accessibilityIdentifier("settings.icloud.error")
                }
            }
            .padding(.top, 20)
            // A pull applied server state through the engine's own owner
            // instances — this screen's instances re-read the same keys
            // (round-6 item 10: watchPriority included — without it the
            // toggle stays stale after a pull and confusingly writes
            // back over the pulled value).
            .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidApply)) { _ in
                preferences.reload()
                insightPrefs.reload()
                watchPriority.reload()
            }

            // Tip jar (StoreKit 2 consumables). Before the products exist
            // in App Store Connect, `products` is empty.
            // WP-94 (review F10): no tip jar until it has something to
            // offer -- "coming soon" reads as unfinished to App Review.
            // The stack is always there so the product load below runs
            // whether or not the section shows.
            VStack(spacing: 0) {
                if TipStore.showsSection(
                    slot: TipStore.slot(productCount: appEnvironment.tipStore.products.count, loadState: appEnvironment.tipStore.loadState),
                    tipCount: appEnvironment.tipStore.tipCount
                ) {
                    ThemedSectionHeader(title: "Tip Jar")
                    ThemedPanel {
                        if appEnvironment.tipStore.tipCount > 0 {
                            Text("Thanks for supporting HealthLoom — \(appEnvironment.tipStore.tipCount) tip\(appEnvironment.tipStore.tipCount == 1 ? "" : "s") so far!")
                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, 11)
                                .accessibilityIdentifier("settings.tips.thanks")
                            ThemedRowDivider()
                        }
                        // Load states (round-4 item 3): the slot is pure
                        // (`TipStore.slot`, table-pinned) — tiers persist
                        // through a refresh-from-settled instead of blanking
                        // into a spinner; the `.failed` error + retry rides
                        // under preserved tiers, alone when the catalogue is
                        // empty.
                        let slot = TipStore.slot(
                            productCount: appEnvironment.tipStore.products.count,
                            loadState: appEnvironment.tipStore.loadState
                        )
                        if slot == .tiers {
                            ForEach(appEnvironment.tipStore.products.sorted(by: { $0.price < $1.price })) { product in
                                Button {
                                    Task {
                                        await appEnvironment.tipStore.purchase(product)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(product.displayName)
                                                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                                                .foregroundStyle(Theme.ink)
                                            Text(product.description)
                                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                                                .foregroundStyle(Theme.secondary)
                                        }
                                        Spacer()
                                        Text(product.displayPrice)
                                            .font(Theme.font(Theme.Step.body, .regular, relativeTo: .subheadline))
                                            .foregroundStyle(Theme.secondary)
                                            .monospacedDigit()
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 13)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("settings.tips.\(TipProductID(rawValue: product.id)?.shortName ?? product.id)")
                                .disabled(appEnvironment.tipStore.isPurchasing)
                            }
                        }
                        if appEnvironment.tipStore.loadState == .failed {
                            // Round-3 item 6: under preserved tiers, alone when
                            // the catalogue is empty.
                            if slot == .tiers {
                                ThemedRowDivider()
                            }
                            Text("Couldn't load tips — check your connection and try again.")
                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, 13)
                                .accessibilityIdentifier("settings.tips.loadError")
                            ThemedRowDivider()
                            Button {
                                Task {
                                    await appEnvironment.tipStore.loadProducts()
                                }
                            } label: {
                                Text("Retry")
                                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                                    .foregroundStyle(Theme.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.vertical, 13)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings.tips.retry")
                        } else if slot == .comingSoon {
                            Text("Tips are coming soon — in-app purchase products are being set up.")
                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, 13)
                                .accessibilityIdentifier("settings.tips.status")
                        } else if slot == .spinner {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .accessibilityIdentifier("settings.tips.loading")
                        }
                        // `.errorAlone` contributes no slot content — the
                        // `.failed` block above renders message + retry.
                        if case .failed(let message) = appEnvironment.tipStore.lastResult {
                            ThemedRowDivider()
                            Text(message)
                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                                .foregroundStyle(Theme.secondary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, 11)
                                .accessibilityIdentifier("settings.tips.error")
                        }
                        // Third-party N1: Ask-to-Buy (or parental approval)
                        // defers the purchase — the section must say so instead
                        // of idling as if nothing happened. Cancellations stay
                        // silent (tapping away is not an error).
                        if appEnvironment.tipStore.lastResult == .pendingApproval {
                            ThemedRowDivider()
                            Text("Waiting for approval — the tip completes if approved in the App Store.")
                                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                                .foregroundStyle(Theme.secondary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, 11)
                                .accessibilityIdentifier("settings.tips.pending")
                        }
                    }
                    .padding(.top, 20)
                }
            }
            // Hermetic UI tests never hit StoreKit (round-1 item 7
            // stands) — UNLESS an explicit tips stub is requested, which
            // short-circuits inside the store without touching the
            // network (round-2 item 7).
            .task {
                let config = appEnvironment.launchConfiguration
                if !config.tipsStub.isEmpty || !config.isUITest {
                    await appEnvironment.tipStore.loadProducts()
                }
            }

            // WP-35 (implementation-plan.md): export (JSON dump + share
            // sheet, user-initiated) and the disconnect-and-wipe flow.
            ThemedPanel {
                Button {
                    prepareExport()
                } label: {
                    HStack {
                        Text("Export my data")
                            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        if isExporting {
                            ProgressView().controlSize(.mini).tint(Theme.accent)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                // 44pt target via frame alone: adding `.contentShape`
                // here silently eats taps (proven by UI-test failure;
                // mechanism unknown, so do not "fix" this line).
                .frame(minWidth: 44, minHeight: 44)
                .disabled(isExporting)
                .accessibilityIdentifier("settings.export.prepare")
                if let exportURL {
                    ThemedRowDivider()
                    ShareLink(item: exportURL, subject: Text("HealthLoom data export")) {
                        HStack {
                            Text("Share export file")
                                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                                .foregroundStyle(Theme.accentDeep)
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .light))
                                .foregroundStyle(Theme.accentDeep)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.export.share")
                }
                if let exportError {
                    ThemedErrorText(
                        message: exportError,
                        accessibilityIdentifier: "settings.export.error"
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                ThemedRowDivider()
                // NavigationLink, not a sheet: nav rows are the proven
                // drill-in pattern on this screen (AI Models UI tests),
                // and a multi-step flow wants a back stack anyway.
                ThemedNavRow(
                    title: "Disconnect & wipe",
                    accessibilityIdentifier: "settings.wipe.open"
                ) {
                    WipeFlowView()
                }
                ThemedRowDivider()
                // WP-92: what HealthLoom does with your data, in full.
                ThemedLinkRow(
                    title: AppLinks.privacyPolicyTitle,
                    destination: AppLinks.privacyPolicy,
                    accessibilityIdentifier: "settings.privacyPolicy"
                )
            }
            .padding(.top, 20)

            Text("Export downloads LocalSample rows, your knowledge profile, and chat history as one JSON file. Disconnect & wipe signs out of Google, deletes saved keys, HealthKit samples HealthLoom wrote, all app data, and settings — then restart the app.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

            // WP-26 (implementation-plan.md): the coach prompt editor --
            // base prompt, token estimate, reset, history restore,
            // diff-vs-default, and the locked-suffix effective preview.
            ThemedPanel {
                ThemedNavRow(
                    title: "Coach Prompt",
                    accessibilityIdentifier: "settings.prompt.link"
                ) {
                    PromptEditorView(viewModel: PromptEditorViewModel(deps: PromptEditorViewModel.Dependencies(
                        manager: appEnvironment.promptManager,
                        factory: appEnvironment.coachSessionFactory
                    )))
                }
            }
            .padding(.top, 20)

            // WP-12b (architecture.md D13.5): watch-priority conflict
            // resolution, default Apple Health (a toggle until WP-66). The
            // callout copy documents the one asymmetry D13.5 mandates: Keep
            // both is forward-only (previously skipped data isn't restored),
            // Apple Health cleans up duplicates on the next sync (D13.4's
            // retroactive pass).
            ThemedPanel {
                ThemedSegmentedRow(
                    title: "Workout source",
                    options: WatchPriorityPreferences.options,
                    selection: Binding(
                        get: { watchPriority.isEnabled },
                        set: { watchPriority.setEnabled($0) }
                    ),
                    accessibilityIdentifier: "settings.watchPriority.picker"
                )
            }
            .padding(.top, 20)

            Text("Apple Health: a workout already in Apple Health wins over the Fitbit's copy, and the overlapping Fitbit session is kept in HealthLoom as a supplement instead of added again. An Apple Watch workout also wins its heart rate, steps, energy and distance; a workout another app saved, like a rower's, wins only the session, so the Fitbit's heart rate still fills in. Keep both: every Fitbit workout imports too. Switching to Keep both doesn't restore what was already skipped; switching back removes duplicates on the next sync.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.tertiary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

            ThemedPanel {
                ThemedSegmentedRow(
                    title: "Sleep source",
                    options: SleepSourcePreferences.options,
                    selection: Binding(
                        get: { sleepSource.source },
                        set: { sleepSource.setSource($0) }
                    ),
                    accessibilityIdentifier: "settings.sleepSource.picker"
                )
            }
            .padding(.top, 20)

            Text("When the Fitbit and an Apple Watch both record a night, HealthLoom reads that night from this one for Today, readiness, the Data tab and the coach. A night only one of them recorded is read from that one. Apple Health keeps both, and its own sleep chart follows the source order set in the Health app.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.tertiary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

            // WP-79: each kind of measurement's display unit, chosen on its
            // own. Stored values never change; only what's shown does.
            ThemedSectionHeader(title: "Units")
            UnitSettingsPanel(settings: appEnvironment.unitSettings)

            Text("How Today, the Data tab, Activities and the coach's workout answers show each measurement. Distance covers speed and pace; pool is swim distance; stride and bounce are a run's stride length and vertical oscillation. Apple Health keeps its own units.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.tertiary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

            // WP-90: the app icon -- Knotted Heart by default, two alternates.
            AppIconPickerPanel()

            ForEach(groupedByScope, id: \.scope) { group in
                ThemedSectionHeader(title: scopeDisplayName(group.scope))
                ThemedPanel {
                    ForEach(Array(group.types.enumerated()), id: \.element) { index, type in
                        if index > 0 { ThemedRowDivider() }
                        row(for: type)
                    }
                }
            }

            if !googleSkipped {
                // WP-52: catch-up for installs connected before consent
                // covered every synced type (see `refreshGoogleAccess`).
                ThemedSectionHeader(title: "Google Access")
                ThemedPanel {
                    Button {
                        refreshGoogleAccess()
                    } label: {
                        HStack {
                            Text("Update Google Access")
                            Spacer()
                            if isRefreshingGoogleAccess {
                                ProgressView()
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("settings.googleAccess.refresh")
                    .disabled(isRefreshingGoogleAccess)

                    if let message = googleAccessMessage {
                        ThemedErrorText(
                            message: message,
                            accessibilityIdentifier: "settings.googleAccess.message"
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }
            }

            // One-shot catch-up for installs onboarded before workout
            // sharing shipped (see `refreshHealthSharing`): re-presents
            // only the still-undetermined HealthKit types.
            ThemedSectionHeader(title: "Apple Health Sharing")
            ThemedPanel {
                Button {
                    refreshHealthSharing()
                } label: {
                    HStack {
                        Text(SyncStatus.healthSharingButtonTitle)
                        Spacer()
                        if isRefreshingHealthSharing {
                            ProgressView()
                        }
                    }
                    // WP-37: row geometry + 44pt target (the bare text
                    // measured 358×20 — audit-small).
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("settings.healthSharing.refresh")
                .disabled(isRefreshingHealthSharing)

                if let message = healthSharingMessage {
                    ThemedErrorText(
                        message: message,
                        accessibilityIdentifier: "settings.healthSharing.message"
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
        }
        .onDisappear(perform: sweepStagedExport)
    }

    private func row(for type: GoogleDataType) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemedToggleRow(
                title: displayName(type),
                isBusy: pendingTypes.contains(type),
                accessibilityIdentifier: "settings.toggle.\(type.rawValue)",
                isOn: Binding(
                    get: { preferences.isEnabled(type) },
                    set: { toggle(type: type, isOn: $0) }
                )
            )

            if let message = scopeErrors[type] {
                ThemedErrorText(
                    message: message,
                    accessibilityIdentifier: "settings.error.\(type.rawValue)"
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    private func refreshInsightAuthStatus() async {
        insightAuthStatus = await appEnvironment.insightNotifier.authorizationStatus()
    }

    /// Round-10 item 15: sweep the staged export when leaving Settings
    /// (`ShareLink` offers no dismissal callback, and the sheet reads
    /// the file lazily while open — so the safe sweep points are
    /// view-disappear and re-prepare, both after any sheet is gone).
    private func sweepStagedExport() {
        exportURL = nil
        _ = try? StoreDeleter.deleteExportFiles()
    }

    /// WP-35 export: fetches every exportable row, encodes the versioned
    /// document, and stages a temp file for the `ShareLink` above. Errors
    /// surface inline (never a silent no-op). Previous staged files are
    /// swept first (F3): exports must not accumulate health JSON in tmp.
    private func prepareExport() {
        isExporting = true
        exportError = nil
        sweepStagedExport() // round-10 item 15: re-prepare retires the previous staged file now, not at some later export/wipe
        Task {
            defer { isExporting = false }
            do {
                let context = ModelContext(appEnvironment.modelContainer)
                let samples = try context.fetch(FetchDescriptor<LocalSample>())
                let profile = try context.fetch(FetchDescriptor<KnowledgeProfile>()).first
                let turns = try context.fetch(FetchDescriptor<ChatTurn>(
                    sortBy: [SortDescriptor(\.createdAt, order: .forward)]
                ))
                let document = ExportBuilder.build(
                    samples: samples,
                    profile: profile,
                    turns: turns,
                    now: Date()
                )
                let data = try ExportBuilder.encode(document)
                // Round-6 item 13: staged WITH Complete protection
                // (sweep included — stale unprotected copies go here).
                exportURL = try ExportBuilder.stageForSharing(data)
            } catch {
                exportError = "Couldn't prepare the export file."
            }
        }
    }

    /// Morning-insights toggle with the in-context permission request.
    /// Optimistic ON: enabling requests unless already authorized — the
    /// user action is the context, never launch. A denial (or an already-
    /// denied status, which answers immediately) reverts the toggle and
    /// the guidance line appears.
    private func toggleInsights(isOn: Bool) {
        insightPrefs.morningInsightsEnabled = isOn
        guard isOn else { return }
        Task {
            let already = await appEnvironment.insightNotifier.authorizationStatus() == .authorized
            var granted = already
            if !granted {
                granted = await appEnvironment.insightNotifier.requestAuthorization()
            }
            if !granted {
                insightPrefs.morningInsightsEnabled = false
            }
            insightAuthStatus = await appEnvironment.insightNotifier.authorizationStatus()
        }
    }

    private func toggle(type: GoogleDataType, isOn: Bool) {
        // Every flip mints a new attempt token: flipping OFF invalidates a
        // stalled ON attempt (its late failure then no-ops below), and a
        // second ON supersedes the first.
        consentAttempts[type] = UUID()
        preferences.setEnabled(isOn, for: type)
        scopeErrors[type] = nil
        guard isOn else { return }

        let attempt = consentAttempts[type]
        let scopes = Array(preferences.requiredScopes(toEnable: type))
        pendingTypes.insert(type)
        Task {
            defer { pendingTypes.remove(type) }
            do {
                try await appEnvironment.googleAuthManager.ensure(
                    scopes: scopes,
                    presentationContextProvider: consentPresenter
                )
                // Success clears only its own token (a newer flip already
                // replaced it, and must not be disturbed).
                if consentAttempts[type] == attempt {
                    consentAttempts[type] = nil
                }
                // A fresh consent means Google is connected — a prior onboarding
                // skip no longer describes this device (single source: the flag
                // only ever means "skipped AND never since consented").
                GoogleConnectionSetting().clearSkipped()
            } catch {
                // Revert the optimistic toggle ONLY if no newer flip
                // superseded this attempt: otherwise a stalled first attempt
                // failing late would turn OFF a type a second attempt just
                // enabled (with a granted scope and an error banner).
                guard consentAttempts[type] == attempt else { return }
                consentAttempts[type] = nil
                preferences.setEnabled(false, for: type)
                scopeErrors[type] = "Couldn't confirm Google access for \(displayName(type)): \(SyncLogRedactor.redact(String(describing: error)))"
            }
        }
    }

    /// Explicit Google connect (onboarding-skip-Google): requests
    /// `SyncPreferences.consentScopes()` via the same incremental `ensure`
    /// the toggles use, then clears the skip flag so Dashboard/background
    /// sync resume. Failure renders inline, never throws out.
    private func connectGoogle() {
        isConnectingGoogle = true
        googleConnectMessage = nil
        let scopes = SyncPreferences.consentScopes()
        Task {
            defer { isConnectingGoogle = false }
            do {
                try await appEnvironment.googleAuthManager.ensure(
                    scopes: scopes,
                    presentationContextProvider: consentPresenter
                )
                GoogleConnectionSetting().clearSkipped()
            } catch {
                googleConnectMessage = "Couldn't connect Google: \(SyncLogRedactor.redact(String(describing: error)))"
            }
        }
    }

    /// Asks Google for whichever of `SyncPreferences.consentScopes()` the
    /// account hasn't granted (WP-52). Exists for installs connected while
    /// consent covered only the P0 types' scopes -- their ECG, irregular-
    /// rhythm, and nutrition reads fail with "permissionDenied", and they
    /// never see onboarding again. `ensure` shows no UI when nothing is
    /// missing.
    private func refreshGoogleAccess() {
        isRefreshingGoogleAccess = true
        googleAccessMessage = nil
        Task {
            defer { isRefreshingGoogleAccess = false }
            do {
                try await appEnvironment.googleAuthManager.ensure(
                    scopes: SyncPreferences.consentScopes(),
                    presentationContextProvider: consentPresenter
                )
                googleAccessMessage = "Google access is up to date."
            } catch {
                googleAccessMessage = "Couldn't update Google access: \(SyncLogRedactor.redact(String(describing: error)))"
            }
        }
    }

    /// Re-requests HealthKit sharing including the workout/distance buckets
    /// (round-3 fix: `includingWorkoutShare`). Exists for installs onboarded
    /// BEFORE that flag shipped -- onboarding passes it, but
    /// already-onboarded users never see that sheet again, so without this
    /// their workout/distance types sit at `.notDetermined` and every
    /// exercise sync fails permanently. User-initiated, idempotent
    /// (HealthKit only prompts for still-undetermined types). Launch now
    /// asks the same automatically when HealthKit reports an unasked type
    /// (RootView); this stays the manual path.
    private func refreshHealthSharing() {
        isRefreshingHealthSharing = true
        healthSharingMessage = nil
        Task {
            defer { isRefreshingHealthSharing = false }
            do {
                // Round-9 item 2: same funnel as onboarding — the old
                // p0Types share defeated this repair path's purpose
                // (pre-widening installs stayed narrow after repair).
                try await SyncPreferences.requestHealthSharing(appEnvironment.healthKitAuth)
                healthSharingMessage = "Health sharing is up to date."
                // The button the needs-permission guidance names: sync now,
                // so a type just allowed leaves its
                // `SyncStatus.needsPermissionLabel` row at once (same entry
                // as the launch grant).
                appEnvironment.foregroundSync.startManualSync(whileRunning: .runAfter)
            } catch {
                healthSharingMessage = "Couldn't update Health sharing: \(SyncLogRedactor.redact(String(describing: error)))"
            }
        }
    }

    private func displayName(_ type: GoogleDataType) -> String {
        type.displayName
    }

    private func scopeDisplayName(_ scope: GoogleDataType.Scope) -> String {
        switch scope {
        case .activityAndFitness: return "Activity & Fitness"
        case .healthMetrics: return "Health Metrics"
        case .sleep: return "Sleep"
        case .nutrition: return "Nutrition"
        case .ecg: return "ECG"
        case .irn: return "Irregular Rhythm Notifications"
        }
    }

    /// iCloud status line. Every state names what it means for the user's
    /// data — especially local-only (not an error) and pending (nothing
    /// lost, intent queued).
    private var cloudSyncStatusText: String {
        switch appEnvironment.cloudSync.status {
        case .localOnly:
            return "Local only — sign in to iCloud to sync"
        case .syncing:
            return "Syncing…"
        case .synced(_, let pending) where pending > 0:
            return "Waiting to sync (\(pending))"
        case .synced(let at, _):
            guard let at else { return "Not synced yet" }
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .abbreviated
            return "Synced \(formatter.localizedString(for: at, relativeTo: Date()))"
        case .failed:
            return "Sync needs attention"
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(AppEnvironment())
}
