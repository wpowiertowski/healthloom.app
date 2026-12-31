// ActivityJumpList.swift
//
// WP-174: every jump of a kite session, in order: when, how high, how long
// and how far. The highest is marked.

import CoreModel
import SwiftUI

struct ActivityJumpList: View {
    let jumps: KiteJumps
    /// The workout's.
    let start: Date

    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.unitPreferences) private var units
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ThemedPanel {
            // Four columns don't fit at the accessibility sizes; there each
            // jump is a sentence.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        Text("\(row.time): \(row.spoken)").foregroundStyle(row.isHighest ? Theme.accentDeep : Theme.ink)
                    }
                }
                .font(Theme.font(Theme.Step.body, .regular, relativeTo: .subheadline))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 9) {
                    GridRow {
                        heading("Time").gridColumnAlignment(.leading)
                        heading("Height")
                        heading("Air")
                        heading("Distance")
                    }
                    .accessibilityHidden(true)
                    ForEach(rows) { row in
                        GridRow {
                            cell(row.time, row)
                            cell(row.height, row)
                            cell(row.airTime, row)
                            cell(row.distance ?? "\u{2013}", row)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.time)
                        .accessibilityValue(row.spoken)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .accessibilityIdentifier("activity.detail.jumps")
    }

    private struct Row: Identifiable {
        let id: Int
        let time: String
        let height: String
        let airTime: String
        let distance: String?
        let isHighest: Bool

        var spoken: String {
            let figures = ["\(height) high", "\(airTime) in the air", distance.map { "\($0) far" }, isHighest ? "highest" : nil]
            return figures.compactMap(\.self).joined(separator: ", ")
        }
    }

    private var rows: [Row] {
        let time = Date.FormatStyle(locale: locale, timeZone: timeZone).hour().minute().second()
        let highest = jumps.jumps.firstIndex { $0.height == jumps.highest }
        return jumps.jumps.enumerated().map { index, jump in
            Row(
                id: index, time: (start + jump.start).formatted(time),
                height: ActivityFormat.jumpHeight(jump.height, units: units, locale: locale),
                airTime: ActivityFormat.airTime(jump.airTime, locale: locale),
                distance: jump.distance.map { ActivityFormat.jumpDistance($0, units: units, locale: locale) },
                isHighest: index == highest
            )
        }
    }

    private func heading(_ text: String) -> some View {
        SilkscreenText(text)
            .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2))
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: text == "Time" ? .leading : .trailing)
    }

    private func cell(_ text: String, _ row: Row) -> some View {
        Text(text)
            .font(Theme.mono(Theme.Step.caption, row.isHighest ? .medium : .regular, relativeTo: .body))
            .foregroundStyle(row.isHighest ? Theme.accentDeep : Theme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}
