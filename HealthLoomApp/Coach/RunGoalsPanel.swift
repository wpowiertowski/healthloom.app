// RunGoalsPanel.swift
//
// WP-156: the coach's goals for the next run, above the conversation, with
// the one thing to do to them here. Changing them is asking the coach, who
// suggests; the second panel is where the user accepts (WP-183). Each is
// absent without content (D16.6).

import SwiftUI

struct RunGoalsPanel: View {
    /// "pace 5:20–5:40 /km", "cadence 165–175 steps/min".
    let goals: [String]
    let clear: () -> Void

    var body: some View {
        ThemedPanel {
            HStack(spacing: 12) {
                RunGoalsLines(title: "Run goals", goals: goals)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("chat.runGoals")
                Spacer(minLength: 0)
                Button("Clear", action: clear)
                    .buttonStyle(.plain)
                    .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .footnote))
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityLabel("Clear run goals")
                    .accessibilityIdentifier("chat.runGoals.clear")
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
        }
    }
}

/// The coach's suggestion: nothing changes until it is accepted here.
struct RunGoalsSuggestionPanel: View {
    let goals: [String]
    let answer: (_ accepted: Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Beside the buttons, the largest text sizes leave the goals too
        // little room.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        ThemedPanel {
            layout {
                RunGoalsLines(title: "Your coach suggests", goals: goals)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("chat.runGoals.suggestion")
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 16) {
                    button("Not now", weight: .regular, identifier: "decline") { answer(false) }
                    button("Accept", weight: .semibold, identifier: "accept") { answer(true) }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
        }
    }

    private func button(_ title: String, weight: Font.Weight, identifier: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Theme.font(Theme.Step.caption, weight, relativeTo: .footnote))
            .foregroundStyle(Theme.accent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .accessibilityIdentifier("chat.runGoals.\(identifier)")
    }
}

private struct RunGoalsLines: View {
    let title: String
    let goals: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SilkscreenText(title)
                .font(Theme.mono(Theme.Step.micro, .semibold, relativeTo: .caption2)).tracking(0.6)
                .foregroundStyle(Theme.secondary)
            Text(goals.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "\n"))
                .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .footnote))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
