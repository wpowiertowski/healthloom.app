// WorkoutViews.swift
//
// The watch app's screens, one per `WorkoutModel.Phase`, in the app's own
// system (D16): matte content, buttons shaped as the case is (D19), `Theme`'s faces and dark palette, on
// the black the watch's display is built around.
//
// Dense by the owner's request: the title, or a run's time, shares the
// clock's line, figures sit two to four in a row, and on a 46 mm or larger
// watch only the picker, a failure and the figures of an ended workout scroll
// at ordinary text sizes.

import CoreModel
import SwiftUI
import WorkoutCore

struct WorkoutRootView: View {
    let model: WorkoutModel

    var body: some View {
        screen.measuresCaseCorners()
    }

    /// The picker has a stack of its own, not one shared with the workout: a screen pushed on a
    /// shared one stays on top when the phase changes, and the swim's setup
    /// hid the swim it had started.
    @ViewBuilder private var screen: some View {
        switch model.phase {
        case .choosing:
            NavigationStack {
                SportPicker(units: model.settings.units) { plan in Task { await model.run(plan) } }
                    .watchTitle("HealthLoom")
            }
        case .starting, .active, .ended, .saving, .discarding, .finished, .failed:
            NavigationStack { workoutScreen }
        }
    }

    private static func untilAnswered(_ sport: WorkoutSport) -> String {
        let limit = WorkoutModel.saveUnaskedAfter.formatted(.units(allowed: [.minutes], width: .wide))
        return (sport == .poolSwimming ? "The last laps can still be missing here. " : "") + "With no answer it's saved after \(limit)."
    }

    @ViewBuilder private var workoutScreen: some View {
        switch model.phase {
        case .choosing:
            EmptyView()
        case .starting(let sport):
            WorkoutProgress(status: "Starting").watchTitle(sport.title)
        case .active(let live):
            LiveWorkoutView(live: live, model: model)
        case .ended(let live):
            // The clock stands still, so any later moment gives its time.
            WorkoutSummaryView(summary: live.summary(at: .now), units: live.units) {
                SaveOrDiscard(save: model.save, discard: model.discard)
            } footer: {
                Text(Self.untilAnswered(live.sport))
                    .font(Theme.font(Theme.Step.caption, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
            }
            .watchTitle("Save \(live.sport.title)?")
        case .discarding(let sport):
            WorkoutProgress(status: "Discarding").watchTitle(sport.title)
        case .saving(let live):
            WorkoutProgress(status: "Saving", detail: live.sport == .poolSwimming ? "Waiting for the last laps. This can take half a minute." : nil)
                .watchTitle(live.sport.title)
        case .finished(let summary, let units):
            WorkoutSummaryView(summary: summary, units: units) {} footer: {
                WatchBarButton(title: "Done", kind: .primary, action: model.done)
                    .accessibilityIdentifier("summary.done")
            }
            .watchTitle("\(summary.sport.title) saved")
        case .failed(let failure):
            WorkoutFailureView(failure: failure, done: model.done).watchTitle("Workout")
        }
    }
}

private struct SportPicker: View {
    let units: UnitPreferences
    let start: (WorkoutPlan) -> Void

    @State private var isSettingUpSwim = false

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(WorkoutSport.allCases) { sport in
                    WatchBarButton(title: sport.title, kind: .primary) { choose(sport) }
                        .accessibilityIdentifier("sport.\(sport.rawValue)")
                }
            }
            .scenePadding(.horizontal)
        }
        .navigationDestination(isPresented: $isSettingUpSwim) {
            SwimSetup(unit: units.pool) { start(.poolSwim($0)) }
                .watchTitle(WorkoutSport.poolSwimming.title)
        }
    }

    private func choose(_ sport: WorkoutSport) {
        switch sport {
        case .running: start(.running)
        case .strength: start(.strength)
        case .poolSwimming: isSettingUpSwim = true
        case .kiteFoil: start(.kiteFoil)
        }
    }
}

private struct WorkoutProgress: View {
    let status: String
    /// Why it takes long, when it does.
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
            SectionLabel(status)
            if let detail {
                Text(detail)
                    .font(Theme.font(Theme.Step.caption, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .scenePadding(.horizontal)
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
        // A wet screen taps itself. Water Lock leaves it readable, and the
        // Digital Crown unlocks it. Once, as the workout starts: on the figures'
        // page it would lock again after every look at the controls.
        .onAppear { if live.sport.isInWater { WKInterfaceDevice.current().enableWaterLock() } }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Kiting has its time among the figures, large.
                if live.sport == .kiteFoil, page == .figures {
                    WatchTitle(live.sport.title)
                } else {
                    TimeTitle(clock: live.clock)
                }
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
                case .poolSwimming: SwimFigures(live: live, date: context.date)
                case .kiteFoil: KiteFigures(live: live, date: context.date)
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

/// A sport's figures with as many small rows as fit. A large watch's own text
/// size, one step up from `.large`, is a few points too tall for the second
/// row, so the text goes down that step before a row goes, but never below
/// `.large`, the smaller watches' own size, and not at all from the larger
/// sizes. Text too large for either scrolls.
private struct FittingRows<Rows: View>: View {
    @ViewBuilder let rows: (Int) -> Rows

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows(2)
            if typeSize <= .xLarge { rows(2).dynamicTypeSize(.large) }
            rows(1)
            ScrollView { rows(2) }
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
        FittingRows { figures(smallRows: $0) }
    }

    private func figures(smallRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow {
                    Figure(
                        label: "Distance", value: WorkoutFormat.distance(meters: live.distance, unit: units.distance),
                        unit: units.distance.symbol, size: Theme.Step.value
                    )
                    Figure(heartRateOf: live, at: date)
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
}

/// A pool swim (WP-159). The four figures the owner asked for are large, to
/// be read in the moment at a wall; the bar shows the way to the target.
private struct SwimFigures: View {
    let live: LiveWorkout
    let date: Date

    private var units: UnitPreferences { live.units }

    var body: some View {
        FittingRows { figures(smallRows: $0) }
        .sensoryFeedback(.success, trigger: isReached) { _, isReached in isReached }
    }

    private var isReached: Bool {
        if case .reached = live.swimFinish(at: date) { true } else { false }
    }

    private func figures(smallRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 1) {
                GridRow {
                    Figure(label: "Laps", value: "\(live.swim?.laps ?? 0)", size: Theme.Step.hero)
                    Figure(
                        label: "Avg/100\(units.pool.symbol)", spokenLabel: "Average pace per 100 \(units.pool.spokenName)",
                        value: WorkoutFormat.swimPace(metersPerSecond: live.swim?.averageSpeed, unit: units.pool),
                        size: Theme.Step.hero
                    )
                }
                if let swim = live.swim, let target = swim.swim.target {
                    SwimTrack(fraction: swim.distance / target)
                    GridRow {
                        finish
                        Figure(label: "To go", value: distance(swim.remaining), unit: units.pool.symbol, spokenUnit: units.pool.spokenName)
                    }
                }
                Hairline()
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 4, verticalSpacing: 1) {
                GridRow {
                    small("Dist", "Distance", distance(live.swim?.distance), unit: units.pool.symbol, spokenUnit: units.pool.spokenName)
                    small("Last lap", "Last lap", live.swim?.lastLap.map { WorkoutFormat.elapsed($0) } ?? WorkoutFormat.noReading)
                    Figure(heartRateOf: live, at: date, size: Theme.Step.body)
                }
                if smallRows > 1 {
                    GridRow {
                        small("Strk/lap", "Strokes per lap", WorkoutFormat.whole(live.strokesPerLap))
                        small("Avg HR", "Average heart rate", WorkoutFormat.whole(live.averageHeartRate))
                        small(
                            units.energy.symbol, "Active energy", WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)),
                            spokenUnit: units.energy.spokenName
                        )
                    }
                }
            }
        }
    }

    private var finish: Figure {
        switch live.swimFinish(at: date) {
        case .predicted(let time): Figure(label: "Finish", spokenLabel: "Predicted finish", value: WorkoutFormat.elapsed(time))
        case .reached(let time): Figure(label: "Done in", value: WorkoutFormat.elapsed(time))
        case nil: Figure(label: "Finish", spokenLabel: "Predicted finish", value: WorkoutFormat.noReading)
        }
    }

    private func distance(_ meters: Double?) -> String {
        WorkoutFormat.poolDistance(meters: meters, unit: units.pool)
    }
}

/// Kite and foil surfing (WP-164). Time and distance are the prominent ones
/// (owner), each on a line of its own, without a label: neither can be taken
/// for anything else. The last and the highest jump (WP-174) are as large as the speed,
/// to be read at a glance after a landing. Time and distance shrink before any other figure
/// goes; the last row goes only on the smallest watches.
private struct KiteFigures: View {
    let live: LiveWorkout
    let date: Date

    /// The largest that leaves room for the rest on an Ultra 2.
    private static let largest: CGFloat = 31
    private static let large: CGFloat = 28
    private static let least: CGFloat = 24
    /// Part of the empty strip under the title, which the line of large
    /// digits makes taller (owner).
    private static let raisedBy: CGFloat = 12
    /// Part of the strip the system keeps free at the bottom, for the last
    /// row: three short figures, clear of the case's corners.
    private static let loweredBy: CGFloat = 17

    @Environment(\.dynamicTypeSize) private var typeSize

    private var units: UnitPreferences { live.units }

    var body: some View {
        ViewThatFits(in: .vertical) {
            figures(prominent: Self.largest)
            figures(prominent: Self.large)
            if typeSize <= .xLarge { figures(prominent: Self.large).dynamicTypeSize(.large) }
            figures(prominent: Self.least)
            figures(prominent: Self.large, withLastRow: false)
            ScrollView { figures(prominent: Self.large) }
        }
        .padding(.top, -Self.raisedBy)
        .padding(.bottom, -Self.loweredBy)
    }

    private func figures(prominent size: CGFloat, withLastRow: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ProminentFigure(
                label: live.clock.isPaused ? "Time, paused" : "Time",
                value: WorkoutFormat.elapsed(live.clock.elapsed(at: date)), symbol: live.clock.isPaused ? "pause.fill" : nil, size: size
            )
            .accessibilityIdentifier("live.time")
            ProminentFigure(
                label: "Distance", value: WorkoutFormat.distance(meters: live.distance, unit: units.distance),
                unit: units.distance.symbol, spokenUnit: units.distance.spokenName, size: size
            )
            Hairline()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow {
                    Figure(label: "Speed", speed: live.track?.speed.value(at: date), unit: units.distance)
                    Figure(heartRateOf: live, at: date)
                }
                GridRow {
                    Figure(label: "Last jump", jumpHeight: live.jumps?.last?.height, unit: units.distance)
                    Figure(label: "Max jump", spokenLabel: "Highest jump", jumpHeight: live.jumps?.highest, unit: units.distance)
                }
            }
            if withLastRow {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 4) {
                    GridRow {
                        small(
                            units.energy.symbol, "Active energy", WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)),
                            spokenUnit: units.energy.spokenName
                        )
                        // In the unit the current speed names.
                        small(
                            "Top", "Top speed", WorkoutFormat.speed(metersPerSecond: live.track?.topSpeed, unit: units.distance),
                            spokenUnit: "\(units.distance.spokenName) per hour"
                        )
                        small("Jumps", "Jumps", "\(live.jumps?.count ?? 0)")
                    }
                }
            }
        }
    }
}

/// A figure large enough to need no label on screen.
private struct ProminentFigure: View {
    /// What VoiceOver calls it.
    let label: String
    let value: String
    var unit: String?
    var spokenUnit: String?
    /// Beside the value; `label` says what it means.
    var symbol: String?
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(Theme.font(size, .medium, relativeTo: .largeTitle))
                .monospacedDigit()
            if let unit {
                Text(unit)
                    .font(Theme.mono(Theme.Step.caption, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
            }
            if let symbol {
                Image(systemName: symbol)
                    .font(Theme.font(Theme.Step.lead, relativeTo: .caption))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(WorkoutFormat.spoken(value, unit: spokenUnit))
    }
}

/// The way to the swim's target.
private struct SwimTrack: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Rectangle().fill(Theme.border)
            Rectangle().fill(Theme.accent).frame(width: proxy.size.width * min(max(fraction, 0), 1))
        }
        .frame(height: 5)
        .accessibilityHidden(true)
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
        FittingRows { figures(withTotals: $0 > 1) }
    }

    private func figures(withTotals: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8) {
                GridRow {
                    Figure(heartRateOf: live, at: date)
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
                        small("Total sets", "Total sets", "\(live.setLog?.totalSets ?? 0)")
                        small("Avg HR", "Average heart rate", WorkoutFormat.whole(live.averageHeartRate))
                        small(
                            units.energy.symbol, "Active energy", WorkoutFormat.whole(live.activeEnergy.map(units.energy.value)),
                            spokenUnit: units.energy.spokenName
                        )
                    }
                }
            }
        }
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

/// Keep the workout that just ended, or not (WP-167). Discarding asks again:
/// it can't be undone, and a second tap on End lands about where Discard is.
/// The buttons are large (owner) and above the figures, so always on screen.
private struct SaveOrDiscard: View {
    let save: () -> Void
    let discard: () -> Void

    @State private var isConfirming = false

    var body: some View {
        VStack(spacing: 6) {
            WatchBarButton(title: "Save", kind: .primary, height: 52, action: save)
                .accessibilityIdentifier("ended.save")
            WatchBarButton(title: "Discard", kind: .secondary, height: 52) { isConfirming = true }
                .accessibilityIdentifier("ended.discard")
        }
        .confirmationDialog("Discard this workout?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Discard", role: .destructive, action: discard)
                .accessibilityIdentifier("ended.discard.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It can't be brought back.")
        }
    }
}

private struct WorkoutSummaryView<Header: View, Footer: View>: View {
    let summary: WorkoutSummary
    let units: UnitPreferences
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                FigureGrid {
                    Figure(label: "Time", value: WorkoutFormat.elapsed(summary.duration), size: Theme.Step.lead)
                    // A figure the watch didn't record is left out, never shown as 0.
                    if let laps = summary.swim?.laps {
                        Figure(label: "Laps", value: "\(laps)", size: Theme.Step.lead)
                        Figure(
                            label: "Distance", value: WorkoutFormat.poolDistance(meters: summary.distance, unit: units.pool),
                            unit: units.pool.symbol, spokenUnit: units.pool.spokenName, size: Theme.Step.lead
                        )
                        Figure(
                            label: "Avg/100\(units.pool.symbol)", spokenLabel: "Average pace per 100 \(units.pool.spokenName)",
                            value: WorkoutFormat.swimPace(metersPerSecond: summary.averageSpeed, unit: units.pool), size: Theme.Step.lead
                        )
                    } else if let distance = summary.distance {
                        Figure(
                            label: "Distance", value: WorkoutFormat.distance(meters: distance, unit: units.distance),
                            unit: units.distance.symbol, size: Theme.Step.lead
                        )
                        if summary.sport == .kiteFoil {
                            Figure(label: "Avg speed", speed: summary.averageSpeed, unit: units.distance, size: Theme.Step.lead)
                            if let topSpeed = summary.topSpeed {
                                Figure(label: "Top speed", speed: topSpeed, unit: units.distance, size: Theme.Step.lead)
                            }
                        } else {
                            Figure(
                                label: "Avg pace",
                                value: WorkoutFormat.pace(metersPerSecond: summary.averageSpeed, unit: units.distance),
                                unit: "/\(units.distance.symbol)", size: Theme.Step.lead
                            )
                        }
                    }
                    if let jumps = summary.jumps {
                        Figure(label: "Jumps", value: "\(jumps.count)", size: Theme.Step.lead)
                        Figure(label: "Max jump", spokenLabel: "Highest jump", jumpHeight: jumps.highest, unit: units.distance, size: Theme.Step.lead)
                        Figure(
                            label: "Max air", spokenLabel: "Longest time in the air", value: WorkoutFormat.tenths(jumps.longestAirTime),
                            unit: "s", spokenUnit: "seconds", size: Theme.Step.lead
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
                footer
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

struct SectionLabel: View {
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

/// A figure of the small rows.
private func small(
    _ label: String, _ spokenLabel: String, _ value: String, unit: String? = nil, spokenUnit: String? = nil
) -> Figure {
    Figure(label: label, spokenLabel: spokenLabel, value: value, unit: unit, spokenUnit: spokenUnit, size: Theme.Step.body)
}

private extension Figure {
    init(label: String, spokenLabel: String? = nil, speed: Double?, unit: DistanceUnit, size: CGFloat = Theme.Step.value) {
        self.init(
            label: label, spokenLabel: spokenLabel, value: WorkoutFormat.speed(metersPerSecond: speed, unit: unit),
            unit: unit.speedSymbol, spokenUnit: "\(unit.spokenName) per hour", size: size
        )
    }

    init(label: String, spokenLabel: String? = nil, jumpHeight: Double?, unit: DistanceUnit, size: CGFloat = Theme.Step.value) {
        self.init(
            label: label, spokenLabel: spokenLabel, value: WorkoutFormat.jump(meters: jumpHeight, unit: unit),
            unit: unit.climbSymbol, spokenUnit: unit.climbSpokenName, size: size
        )
    }

    /// The heart rate with its zone.
    init(heartRateOf live: LiveWorkout, at date: Date, size: CGFloat = Theme.Step.value) {
        let zone = live.heartRateZone(at: date)
        self.init(
            label: "Heart", spokenLabel: "Heart rate", value: WorkoutFormat.whole(live.heartRate(at: date)),
            unit: zone.map { "Z\($0)" },
            spokenUnit: ["beats per minute", zone.map { "zone \($0)" }].compactMap(\.self).joined(separator: ", "),
            size: size
        )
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
        let reading = WorkoutFormat.spoken(value, unit: spokenUnit ?? unit)
        guard value != WorkoutFormat.noReading else { return reading }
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
struct WatchBarButton: View {
    enum Kind { case primary, secondary }

    @Environment(\.buttonShape) private var shape
    let title: String
    let kind: Kind
    var height: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .headline))
                .frame(maxWidth: .infinity, minHeight: height)
                .foregroundStyle(kind == .primary ? Color.black : Theme.ink)
                .background(kind == .primary ? Theme.accent : Theme.surface, in: shape)
                .overlay { if kind == .secondary { shape.strokeBorder(Theme.border) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}
