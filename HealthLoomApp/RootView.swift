// RootView.swift
//
// WP-10 (implementation-plan.md): the app's root router -- onboarding until
// completed, the main app after. Replaces WP-01's placeholder `ContentView`.
//
// WP-33: post-onboarding now routes to `HomeView` (the Yacht club tab
// shell, Today/HomeView.swift) instead of bare `DashboardView`. The
// pre-existing `startOnDashboard` launch flag (`-UITestSeedData`, see
// LaunchConfiguration.swift) keeps both of its jobs -- skip onboarding
// *and* land on the sync dashboard -- by selecting the Data tab as the
// initial tab, so `DashboardUITests`' seeded launches still find
// `dashboard.syncNow` immediately, no test churn. A normal launch lands
// on Today.
//
// WP-50: onboarding runs once. A normal launch starts in the app once
// onboarding has finished on this install (`OnboardingCompletion`); a
// wipe clears that and brings it back.

import SwiftUI

struct RootView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @State private var isOnboarded: Bool
    private let initialRoute: InitialRoute
    /// `nil` when completion isn't persisted -- every `-UITest*` launch.
    private let completion: OnboardingCompletion?

    /// - Parameter initialRoute: `.default` runs onboarding-then-Today, or
    ///   straight to Today once onboarding has finished (`completion`);
    ///   `.data`/`.coach`/… skip onboarding and land on the named tab
    ///   (UI-test launches only); `.onboardingGoogle` runs onboarding starting
    ///   at the Google consent step (skip-path UI test only).
    /// - Parameter completion: the persisted "onboarding finished" flag, or
    ///   `nil` to ignore it (see `OnboardingCompletion.startsInApp`).
    init(initialRoute: InitialRoute = .default, completion: OnboardingCompletion? = nil) {
        _isOnboarded = State(initialValue: OnboardingCompletion.startsInApp(route: initialRoute, completion: completion))
        self.initialRoute = initialRoute
        self.completion = completion
    }

    var body: some View {
        if isOnboarded {
            HomeView(initialTab: initialRoute.homeTab)
                .task { await catchUpHealthSharing() }
                // WP-115: Google's data disclosure, before any consent a
                // tab asks for (Dashboard's Connect Google, Settings').
                // Swiping it away is a "Not now".
                .sheet(item: Binding(
                    get: { appEnvironment.googleDisclosure.request },
                    set: { if $0 == nil { appEnvironment.googleDisclosure.answer(nil) } }
                ), onDismiss: {
                    appEnvironment.googleDisclosure.sheetDidClose()
                }) { request in
                    GoogleDisclosureSheet(request: request, presenter: appEnvironment.googleDisclosure)
                }
        } else if let startStep = initialRoute.onboardingStep {
            OnboardingFlowView(initialStep: startStep, onFinished: finishOnboarding)
        } else {
            // Unreachable: a route without an onboarding step always starts in
            // the app (`OnboardingCompletion.startsInApp`). Kept as the honest
            // fallback rather than force-unwrapping — a future route mismatch
            // onboards from Welcome.
            OnboardingFlowView(onFinished: finishOnboarding)
        }
    }

    /// Asks Apple Health for any type this version writes or reads that
    /// this install was never asked about. Onboarding and Settings' button
    /// were the only requests, so a type a later version added (a workout
    /// distance bucket, respiratory rate) stayed unasked -- absent from
    /// Health settings, every write or query of it refused. HealthKit only
    /// prompts for unasked types, and `healthSharingNeedsRequest` asks
    /// first without prompting, so an up-to-date install sees nothing.
    /// Once per appearance of the app shell (each launch; the finishing of
    /// onboarding, which just asked, finds nothing to ask). Only on a real
    /// install: every `-UITest*` launch has no persisted completion and
    /// must never raise the system sheet.
    private func catchUpHealthSharing() async {
        guard completion != nil else { return }
        let auth = appEnvironment.healthKitAuth
        guard await SyncPreferences.healthSharingNeedsRequest(auth) else { return }
        // WP-119 review F1: what HealthKit says about each type, saved before
        // the sheet settles it, so the Sync Log can show what raised it.
        // Review N2: never twice after an attempt that didn't finish -- a
        // HealthKit exception would crash it at every launch, before the sheet.
        let record = LaunchHealthSheetRecord()
        if record.beginAttempt() {
            if let report = try? await SyncPreferences.healthAccessReport(auth) {
                record.save(report.text, at: .now)
            }
            record.endAttempt()
        } else {
            record.save(LaunchHealthSheetRecord.skippedText, at: .now)
        }
        // A failure changes nothing here: the affected types' rows say they
        // need Apple Health access (`.needsPermission`), and Settings keeps
        // the manual path.
        do {
            try await SyncPreferences.requestHealthSharing(auth)
        } catch {
            return
        }
        // Answered: sync now, so a type the user just allowed leaves its
        // `SyncStatus.needsPermissionLabel` row at once instead of at the next
        // background wake -- otherwise the grant looks like it did nothing.
        // (A type still declined just reports needsPermission again.)
        // Backfill resumes on its own: it runs only while its screen is
        // open, which restarts the walk on appearing.
        appEnvironment.foregroundSync.startManualSync(whileRunning: .runAfter)
    }

    /// The flow's single exit. Persist first, so a crash right after
    /// finishing can't send the user back through onboarding.
    private func finishOnboarding() {
        completion?.markCompleted()
        isOnboarded = true
    }
}

#Preview {
    RootView()
        .environment(AppEnvironment())
}
