// WorkoutViews.swift
//
// The watch app's screens, one per `WorkoutModel.Phase`, in the app's own
// system (D16): matte content, buttons shaped as the case is (D19), `Theme`'s faces and dark palette, on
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
        NavigationStack { screen }
            .measuresCaseCorners()
    }

    @ViewBuilder private var screen: some View {
        switch model.phase {
        case .choosing:
            SportPicker { sport in Task { await model.run(sport) } }
                .watchTitle("HealthLoom")
        case .starting(let sport):
            WorkoutProgress(status: "Starting").watchTitle(sport.title)
        case .active(let live):
            LiveWorkoutView(live: live, model: model)
        case .saving(let live):
            WorkoutProgress(status: "Saving").watchTitle(live.sport.title)
        case .finished(let summary, let units):
            WorkoutSummaryView(summary: summary, units: units, done: model.done)
                .watchTitle("\(summary.sport.title) saved")
        case .failed(let failure):
            WorkoutFailureView(failure: failure, done: model.done).watchTitle("Workout")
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
                TimeTitle(clock: live.clock)
            }
        }
    }

    /// Redrawn every second: the time, and readings that go out of date.
    private var figures: some View {
        TimelineView(.everySecond) { context in
            Group {
                switch live.sport {
                case .running: RunFigures(live: live, date: context.date)
                case .strength: StrengthFigures(live: live, model: model, date: context.date)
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

/// The workout's time, in the title's place on the clock's line: it needs no
/// label, and the row it frees is what lets all of a run's figures fit.
private struct TimeTitle: View {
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
    let date: Date

    private var units: UnitPreferences { live.units }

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
                        label: "Pace", goal: live.goals?.paceRange(unit: units.distance),
                        value: pace(live.speed.value(at: date)), unit: "/\(units.distance.symbol)", size: Theme.Step.value
                    )
                    Figure(
                        label: live.goals?.cadence == nil ? "Cadence" : "Cad", spokenLabel: "Cadence",
                        goal: live.goals?.cadenceRange(),
                        value: WorkoutFormat.whole(live.cadence.value(at: date)), unit: "spm",
                        spokenUnit: "steps per minute", size: Theme.Step.value
                    )
                }
                // The goals' tracks take the hairline's place: with them the
                // screen still holds every figure.
                if let goals = live.goals {
                    GridRow {
                        GoalTrack(isShown: goals.pace != nil, position: live.pacePosition(at: date))
                        GoalTrack(isShown: goals.cadence != nil, position: live.cadencePosition(at: date))
                    }
                } else {
                    Hairline()
                }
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

/// Strength (WP-158): the two counters fill the screen, to be hit without
/// looking; what there is to read sits around them. A small watch, or large
/// text, drops the last row before the counters shrink.
private struct StrengthFigures: View {
    let live: LiveWorkout
    let model: WorkoutModel
    let date: Date

    private var units: UnitPreferences { live.units }

    var body: some View {
        ViewThatFits(in: .vertical) {
            figures(withTotals: true)
            figures(withTotals: false)
        }
    }

    private func figures(withTotals: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8) {
                GridRow {
                    Figure(
                        label: "Heart", spokenLabel: "Heart rate", value: WorkoutFormat.whole(live.heartRate(at: date)),
                        unit: live.heartRateZone(at: date).map { "Z\($0)" }, spokenUnit: "beats per minute"
                    )
                    Figure(
                        label: "Since set", spokenLabel: "Time since the last set",
                        value: live.sinceLastSet(at: date).map { WorkoutFormat.elapsed($0) } ?? WorkoutFormat.noReading
                    )
                }
            }
            HStack(spacing: 6) {
                CounterButton(
                    label: "Sets", count: live.setLog?.setCount ?? 0, kind: .primary,
                    hint: "Adds one", add: { model.countSet() }, takeBack: model.uncountSet
                )
                .accessibilityIdentifier("strength.sets")
                CounterButton(
                    label: "Exercise", count: live.setLog?.exercise ?? 1, first: 1, kind: .secondary,
                    hint: "Starts the next, its sets at zero", add: model.nextExercise, takeBack: model.previousExercise
                )
                .accessibilityIdentifier("strength.exercise")
            }
            if withTotals {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 4) {
                    GridRow {
                        small("Total sets", "\(live.setLog?.totalSets ?? 0)")
                        small("Avg HR", WorkoutFormat.whole(live.averageHeartRate))
                        small(units.energy.symbol, WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)))
                    }
                }
            }
        }
    }

    private func small(_ label: String, _ value: String) -> Figure {
        Figure(label: label, value: value, size: Theme.Step.body)
    }
}

/// Counts up by one with a tap anywhere on it, and back by one when held.
private struct CounterButton: View {
    let label: String
    let count: Int
    /// Where it starts, and can't be taken back from.
    var first = 0
    let kind: WatchBarButton.Kind
    let hint: String
    let add: () -> Void
    let takeBack: () -> Void

    @Environment(\.buttonShape) private var shape
    @State private var isPressed = false

    var body: some View {
        VStack(spacing: -2) {
            Text("\(count)")
                .font(Theme.font(Theme.Step.display, .medium, relativeTo: .largeTitle))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            SilkscreenText(label)
                .font(Theme.mono(Theme.Step.caption, .medium, relativeTo: .caption))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(kind == .primary ? Color.black : Theme.ink)
        .frame(maxWidth: .infinity, minHeight: 76, maxHeight: .infinity)
        .background(kind == .primary ? Theme.accent : Theme.surface, in: shape)
        .overlay { if kind == .secondary { shape.strokeBorder(Theme.border) } }
        .opacity(isPressed ? 0.7 : 1)
        .contentShape(shape)
        // Not a `Button`, which would also count the tap that ends a hold.
        .onTapGesture {
            add()
            WKInterfaceDevice.current().play(.click)
        }
        .onLongPressGesture(minimumDuration: 0.5) {
            // Nothing to take back must not feel as if something was.
            guard count > first else { return }
            takeBack()
            WKInterfaceDevice.current().play(.directionDown)
        } onPressingChanged: { isPressed = $0 }
        .animation(.snappy(duration: 0.15), value: count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(hint)
        .accessibilityAction { add() }
        .accessibilityAction(named: "Take one back") { takeBack() }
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
                    if let sets = summary.sets {
                        Figure(label: "Exercises", value: "\(sets.exercises)", size: Theme.Step.lead)
                        Figure(label: "Sets", value: "\(sets.totalSets)", size: Theme.Step.lead)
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
    /// The range the coach set for it, beside the label.
    var goal: String?
    let value: String
    var unit: String?
    /// What VoiceOver says for a unit that is a symbol on screen.
    var spokenUnit: String?
    var size: CGFloat = Theme.Step.value

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            if let goal {
                // A small watch has no room for both; the unit beside the
                // figure still says which it is.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        SectionLabel(label)
                        GoalRange(goal)
                    }
                    GoalRange(goal)
                }
            } else {
                SectionLabel(label)
            }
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
        let reading = [value, spokenUnit ?? unit].compactMap(\.self).joined(separator: " ")
        return goal.map { "\(reading), goal \($0)" } ?? reading
    }
}

/// The range the coach set, beside or in place of a figure's label.
private struct GoalRange: View {
    let range: String
    init(_ range: String) { self.range = range }

    var body: some View {
        Text(range)
            .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2))
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
    }
}

/// Where a figure is against its goal: the goal is the light middle third,
/// the rust mark is now. Pace runs fast to slow, cadence low to high, as the
/// range beside the label reads.
private struct GoalTrack: View {
    let isShown: Bool
    /// 0...1; nil with no reading, when the track stands empty.
    let position: Double?

    var body: some View {
        GeometryReader { proxy in
            if isShown {
                Rectangle().fill(Theme.border)
                Rectangle().fill(Theme.Field.slate.color)
                    .frame(width: proxy.size.width / 3)
                    .offset(x: proxy.size.width / 3)
                if let position {
                    Rectangle().fill(Theme.accent)
                        .frame(width: 4)
                        .offset(x: (proxy.size.width - 4) * position)
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// The app's full-width bar, in the shape of the watch's case (D16, D19).
private struct WatchBarButton: View {
    enum Kind { case primary, secondary }

    @Environment(\.buttonShape) private var shape
    let title: String
    let kind: Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .headline))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(kind == .primary ? Color.black : Theme.ink)
                .background(kind == .primary ? Theme.accent : Theme.surface, in: shape)
                .overlay { if kind == .secondary { shape.strokeBorder(Theme.border) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}
