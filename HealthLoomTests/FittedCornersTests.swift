// FittedCornersTests.swift (WP-163)

import SwiftUI
import Testing
@testable import HealthLoom

@Suite("Box corners (WP-163)")
struct FittedCornersTests {
    private let panel = CGRect(x: 0, y: 0, width: 300, height: 500)

    // catches: a panel cut off by a sheet's buttons ending in a straight
    // edge, or with corners below the edge.
    @Test func aCutPanelClosesAtTheEdge() {
        let path = FittedCorners(radius: 16, cutHeight: 200).path(in: panel)
        #expect(path.boundingRect == CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(path.contains(CGPoint(x: 150, y: 199)))
        #expect(!path.contains(CGPoint(x: 1, y: 199)))
        #expect(!path.contains(CGPoint(x: 299, y: 199)))
    }

    // catches: a panel stretched past its own end, or drawn upside down, when
    // the edge is below it or above it.
    @Test func anEdgeOutsideThePanelIsHarmless() {
        let whole = FittedCorners(radius: 16).path(in: panel)
        #expect(FittedCorners(radius: 16, cutHeight: 900).path(in: panel) == whole)
        #expect(FittedCorners(radius: 16, cutHeight: -40).path(in: panel).boundingRect.height == 0)
    }

    // catches: a panel left whole though it runs past the edge, or cut though
    // it ends above it or isn't in a scroll view at all.
    @Test func aPanelIsCutOnlyWhereItRunsPastTheEdge() {
        #expect(ThemedPanelBox.heightAboveEdge(300, height: 500) == 299)
        #expect(ThemedPanelBox.heightAboveEdge(520, height: 500) == nil)
        #expect(ThemedPanelBox.heightAboveEdge(nil, height: 500) == nil)
    }

    // catches: a small box's corners collapsing into half circles, which is
    // what a radius too large for it draws.
    @Test func aSmallBoxIsNotAPill() {
        let badge = CGRect(x: 0, y: 0, width: 60, height: 24)
        let corner = CGPoint(x: 3, y: 3)
        #expect(!Path(roundedRect: badge, cornerRadius: 12, style: .circular).contains(corner))
        #expect(FittedCorners.box.path(in: badge).contains(corner))
    }
}
