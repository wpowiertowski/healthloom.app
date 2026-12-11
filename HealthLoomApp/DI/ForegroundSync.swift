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

import CoreModel
import Observation
import SyncKit

/// What a manual sync checks before it starts: a latched wipe, a skipped
/// Google connection, and the types to sync. Read each time a run starts
/// -- a queued run included -- so a wipe begun or a type turned off while
/// it waited is honoured. The live flags in production; tests pass their
/// own.
struct ManualSyncGates {
    let wipeLatched: @MainActor () -> Bool
    let googleSkipped: @MainActor () -> Bool
    let types: @MainActor () -> [GoogleDataType]

    static var live: ManualSyncGates {
        ManualSyncGates(
            wipeLatched: { WipeQuiesce.isLatched },
            googleSkipped: { GoogleConnectionSetting().isSkipped },
            types: { SyncPreferences.manualSyncTypes() }
        )
    }
}

@Observable
@MainActor
final class ForegroundSync {
    /// The types syncing right now, in the order they started (WP-63: a
    /// few run at once); empty when idle.
    private(set) var inFlight: [GoogleDataType] = []
    private(set) var isRunning = false

    /// Syncs one type. The engine in production; tests pass a recorder.
    @ObservationIgnored private let syncType: @MainActor (GoogleDataType) async -> Void
    /// The background-time assertion. UIKit in production; tests record.
    @ObservationIgnored private let backgroundTime: BackgroundTime
    @ObservationIgnored private let gates: ManualSyncGates
    @ObservationIgnored private var run: Task<Void, Never>?
    /// A `.runAfter` request arrived while a run was under way. Cleared by
    /// the next run to start, which syncs every enabled type and so covers
    /// it; kept if iOS cuts the current run short (`resumeRequestedSync`).
    @ObservationIgnored private(set) var rerunRequested = false

    init(engine: SyncEngine) {
        self.syncType = { type in _ = await engine.sync(type: type) }
        self.backgroundTime = .system
        self.gates = .live
    }

    init(
        backgroundTime: BackgroundTime,
        gates: ManualSyncGates = .live,
        syncType: @escaping @MainActor (GoogleDataType) async -> Void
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
        rerunRequested = false
        let syncType = syncType
        let endBackgroundTime = backgroundTime.begin("sync-now") { [weak self] in
            self?.run?.cancel()
        }
        let task = Task {
            // Once cancelled (out of background time), start nothing more.
            _ = await SyncSchedule.run(types, shouldStart: {
                !Task.isCancelled
            }, didStart: { @MainActor type in
                self.inFlight.append(type)
            }, didFinish: { @MainActor type in
                self.inFlight.removeAll { $0 == type }
            }, work: { type in
                await syncType(type)
            })
            inFlight = []
            isRunning = false
            run = nil
            endBackgroundTime()
            // A request queued while this ran (a Health grant) starts now,
            // through the gates again. If iOS cut this run short, nothing
            // more may start: the request waits for the app to come back.
            if rerunRequested, !Task.isCancelled {
                rerunRequested = false
                startManualSync(whileRunning: .skip)
            }
        }
        run = task
        return task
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
        guard isRunning else { return start(types: gates.types()) }
        switch whileRunning {
        case .skip: break
        case .runAfter: rerunRequested = true
        }
        return nil
    }

    /// Starts a request a cut-short run left waiting (iOS ran out of
    /// background time before it could start). Called when the app becomes
    /// active; does nothing when none is waiting.
    @discardableResult
    func resumeRequestedSync() -> Task<Void, Never>? {
        guard rerunRequested else { return nil }
        return startManualSync(whileRunning: .runAfter)
    }
}
