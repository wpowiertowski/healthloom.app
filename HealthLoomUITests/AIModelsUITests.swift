// AIModelsUITests.swift
//
// WP-29 (implementation-plan.md) "Tests:" line -- enable blocked without
// key (Claude), blocked without consent (all off-device tiers incl. PCC),
// key delete disables tier, tier switcher in chat shows only enabled tiers.
// `-UITestAIModels[=<scenario>]` scripts every gate input (PCC + Claude
// rows live, stubbed validator, in-memory keys, scrubbed preferences), so
// these flows are deterministic on a simulator where the real gates never
// pass. Each launch starts from scrubbed preferences (the scenario seeds
// only what it names), so assertions never depend on run order.

import XCTest

final class AIModelsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Taps a row control at its trailing edge. A plain `tap()` hits
    /// the element's center -- row controls' accessibility frames span the
    /// whole row width, so center lands on the label/text and never fires
    /// (verified on toggles: no `set()` call, no sheet; and on the key
    /// delete button: key survived). The control itself sits trailing, so
    /// the edge hits reliably on every device size.
    @MainActor
    private func tapTrailing(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    /// Taps a tier toggle and waits for the sheet it should raise, named by
    /// its accessibility identifier.
    ///
    /// On the slow CI VM a toggle tap sometimes never reaches the switch:
    /// WP-111 (run 49432600765) on the re-tap after a sheet, WP-120 (run
    /// 49975867887) on the first tap right after the push to AI Models --
    /// the toggle stayed off, no sheet came, and the screen recording
    /// stopped mid-push. Waiting until the toggle is hittable states the
    /// precondition. If the sheet doesn't come within 10 s, the test fails,
    /// and the message says which of these it was, checked in this order:
    /// - another sheet came up instead (the app asked for the wrong thing);
    /// - the toggle turned on with no sheet (the app skipped its gate);
    /// - the sheet came within a further 10 s, untapped (a slow screen);
    /// - another sheet came up during that wait (as the first case);
    /// - a second tap brought it (the first tap was lost);
    /// - nothing did (the screen is stuck).
    /// It never passes on the extra wait or the second tap: they diagnose.
    @MainActor
    private func tapToggle(
        _ toggle: XCUIElement, expecting sheetID: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let anyElement = XCUIApplication().descendants(matching: .any)
        let sheet = anyElement[sheetID]
        waitUntilHittable(toggle, file: file, line: line)
        tapTrailing(toggle)
        guard !sheet.waitForExistence(timeout: 10) else { return }
        let failure = "\"\(sheetID)\" did not appear within 10 s of tapping \(toggle)"
        // The app's sheets' identifiers all end in ".sheet". The expected
        // one is excluded: it may arrive between the wait above and this
        // query, and that is the slow case, not a wrong sheet (review N1).
        let otherSheet = anyElement.matching(NSPredicate(
            format: "identifier ENDSWITH %@ AND identifier != %@", ".sheet", sheetID
        )).firstMatch
        func failedOnOtherSheet() -> Bool {
            guard otherSheet.exists else { return false }
            XCTFail("\(failure): \"\(otherSheet.identifier)\" came up instead", file: file, line: line)
            return true
        }
        if failedOnOtherSheet() { return }
        let value = toggle.value as? String
        if value == "1" {
            XCTFail("\(failure): the toggle turned on with no sheet", file: file, line: line)
            return
        }
        if sheet.waitForExistence(timeout: 10) {
            XCTFail("\(failure): it came later with no second tap, so the screen was slow", file: file, line: line)
            return
        }
        // A second tap would land on a sheet that came up during the wait.
        if failedOnOtherSheet() { return }
        let hittable = toggle.isHittable
        tapTrailing(toggle)
        let secondTapWorked = sheet.waitForExistence(timeout: 10)
        XCTFail(
            "\(failure) (hittable: \(hittable), value: \(value ?? "nil")); "
                + (secondTapWorked
                    ? "a second tap brought it, so the first tap was lost or its request was cleared"
                    : "a second tap didn't either, so the screen is stuck"),
            file: file, line: line
        )
    }

    /// Polls an element's label until it matches (sheet/keyboard
    /// dismissal re-renders the tree under settling snapshots -- a single
    /// `label` read can land on a stale generation while the state itself
    /// is already correct).
    @MainActor
    private func waitForLabel(_ identifier: String, _ label: String, in app: XCUIApplication, timeout: TimeInterval = 10) {
        let element = app.descendants(matching: .any)[identifier]
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label),
            object: element
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
            "waiting for \(identifier) to read [\(label)]"
        )
    }

    /// Waits until the element is hittable -- e.g. a row control again
    /// after a sheet over it finished dismissing.
    @MainActor
    private func waitUntilHittable(
        _ element: XCUIElement, timeout: TimeInterval = 10,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
            "waiting for \(element) to become hittable",
            file: file, line: line
        )
    }

    /// Scrolls until the element is hittable (exists + visible +
    /// enabled), not merely existing: row controls near the screen bottom
    /// exist while still tucked under the tab bar, and taps there hit the
    /// chrome instead of the control.
    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication, maxAttempts: Int = 20) {
        var attempts = 0
        while !element.isHittable && attempts < maxAttempts {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end)
            attempts += 1
        }
    }

    /// Launches into the scenario, lands on Settings, opens AI Models.
    @MainActor
    private func openAIModels(_ app: XCUIApplication) -> XCUIElementQuery {
        let anyElement = app.descendants(matching: .any)
        // The scenario lands directly on the Settings tab.
        let link = anyElement["settings.aimodels.link"]
        scrollUntilExists(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(anyElement["aimodels.screen"].waitForExistence(timeout: 10))
        return anyElement
    }

    @MainActor
    func testPCCEnableBlockedWithoutConsent() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels"]
        app.launch()
        let anyElement = openAIModels(app)

        // Enabling with nothing recorded presents the consent sheet; the
        // tier stays off behind it.
        let toggle = anyElement["aimodels.toggle.privateCloudCompute"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        // The sheet names the destination and the forget-forward rule.
        XCTAssertTrue(app.staticTexts["Apple Private Cloud Compute"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "can't be recalled")).count > 0)

        // Decline: sheet gone, toggle still off, status still blocked.
        anyElement["aimodels.consent.decline"].tap()
        XCTAssertFalse(anyElement["aimodels.consent.sheet"].waitForExistence(timeout: 2))
        XCTAssertEqual((toggle.value as? String), "0")
        XCTAssertTrue(anyElement["aimodels.status.privateCloudCompute"].label.contains("Requires opt-in consent."))

        // Accept: consent recorded, PCC needs no key, tier on.
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        anyElement["aimodels.consent.accept"].tap()
        XCTAssertFalse(anyElement["aimodels.consent.sheet"].waitForExistence(timeout: 2))
        XCTAssertEqual((toggle.value as? String), "1")
        XCTAssertEqual(anyElement["aimodels.status.privateCloudCompute"].label, "On")
        // Quota line renders (the scenario's quota is ok).
        XCTAssertTrue(anyElement["aimodels.quota.pcc"].label.contains("included"))
    }

    // WP-109: turning a cloud tier on offers it to the coach; taking the
    // offer makes it the tier the coach header names.
    @MainActor
    func testTurningOnATierOffersItToTheCoach() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels"]
        app.launch()
        let anyElement = openAIModels(app)

        let toggle = anyElement["aimodels.toggle.privateCloudCompute"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        anyElement["aimodels.consent.accept"].tap()
        let use = anyElement["aimodels.coachOffer.use.privateCloudCompute"]
        XCTAssertTrue(use.waitForExistence(timeout: 10))
        use.tap()
        XCTAssertFalse(use.waitForExistence(timeout: 2))

        anyElement["tabbar.coach"].tap()
        let slot = anyElement["chat.tierSlot"]
        XCTAssertTrue(slot.waitForExistence(timeout: 10))
        XCTAssertTrue(slot.label.contains("Apple cloud (PCC)"), slot.label)
    }

    @MainActor
    func testClaudeEnableBlockedWithoutKeyThenSaved() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels"]
        app.launch()
        let anyElement = openAIModels(app)

        // Consent first, then the key sheet (blocked without key).
        let toggle = anyElement["aimodels.toggle.claude"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        anyElement["aimodels.consent.accept"].tap()
        XCTAssertTrue(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 10))
        XCTAssertEqual((toggle.value as? String), "0")

        // Cancel leaves the tier off with consent recorded (re-enable goes
        // straight to key entry, no second consent sheet).
        anyElement["aimodels.key.cancel"].tap()
        XCTAssertFalse(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 2))
        XCTAssertEqual((toggle.value as? String), "0")
        // WP-111: on a slow CI VM (run 49432600765) this re-tap once brought
        // no sheet back within 12 s. The app is ruled out for a sheet asked
        // for mid-dismissal (AIModelsSheetRaceTests), and the 2 s absence
        // check above already lets the dismissal finish; `tapToggle` says
        // which way it failed if it happens again. Consent is recorded, so
        // the key sheet comes back alone: a second consent sheet fails here
        // as "came up instead".
        tapToggle(toggle, expecting: "aimodels.key.sheet")

        // The scenario's validator accepts any key: save stores and enables.
        let field = app.secureTextFields["aimodels.key.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("sk-ant-uitest")
        anyElement["aimodels.key.save"].tap()
        XCTAssertFalse(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 10))
        XCTAssertEqual((toggle.value as? String), "1")
        XCTAssertEqual(anyElement["aimodels.status.claude"].label, "On")
    }

    @MainActor
    func testRejectedKeyIsNotStored() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels=invalidKey"]
        app.launch()
        let anyElement = openAIModels(app)

        let toggle = anyElement["aimodels.toggle.claude"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        anyElement["aimodels.consent.accept"].tap()
        XCTAssertTrue(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 10))

        let field = app.secureTextFields["aimodels.key.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("sk-ant-wrong")
        anyElement["aimodels.key.save"].tap()

        // Rejection copy (not a transport message), sheet stays, tier off.
        let error = anyElement["aimodels.key.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertTrue(error.label.contains("rejected"))
        XCTAssertTrue(anyElement["aimodels.key.sheet"].exists)
        XCTAssertEqual((toggle.value as? String), "0")
    }

    @MainActor
    func testKeyDeleteDisablesTier() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels"]
        app.launch()
        let anyElement = openAIModels(app)

        // Enable Claude fully first (consent + key).
        let toggle = anyElement["aimodels.toggle.claude"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapToggle(toggle, expecting: "aimodels.consent.sheet")
        anyElement["aimodels.consent.accept"].tap()
        XCTAssertTrue(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 10))
        let field = app.secureTextFields["aimodels.key.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("sk-ant-uitest")
        anyElement["aimodels.key.save"].tap()
        XCTAssertFalse(anyElement["aimodels.key.sheet"].waitForExistence(timeout: 10))
        waitForLabel("aimodels.status.claude", "On", in: app)

        // Delete the key: the row reports the key blocker (toggle
        // preference stays; the gate is what dropped).
        let delete = anyElement["aimodels.key.delete.claude"]
        scrollUntilHittable(delete, in: app)
        XCTAssertTrue(delete.isHittable, "delete key button never became hittable")
        // WP-29 re-review: the Delete button needs the trailing-edge tap
        // (same whole-row accessibility-frame reason as the toggles).
        tapTrailing(delete)
        // The delete round-trips the (in-memory, stubbed) Keychain on a
        // Task -- poll until the gate drop renders, same settle race as
        // above. The toggle preference stays on, so the row reads the bare
        // blocker reason.
        waitForLabel("aimodels.status.claude", "Requires an API key.", in: app)
    }

    @MainActor
    func testChatSlotShowsOnlyEnabledTiers() throws {
        // The pccOn scenario pre-consents and enables PCC (on-device is
        // always on); Claude is neither consented nor keyed.
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels=pccOn"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        anyElement["tabbar.coach"].tap()
        let slot = anyElement["chat.tierSlot"]
        XCTAssertTrue(slot.waitForExistence(timeout: 10))
        // WP-109: the slot names the answering tier; the enabled ones are
        // its value.
        XCTAssertTrue(slot.label.contains("On-device"))
        let available = slot.value as? String ?? ""
        XCTAssertTrue(available.contains("Apple cloud (PCC)"))
        XCTAssertFalse(available.contains("Claude"))
        XCTAssertFalse(available.contains("Gemini"))
        // WP-37: no hit-region audit here — returning to Settings
        // lands on toggle rows whose native 28pt AX frames the beta
        // audit flags immutably (see InsightUITests' note).
    }
}
