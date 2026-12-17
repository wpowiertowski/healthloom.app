// ForegroundSync.swift
//
// WP-53: the manual Sync Now run, owned by `AppEnvironment` instead of the
// Data tab's `@State`. `HomeView` rebuilds a tab's stack whenever the tab
// changes, so a view-owned spinner reset to idle mid-run -- and since WP-52
// a first heart-rate sync runs for minutes. The Data tab looked finished
// while the engine kept going, and a second tap started a parallel pass.
// Owned here, the run survives view rebuilds, names the types in flight,
// and a second Sync Now while one runs does nothing.
//
// WP-71: a run holds background time, so leaving the app mid-sync no
// longer cuts off the types in flight. If iOS's time runs out anyway, the
// run is cancelled (the engine records it as cancelled, not failed) and
// no further type starts.
//
// WP-89: a run reports how far each type has come (`SyncRunProgress`), to
// the Data tab and to the lease -- Sync Now's lease is iOS's continued
// processing task, which keeps the run going in the background while it
// progresses and shows it in a system banner. A locked phone seals Apple
// Health against the reads a type opens with, so no type starts while it
// is locked. Those types, and any the lock stopped, start when the app
// next becomes active, or when a run ends while the app is on screen --
// never from the background, where the resumed run couldn't get the
// continued task and would lose them when its UIKit time ran out.

import CoreModel
import Observation
import SyncKit
import UIKit

/// What a manual sync checks before it starts: a latched wipe, a skipped
/// Google connection, and the types to sync. Read each time a run starts
/// -- a queued run included -- so a wipe begun or a type turned off while
/// it waited is honoured. The live flags in production; tests pass their
/// own.
struct ManualSyncGates {
    let wipeLatched: @MainActor () -> Bool
    let googleSkipped: @MainActor () -> Bool
    let types: @MainActor () -> [GoogleDataType]
    /// WP-89: Apple Health is readable -- false while the phone is locked.
    /// Asked before each type starts, not only when the run does.
    var healthReadable: @MainActor () -> Bool = { true }
    /// WP-89 review N1: the app is on screen. Lock-held types resume only
    /// then: a run started in the background can't get iOS's continued
    /// task, and the half minute of UIKit time it falls back to would cut
    /// it short and lose them.
    var appActive: @MainActor () -> Bool = { true }

    static var live: ManualSyncGates {
        ManualSyncGates(
            wipeLatched: { WipeQuiesce.isLatched },
            googleSkipped: { GoogleConnectionSetting().isSkipped },
            types: { SyncPreferences.manualSyncTypes() },
            healthReadable: { UIApplication.shared.isProtectedDataAvailable },
            // The scene, not `UIApplication.applicationState` (review B1):
            // when SwiftUI's scene phase turns `.active` -- the activation
            // resume's trigger -- the app's state still reads `.inactive`,
            // while the scene is already `.foregroundActive`.
            appActive: {
                UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
            }
        )
    }
}

/// Syncs one type, reporting its progress, and returns how it ended. The
/// engine in production; tests pass a recorder.
typealias SyncTypeWork = @MainActor (GoogleDataType, @escaping SyncProgressHandler) async -> SyncStatus

@Observable
@MainActor
final class ForegroundSync {
    /// How far the run under way has come (WP-89); nil when idle.
    private(set) var progress: SyncRunProgress?
    private(set) var isRunning = false

    /// The types syncing right now, in the order they started (WP-63: a
    /// few run at once); empty when idle.
    var inFlight: [GoogleDataType] { progress?.inFlight ?? [] }

    /// WP-89: types a run left for the phone's lock -- never started, or
    /// stopped by it. `resumeRequestedSync` starts them.
    private(set) var stoppedByLock: [GoogleDataType] = []

    @ObservationIgnored private let syncType: SyncTypeWork
    /// The background-time assertion. UIKit in production; tests record.
    @ObservationIgnored private let backgroundTime: BackgroundTime
    @ObservationIgnored private let gates: ManualSyncGates
    @ObservationIgnored private var run: Task<Void, Never>?
    /// Counts runs started; each run knows its own.
    @ObservationIgnored private var runGeneration = 0
    /// The run a `.runAfter` request arrived during. Only a run started
    /// after it -- a later generation -- that finishes without iOS cutting
    /// it short covers the request and clears it, so a follow-up that is
    /// itself cut short leaves it for `resumeRequestedSync`.
    @ObservationIgnored private var requestedDuring: Int?
    /// A grant's re-sync is still owed.
    var rerunRequested: Bool { requestedDuring != nil }

    init(engine: SyncEngine, backgroundTime: BackgroundTime = .continuedSync) {
        self.syncType = { type, progress in await engine.sync(type: type, progress: progress).status }
        self.backgroundTime = backgroundTime
        self.gates = .live
    }

    init(
        backgroundTime: BackgroundTime,
        gates: ManualSyncGates = .live,
        syncType: @escaping SyncTypeWork
    ) {
        self.syncType = syncType
        self.backgroundTime = backgroundTime
        self.gates = gates
    }

    /// Syncs `types`, a few at a time in order (`SyncSchedule`, WP-63).
    /// Returns `nil` without doing anything when a run is already under
    /// way; otherwise the run's task.
    @discardableResult
    func start(types: [GoogleDataType]) -> Task<Void, Never>? {
        guard !isRunning else { return nil }
        isRunning = true
        runGeneration += 1
        let generation = runGeneration
        let syncType = syncType
        let gates = gates
        progress = SyncRunProgress(types: types)
        // This run takes over any lock-stopped type it covers.
        stoppedByLock.removeAll { types.contains($0) }
        let lease = backgroundTime.begin("sync-now") { [weak self] in
            self?.run?.cancel()
        }
        lease.report(SyncRunProgress(types: types).backgroundProgress)
        let task = Task {
            // Once cancelled (out of background time), start nothing more;
            // while the phone is locked, nothing more either (WP-89). Each
            // started type reports whether the lock stopped it: `.cancelled`
            // while Apple Health is sealed -- not every `.cancelled` (a wipe,
            // or a joined background run iOS expired, also stop a type).
            let stoppedByTheLock = await SyncSchedule.run(types, shouldStart: { @MainActor in
                !Task.isCancelled && gates.healthReadable()
            }, didStart: { @MainActor type in
                self.update(generation, lease) { $0.start(type) }
            }, didFinish: { @MainActor type in
                self.update(generation, lease) { $0.finish(type) }
            }, work: { type in
                let status = await syncType(type) { @MainActor report in
                    self.update(generation, lease) { $0.report(report, for: type) }
                }
                return await MainActor.run { status == .cancelled && !gates.healthReadable() }
            })
            // Cut short by iOS (or the user, in the banner): nothing is
            // kept for the lock -- the run was stopped, not paused.
            if !Task.isCancelled {
                stoppedByLock += Self.leftForTheLock(types: types, stoppedByTheLock: stoppedByTheLock)
            }
            progress = nil
            isRunning = false
            run = nil
            // A request made during this run (a Health grant) starts now,
            // through the gates again; one made before it is covered by it.
            // If iOS cut this run short, nothing more may start: the
            // request waits for the app to come back. The follow-up begins
            // its background time before this run's ends.
            if let requested = requestedDuring, !Task.isCancelled {
                if generation > requested {
                    requestedDuring = nil
                } else {
                    startManualSync(whileRunning: .skip)
                }
            }
            // WP-89 review F1: the phone may have unlocked, and the app come
            // back, while this run's last types finished -- the activation's
            // own resume found it still running -- so what the lock held
            // back starts now. Not after a cut-short run, not when the
            // grant's follow-up just began (it covers every type), and not
            // in the background (N1: `resumeRequestedSync`'s gates).
            if !Task.isCancelled {
                resumeRequestedSync()
            }
            lease.end()
        }
        run = task
        return task
    }

    /// Applies `change` to the run's progress and shows the result in the
    /// background banner -- only while `generation` is the run under way.
    private func update(_ generation: Int, _ lease: BackgroundLease, _ change: (inout SyncRunProgress) -> Void) {
        guard generation == runGeneration, var current = progress else { return }
        change(&current)
        progress = current
        lease.report(current.backgroundProgress)
    }

    /// The types an uncancelled run left for the lock: the ones that never
    /// started (the only other reason a type isn't started is cancellation)
    /// and the ones the lock stopped. `stoppedByTheLock` holds one flag per
    /// started type, in `types` order.
    static func leftForTheLock(types: [GoogleDataType], stoppedByTheLock: [Bool]) -> [GoogleDataType] {
        let started = types.prefix(stoppedByTheLock.count)
        let stopped = zip(started, stoppedByTheLock).filter(\.1).map(\.0)
        return stopped + types.dropFirst(stoppedByTheLock.count)
    }
}

extension ForegroundSync {
    /// What a Sync Now request does when a run is already under way.
    enum WhileRunning {
        /// Nothing: the Data tab's button -- the run in flight is what it
        /// asked for, and a second tap must not start another (WP-53).
        case skip
        /// Run once the current run ends: a Health grant, which a run that
        /// started before it can't reflect -- a type it lifted would keep
        /// its `SyncStatus.needsPermissionLabel` row until the next wake.
        case runAfter
    }

    /// Sync Now: every syncable type minus disabled
    /// (`SyncPreferences.manualSyncTypes()`). Does nothing (nil) while a
    /// wipe is latched (relaunch pending: `SyncEngine.sync` would only
    /// return stopped) or when Google was skipped at onboarding (no
    /// credentials: every type would only mint an `.unauthorized` row).
    /// THE entry every Sync Now trigger uses -- the Data tab's button and
    /// the Health grants (launch, Settings) -- so their gates can't drift
    /// apart. A queued request re-enters here when it starts, so the gates
    /// and types are read then, not when it was queued.
    @discardableResult
    func startManualSync(whileRunning: WhileRunning) -> Task<Void, Never>? {
        guard !gates.wipeLatched(), !gates.googleSkipped() else { return nil }
        switch whileRunning {
        case .skip: break
        // Owed until a run later than the current (or last) one finishes
        // without iOS cutting it short -- the one this starts, if idle.
        case .runAfter: requestedDuring = runGeneration
        }
        guard isRunning else { return start(types: gates.types()) }
        return nil
    }

    /// WP-123: the app opened -- runs Sync Now when `SyncOnOpen` says one
    /// is due. Through `startManualSync`, so the same gates and types apply,
    /// and a run already under way (a resumed one, the Data tab's) is left
    /// alone rather than doubled.
    @discardableResult
    func syncOnOpen(onboarded: Bool, newestSync: Date?, now: Date = Date()) -> Task<Void, Never>? {
        guard SyncOnOpen.isDue(onboarded: onboarded, newestSync: newestSync, now: now) else { return nil }
        return startManualSync(whileRunning: .skip)
    }

    /// Starts what a run left waiting: a request a cut-short run couldn't
    /// serve (iOS ran out of background time before it could start), or
    /// the types the phone's lock held back (WP-89) -- those only while the
    /// app is on screen. Called when the app becomes active, when the phone
    /// unlocks, and when a run ends; does nothing when none is waiting, or
    /// while a run is under way (that run clears the request or starts its
    /// follow-up, and keeps what the lock holds back again).
    @discardableResult
    func resumeRequestedSync() -> Task<Void, Never>? {
        guard !isRunning else { return nil }
        // A full pass covers every lock-stopped type too.
        if rerunRequested { return startManualSync(whileRunning: .runAfter) }
        // Still locked: starting would only leave them again. In the
        // background: the run couldn't hold on long enough (N1).
        guard !stoppedByLock.isEmpty, gates.healthReadable(), gates.appActive(),
              !gates.wipeLatched(), !gates.googleSkipped() else { return nil }
        // Through the gates' types, so one turned off since is left out.
        let types = gates.types().filter(stoppedByLock.contains)
        stoppedByLock = []
        guard !types.isEmpty else { return nil }
        return start(types: types)
    }
}

/// WP-123: when opening the app starts a Google sync on its own. The owner
/// asked for it with no setting: background refresh runs when iOS allows,
/// so opening the app after a while could show old numbers until Sync Now.
enum SyncOnOpen {
    /// How old the last sync may be before opening the app syncs again.
    static let staleAfter: TimeInterval = 30 * 60

    /// Due once onboarding has finished (before that, Google may not be
    /// connected and onboarding runs the first sync itself) and the last
    /// sync is more than `staleAfter` old, or there has been none. A last
    /// sync in the future (the clock moved back) is not stale.
    static func isDue(onboarded: Bool, newestSync: Date?, now: Date) -> Bool {
        guard onboarded else { return false }
        guard let newestSync else { return true }
        return now.timeIntervalSince(newestSync) > staleAfter
    }
}
