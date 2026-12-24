// ThemedBox.swift
//
// A box of the content layer (WP-163): fill, hairline and rounded corners,
// in one place for the panels, callouts, badges and the secondary bar,
// which each drew their own square. (`ThemedFieldBackground` draws its own,
// with the same shape: its fill takes taps.)

import SwiftUI

extension FittedCorners {
    /// The corners of the iPhone app's boxes and bars.
    static let box = FittedCorners(radius: 16)
}

extension EnvironmentValues {
    /// Set where a scroll view ends above something else on the canvas (a
    /// sheet's pinned buttons): a panel cut off there closes at the edge
    /// with its own corners. Off where content runs under the tab bar.
    @Entry var closesPanelsAtScrollEdge = false
}

extension View {
    /// Fills, clips and outlines a box.
    func themedBox(
        fill: Color, stroke: Color = Theme.border, shape: FittedCorners = .box
    ) -> some View {
        background(fill)
            .clipShape(shape)
            .overlay(shape.stroke(stroke).allowsHitTesting(false))
    }
}

/// `themedBox` for a panel, which can be taller than the scroll view
/// showing it.
struct ThemedPanelBox: ViewModifier {
    @Environment(\.closesPanelsAtScrollEdge) private var closesAtScrollEdge
    /// How much of the panel is above the scroll view's bottom edge; nil
    /// when all of it is.
    @State private var heightAboveEdge: CGFloat?

    func body(content: Content) -> some View {
        content
            .themedBox(
                fill: Theme.surface,
                shape: FittedCorners(
                    radius: FittedCorners.box.radius,
                    cutHeight: closesAtScrollEdge ? heightAboveEdge : nil
                )
            )
            .onGeometryChange(for: CGFloat?.self) { proxy in
                Self.heightAboveEdge(
                    proxy.bounds(of: .scrollView(axis: .vertical))?.maxY, height: proxy.size.height
                )
            } action: { heightAboveEdge = $0 }
    }

    /// Where to cut a panel of this height, its scroll view ending at `edge`
    /// in the panel's own coordinates; nil to leave it whole, as outside a
    /// scroll view. Half the hairline is outside the shape: 1 pt keeps it in.
    nonisolated static func heightAboveEdge(_ edge: CGFloat?, height: CGFloat) -> CGFloat? {
        guard let edge, edge - 1 < height else { return nil }
        return edge - 1
    }
}
