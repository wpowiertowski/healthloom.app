// AIModelsSheetRaceTests.swift
//
// WP-111: a sheet requested while the previous one is still sliding away.
// The AI Models screen drives one `.sheet(item:)` from the view model, so if
// SwiftUI drops a presentation requested mid-dismissal, the model would say
// "key sheet" while nothing is on screen -- and every later tap writes the
// same value, so the screen stays dead. XCUITest can't reach this window
// (it waits for the app to idle before each action), so this hosts the real
// view in a window and drives the model directly.

import CoachKit
import Foundation
import Secrets
import SwiftUI
import Testing
import UIKit

@testable import HealthLoom

@MainActor
@Suite("AI Models: a sheet requested while the last one is dismissing")
struct AIModelsSheetRaceTests {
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
            validator: StubCloudKeyValidator(result: .valid)
        ))
    }

    /// The view controller on top of the window's presentation chain.
    private func topPresented(_ root: UIViewController) -> UIViewController? {
        var top = root.presentedViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// Lets UIKit run (animations, presentation callbacks) until `done` or
    /// the deadline.
    private func spin(seconds: Double, until done: () -> Bool = { false }) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !done() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test(
        "the key sheet comes back when asked for during the dismissal",
        // Not 0 ms: nil then .keyEntry in one run-loop turn coalesce, so
        // SwiftUI never sees a dismissal. 50 and 150 ms land mid-slide
        // (asserted below); 300 ms is about when it ends.
        arguments: [50, 150, 300]
    )
    func keySheetRequestedDuringDismissal(delayMilliseconds: Int) async throws {
        let ephemeral = try EphemeralDefaults(prefix: "aimodels-race")
        let viewModel = makeViewModel(suite: ephemeral.defaults)
        let hosting = UIHostingController(rootView: NavigationStack { AIModelsView(viewModel: viewModel) })
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await spin(seconds: 1)

        viewModel.beginKeyEntry(for: .claude)
        try await spin(seconds: 3) { topPresented(hosting) != nil }
        try #require(topPresented(hosting) != nil, "the key sheet never presented the first time")

        let firstSheet = topPresented(hosting)
        viewModel.dismissSheet()
        try await Task.sleep(for: .milliseconds(delayMilliseconds))
        // The race this test is for: the old sheet still on screen, being
        // dismissed, when the new one is asked for. Without this a pass
        // could mean the request simply came after the dismissal.
        if delayMilliseconds < 300 {
            try #require(
                topPresented(hosting) === firstSheet,
                "the first sheet was already gone \(delayMilliseconds) ms into the dismissal; the test missed the race"
            )
        }
        viewModel.beginKeyEntry(for: .claude)
        try await spin(seconds: 2)

        #expect(viewModel.sheet == .keyEntry(.claude))
        #expect(
            topPresented(hosting) != nil,
            "model says .keyEntry but no sheet is on screen (re-asked \(delayMilliseconds) ms into the dismissal)"
        )
    }
}
