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
import SyncKit

enum KeptOutFitbitSamples {
    /// The streams the watch-conflict rule keeps out of Apple Health, and
    /// the metric each plots as. A test pins the types to
    /// `WatchConflictResolver.coveredStreamTypes`.
    static let streams: [(type: GoogleDataType, metric: ActivityMetric)] = [
        (.heartRate, .heartRate),
        (.steps, .steps),
        (.distance, .distance),
        (.activeEnergyBurned, .activeEnergy),
    ]

    /// The streams worth reading from Google for an activity: ones the Apple
    /// Watch recorded in Apple Health and the Fitbit has nothing for there --
    /// the case where the Fitbit's were kept out. A Fitbit-only activity
    /// already has its line, and one the watch didn't record has nothing to
    /// compare against, so neither costs a request.
    static func streamsToFetch(alongside healthSamples: [ActivitySample]) -> [(type: GoogleDataType, metric: ActivityMetric)] {
        streams.filter { stream in
            let recorded = healthSamples.filter { $0.metric == stream.metric }
            return recorded.contains { $0.origin == .appleWatch } && !recorded.contains { $0.origin == .fitbit }
        }
    }

    /// Google points as kept-out Fitbit samples, in the units the Apple
    /// Health samples use -- converted by sync's own `TypeMapper`, so the
    /// two lines can't disagree on units, and points sync would skip as
    /// implausible are skipped here too.
    static func samples(from points: [GoogleDataPoint], metric: ActivityMetric) -> [ActivitySample] {
        points.compactMap { point in
            guard case .quantity(let sample) = TypeMapper.decide(point) else { return nil }
            return ActivitySample(
                metric: metric, start: sample.start, end: sample.end, value: sample.value,
                origin: .fitbit, keptOutOfAppleHealth: true
            )
        }
    }
}

/// Reads an activity window's kept-out Fitbit streams from Google.
struct GoogleActivityReader: Sendable {
    let client: any GoogleReconcileClient

    /// Most pages read per stream: an activity window is minutes to hours,
    /// one or two pages in practice; a cursor that never ends stops here.
    static let maxPages = 20

    /// Fitbit samples kept out of Apple Health for `start ..< end`, for the
    /// streams `healthSamples` shows were kept out. A stream whose read fails
    /// (offline, signed out of Google, rate-limited) contributes nothing:
    /// half a line would read as the device stopping.
    func keptOutSamples(alongside healthSamples: [ActivitySample], from start: Date, to end: Date) async -> [ActivitySample] {
        var samples: [ActivitySample] = []
        for stream in KeptOutFitbitSamples.streamsToFetch(alongside: healthSamples) {
            guard let points = await points(of: stream.type, from: start, to: end) else { continue }
            samples += KeptOutFitbitSamples.samples(from: points, metric: stream.metric)
        }
        return samples
    }

    /// Every page of `type` in the window, or nil if any read fails.
    private func points(of type: GoogleDataType, from start: Date, to end: Date) async -> [GoogleDataPoint]? {
        var points: [GoogleDataPoint] = []
        var token: String?
        for _ in 0..<Self.maxPages {
            guard let page = try? await client.reconcile(type: type, since: start, until: end, pageToken: token) else {
                return nil
            }
            points += page.points
            token = page.nextPageToken
            if token == nil { return points }
        }
        return points
    }
}
