// SwimSetup.swift
//
// WP-159: the pool and the target, chosen before a swim with the Digital
// Crown. Both are remembered, so the next swim in the same pool is one tap.

import CoreModel
import SwiftUI
import WorkoutCore

struct SwimSetup: View {
    let unit: PoolDistanceUnit
    let start: (PoolSwim) -> Void

    /// In metres, so a change of unit on the iPhone finds the same pool or
    /// falls back, rather than turn 25 m into 25 yd.
    @AppStorage("swim.poolLength") private var storedPool = 25.0
    /// In metres; 0 for none.
    @AppStorage("swim.target") private var storedTarget = 0.0

    private var pools: [Double] { PoolSwim.poolLengths(in: unit) }

    /// The stored length in the unit, if that unit's pools have it; else 25.
    private var pool: Binding<Double> {
        Binding {
            pools.first { abs($0 * unit.meters - storedPool) < 0.01 } ?? 25
        } set: {
            storedPool = $0 * unit.meters
        }
    }

    private var target: Binding<Double> {
        Binding {
            PoolSwim.targets.first { abs($0 * unit.meters - storedTarget) < 0.01 } ?? 0
        } set: {
            storedTarget = $0 * unit.meters
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                wheel("Pool", selection: pool) {
                    ForEach(pools, id: \.self) { option($0) }
                }
                .accessibilityIdentifier("swim.pool")
                wheel("Target", selection: target) {
                    Text("None").minimumScaleFactor(0.6).tag(0.0)
                    ForEach(PoolSwim.targets, id: \.self) { option($0) }
                }
                .accessibilityIdentifier("swim.target")
            }
            .font(Theme.font(Theme.Step.lead, .medium, relativeTo: .title3))
            .foregroundStyle(Theme.ink)
            WatchBarButton(title: "Start", kind: .primary) {
                start(PoolSwim(
                    poolLength: pool.wrappedValue * unit.meters,
                    target: target.wrappedValue > 0 ? target.wrappedValue * unit.meters : nil
                ))
            }
            .accessibilityIdentifier("swim.start")
        }
        .scenePadding(.horizontal)
    }

    /// A wheel with its name and unit above it: the system shows a wheel's
    /// own label only while the Digital Crown turns it, and "1,000 yd" is too
    /// long for half a watch's width.
    private func wheel(
        _ title: String, selection: Binding<Double>, @ViewBuilder options: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel("\(title) \(unit.symbol)").accessibilityHidden(true)
            Picker(title, selection: selection, content: options)
                .pickerStyle(.wheel)
                .labelsHidden()
        }
    }

    private func option(_ length: Double) -> some View {
        let number = WorkoutFormat.poolDistance(meters: length * unit.meters, unit: unit)
        return Text(number).accessibilityLabel("\(number) \(unit.spokenName)").tag(length)
    }
}
