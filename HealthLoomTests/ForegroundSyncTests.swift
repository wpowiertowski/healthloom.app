// ForegroundSyncTests.swift
//
// WP-53: the manual Sync Now run owned by `AppEnvironment`. The syncType
// closure stands in for `SyncEngine.sync(type:)` (the network + HealthKit
// boundary) and records what the run looked like while each type synced.
// WP-71: `BackgroundTime` stands in for UIKit's background-task assertion.

import CoreModel
import Foundation
import SyncKit
import Testing
@testable import HealthLoom

@MainActor
@Suite struct ForegroundSyncTests {
    /// Records each call and what the run reported at that moment.
    @MainActor
    final class Recorder {
        var synced: [GoogleDataType] = []
        var inFlightDuringSync: [GoogleDataType: [GoogleDataType]] = [:]
        var runningDuringSync: [Bool] = []
        var secondStartWasRefused: Bool?
        var backgroundTimeBegun = 0
        var backgroundTimeEnded = 0
        var backgroundTimeEndedDuringSync: [Int] = []
        /// How many assertions had ended as each one began.
        var backgroundTimeEndedAtBegin: [Int] = []
        var expire: (@MainActor @Sendable () -> Void)?
        var sawCancellation = false

        /// Records the assertion's lifetime; `expire` plays iOS running
        /// out of background time.
        var backgroundTime: BackgroundTime {
            BackgroundTime { _, expired in
                self.backgroundTimeEndedAtBegin.append(self.backgroundTimeEnded)
                self.backgroundTimeBegun += 1
                self.expire = expired
                return { self.backgroundTimeEnded += 1 }
            }
        }
    }

    // catches: the run reporting idle (or leaving out a type) while that
    // type is still syncing -- the Data tab's spinner went idle mid-run and
    // looked finished -- and staying "running" after the last type. Types
    // overlap since WP-63, so each must be named while it syncs.
    @Test func reportsTheTypesInFlightAndEndsIdle() async throws {
        let recorder = Recorder()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime) { type in
            recorder.synced.append(type)
            recorder.inFlightDuringSync[type] = foreground?.inFlight ?? []
            recorder.runningDuringSync.append(foreground?.isRunning ?? false)
        }
        let sync = try #require(foreground)

        let task = try #require(sync.start(types: [.steps, .heartRate]))
        await task.value

        #expect(Set(recorder.synced) == [.steps, .heartRate])
        #expect(recorder.inFlightDuringSync[.steps]?.contains(.steps) == true)
        #expect(recorder.inFlightDuringSync[.heartRate]?.contains(.heartRate) == true)
        #expect(recorder.runningDuringSync == [true, true])
        #expect(sync.inFlight.isEmpty)
        #expect(!sync.isRunning)
    }

    // catches: the progress line naming one type while three sync.
    @Test func theProgressLineNamesEveryTypeInFlight() throws {
        #expect(DashboardView.syncProgressText([]) == nil)
        let text = try #require(DashboardView.syncProgressText([.steps, .sleep, .weight]))
        #expect(text.contains(GoogleDataType.steps.displayName))
        #expect(text.contains(GoogleDataType.sleep.displayName))
        #expect(text.contains(GoogleDataType.weight.displayName))
    }

    // catches: a second Sync Now while one runs starting a parallel pass
    // (the view-owned flag was lost on every tab switch, so the button
    // re-enabled mid-run).
    @Test func aSecondStartWhileRunningDoesNothing() async throws {
        let recorder = Recorder()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime) { type in
            recorder.synced.append(type)
            if recorder.secondStartWasRefused == nil {
                recorder.secondStartWasRefused = foreground?.start(types: [.weight]) == nil
            }
        }
        let sync = try #require(foreground)

        let task = try #require(sync.start(types: [.steps]))
        await task.value

        #expect(recorder.secondStartWasRefused == true)
        #expect(recorder.synced == [.steps])
        // Idle again: the next tap runs.
        let next = try #require(sync.start(types: [.weight]))
        await next.value
        #expect(recorder.synced == [.steps, .weight])
    }

    // catches: a Sync Now run without background time (leaving the app
    // cut off the types in flight), and the assertion never ended -- or
    // ended before the last type finished.
    @Test func holdsBackgroundTimeForTheWholeRun() async throws {
        let recorder = Recorder()
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime) { _ in
            recorder.backgroundTimeEndedDuringSync.append(recorder.backgroundTimeEnded)
        }

        let task = try #require(sync.start(types: [.steps, .heartRate]))
        #expect(recorder.backgroundTimeBegun == 1)
        await task.value

        #expect(recorder.backgroundTimeEndedDuringSync == [0, 0])
        #expect(recorder.backgroundTimeEnded == 1)
    }

    // catches: running out of background time leaving the run going (iOS
    // kills an app that overstays), or starting further types after it.
    @Test func runningOutOfBackgroundTimeCancelsTheRun() async throws {
        let recorder = Recorder()
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime) { type in
            recorder.synced.append(type)
            // The first type to run expires the time, before any finishes.
            if let expire = recorder.expire {
                recorder.expire = nil
                expire()
                recorder.sawCancellation = Task.isCancelled
            }
        }
        let types: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep, .distance]

        let task = try #require(sync.start(types: types))
        await task.value

        #expect(recorder.sawCancellation)
        #expect(recorder.synced.count <= SyncSchedule.maxConcurrentTypes)
        #expect(!sync.isRunning)
        #expect(sync.inFlight.isEmpty)
    }

    // catches (WP-74, review): the Data tab's trends and in-app rows
    // refreshing only on Sync Now -- a background sync or backfill landing
    // new rows (a new type's last sync, a backfill step, more items) left
    // them stale -- and state no sync writes forcing reloads.
    @Test func theDataTabRefreshesWheneverASyncLandsData() {
        let date = Date(timeIntervalSince1970: 1_790_500_000)
        func key(_ states: [SyncState], syncing: Bool = false) -> DashboardView.RefreshKey {
            DashboardView.refreshKey(states, isSyncing: syncing)
        }
        let base = key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, itemCount: 10)])
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, itemCount: 10)]) == base)
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date.addingTimeInterval(60), itemCount: 10)]) != base)
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, backfillCursor: date, itemCount: 10)]) != base)
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, itemCount: 11)]) != base)
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, itemCount: 10)], syncing: true) != base)
        #expect(key([SyncState(dataType: "activeMinutes", lastSyncedAt: date, lastError: "x", itemCount: 10)]) == base)
    }

    /// The Sync Now gates as mutable state, so a test can close one while a
    /// run is under way.
    @MainActor
    final class Gates {
        var wipeLatched = false
        var googleSkipped = false
        var types: [GoogleDataType] = [.steps]

        var seam: ManualSyncGates {
            ManualSyncGates(
                wipeLatched: { self.wipeLatched },
                googleSkipped: { self.googleSkipped },
                types: { self.types }
            )
        }
    }

    /// Waits for a follow-up run that a finished run started on its own.
    @MainActor
    private func waitUntilIdle(_ sync: ForegroundSync) async {
        var spins = 0
        while sync.isRunning, spins < 10_000 {
            await Task.yield()
            spins += 1
        }
    }

    // catches: the launch Health grant and the Data tab's button gating
    // Sync Now differently -- a grant syncing during a latched wipe, or
    // minting ".unauthorized" rows for an install that skipped Google.
    @Test func manualSyncRunsOnlyWhenNeitherGateIsClosed() async throws {
        let recorder = Recorder()
        let gates = Gates()
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
        }
        gates.wipeLatched = true
        #expect(sync.startManualSync(whileRunning: .skip) == nil)
        gates.wipeLatched = false
        gates.googleSkipped = true
        #expect(sync.startManualSync(whileRunning: .skip) == nil)
        #expect(recorder.synced.isEmpty)
        gates.googleSkipped = false
        let task = try #require(sync.startManualSync(whileRunning: .skip))
        await task.value
        #expect(recorder.synced == [.steps])
    }

    // catches: the Data tab's second tap during a run starting (or queuing)
    // another run (WP-53).
    @Test func aTapDuringARunDoesNothing() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            _ = foreground?.startManualSync(whileRunning: .skip)
        }
        let sync = try #require(foreground)
        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        await waitUntilIdle(sync)
        #expect(recorder.synced == [.steps])
        #expect(!sync.rerunRequested)
    }

    // catches: a Health grant made while a Sync Now run is under way
    // dropped (the type it lifted kept its needs-permission row until the
    // next wake), or the follow-up syncing the types read when it was
    // queued instead of when it starts.
    @Test func aGrantDuringARunSyncsAgainAfterIt() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            guard type == .steps else { return }
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.types = [.heartRate]
        }
        let sync = try #require(foreground)
        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        await waitUntilIdle(sync)
        #expect(!sync.isRunning)
        #expect(!sync.rerunRequested)
        #expect(recorder.synced == [.steps, .heartRate])
    }

    // catches: a queued follow-up starting without the gates -- a wipe
    // latched (or Google skipped) while it waited still syncing.
    @Test func aQueuedSyncChecksTheGatesWhenItStarts() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.wipeLatched = true
        }
        let sync = try #require(foreground)
        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        await waitUntilIdle(sync)
        #expect(recorder.synced == [.steps])
        #expect(recorder.backgroundTimeBegun == 1)
    }

    // catches: a grant's follow-up lost when iOS cuts the run short (the
    // row kept its needs-permission guidance), or started anyway after
    // the background time ran out.
    @Test func aGrantACutShortRunCouldNotServeWaitsForTheApp() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            guard type == .steps else { return }
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.types = [.heartRate]
            if let expire = recorder.expire {
                recorder.expire = nil
                expire()
            }
        }
        let sync = try #require(foreground)
        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        await waitUntilIdle(sync)
        #expect(recorder.synced == [.steps])
        #expect(sync.rerunRequested)

        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        #expect(recorder.synced == [.steps, .heartRate])
        #expect(!sync.rerunRequested)
        #expect(sync.resumeRequestedSync() == nil)
    }

    // catches: a grant's follow-up that iOS itself cuts short clearing the
    // request as it started, so the app's return had nothing to resume and
    // the granted type kept its needs-permission row.
    @Test func aCutShortFollowUpLeavesTheGrantForTheApp() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var expiredFollowUp = false
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            if type == .steps {
                _ = foreground?.startManualSync(whileRunning: .runAfter)
                gates.types = [.heartRate]
            } else if !expiredFollowUp, let expire = recorder.expire {
                expiredFollowUp = true
                expire()
            }
        }
        let sync = try #require(foreground)
        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        await waitUntilIdle(sync)
        #expect(recorder.synced == [.steps, .heartRate])
        #expect(expiredFollowUp)
        #expect(sync.rerunRequested)
        // The follow-up's background time began before the first run's ended.
        #expect(recorder.backgroundTimeEndedAtBegin == [0, 0])

        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        #expect(recorder.synced == [.steps, .heartRate, .heartRate])
        #expect(!sync.rerunRequested)
    }

    // catches: a grant made with nothing syncing forgotten when iOS cuts
    // its run short (the app's return had nothing to resume), or a return
    // during a run that already covers the request queuing another pass.
    @Test func aGrantWhileIdleSurvivesACutShortRun() async throws {
        let recorder = Recorder()
        let gates = Gates()
        var expired = false
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type in
            recorder.synced.append(type)
            if !expired, let expire = recorder.expire {
                expired = true
                expire()
            } else {
                // The app returns while the resumed run is under way.
                recorder.secondStartWasRefused = foreground?.resumeRequestedSync() == nil
            }
        }
        let sync = try #require(foreground)
        let grant = try #require(sync.startManualSync(whileRunning: .runAfter))
        await grant.value
        #expect(expired)
        #expect(sync.rerunRequested)

        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        await waitUntilIdle(sync)
        #expect(recorder.secondStartWasRefused == true)
        #expect(recorder.synced == [.steps, .steps])
        #expect(!sync.rerunRequested)
    }
}
