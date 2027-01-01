// BackfillChunkLengthTests.swift
//
// WP-186: a dense stream is walked in short chunks, so that an interrupted
// import loses little, and one that outgrew the page cap is retried short.

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import SwiftData
import Testing
@testable import SyncKit

@Suite struct BackfillChunkLengthTests {
    private static let now = BackfillTestFixtures.date("2026-07-10T12:00:00Z")
    private static let day: TimeInterval = 24 * 3600

    /// One steps point at noon of each of `days` (counted back from now).
    private static func page(daysAgo days: some Sequence<Int>) -> Page {
        Page(points: days.map { ago in
            let start = now.addingTimeInterval(-Double(ago) * day)
            return BackfillTestFixtures.stepsPoint(id: "day-\(ago)", start: start, end: start.addingTimeInterval(60))
        }, nextPageToken: nil)
    }

    private static func coordinator(
        types: [GoogleDataType] = [.steps], client: MockGoogleReconcileClient, container: ModelContainer,
        store: MockHealthStore = MockHealthStore()
    ) -> BackfillCoordinator {
        BackfillCoordinator(
            types: types, client: client, writer: HealthKitWriter(store: store), modelContainer: container,
            clock: TestSyncClock(now), conflictFilter: IdentityConflictFilter(),
            horizonStore: InMemoryBackfillHorizonRecordStore(), horizon: .year1
        )
    }

    /// The lengths in days of the next `count` chunks of `type`, checked to
    /// follow each other without a gap or an overlap.
    private static func lengths(
        of coordinator: BackfillCoordinator, type: GoogleDataType = .steps, count: Int
    ) async throws -> [Double] {
        var lengths: [Double] = []
        var previous: Date?
        for _ in 0..<count {
            guard case .processedChunk(let window, _) = await coordinator.runNextChunk(for: type) else {
                Issue.record("a chunk didn't process")
                break
            }
            if let previous { #expect(window.upperBound == previous) }
            previous = window.lowerBound
            lengths.append(window.upperBound.timeIntervalSince(window.lowerBound) / day)
        }
        return lengths
    }

    // catches: a dense stream back in 30-day chunks, which start over from
    // nothing when interrupted -- or a light one cut up for no reason.
    @Test func onlyDenseStreamsAreWalkedInShortChunks() async throws {
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Self.page(daysAgo: 1...60))
        let coordinator = Self.coordinator(types: [.steps, .weight], client: mock, container: try CoreModel.makeContainer(inMemory: true))
        #expect(try await Self.lengths(of: coordinator, count: 4) == [5, 5, 5, 5])
        #expect(try await Self.lengths(of: coordinator, type: .weight, count: 2) == [30, 30])
        for type in GoogleDataType.allCases {
            let expected: TimeInterval = SyncConfiguration.denseTypes.contains(type) ? 5 : 30
            #expect(BackfillConfiguration().chunkDuration(for: type, afterEmptyChunks: 0) == expected * Self.day)
        }
    }

    // catches: "All available history" asking in five-day steps back to
    // 1970, and a walk that stays long once it reaches data again.
    @Test func emptyStretchesAreWalkedInGrowingChunks() async throws {
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Self.page(daysAgo: 100...120))
        let coordinator = Self.coordinator(client: mock, container: try CoreModel.makeContainer(inMemory: true))
        // Empty to day 95; the chunk to day 125 finds the data.
        #expect(try await Self.lengths(of: coordinator, count: 7) == [5, 10, 20, 30, 30, 30, 5])
        #expect(BackfillConfiguration().chunkDuration(for: .steps, afterEmptyChunks: 5000) == 30 * Self.day)
    }

    // catches: a history walked again (after a restart) growing its chunks,
    // because every point is already written and so none counts as new.
    @Test func pointsAlreadyWrittenAreNotAnEmptyStretch() async throws {
        let mock = MockGoogleReconcileClient()
        mock.setPage(type: .steps, pageToken: nil, page: Self.page(daysAgo: 1...60))
        let container = try CoreModel.makeContainer(inMemory: true)
        let coordinator = Self.coordinator(client: mock, container: container)
        _ = try await Self.lengths(of: coordinator, count: 3)
        await coordinator.restartHistory(for: .steps)
        #expect(try await Self.lengths(of: coordinator, count: 3) == [5, 5, 5])
        let written = try BackfillTestFixtures.syncState(container, type: .steps)?.itemCount
        #expect(written == 15)
    }

    // catches: a long chunk that reached too much data after a gap tried
    // again at the same length, and failing the same way for good.
    @Test func aFailedChunkIsTriedAgainShort() async throws {
        let empty = Page(points: [], nextPageToken: nil)
        let mock = MockGoogleReconcileClient()
        mock.setScript(type: .steps, pageToken: nil, results: [
            .success(empty), .success(empty), .success(empty), .failure(.cancelled), .success(empty),
        ])
        let coordinator = Self.coordinator(client: mock, container: try CoreModel.makeContainer(inMemory: true))
        #expect(try await Self.lengths(of: coordinator, count: 3) == [5, 10, 20])
        #expect(await coordinator.runNextChunk(for: .steps) == .suspendedCancelled)
        #expect(try await Self.lengths(of: coordinator, count: 1) == [5])
        // The failed chunk was the long one, and the retry begins where it did.
        #expect(mock.calls[3].since == Self.now.addingTimeInterval(-65 * Self.day))
        #expect(mock.calls[4].until == mock.calls[3].until)
    }

    // catches: the long chunks of an empty stretch used in the middle of the
    // data, after the range was narrowed (which ends the walk) and widened.
    @Test func aWiderRangeAfterANarrowOneBeginsShort() async throws {
        let mock = MockGoogleReconcileClient()
        let coordinator = Self.coordinator(client: mock, container: try CoreModel.makeContainer(inMemory: true))
        #expect(try await Self.lengths(of: coordinator, count: 5) == [5, 10, 20, 30, 30])
        await coordinator.setHorizon(.days90)
        #expect(await coordinator.runNextChunk(for: .steps) == .alreadyDone)
        await coordinator.setHorizon(.year1)
        mock.setPage(type: .steps, pageToken: nil, page: Self.page(daysAgo: 91...120))
        #expect(try await Self.lengths(of: coordinator, count: 2) == [5, 5])
    }

    // catches: a restarted history beginning with the long chunks of the
    // empty stretch the earlier walk had reached.
    @Test func aRestartBeginsShort() async throws {
        let mock = MockGoogleReconcileClient()
        let coordinator = Self.coordinator(client: mock, container: try CoreModel.makeContainer(inMemory: true))
        #expect(try await Self.lengths(of: coordinator, count: 4) == [5, 10, 20, 30])
        await coordinator.restartHistory(for: .steps)
        #expect(try await Self.lengths(of: coordinator, count: 1) == [5])
    }
}
#endif
