// SyncRunProgress.swift
//
// WP-89: how far one Sync Now run has come -- per type in flight, and the
// run as a whole -- for the Data tab's progress line and bar and the
// system's background banner. A first heart-rate sync runs for minutes, and
// "Syncing Heart Rate…" alone said nothing about how long was left.
//
// Pure value: `ForegroundSync` feeds it the run's events (a type starts, the
// engine reports a span, a type finishes); everything shown is computed
// here, so the arithmetic and wording are tested without a run.

import CoreModel
import SyncKit

struct SyncRunProgress: Equatable {
    /// Every type the run covers, in the order they start.
    let types: [GoogleDataType]
    /// Started and not yet finished, in the order they started.
    private(set) var inFlight: [GoogleDataType] = []
    private(set) var finished: Set<GoogleDataType> = []
    /// The latest report from each type in flight.
    private var reports: [GoogleDataType: SyncProgress] = [:]

    init(types: [GoogleDataType]) {
        self.types = types
    }

    mutating func start(_ type: GoogleDataType) {
        guard types.contains(type), !inFlight.contains(type), !finished.contains(type) else { return }
        inFlight.append(type)
    }

    /// Ignored for a type not in flight: a report can't move a type that
    /// hasn't started, or one already counted as done.
    mutating func report(_ progress: SyncProgress, for type: GoogleDataType) {
        guard inFlight.contains(type) else { return }
        reports[type] = progress
    }

    /// Done, whatever its outcome: the run won't come back to it.
    mutating func finish(_ type: GoogleDataType) {
        guard inFlight.contains(type) else { return }
        inFlight.removeAll { $0 == type }
        reports[type] = nil
        finished.insert(type)
    }

    /// `0 ... 1`: 1 once finished, the latest report while in flight, 0
    /// before it starts or reports.
    func fraction(of type: GoogleDataType) -> Double {
        if finished.contains(type) { return 1 }
        return reports[type]?.fraction ?? 0
    }

    /// `0 ... 1`, each type weighing the same; a run with no types is done.
    var overall: Double {
        guard !types.isEmpty else { return 1 }
        return types.map(fraction(of:)).reduce(0, +) / Double(types.count)
    }

    /// "42%" -- rounded down, so a type never reads 100% before it is done.
    static func percentText(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded(.down)))%"
    }

    /// "Heart Rate 42% and Steps 90%": the types in flight with their
    /// percentages -- THE wording for the Data tab's line and the
    /// background banner. Nil when none is in flight.
    var inFlightSummary: String? {
        guard !inFlight.isEmpty else { return nil }
        return inFlight
            .map { "\($0.displayName) \(Self.percentText(fraction(of: $0)))" }
            .formatted(.list(type: .and))
    }

    /// What the background banner shows.
    var backgroundProgress: BackgroundProgress {
        BackgroundProgress(fraction: overall, detail: inFlightSummary ?? Self.percentText(overall))
    }
}
