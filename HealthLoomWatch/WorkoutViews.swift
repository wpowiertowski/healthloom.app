// WorkoutViews.swift
//
// The watch app's screens, one per `WorkoutModel.Phase`, in the app's own
// system (D16): square matte content, `Theme`'s faces and dark palette, on
// the black the watch's display is built around.
//
// Dense by the owner's request: the title shares the clock's line, figures
// sit two to a row, and nothing but the picker and a failure may scroll.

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
                    .watchTitle(live.clock.isPaused ? "Paused" : live.sport.title)
            case .saving(let sport):
                WorkoutProgress(status: "Saving").watchTitle(sport.title)
            case .finished(let summary):
                WorkoutSummaryView(summary: summary, done: model.done)
                    .watchTitle(summary.sport.title)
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
        .tabViewStyle(.page)
    }

    private var figures: some View {
        VStack(alignment: .leading, spacing: 6) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = WorkoutFormat.elapsed(live.clock.elapsed(at: context.date))
                Text(elapsed)
                    .font(Theme.font(Theme.Step.display, .medium, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("Time")
                    .accessibilityValue(elapsed)
                    .accessibilityIdentifier("live.time")
            }
            FigureGrid {
                Figure(label: "Heart rate", value: WorkoutFormat.whole(live.heartRate), unit: "bpm")
                Figure(label: "Energy", value: WorkoutFormat.whole(live.activeEnergy), unit: "kcal")
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

private struct WorkoutSummaryView: View {
    let summary: WorkoutSummary
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Saved to Health")
                FigureGrid {
                    Figure(label: "Time", value: WorkoutFormat.elapsed(summary.duration), unit: nil)
                    // A figure the watch didn't record is left out, never shown as 0.
                    if let heartRate = summary.averageHeartRate {
                        Figure(label: "Avg heart", value: WorkoutFormat.whole(heartRate), unit: "bpm")
                    }
                    if let energy = summary.activeEnergy {
                        Figure(label: "Energy", value: WorkoutFormat.whole(energy), unit: "kcal")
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

private extension View {
    /// The screen's title, on the clock's line.
    func watchTitle(_ title: String) -> some View {
        toolbar {
            // Not `navigationTitle`, which sits on a line of its own below
            // the clock.
            ToolbarItem(placement: .topBarLeading) {
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .headline))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
            }
        }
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
    }
}

/// Figures two to a row, under a hairline.
private struct FigureGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 6) {
            Rectangle().fill(Theme.border).frame(height: 1).accessibilityHidden(true)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8, alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading, spacing: 6
            ) { content }
        }
    }
}

/// The label above its figure; VoiceOver reads the two as one.
private struct Figure: View {
    let label: String
    let value: String
    let unit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Theme.font(Theme.Step.value, .medium, relativeTo: .title3))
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
        .accessibilityElement(children: .combine)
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
