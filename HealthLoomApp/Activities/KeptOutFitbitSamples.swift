// KeptOutFitbitSamples.swift
//
// WP-99: the activity detail plots the Fitbit's own line beside the Apple
// Watch's. Where the watch recorded, HealthLoom keeps the Fitbit's heart
// rate, steps, distance and energy out of Apple Health so nothing counts
// twice (`WatchConflictResolver`), so the detail screen reads them straight
// from Google, for that activity's window only, and plots them as a
// comparison line -- nothing is stored, and nothing else in the app uses
// them. The decisions are pure and tested; `GoogleActivityReader` is the
// thin network adapter.

import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SyncKit

enum KeptOutFitbitSamples {
    /// One kept-out stream and the metric it plots as.
    struct Stream: Equatable {
        let type: GoogleDataType
        let metric: ActivityMetric
    }

    /// The metric a watch-covered stream plots as; nil for a type the
    /// detail screen has no metric for. Exhaustive over the covered types
    /// in practice -- a test checks every one maps.
    static func metric(for type: GoogleDataType) -> ActivityMetric? {
        switch type {
        case .heartRate: .heartRate
        case .steps: .steps
        case .distance: .distance
        case .activeEnergyBurned: .activeEnergy
        default: nil
        }
    }

    /// The streams the watch-conflict rule keeps out of Apple Health --
    /// derived from the rule's own set, so the two can't drift.
    static var streams: [Stream] {
        WatchConflictResolver.coveredStreamTypes
            .sorted { $0.rawValue < $1.rawValue }
            .compactMap { type in metric(for: type).map { Stream(type: type, metric: $0) } }
    }

    /// The streams worth reading from Google for an activity: ones the Apple
    /// Watch recorded in Apple Health and the Fitbit has nothing for there --
    /// the case where the Fitbit's were kept out. Only while watch priority
    /// is on (off, the rule keeps nothing out: a Fitbit gap is just a sync
    /// not yet run), and never a type the user switched off in Sync
    /// Settings. A Fitbit-only activity already has its line, and one the
    /// watch didn't record has nothing to compare against, so neither costs
    /// a request.
    static func streamsToFetch(
        alongside healthSamples: [ActivitySample],
        disabled: Set<GoogleDataType>,
        watchPriority: Bool
    ) -> [Stream] {
        guard watchPriority else { return [] }
        return streams.filter { stream in
            guard !disabled.contains(stream.type) else { return false }
            let recorded = healthSamples.filter { $0.metric == stream.metric }
            return recorded.contains { $0.origin == .appleWatch } && !recorded.contains { $0.origin == .fitbit }
        }
    }

    /// Google points as kept-out Fitbit samples, converted the way sync
    /// writes them (`TypeMapper.map` to a HealthKit sample) and read back in
    /// the unit the Apple Health line uses (`ActivityDetailProvider
    /// .healthKitType(for:)`), so the two lines can't disagree on units.
    /// Points sync would skip as implausible are skipped here too.
    static func samples(from points: [GoogleDataPoint], metric: ActivityMetric) -> [ActivitySample] {
        guard let unit = ActivityDetailProvider.healthKitType(for: metric)?.unit else { return [] }
        return points.compactMap { point in
            guard case .quantity(let sample) = TypeMapper.map(point), sample.quantity.is(compatibleWith: unit) else {
                return nil
            }
            return ActivitySample(
                metric: metric, start: sample.startDate, end: sample.endDate,
                value: sample.quantity.doubleValue(for: unit),
                origin: .fitbit, keptOutOfAppleHealth: true
            )
        }
    }
}

/// Reads an activity window's kept-out Fitbit streams from Google.
struct GoogleActivityReader: Sendable {
    let client: any GoogleReconcileClient

    /// Most pages read per stream: an activity window is minutes to hours,
    /// one or two pages in practice. A stream that reaches it draws nothing
    /// rather than half a line.
    static let maxPages = 20

    /// What a read brought back, and whether it read every stream it set
    /// out to. Only a complete read is worth keeping for the screen's life:
    /// one cut short (offline, rate-limited, the screen left mid-read)
    /// should be tried again next time (WP-99 review R2-1).
    struct Read: Equatable {
        let samples: [ActivitySample]
        let isComplete: Bool
    }

    /// Fitbit samples kept out of Apple Health for `start ..< end`, for the
    /// streams `KeptOutFitbitSamples.streamsToFetch` picks. A stream whose
    /// read fails contributes nothing: half a line would read as the device
    /// stopping. A failure that would fail every stream the same way
    /// (rate-limited, signed out, offline, cancelled) stops the rest. A
    /// stream Google refuses or doesn't offer counts as complete and empty
    /// (`StreamFailure.final`).
    func keptOutSamples(
        alongside healthSamples: [ActivitySample],
        from start: Date,
        to end: Date,
        disabled: Set<GoogleDataType>,
        watchPriority: Bool
    ) async -> Read {
        var samples: [ActivitySample] = []
        var isComplete = true
        let streams = KeptOutFitbitSamples.streamsToFetch(
            alongside: healthSamples, disabled: disabled, watchPriority: watchPriority
        )
        for stream in streams {
            switch await read(stream.type, from: start, to: end) {
            case .points(let points):
                samples += KeptOutFitbitSamples.samples(from: points, metric: stream.metric)
            case .skipStream:
                isComplete = false
            case .stopAll:
                return Read(samples: samples, isComplete: false)
            }
        }
        return Read(samples: samples, isComplete: isComplete)
    }

    private enum ReadOutcome {
        case points([GoogleDataPoint])
        case skipStream
        case stopAll
    }

    /// What a stream's read error means for the read (WP-104). One
    /// exhaustive decision, so no check order can change the outcome.
    enum StreamFailure: Equatable {
        /// Google refuses the type for this account or doesn't offer it, so
        /// reading it again would fail the same way. The stream counts as
        /// complete and empty, and the screen keeps the read instead of
        /// asking Google on every return.
        case final
        /// This stream alone failed: read the rest, and read it again next
        /// time.
        case skipStream
        /// Every other stream would fail the same way (rate-limited, signed
        /// out, offline, cancelled): stop, and read again next time.
        case stopAll
    }

    static func failure(for error: GoogleHealthClientError) -> StreamFailure {
        switch error {
        case .permissionDenied, .notAvailableFromGoogle: .final
        case .server, .decodingFailed: .skipStream
        case .rateLimited, .unauthorized, .transport, .cancelled: .stopAll
        }
    }

    /// Every page of `type` in the window.
    private func read(_ type: GoogleDataType, from start: Date, to end: Date) async -> ReadOutcome {
        var points: [GoogleDataPoint] = []
        var token: String?
        for _ in 0..<Self.maxPages {
            let page: Page
            do {
                page = try await client.reconcile(type: type, since: start, until: end, pageToken: token)
            } catch {
                switch Self.failure(for: error) {
                case .final where token == nil:
                    return .points([])
                case .final, .skipStream:
                    // A refusal after pages that read is a change mid-read,
                    // not the stream's answer: read it again next time
                    // (WP-104 review F1).
                    return .skipStream
                case .stopAll:
                    return .stopAll
                }
            }
            points += page.points
            token = page.nextPageToken
            if token == nil { return .points(points) }
        }
        return .skipStream
    }
}
