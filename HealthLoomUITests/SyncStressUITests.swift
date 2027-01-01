// SyncStressUITests.swift
//
// WP-69: reproduces the owner's watchdog kill -- switching tabs while a
// sync runs hung Today. `-HLStressVolume` gives the sync realistic
// per-minute Active Minutes / Zone Minutes volume and seeds 60 days of that
// history, with the production-only monitors left on (no `-UITest`
// prefix); this drives Data -> Settings -> Data -> Today during the sync
// and times each arrival on Today. Skipped unless `HL_RUN_STRESS=1`
// (`make stress` sets it through xcodebuild's TEST_RUNNER_ prefix).

import XCTest

final class SyncStressUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testTodayStaysResponsiveWhileSyncing() throws {
        // On demand only (`make stress`): ~30 s+ per run, kept out of the
        // default suite so every commit and CI run doesn't pay for it.
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["HL_RUN_STRESS"] == "1",
            "Stress test: run with `make stress`"
        )
        let app = XCUIApplication()
        app.launchArguments = ["-HLStressVolume"]
        app.launch()
        let anyElement = app.descendants(matching: .any)

        let syncNow = anyElement["dashboard.syncNow"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 60))
        allowHealthAccess()
        syncNow.tap()

        var arrivals: [TimeInterval] = []
        for _ in 0..<8 {
            anyElement["tabbar.settings"].tap()
            anyElement["tabbar.data"].tap()
            let started = Date()
            anyElement["tabbar.today"].tap()
            XCTAssertTrue(anyElement["today.editButton"].waitForExistence(timeout: 30))
            arrivals.append(Date().timeIntervalSince(started))
        }
        let summary = arrivals.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        print("STRESS Today arrivals (s): \(summary)")
        XCTAssertLessThan(arrivals.max() ?? 0, 3, "Today took \(summary) s to appear during a sync")
    }

    /// The app asks for Apple Health at its first launch, and each run has a
    /// new simulator: the sheet lay over the tabs, no tap reached them, and
    /// the test failed whatever the app did (WP-187). Driven in the sheet's
    /// own process (OnboardingUITests explains why).
    @MainActor
    private func allowHealthAccess() {
        let sheet = XCUIApplication(bundleIdentifier: "com.apple.HealthPrivacyService")
        let all = sheet.cells["UIA.Health.AuthSheet.AllCategoryButton"]
        let allow = sheet.buttons["UIA.Health.Allow.Button"]
        XCTAssertTrue(all.waitForExistence(timeout: 60), "The Health Access sheet never appeared")
        // A tap while the sheet still slides in misses.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        all.tap()
        // Allow is the list's last row, and only there once scrolled to.
        for _ in 0..<20 where !(allow.exists && allow.isHittable) {
            sheet.swipeUp(velocity: .fast)
        }
        allow.tap()
        XCTAssertTrue(all.waitForNonExistence(timeout: 30), "The Health Access sheet stayed open")
    }
}
