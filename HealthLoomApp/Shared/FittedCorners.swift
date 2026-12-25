// FittedCorners.swift
//
// The corners of every box and button (WP-163): Apple's continuous curve,
// at the radius asked for or, on a box too small for it, the largest whose
// whole curve fits. Compiled into the watch app too, whose buttons
// ask for the radius that nests in the watch's case (WP-162).

import SwiftUI

nonisolated struct FittedCorners: InsettableShape {
    /// How far along each side a continuous corner reaches, in radii. A
    /// radius over half the side divided by this leaves the curve no room,
    /// and the system falls back to a plain circle.
    private static let reach: CGFloat = 1.528665

    var radius: CGFloat
    /// Where the box is cut off, down from its top edge: it closes there,
    /// corners and all. Nil draws the whole box.
    var cutHeight: CGFloat?
    private var insetAmount: CGFloat = 0

    init(radius: CGFloat, cutHeight: CGFloat? = nil) {
        self.radius = radius
        self.cutHeight = cutHeight
    }

    func path(in rect: CGRect) -> Path {
        var box = rect
        if let cutHeight { box.size.height = min(max(cutHeight, 0), rect.height) }
        let fitting = min(radius, min(box.width, box.height) / 2 / Self.reach)
        let inner = box.insetBy(dx: min(insetAmount, box.width / 2), dy: min(insetAmount, box.height / 2))
        return Path(roundedRect: inner, cornerRadius: max(fitting - insetAmount, 0), style: .continuous)
    }

    func inset(by amount: CGFloat) -> FittedCorners {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}
