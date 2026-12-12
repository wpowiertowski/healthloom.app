// SyncEngineProgressTests.swift
//
// WP-89: a run's `SyncProgress` -- the plan, one report per committed span,
// none for a span that failed -- and a caller that joins a run already
// under way hearing it from the run's latest report on.

#if canImport(HealthKit)
import CoreModel
import Foundation
import GoogleHealthClient
import Testing
@testable import SyncKit

@Suite struct SyncEngineProgressTests {
    /// Collects the reports one handler received, in delivery order.
    actor ProgressLog {
        private(set) var reports: [SyncProgress] = []
        func append(_ progress: SyncProgress) { reports.append(progress) }
        nonisolated var handler: SyncProgressHandler { { await self.append($0) } }
    }

    static func engine(_ mock: MockGoogleReconcileClient) throws -> SyncEngine {
        SyncEngine(
            client: mock,
            writer: HealthKitWriter(store: MockHealthStore()),
            modelContainer: try CoreModel.makeContainer(inMemory: true),
            clock: TestSyncClock(SyncEngineSpanClaimTests.fixedNow)
        )
    }

    /// `0/n, 1/n, ..., n/n`.
    static func everySpan(of total: Int) -> [SyncProgress] {
        (0...total).map { SyncProgress(completedSpans: $0, totalSpans: total) }
    }

    // catches: no percentage until a multi-span run ends (the report sent
    // only at the end, or only at the start), a report per page instead of
    // per committed span, or a plan that doesn't match the spans walked.
    @Test func aRunReportsItsPlanThenEachCommittedSpan() async throws {
        let mock = MockGoogleReconcileClient()
        let engine = try Self.engine(mock)
        let log = ProgressLog()

        let outcome = await engine.sync(type: .steps, progress: log.handler)

        #expect(outcome.status == .ok)
        let spans = mock.calls.count
        #expect(spans > 1, "a dense type's first sync walks several spans")
        #expect(await log.reports == Self.everySpan(of: spans))
    }

    // catches: a failed span reported as done -- the percentage reaching
    // 100% on a run that stopped short, its window not committed.
    @Test func aFailedSpanIsNotReported() async throws {
        let mock = MockGoogleReconcileClient()
        mock.setScript(type: .steps, pageToken: nil, results: [
            .success(Page(points: [], nextPageToken: nil)),
            .success(Page(points: [], nextPageToken: nil)),
            .failure(.server(status: 500)),
        ])
        let engine = try Self.engine(mock)
        let log = ProgressLog()

        let outcome = await engine.sync(type: .steps, progress: log.handler)

        #expect(outcome.status == .error)
        let reports = await log.reports
        let total = try #require(reports.first).totalSpans
        #expect(total > 3)
        #expect(reports == Array(Self.everySpan(of: total).prefix(3)))
    }

    // catches: a caller that coalesces onto a run already under way (Sync
    // Now landing on a background run's heart rate) hearing nothing until
    // it ends, missing the report current when it joined, or hearing
    // reports out of order.
    // A lost first report would spin the join wait below forever.
    @Test(.timeLimit(.minutes(1)))
    func aCallerJoiningARunHearsItFromItsLatestReport() async throws {
        let mock = MockGoogleReconcileClient()
        let gate = AsyncGate()
        mock.gate = gate
        let engine = try Self.engine(mock)
        let starter = ProgressLog()
        let joiner = ProgressLog()

        let first = Task { await engine.sync(type: .steps, progress: starter.handler) }
        await gate.waitUntilEntered()
        let second = Task { await engine.sync(type: .steps, progress: joiner.handler) }
        // Joined once the plan -- the run's latest report -- reaches it.
        // Cancellation-aware, so the time limit can end a lost report.
        while await joiner.reports.isEmpty {
            try Task.checkCancellation()
            await Task.yield()
        }
        await gate.open()
        let outcomes = await (first.value, second.value)

        #expect(outcomes.0 == outcomes.1)
        let total = mock.calls.count
        #expect(await starter.reports == Self.everySpan(of: total))
        #expect(await joiner.reports == Self.everySpan(of: total))
    }

    // catches: an undivided type reporting nothing (its one request is the
    // whole run), and the next run of the type starting from a finished
    // run's 100% instead of its own plan.
    @Test func aOneSpanRunReportsItsStartAndEndEachRun() async throws {
        let mock = MockGoogleReconcileClient()
        let engine = try Self.engine(mock)
        let first = ProgressLog()
        let second = ProgressLog()

        _ = await engine.sync(type: .weight, progress: first.handler)
        _ = await engine.sync(type: .weight, progress: second.handler)

        #expect(await first.reports == Self.everySpan(of: 1))
        #expect(await second.reports == Self.everySpan(of: 1))
    }

    // catches: a fraction outside 0...1 from a bad count, or an empty
    // window reading as 0% forever.
    @Test func theFractionStaysInRange() {
        #expect(SyncProgress(completedSpans: 3, totalSpans: 4).fraction == 0.75)
        #expect(SyncProgress(completedSpans: 9, totalSpans: 4).fraction == 1)
        #expect(SyncProgress(completedSpans: -1, totalSpans: 4).fraction == 0)
        #expect(SyncProgress(completedSpans: 0, totalSpans: 0).fraction == 1)
        #expect(SyncProgress(completedSpans: 0, totalSpans: -2).fraction == 1)
    }
}
#endif
