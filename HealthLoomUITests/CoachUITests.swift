// CoachUITests.swift
//
// WP-25 (implementation-plan.md) "Tests:" line: UI test with a scripted mock
// `CoachSession` (WP-22's seam, `-UITestScriptedCoach`) -- send → stream
// renders → turn persisted → relaunch shows history -- plus unavailable
// state rendering (launched without the flag on this model-less simulator).
//
// The scripted flag deliberately uses the on-disk store (not the in-memory
// container every other UI test forces): the relaunch leg asserts a turn
// persisted across launches shows history, which is unobservable
// in-memory. Each run sends a UUID-marked message and asserts on that
// marker, so turns accumulated by earlier runs can't satisfy the
// assertions.

import XCTest

final class CoachUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testChatStreamsReplyAndPersistsAcrossRelaunch() throws {
        let marker = UUID().uuidString
        let ping = "UITest ping \(marker)"

        let app = XCUIApplication()
        app.launchArguments = ["-UITestScriptedCoach"]
        app.launch()

        // Scripted launches land directly on the Coach tab, input enabled
        // (forced `.available`), tier slot reserved for WP-32.
        let anyElement = app.descendants(matching: .any)
        XCTAssertTrue(anyElement["chat.screen"].waitForExistence(timeout: 10))
        XCTAssertTrue(anyElement["chat.tierSlot"].exists)
        let input = anyElement["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertTrue(input.isEnabled, "input must be enabled in the scripted available state")
        // WP-141: send is disabled (and drawn gray) with nothing to send.
        XCTAssertFalse(anyElement["chat.send"].isEnabled, "send must be disabled with an empty field")

        // WP-141 review F5: the glass beside the field focuses it -- tapped
        // in the bar's leading inset, 9 pt left of the field, so typing
        // only lands if that tap focused the field.
        input.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -9, dy: 0))
            .tap()
        input.typeText(ping)
        XCTAssertTrue(anyElement["chat.send"].isEnabled, "send must enable once there is text")
        anyElement["chat.send"].tap()

        // The user turn persists immediately...
        XCTAssertTrue(app.staticTexts[ping].waitForExistence(timeout: 10))

        // ...a stream is visibly in flight (stop button and typing
        // indicator present)...
        XCTAssertTrue(anyElement["chat.stop"].waitForExistence(timeout: 10))
        XCTAssertTrue(anyElement["chat.activity"].exists)

        // ...and the scripted reply's chunks join into the full reply.
        XCTAssertTrue(
            app.staticTexts["Scripted coach reply: rest well and hydrate."].waitForExistence(timeout: 20)
        )

        app.terminate()

        // Relaunch with the same flags: the on-disk store kept both turns.
        let relaunched = XCUIApplication()
        relaunched.launchArguments = ["-UITestScriptedCoach"]
        relaunched.launch()

        XCTAssertTrue(relaunched.staticTexts[ping].waitForExistence(timeout: 10))
        XCTAssertTrue(relaunched.staticTexts["Scripted coach reply: rest well and hydrate."].exists)
    }

    @MainActor
    func testTraceExpanderNamesServingTier() throws {
        // WP-30 trace badge (D15.b): the per-message "What did the coach
        // see?" expander names the serving tier persisted on the turn.
        let app = XCUIApplication()
        app.launchArguments = ["-UITestScriptedCoach", "-UITestScrubChat"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        XCTAssertTrue(anyElement["chat.screen"].waitForExistence(timeout: 10))
        let input = anyElement["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("UITest trace \(UUID().uuidString)")
        anyElement["chat.send"].tap()
        XCTAssertTrue(
            app.staticTexts["Scripted coach reply: rest well and hydrate."].waitForExistence(timeout: 20)
        )
        // Wait for the stream to finish: the reply text above also matches
        // the mid-stream draft, so the stop button's *disappearance* (not
        // the reply's appearance) is the stream-end signal.
        let streamEnd = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: anyElement["chat.stop"]
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [streamEnd], timeout: 30), .completed,
            "stream did not finish"
        )
        // The DisclosureGroup label renders as a static text; tapping it
        // toggles expansion. Scrubbed transcript, so exactly one expander
        // exists and no scroll is needed.
        let expanders = app.staticTexts.matching(NSPredicate(format: "label == %@", "What did the coach see?"))
        XCTAssertEqual(expanders.count, 1, "scrubbed transcript holds exactly this run's turn")
        expanders.firstMatch.tap()
        let tier = anyElement["chat.context.tier"]
        XCTAssertTrue(tier.waitForExistence(timeout: 10))
        XCTAssertTrue(tier.label.contains("On-device"))
    }

    @MainActor
    func testTierMenuOffersEnabledTiers() throws {
        // WP-32 switcher menu: the pccOn scenario enables On-device + PCC
        // (Claude neither consented nor keyed), so the menu offers exactly
        // those two — a tier that cannot serve never appears.
        let app = XCUIApplication()
        app.launchArguments = ["-UITestAIModels=pccOn"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        anyElement["tabbar.coach"].tap()
        XCTAssertTrue(anyElement["chat.screen"].waitForExistence(timeout: 10))
        anyElement["chat.tierSlot"].tap()
        XCTAssertTrue(anyElement["chat.tier.onDevice"].waitForExistence(timeout: 10))
        XCTAssertTrue(anyElement["chat.tier.privateCloudCompute"].exists)
        XCTAssertFalse(anyElement["chat.tier.claude"].exists)
        XCTAssertFalse(anyElement["chat.tier.gemini"].exists)
        // Picking an offered tier dismisses the menu without error.
        anyElement["chat.tier.privateCloudCompute"].tap()
        XCTAssertFalse(anyElement["chat.tier.onDevice"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testUnavailableStateRenders() throws {
        // `-UITestCoachUnavailable` forces `.modelNotReady`: the iOS 27
        // simulator's on-device model reports `.available` (verified via a
        // debug hierarchy dump), so live unavailability is not producible
        // here and the rendering path takes a forced state -- the same
        // approach as the scripted available path. The test asserts the
        // banner container plus both copy lines (not just existence), and
        // disabled input.
        let app = XCUIApplication()
        app.launchArguments = ["-UITestCoachUnavailable"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        XCTAssertTrue(anyElement["chat.screen"].waitForExistence(timeout: 10))
        // `ThemedCallout` combines its children into one accessibility
        // element, so both copy lines are asserted on the banner's label
        // rather than as separate static texts.
        let banner = anyElement["chat.unavailable"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(banner.label.contains("The on-device model is still downloading. Try again shortly."))
        XCTAssertTrue(banner.label.contains("Wait for the download to finish, or use a cloud coach tier once enabled."))
        XCTAssertFalse(anyElement["chat.input"].isEnabled, "input must be disabled while unavailable")
        // WP-37: hit-region audit over the Coach screen (test plan §6).
        try app.performAccessibilityAudit(for: [.hitRegion])
    }

    @MainActor
    func testLastMessageClearsFloatingBars() throws {
        // WP-144: the transcript scrolls beneath the floating input bar and
        // tab bar, and its last row must still come to rest above them --
        // both where a reply scrolls it and after the user drags to the
        // end. Long messages so the transcript outgrows the screen.
        let app = XCUIApplication()
        app.launchArguments = ["-UITestScriptedCoach", "-UITestScrubChat"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        let input = anyElement["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let reply = "Scripted coach reply: rest well and hydrate."
        for round in 1...4 {
            input.tap()
            input.typeText(
                "UITest clearance \(round): how should I plan next week around my long run, "
                    + "given my HRV trend and resting heart rate over the last month?"
            )
            anyElement["chat.send"].tap()
            let streamEnd = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: anyElement["chat.stop"]
            )
            XCTAssertTrue(anyElement["chat.stop"].waitForExistence(timeout: 10))
            XCTAssertEqual(XCTWaiter.wait(for: [streamEnd], timeout: 30), .completed, "stream \(round) did not finish")
        }
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", reply)).count, 4)

        // Where the reply's own scroll leaves it.
        Thread.sleep(forTimeInterval: 0.5)
        assertLastRowClearsBars(app, when: "after the reply")

        // Up, then by hand to the end: the scroll view's content insets,
        // not the reply's scroll, have to bring the row above the bars.
        let screen = anyElement["chat.screen"]
        let upper = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let lower = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        for _ in 0..<3 { upper.press(forDuration: 0.05, thenDragTo: lower) }
        for _ in 0..<4 { lower.press(forDuration: 0.05, thenDragTo: upper) }
        Thread.sleep(forTimeInterval: 1.0)
        assertLastRowClearsBars(app, when: "after dragging to the end")
    }

    @MainActor
    func testStartFreshClearsFloatingBars() throws {
        // WP-144 review N2: the error and "Start fresh" arrive in the same
        // update as the partial reply they follow, at the end of a
        // transcript that outgrows the screen. They must come to rest above
        // the floating bars -- and again when the tab reopens with them
        // pending (the follower's `initial: true`).
        let app = XCUIApplication()
        app.launchArguments = ["-UITestScriptedCoach", "-UITestScrubChat", "-UITestScriptedCoachOverflow"]
        app.launch()

        let anyElement = app.descendants(matching: .any)
        let input = anyElement["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let startFresh = anyElement["chat.startFresh"]
        for round in 1...4 {
            input.tap()
            input.typeText(
                "UITest overflow \(round): how should I plan next week around my long run, "
                    + "given my HRV trend and resting heart rate over the last month?"
            )
            anyElement["chat.send"].tap()
            // Each reply ends in the overflow, which offers Start fresh;
            // the next send clears it. Wait for this round's stream to
            // end first (review N5): the previous round's Start fresh
            // could otherwise satisfy the wait.
            let streamEnd = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: anyElement["chat.stop"]
            )
            XCTAssertTrue(anyElement["chat.stop"].waitForExistence(timeout: 10), "round \(round) never streamed")
            XCTAssertEqual(XCTWaiter.wait(for: [streamEnd], timeout: 30), .completed, "stream \(round) did not finish")
            XCTAssertTrue(startFresh.waitForExistence(timeout: 10), "round \(round) offered no Start fresh")
        }
        XCTAssertTrue(anyElement["chat.error"].exists)

        Thread.sleep(forTimeInterval: 0.5)
        assertClearsBars(startFresh.frame.maxY, app, what: "Start fresh, after the reply")

        anyElement["tabbar.today"].tap()
        XCTAssertTrue(anyElement["tabbar.coach"].waitForExistence(timeout: 10))
        anyElement["tabbar.coach"].tap()
        XCTAssertTrue(startFresh.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 0.5)
        assertClearsBars(startFresh.frame.maxY, app, what: "Start fresh, back on the tab")
    }

    /// The lowest row of the transcript (the last reply's "What did the
    /// coach see?" expander) clears the input bar (`assertClearsBars`).
    @MainActor
    private func assertLastRowClearsBars(_ app: XCUIApplication, when: String) {
        let expanders = app.staticTexts.matching(NSPredicate(format: "label == %@", "What did the coach see?"))
        guard let lastRowBottom = expanders.allElementsBoundByIndex.map(\.frame.maxY).max() else {
            XCTFail("no transcript rows \(when)")
            return
        }
        assertClearsBars(lastRowBottom, app, what: "last row, \(when)")
    }

    /// A row's bottom ends at least `CoachChatView.transcriptClearance`
    /// (16 pt, less 1 pt for rounding) above the input bar's glass, which
    /// is 1 pt outside the send button (WP-141). The UI-test process can't
    /// read the app's constant, so this names it.
    @MainActor
    private func assertClearsBars(_ rowBottom: CGFloat, _ app: XCUIApplication, what: String) {
        let anyElement = app.descendants(matching: .any)
        let barTop = min(anyElement["chat.send"].frame.minY, anyElement["chat.input"].frame.minY) - 1
        XCTAssertLessThanOrEqual(
            rowBottom, barTop - 15,
            "\(what) ends at \(rowBottom), the input bar's glass starts at \(barTop)"
        )
    }
}
