// WorkoutViews.swift
//
// The watch app's screens, one per `WorkoutModel.Phase`, in the app's own
// system (D16): square matte content, `Theme`'s faces and dark palette, on
// the black the watch's display is built around.
//
// Dense by the owner's request: the title, or a run's time, shares the
// clock's line, figures sit two to four in a row, and on a 46 mm or larger
// watch nothing but the picker and a failure scrolls at ordinary text sizes.

import CoreModel
import SwiftUI
import WorkoutCore

struct WorkoutRootView: View {
    let model: WorkoutModel

    var body: some View {
        NavigationStack {
            switch model.phase {
            case .choosing:
                SportPicker { sport in Task { await model.run(sport) } }
                    .watchTitle("HealthLoom")
            case .starting(let sport):
                WorkoutProgress(status: "Starting").watchTitle(sport.title)
            case .active(let live):
                LiveWorkoutView(live: live, model: model)
            case .saving(let sport):
                WorkoutProgress(status: "Saving").watchTitle(sport.title)
            case .finished(let summary):
                WorkoutSummaryView(summary: summary, units: model.units, done: model.done)
                    .watchTitle("\(summary.sport.title) saved")
            case .failed(let failure):
                WorkoutFailureView(failure: failure, done: model.done).watchTitle("Workout")
            }
        }
    }
}

private struct SportPicker: View {
    let start: (WorkoutSport) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(WorkoutSport.allCases) { sport in
                    WatchBarButton(title: sport.title, kind: .primary) { start(sport) }
                        .accessibilityIdentifier("sport.\(sport.rawValue)")
                }
            }
            .scenePadding(.horizontal)
        }
    }
}

private struct WorkoutProgress: View {
    let status: String

    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
            SectionLabel(status)
        }
    }
}

/// The figures, with the controls one swipe away, as in Apple's Workout app.
private struct LiveWorkoutView: View {
    private enum Page { case controls, figures }

    let live: LiveWorkout
    let model: WorkoutModel
    @State private var page = Page.figures

    var body: some View {
        TabView(selection: $page) {
            // The margin is each page's, not the TabView's: a padded TabView
            // lays its pages out off by the padding, so the controls showed
            // beside the figures and a swipe didn't reach them.
            controls.scenePadding(.horizontal).tag(Page.controls)
            figures.scenePadding(.horizontal).tag(Page.figures)
        }
        // No page dots: they take a strip the figures need, and the controls
        // are where Apple's Workout app has them.
        .tabViewStyle(.page(indexDisplayMode: .never))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                switch live.sport {
                case .running: RunTimeTitle(clock: live.clock)
                case .strength: WatchTitle(live.clock.isPaused ? "Paused" : live.sport.title)
                }
            }
        }
    }

    /// Redrawn every second: the time, and readings that go out of date.
    private var figures: some View {
        TimelineView(.everySecond) { context in
            Group {
                switch live.sport {
                case .running: RunFigures(live: live, units: model.units, date: context.date)
                case .strength: StrengthFigures(live: live, units: model.units, date: context.date)
                }
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            if live.clock.isPaused {
                WatchBarButton(title: "Resume", kind: .primary) {
                    model.resume()
                    page = .figures
                }
                .accessibilityIdentifier("live.resume")
            } else {
                WatchBarButton(title: "Pause", kind: .primary) {
                    model.pause()
                    page = .figures
                }
                .accessibilityIdentifier("live.pause")
            }
            WatchBarButton(title: "End", kind: .secondary) { model.end() }
                .accessibilityIdentifier("live.end")
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A run's time, in the title's place on the clock's line: it needs no label,
/// and the row it frees is what lets all thirteen figures fit.
private struct RunTimeTitle: View {
    let clock: WorkoutClock

    var body: some View {
        TimelineView(.everySecond) { context in
            let elapsed = WorkoutFormat.elapsed(clock.elapsed(at: context.date))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(elapsed)
                    .font(Theme.font(Theme.Step.value, .medium, relativeTo: .title3))
                    .monospacedDigit()
                // A symbol, not the word: after an hour the word pushes the
                // clock off a 40 mm watch.
                if clock.isPaused {
                    Image(systemName: "pause.fill")
                        .font(Theme.font(Theme.Step.caption, relativeTo: .caption))
                }
            }
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(clock.isPaused ? "Time, paused" : "Time")
            .accessibilityValue(elapsed)
            .accessibilityIdentifier("live.time")
        }
    }
}

/// The other twelve of a run's thirteen figures (owner, WP-157). The four to
/// run by are large; the rest are for a slower moment. A watch too small for
/// both small rows drops the last; text too large even for that scrolls.
private struct RunFigures: View {
    let live: LiveWorkout
    let units: UnitPreferences
    let date: Date

    var body: some View {
        ViewThatFits(in: .vertical) {
            figures(smallRows: 2)
            figures(smallRows: 1)
            ScrollView { figures(smallRows: 2) }
        }
    }

    private func figures(smallRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow {
                    Figure(
                        label: "Distance", value: WorkoutFormat.distance(meters: live.distance, unit: units.distance),
                        unit: units.distance.symbol, size: Theme.Step.value
                    )
                    Figure(
                        label: "Heart", spokenLabel: "Heart rate", value: WorkoutFormat.whole(live.heartRate(at: date)),
                        unit: live.heartRateZone(at: date).map { "Z\($0)" },
                        spokenUnit: ["beats per minute", live.heartRateZone(at: date).map { "zone \($0)" }]
                            .compactMap(\.self).joined(separator: ", "),
                        size: Theme.Step.value
                    )
                }
                Hairline()
                GridRow {
                    Figure(
                        label: "Pace", value: pace(live.speed.value(at: date)), unit: "/\(units.distance.symbol)",
                        size: Theme.Step.value
                    )
                    Figure(
                        label: "Cadence", value: WorkoutFormat.whole(live.cadence.value(at: date)), unit: "spm",
                        spokenUnit: "steps per minute", size: Theme.Step.value
                    )
                }
                Hairline()
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 4, verticalSpacing: 2) {
                GridRow {
                    small("Avg/\(units.distance.symbol)", "Average pace", pace(live.averageSpeed))
                    // Splits go by number, "km 6" then "km 5": the one being
                    // run and the one before it.
                    small(
                        "\(units.distance.symbol) \(live.splits.number)", "Split \(live.splits.number), so far",
                        WorkoutFormat.elapsed(live.currentSplit(at: date))
                    )
                    if let last = live.splits.last {
                        small(
                            "\(units.distance.symbol) \(live.splits.number - 1)", "Split \(live.splits.number - 1)",
                            WorkoutFormat.elapsed(last)
                        )
                    } else {
                        small("Last", "Last split", WorkoutFormat.noReading)
                    }
                    small("Avg HR", "Average heart rate", WorkoutFormat.whole(live.averageHeartRate))
                }
                if smallRows > 1 {
                    GridRow {
                        small(
                            units.energy.symbol, "Active energy", WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)),
                            spokenUnit: units.energy.spokenName
                        )
                        small(
                            "Climb", "Climbed", WorkoutFormat.whole(live.climbed.map(units.distance.climb)),
                            unit: units.distance.climbSymbol
                        )
                        small(
                            "Stride", "Stride length",
                            WorkoutFormat.hundredths(live.strideLength.value(at: date).map(units.bodyLength.stride)),
                            unit: units.bodyLength.strideSymbol
                        )
                        small("Power", "Power", WorkoutFormat.whole(live.power.value(at: date)), unit: "W")
                    }
                }
            }
        }
    }

    private func pace(_ speed: Double?) -> String {
        WorkoutFormat.pace(metersPerSecond: speed, unit: units.distance)
    }

    private func small(
        _ label: String, _ spokenLabel: String, _ value: String, unit: String? = nil, spokenUnit: String? = nil
    ) -> Figure {
        Figure(label: label, spokenLabel: spokenLabel, value: value, unit: unit, spokenUnit: spokenUnit, size: Theme.Step.body)
    }
}

private struct StrengthFigures: View {
    let live: LiveWorkout
    let units: UnitPreferences
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Figure(label: "Time", value: WorkoutFormat.elapsed(live.clock.elapsed(at: date)), size: Theme.Step.display)
                .accessibilityIdentifier("live.time")
            FigureGrid {
                Figure(label: "Heart rate", value: WorkoutFormat.whole(live.heartRate(at: date)), unit: "bpm")
                Figure(
                    label: "Energy", value: WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)),
                    unit: units.energy.symbol
                )
            }
        }
    }
}

private struct WorkoutSummaryView: View {
    let summary: WorkoutSummary
    let units: UnitPreferences
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                FigureGrid {
                    Figure(label: "Time", value: WorkoutFormat.elapsed(summary.duration), size: Theme.Step.lead)
                    // A figure the watch didn't record is left out, never shown as 0.
                    if let distance = summary.distance {
                        Figure(
                            label: "Distance", value: WorkoutFormat.distance(meters: distance, unit: units.distance),
                            unit: units.distance.symbol, size: Theme.Step.lead
                        )
                        Figure(
                            label: "Avg pace",
                            value: WorkoutFormat.pace(metersPerSecond: summary.averageSpeed, unit: units.distance),
                            unit: "/\(units.distance.symbol)", size: Theme.Step.lead
                        )
                    }
                    if let heartRate = summary.averageHeartRate {
                        Figure(label: "Avg heart", value: WorkoutFormat.whole(heartRate), unit: "bpm", size: Theme.Step.lead)
                    }
                    if let energy = summary.activeEnergy {
                        Figure(label: "Energy", value: WorkoutFormat.whole(units.energy.value(kilocalories: energy)), unit: units.energy.symbol, size: Theme.Step.lead)
                    }
                }
                WatchBarButton(title: "Done", kind: .primary, action: done)
                    .accessibilityIdentifier("summary.done")
            }
            .foregroundStyle(Theme.ink)
            .scenePadding(.horizontal)
        }
    }
}

private struct WorkoutFailureView: View {
    let failure: WorkoutFailure
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(failure.message)
                    .font(Theme.font(Theme.Step.body, relativeTo: .body))
                    .foregroundStyle(Theme.accentDeep)
                    .accessibilityIdentifier("failure.message")
                WatchBarButton(title: "OK", kind: .primary, action: done)
                    .accessibilityIdentifier("failure.ok")
            }
            .scenePadding(.horizontal)
        }
    }
}

// MARK: - Shared pieces

private extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// One tick for the whole screen, so the time in the title and the
    /// figures below it never show different seconds.
    static var everySecond: Self { .periodic(from: SharedTick.start, by: 1) }
}

private enum SharedTick {
    static let start = Date.now
}

private extension View {
    /// The screen's title, on the clock's line.
    func watchTitle(_ title: String) -> some View {
        toolbar {
            // Not `navigationTitle`, which sits on a line of its own below
            // the clock.
            ToolbarItem(placement: .topBarLeading) { WatchTitle(title) }
        }
    }
}

private struct WatchTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .headline))
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        SilkscreenText(text)
            .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2))
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// Figures two to a row, under a hairline.
private struct FigureGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 6) {
            Hairline()
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8, alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading, spacing: 6
            ) { content }
        }
    }
}

private struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 1).accessibilityHidden(true)
    }
}

/// The label above its figure; VoiceOver reads the two as one.
private struct Figure: View {
    let label: String
    /// What VoiceOver says for a label shortened to fit.
    var spokenLabel: String?
    let value: String
    var unit: String?
    /// What VoiceOver says for a unit that is a symbol on screen.
    var spokenUnit: String?
    var size: CGFloat = Theme.Step.value

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            SectionLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(Theme.font(size, .medium, relativeTo: .title3))
                    .monospacedDigit()
                if let unit {
                    Text(unit)
                        .font(Theme.mono(Theme.Step.micro, relativeTo: .caption2))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel ?? label)
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        guard value != WorkoutFormat.noReading else { return "No reading" }
        return [value, spokenUnit ?? unit].compactMap(\.self).joined(separator: " ")
    }
}

/// The app's square, full-width bar (D16, "Buttons are content").
private struct WatchBarButton: View {
    enum Kind { case primary, secondary }

    let title: String
    let kind: Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .headline))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(kind == .primary ? Color.black : Theme.ink)
                // By default a background fills the safe area it touches: the
                // top bar ran up behind the clock.
                .background(kind == .primary ? Theme.accent : Theme.surface, ignoresSafeAreaEdges: [])
                .overlay { if kind == .secondary { Rectangle().strokeBorder(Theme.border) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
