// CaseCorners.swift
//
// WP-162 (owner): buttons have the watch case's corners. What makes a corner
// Apple's is not its size but how it starts: the side bends gradually before
// it turns, over about one and a half radii. A radius too large for a button
// leaves no side to bend, and the corner collapses into a plain circle, which
// is what the first version drew. So a button takes the largest radius whose
// whole curve fits it.
//
// Nor is it ever rounder than the case around it: shapes nested in a rounded
// one look right when their corners share its centre, which is the case's
// radius less the margin between them. That matters on a 40 mm SE, whose case
// is squarer (28 pt) than an Ultra's (54 pt). The system gives the radius, so
// no model is named here.

import SwiftUI

/// A button's shape: the watch case, scaled down to it.
nonisolated struct CaseShape: InsettableShape {
    /// How far along each side a continuous corner reaches, in radii.
    private static let reach: CGFloat = 1.528665

    /// The radius that shares its centre with the case's corner.
    let nestedRadius: CGFloat
    private var insetAmount: CGFloat = 0

    init(nestedRadius: CGFloat) {
        self.nestedRadius = nestedRadius
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(nestedRadius, min(rect.width, rect.height) / 2 / Self.reach)
        return RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: insetAmount).path(in: rect)
    }

    func inset(by amount: CGFloat) -> CaseShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

extension View {
    /// Measures the case for the buttons inside. Once, around the whole app.
    func measuresCaseCorners() -> some View { modifier(CaseCornerReader()) }
}

extension EnvironmentValues {
    /// The shape of a button.
    @Entry fileprivate(set) var buttonShape = CaseShape(nestedRadius: 0)
}

private struct CaseCornerReader: ViewModifier {
    @State private var caseRadius: CGFloat = 0
    @State private var margin: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.buttonShape, CaseShape(nestedRadius: max(caseRadius - margin, 0)))
            .background {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.bottomLeading.width } action: { caseRadius = $0 }
                    .ignoresSafeArea()
            }
            .background {
                // The margin the screens use (`scenePadding`), measured from
                // the screen's edge.
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { margin = $0 }
                    .scenePadding(.horizontal)
            }
    }
}
