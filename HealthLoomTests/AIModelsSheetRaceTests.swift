// AIModelsSheetRaceTests.swift
//
// WP-111: a sheet requested while the previous one is still sliding away.
// The AI Models screen drives one `.sheet(item:)` from the view model, so if
// SwiftUI dropped a presentation requested mid-dismissal, the model would
// say "key sheet" while nothing is on screen -- and every later tap writes
// the same value, so the screen would stay dead. XCUITest can't reach this
// moment (it waits for the app to idle before each action), so this hosts
// the real view in a window and drives the model directly.
//
// The moment is defined by UIKit, not by a delay: the re-request is made
// while the presented sheet reports `isBeingDismissed`. A sleep would drift
// on a loaded machine and quietly test something else.

import CoachKit
import Foundation
import Secrets
import SwiftUI
import Testing
import UIKit

@testable import HealthLoom

@MainActor
@Suite("AI Models: a sheet requested while the last one is dismissing", .serialized)
struct AIModelsSheetRaceTests {
    /// How the first key sheet reached the screen.
    enum Arrival: String, CaseIterable, CustomTestStringConvertible {
        /// The Enter-key path: straight to the key sheet.
        case keyEntry
        /// The toggle path on a fresh install: the consent sheet, swapped
        /// for the key sheet by `acceptConsent` (the path the Mac's CI run
        /// took when the UI test flaked, run 49432600765).
        case consentThenKey

        var testDescription: String { rawValue }
    }

    private func makeViewModel(suite: UserDefaults) -> AIModelsViewModel {
        let settings = TierSettingsStore(defaults: suite)
        let gates = CloudGateCache()
        let catalog = ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { gates.hasConsent($0) },
            hasKey: { gates.hasKey($0) },
            pccAvailable: { true },
            pccQuota: { .ok },
            liveTiers: [.onDevice, .privateCloudCompute, .claude]
        )
        return AIModelsViewModel(deps: AIModelsViewModel.Dependencies(
            catalog: catalog,
            settings: settings,
            gates: gates,
            keys: InMemoryCloudKeyStore(),
            validator: StubCloudKeyValidator(result: .valid),
            factory: CoachSessionFactory(build: { _, _, _ in TestCoachSession() })
        ))
    }

    /// The view controller on top of the window's presentation chain.
    private func topPresented(_ root: UIViewController) -> UIViewController? {
        var top = root.presentedViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// Lets UIKit run (layout, animations, presentation callbacks) until
    /// `done` or the deadline.
    private func spin(seconds: Double, until done: () -> Bool = { false }) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !done() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A sheet is up and settled: presented, not on its way out.
    private func settledSheet(_ hosting: UIViewController) -> UIViewController? {
        guard let top = topPresented(hosting), !top.isBeingPresented, !top.isBeingDismissed else { return nil }
        return top
    }

    @Test("the key sheet comes back when asked for while it is being dismissed", arguments: Arrival.allCases)
    func keySheetRequestedDuringDismissal(arrival: Arrival) async throws {
        let ephemeral = try EphemeralDefaults(prefix: "aimodels-race")
        let viewModel = makeViewModel(suite: ephemeral.defaults)
        let hosting = UIHostingController(rootView: NavigationStack { AIModelsView(viewModel: viewModel) })
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await spin(seconds: 1)

        // The first key sheet, by the chosen path, settled on screen.
        switch arrival {
        case .keyEntry:
            viewModel.beginKeyEntry(for: .claude)
        case .consentThenKey:
            viewModel.setTurnedOn(true, for: .claude)
            try await spin(seconds: 3) { settledSheet(hosting) != nil }
            try #require(viewModel.sheet == .consent(.claude), "the consent sheet should come first")
            viewModel.acceptConsent()
            try #require(viewModel.sheet == .keyEntry(.claude))
        }
        try await spin(seconds: 3)
        let firstSheet = try #require(settledSheet(hosting), "the key sheet never settled on screen")

        // Cancel, and ask again the moment UIKit reports the dismissal --
        // as the toggle does once consent is recorded (setTurnedOn ->
        // beginKeyEntry).
        viewModel.dismissSheet()
        try await spin(seconds: 2) { firstSheet.isBeingDismissed }
        try #require(firstSheet.isBeingDismissed, "the dismissal never started")
        if arrival == .consentThenKey {
            viewModel.setTurnedOn(true, for: .claude)
        } else {
            viewModel.beginKeyEntry(for: .claude)
        }
        try await spin(seconds: 3) { settledSheet(hosting) != nil }

        #expect(viewModel.sheet == .keyEntry(.claude))
        #expect(
            settledSheet(hosting) != nil,
            "model says .keyEntry but no settled sheet is on screen after asking mid-dismissal (\(arrival.rawValue))"
        )
    }
}
