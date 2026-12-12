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
        /// What the lease was told to show, in order (WP-89).
        var leaseReports: [BackgroundProgress] = []
        /// Lets a type a test holds open finish.
        var release = false
        /// The types whose work returned, in order.
        var finished: [GoogleDataType] = []

        /// Records the assertion's lifetime; `expire` plays iOS running
        /// out of background time.
        var backgroundTime: BackgroundTime {
            BackgroundTime { _, expired in
                self.backgroundTimeEndedAtBegin.append(self.backgroundTimeEnded)
                self.backgroundTimeBegun += 1
                self.expire = expired
                return BackgroundLease(
                    end: { self.backgroundTimeEnded += 1 },
                    report: { self.leaseReports.append($0) }
                )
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime) { type, _ in
            recorder.synced.append(type)
            recorder.inFlightDuringSync[type] = foreground?.inFlight ?? []
            recorder.runningDuringSync.append(foreground?.isRunning ?? false)
            return .ok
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

    // catches: the progress line naming one type while three sync, or
    // showing a line with nothing in flight.
    @Test func theProgressLineNamesEveryTypeInFlight() throws {
        var run = SyncRunProgress(types: [.steps, .sleep, .weight])
        #expect(DashboardView.syncProgressText(run) == nil)
        for type in run.types { run.start(type) }
        let text = try #require(DashboardView.syncProgressText(run))
        #expect(text.contains(try #require(run.inFlightSummary)))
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime) { type, _ in
            recorder.synced.append(type)
            if recorder.secondStartWasRefused == nil {
                recorder.secondStartWasRefused = foreground?.start(types: [.weight]) == nil
            }
            return .ok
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
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime) { _, _ in
            recorder.backgroundTimeEndedDuringSync.append(recorder.backgroundTimeEnded)
            return .ok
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
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime) { type, _ in
            recorder.synced.append(type)
            // The first type to run expires the time, before any finishes.
            if let expire = recorder.expire {
                recorder.expire = nil
                expire()
                recorder.sawCancellation = Task.isCancelled
            }
            return .ok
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
        /// The phone's lock (WP-89).
        var locked = false
        /// How many times the lock was asked about while locked.
        var refusedForTheLock = 0
        /// The app on screen (review N1).
        var active = true
        /// Runs once the lock has refused a start -- a test changes the
        /// world between the refusal and the run's tail here.
        var afterRefusal: (@MainActor () -> Void)?

        var seam: ManualSyncGates {
            ManualSyncGates(
                wipeLatched: { self.wipeLatched },
                googleSkipped: { self.googleSkipped },
                types: { self.types },
                healthReadable: {
                    guard self.locked else { return true }
                    self.refusedForTheLock += 1
                    self.afterRefusal?()
                    self.afterRefusal = nil
                    return false
                },
                appActive: { self.active }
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
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            _ = foreground?.startManualSync(whileRunning: .skip)
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            guard type == .steps else { return .ok }
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.types = [.heartRate]
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.wipeLatched = true
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            guard type == .steps else { return .ok }
            _ = foreground?.startManualSync(whileRunning: .runAfter)
            gates.types = [.heartRate]
            if let expire = recorder.expire {
                recorder.expire = nil
                expire()
            }
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            if type == .steps {
                _ = foreground?.startManualSync(whileRunning: .runAfter)
                gates.types = [.heartRate]
            } else if !expiredFollowUp, let expire = recorder.expire {
                expiredFollowUp = true
                expire()
            }
            return .ok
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
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            if !expired, let expire = recorder.expire {
                expired = true
                expire()
            } else {
                // The app returns while the resumed run is under way.
                recorder.secondStartWasRefused = foreground?.resumeRequestedSync() == nil
            }
            return .ok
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

    // MARK: - WP-89: progress and the phone's lock

    // catches: the Data tab and the background banner never hearing a
    // type's progress (no percentage until it ends), a type's report landing
    // on another type, or the run's state kept after it ends.
    @Test func eachTypesProgressReachesTheTabAndTheBanner() async throws {
        let recorder = Recorder()
        var seen: [GoogleDataType: Double] = [:]
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime) { type, progress in
            await progress(SyncProgress(completedSpans: 1, totalSpans: type == .heartRate ? 4 : 2))
            seen[type] = foreground?.progress?.fraction(of: type)
            return .ok
        }
        let sync = try #require(foreground)

        let task = try #require(sync.start(types: [.steps, .heartRate]))
        await task.value

        #expect(seen == [.steps: 0.5, .heartRate: 0.25])
        #expect(recorder.leaseReports.contains { $0.detail.contains("\(GoogleDataType.heartRate.displayName) 25%") })
        #expect(recorder.leaseReports.first?.fraction == 0)
        #expect(recorder.leaseReports.last?.fraction == 1)
        #expect(sync.progress == nil)
    }

    // catches: a run on a locked phone starting every remaining type only
    // to have each stop at Apple Health's sealed store, and those types --
    // and the ones the lock stopped mid-run -- then waiting for the next
    // tap or background wake instead of resuming when the phone unlocks.
    @Test func typesTheLockHeldBackResumeOnUnlock() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.steps, .heartRate, .weight, .sleep, .distance]
        var ranFirst: GoogleDataType?
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            // The first type finishes; the phone locks as it does, so the
            // types already started stop on the sealed store.
            guard ranFirst == nil else { return gates.locked ? .cancelled : .ok }
            ranFirst = type
            gates.locked = true
            return .ok
        }

        let first = try #require(sync.startManualSync(whileRunning: .skip))
        await first.value
        let finished = try #require(ranFirst)
        // At most the lanes open when it locked had started.
        #expect(recorder.synced.count <= SyncSchedule.maxConcurrentTypes, "no type starts once locked")
        let held = gates.types.filter { $0 != finished }
        #expect(sync.stoppedByLock == held)

        // Still locked: nothing starts, nothing is forgotten.
        #expect(sync.resumeRequestedSync() == nil)
        #expect(sync.stoppedByLock == held)

        gates.locked = false
        recorder.synced = []
        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        #expect(Set(recorder.synced) == Set(held))
        #expect(sync.stoppedByLock.isEmpty)
        #expect(sync.resumeRequestedSync() == nil)
    }

    // catches: resuming a run iOS -- or the user, from the banner -- cut
    // short: the lock didn't stop it, so the app's return must not
    // restart what was stopped on purpose.
    @Test func aCutShortRunLeavesNothingForTheLock() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.steps, .heartRate, .weight, .sleep, .distance]
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { _, _ in
            if let expire = recorder.expire {
                recorder.expire = nil
                expire()
            }
            return .cancelled
        }

        let run = try #require(sync.startManualSync(whileRunning: .skip))
        await run.value

        #expect(sync.stoppedByLock.isEmpty)
        #expect(sync.resumeRequestedSync() == nil)
    }

    // catches: a resume syncing a type turned off since the lock held it
    // back, or running after a wipe latched.
    @Test func aResumeGoesThroughTheGatesAgain() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.steps, .heartRate, .weight, .sleep, .distance]
        gates.locked = true
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            return .ok
        }
        let locked = try #require(sync.startManualSync(whileRunning: .skip))
        await locked.value
        #expect(recorder.synced.isEmpty)
        #expect(sync.stoppedByLock == gates.types)

        gates.locked = false
        gates.wipeLatched = true
        #expect(sync.resumeRequestedSync() == nil)
        gates.wipeLatched = false
        gates.types = [.heartRate, .sleep]
        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        #expect(recorder.synced == [.heartRate, .sleep])
        #expect(sync.stoppedByLock.isEmpty)
    }

    // catches: the lock bookkeeping misreading which types the lock left --
    // a finished type resumed, or an unstarted one dropped.
    @Test func theLockLeavesTheStoppedAndTheUnstarted() {
        let types: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep]
        #expect(ForegroundSync.leftForTheLock(types: types, stoppedByTheLock: [false, true]) == [.heartRate, .weight, .sleep])
        #expect(ForegroundSync.leftForTheLock(types: types, stoppedByTheLock: [false, false, false, false]).isEmpty)
        #expect(ForegroundSync.leftForTheLock(types: types, stoppedByTheLock: []) == types)
    }

    // catches (review F1): the phone unlocking while a long type is still
    // syncing -- the unlock's resume refused (a run is under way), and the
    // types the lock held back then waited, unlocked, for an activation
    // that never came.
    @Test(.timeLimit(.minutes(1)))
    func anUnlockDuringALongTypeStartsTheHeldTypesWhenTheRunEnds() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.heartRate, .steps, .weight, .sleep, .distance]
        var unlockResumeRefused: Bool?
        var foreground: ForegroundSync?
        foreground = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            // Heart rate is first in the order, so it is in the first run
            // only -- the resumed run holds just the held types.
            if type == .heartRate {
                // The long type: the phone locks under it and unlocks
                // before it ends.
                gates.locked = true
                while !recorder.release {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                return .ok
            }
            // The others finish only once locked, so the lanes they free
            // are refused -- or, held back and resumed, once released.
            while !gates.locked, !recorder.release {
                try? await Task.sleep(for: .milliseconds(1))
            }
            recorder.finished.append(type)
            return .ok
        }
        let sync = try #require(foreground)

        let run = try #require(sync.startManualSync(whileRunning: .skip))
        // Wait until a start has been refused for the lock while heart rate
        // is the only type left syncing. However many lanes started before
        // it locked, the run now starts nothing more on its own.
        while gates.refusedForTheLock == 0 || sync.inFlight != [.heartRate] {
            try await Task.sleep(for: .milliseconds(1))
        }
        gates.locked = false
        unlockResumeRefused = sync.resumeRequestedSync() == nil
        recorder.release = true
        await run.value
        await waitUntilIdle(sync)

        #expect(unlockResumeRefused == true, "the run was still under way at the unlock")
        #expect(!sync.isRunning, "the resumed run ended")
        #expect(Set(recorder.finished) == Set(gates.types).subtracting([.heartRate]), "every held type finished")
        #expect(sync.stoppedByLock.isEmpty)
    }

    // catches (review N1): a run ending while the app is in the background
    // resuming the held types there -- no continued task from the
    // background, so iOS's half minute cut the resumed run short and they
    // were lost instead of waiting for the next open.
    @Test func heldTypesWaitForTheAppWhenARunEndsInTheBackground() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.steps, .heartRate, .weight, .sleep, .distance]
        gates.locked = true
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            return .ok
        }
        // Unlocked into another app after the lock refused the first type,
        // before the run's tail.
        gates.afterRefusal = {
            gates.locked = false
            gates.active = false
        }
        let locked = try #require(sync.startManualSync(whileRunning: .skip))
        await locked.value
        await waitUntilIdle(sync)
        #expect(recorder.synced.isEmpty)
        #expect(sync.stoppedByLock == gates.types, "kept, not started in the background")
        #expect(sync.resumeRequestedSync() == nil)

        gates.active = true
        let resumed = try #require(sync.resumeRequestedSync())
        await resumed.value
        #expect(recorder.synced == gates.types)
        #expect(sync.stoppedByLock.isEmpty)
    }

    // catches (review F2): every `.cancelled` read as the lock -- a type
    // stopped on an unlocked phone (a wipe, a joined background run iOS
    // expired) kept and re-run at every activation.
    @Test func aStopOnAnUnlockedPhoneIsNotTheLock() async throws {
        let recorder = Recorder()
        let gates = Gates()
        gates.types = [.steps, .heartRate]
        let sync = ForegroundSync(backgroundTime: recorder.backgroundTime, gates: gates.seam) { type, _ in
            recorder.synced.append(type)
            return type == .heartRate ? .cancelled : .ok
        }

        let run = try #require(sync.startManualSync(whileRunning: .skip))
        await run.value
        await waitUntilIdle(sync)

        #expect(sync.stoppedByLock.isEmpty)
        #expect(recorder.synced.count == 2, "nothing re-ran")
    }
}
