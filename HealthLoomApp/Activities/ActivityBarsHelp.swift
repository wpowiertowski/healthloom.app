// ActivityBarsHelp.swift
//
// WP-173: what the bars in the Activities list mean, behind the (?) beside
// its title. They look like progress bars and aren't: a bar's length is the
// activity's duration beside the longest listed one's
// (`ActivitySummary.durationFraction`), its colour the kind of activity
// (`ActivityRow.field`).

import SwiftUI

extension ActivityFamily {
    /// Families drawn in one colour share a kind.
    var kind: String {
        switch self {
        case .onFoot: return "On foot"
        case .water, .surfing: return "On the water"
        case .endurance: return "Cardio"
        case .training: return "Training"
        }
    }

    var examples: String {
        switch self {
        case .onFoot: return "runs, walks, hikes"
        case .water: return "swims"
        case .surfing: return "surfing, kite and foil"
        case .endurance: return "rides, rowing, elliptical, stairs"
        case .training: return "strength, yoga, core, HIIT and anything else"
        }
    }
}

/// One colour of the list's bars, and what is drawn in it.
struct ActivityBarColor: Equatable {
    let field: Theme.Field
    let kind: String
    let examples: String

    /// Every colour in use, read off the rule the rows draw by.
    static let all: [ActivityBarColor] = Theme.Field.allCases.compactMap { field in
        let families = ActivityFamily.allCases.filter { ActivityRow.field($0) == field }
        guard let first = families.first else { return nil }
        let examples = families.map(\.examples).joined(separator: ", ")
        return ActivityBarColor(field: field, kind: first.kind, examples: examples.prefix(1).uppercased() + examples.dropFirst())
    }
}

/// Small and without the header buttons' glass (owner): an aside, not one of
/// the screen's controls. Its touch target is still 44 pt.
struct ActivityBarsHelpButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(Theme.secondary)
                .frame(width: 44, height: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Out of the header's height, which would jump as the button appears
        // with the first activity.
        .padding(.vertical, -12)
        .accessibilityLabel("What the bars mean")
        .accessibilityIdentifier("activities.bars.help")
    }
}

struct ActivityBarsHelp: View {
    /// The longest listed activity's duration, as its row says it: a full bar.
    let longest: String?
    let close: () -> Void

    var body: some View {
        ThemedSheet(title: "What the bars mean", accessibilityIdentifier: "activities.bars.sheet") {
            ActivityBarsLegend(longest: longest)
        } actions: {
            ThemedPrimaryButton(title: "Done", accessibilityIdentifier: "activities.bars.done", action: close)
        }
        .presentationDetents([.large])
    }
}

struct ActivityBarsLegend: View {
    let longest: String?

    var body: some View {
        ThemedPanel {
            ThemedFactRow(
                label: "Length",
                text: "How long the activity lasted. A full bar is the longest one in the list\(longest.map { ", now \($0)" } ?? "")."
            )
            ThemedRowDivider()
            ThemedFactRow(label: "Color", text: "The kind of activity.")
            ForEach(ActivityBarColor.all, id: \.field) { color in
                ThemedRowDivider()
                row(color)
            }
        }
    }

    private func row(_ color: ActivityBarColor) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(color.kind)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                .foregroundStyle(Theme.ink)
            Text(color.examples)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DurationField(fraction: 1, field: color.field)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
