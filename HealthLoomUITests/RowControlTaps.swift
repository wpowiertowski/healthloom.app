// RowControlTaps.swift
//
// Shared taps for the controls on themed panel rows (WP-142). Row
// controls' accessibility frames span the whole row width, so a plain
// `tap()` hits the element's center -- the label -- and never fires
// (verified on toggles: no `set()` call, no sheet; and on the key delete
// button: the key survived). The control itself sits trailing, so the
// trailing edge hits it on every device size.

import XCTest

extension XCTestCase {
    /// Where a row control sits: its trailing edge, vertically centered.
    @MainActor
    private func trailingEdge(of element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
    }

    /// Taps a row button (a Delete, say) at its trailing edge. Switches go
    /// through `pressSwitch` instead.
    @MainActor
    func tapTrailing(_ element: XCUIElement) {
        trailingEdge(of: element).tap()
    }

    /// How long `pressSwitch` holds a switch down: well past the longest
    /// main-thread stall CI has shown on a switch's touch-down (196 ms).
    static let switchHold: TimeInterval = 0.5

    /// Turns a row's switch by pressing it at its trailing edge, held for
    /// `switchHold` instead of `tap()`'s 50 ms.
    ///
    /// Why not a tap (WP-142): on the CI VM the app's main thread sometimes
    /// stalls 110-200 ms on the first touch-down after a screen or sheet
    /// changes. A 50 ms tap's touch-up is then already queued when the
    /// touch-down is handled, the two are handled back to back, and the
    /// switch never sends its value change: the tap is lost, with nothing on
    /// screen to show it. The simulator logs of all three CI failures show
    /// this (runs 49432600765, 49975867887, 50503007599), and a 200 ms stall
    /// injected on touch-down reproduced it locally 5 times out of 5. Held
    /// for `switchHold`, the switch handles the touch-down before the
    /// touch-up arrives, and the same injected stall lost 0 presses out of
    /// 5. One gesture, never retried to pass: a press that still doesn't
    /// turn the switch is a failure (`AIModelsUITests.pressToggle` presses
    /// again only to say which kind).
    @MainActor
    func pressSwitch(_ toggle: XCUIElement) {
        trailingEdge(of: toggle).press(forDuration: Self.switchHold)
    }
}
