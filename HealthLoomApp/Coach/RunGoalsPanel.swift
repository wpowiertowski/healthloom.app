// RunGoalsPanel.swift
//
// WP-156: the coach's goals for the next run, above the conversation, with
// the one thing to do to them here. Changing them is asking the coach.
// Absent without goals (D16.6).

import SwiftUI

struct RunGoalsPanel: View {
    /// "pace 5:20–5:40 /km", "cadence 165–175 steps/min".
    let goals: [String]
    let clear: () -> Void

    var body: some View {
        ThemedPanel {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SilkscreenText("Run goals")
                        .font(Theme.mono(Theme.Step.micro, .semibold, relativeTo: .caption2)).tracking(0.6)
                        .foregroundStyle(Theme.secondary)
                    Text(goals.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "\n"))
                        .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .footnote))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
