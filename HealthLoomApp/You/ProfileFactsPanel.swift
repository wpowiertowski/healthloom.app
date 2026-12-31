// ProfileFactsPanel.swift
//
// What the coach knows, a row per fact on one panel (WP-165). Each fact was a
// panel of its own with no gap between them, which read as one box while
// panels were square; with rounded corners (WP-163) every fact had its own.

import CoachKit
import CoreModel
import SwiftUI

struct ProfileFactsPanel: View {
    let fields: [ProfileField]
    /// Turned off, with no data right now (`KnowledgeStore.keptWithoutData`).
    let keptWithoutData: [(key: String, name: String)]
    /// Whether to keep a fact from the coach, and the fact's key.
    let setExcluded: (Bool, String) -> Void
    let edit: (ProfileField) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        ThemedPanel {
            ForEach(Array(fields.enumerated()), id: \.element.key) { index, field in
                if index > 0 { ThemedRowDivider() }
                row(for: field)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("you.row.\(field.key)")
            }
            ForEach(Array(keptWithoutData.enumerated()), id: \.element.key) { index, kept in
                if index > 0 || !fields.isEmpty { ThemedRowDivider() }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(kept.name)
                            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Theme.ink)
                        Text("No recent data")
                            .font(Theme.mono(Theme.Step.micro, .regular, relativeTo: .caption))
                            .foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    aiSwitch(isOn: false, key: kept.key)
                        .accessibilityLabel("Use \(kept.name) for AI replies")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("you.row.\(kept.key)")
            }
        }
    }

    private func row(for field: ProfileField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(field.displayText)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            // Metadata and controls share one line. Where that has no room,
            // the badge goes under the date, and the switches stay in line
            // down the panel; at the largest sizes everything stacks.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) { metadata(for: field) }
                    Spacer(minLength: 8)
                    controls(for: field)
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) { metadata(for: field) }
                    Spacer(minLength: 8)
                    controls(for: field)
                }
                VStack(alignment: .leading, spacing: 8) {
                    metadata(for: field)
                    controls(for: field)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Source, as-of date and any badges — the fact's provenance.
    @ViewBuilder
    private func metadata(for field: ProfileField) -> some View {
        let isCorrection = field.source == KnowledgeStore.correctionSourceLabel
        let date = field.asOf.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
        )
        // D16.3: a source-and-timestamp line is an instrument reading.
        //
        // A corrected field drops its source here: the badge beside it
        // already says "Your correction", and printing the same fact
        // twice would cost the row its one line. The badge keeps the
        // provenance; the line keeps the date.
        Text(isCorrection ? date : "\(field.source) · \(date)")
            .font(Theme.mono(Theme.Step.micro, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if field.isClinical {
            ThemedBadge(
                text: "Clinical",
                style: .accent,
                accessibilityIdentifier: "you.clinical.\(field.key)"
            )
        }
        if isCorrection {
            ThemedBadge(
                text: "Your correction",
                accessibilityIdentifier: "you.correction.\(field.key)"
            )
        }
    }

    /// The fact's two controls. Both keep a 44 pt target (the You screen
    /// runs a `.hitRegion` accessibility audit, test-plan §6) even though
    /// the switch and the label are visually smaller than that.
    @ViewBuilder
    private func controls(for field: ProfileField) -> some View {
        HStack(spacing: 12) {
            // The visible label is gone, so the control states its job here
            // or VoiceOver reads six unnamed switches.
            aiSwitch(isOn: !field.excludedFromAI, key: field.key)
                .accessibilityLabel("Use for AI replies")

            Button("Edit") { edit(field) }
            .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .caption))
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            // Six buttons all labelled "Edit" are ambiguous out of context.
            .accessibilityLabel("Edit \(field.displayText)")
            .accessibilityIdentifier("you.edit.\(field.key)")
        }
    }

    private func aiSwitch(isOn: Bool, key: String) -> some View {
        Toggle("Use for AI replies", isOn: Binding(get: { isOn }, set: { setExcluded(!$0, key) }))
            .labelsHidden()
            .tint(Theme.accent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityIdentifier("you.ai.\(key)")
    }
}
