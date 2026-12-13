// CloudSyncEngine.swift
//
// iCloud sync, CloudKit PRIVATE database only (owner scope lock): the
// user's own iCloud; no app server ever sees this data. Syncs app-owned
// data ONLY — settings and insight preferences. HealthKit-sourced values
// never cross (see CloudSyncPayload.swift's invariant), and since WP-91
// neither do coach chats: assistant replies quote Apple Health values,
// and health data must not be stored in iCloud (Guideline 5.1.3(ii)).
// Every sync deletes the `CoachTurn` records earlier builds uploaded.
//
// Conflict model: a seen-watermark plus a three-way merge. Each singleton
// tracks the newest server `updatedAt` it has ever observed; a push goes
// out when the server is NOT newer than last seen, and a pull applies
// only server state newer than last applied. When the server IS newer,
// the push phase merges against the content both sides last agreed on
// (`SingletonMerge`, WP-59): fields only this device changed survive and
// are pushed, everything else takes the server's, and disabled types
// merge per type. Only a field both devices changed goes to the server --
// the documented convergence tradeoff, pinned by test, now limited to a
// true same-field conflict. No clocks decide a winner, so skew can't.
// (Before WP-59 the whole local edit lost, even a newer one on a
// different field.)
// Every loss direction is tested: server-newer overwrites local,
// local-newer overwrites server, equal content skips the write,
// newer-schema/malformed records are skipped without touching local.
//
// Offline: a persisted retry flag holds push intent when the account
// is undetermined or the network fails; it clears on the next
// successful sync. There is deliberately NO op queue (round-10 item
// 10): `syncNow` always runs the full push+pull, so queued ops could
// never gate work — the old `[CloudOutboxOp]` list was count theater
// (always 0-or-2) around a Bool. Local state is always the source of
// truth, so a failed sync loses nothing — the status surface says so
// honestly.
//
// Account mapping: no account / restricted → `.localOnly`, SILENT (the
// user did nothing wrong); undetermined (transient daemon state) →
// flag silently and retry later; anything else that fails → surfaced
// `.failed` message + retry flag (retryable) or surface-only
// (structural).

import CloudKit
import CoreModel
import SyncKit
import Foundation
import Observation
import OSLog
import SwiftData

/// Container this feature uses. Must ALSO be ticked on the App ID in the
/// portal (human step) — without the tick the account can still report
/// `.available` while every call fails, surfacing a container-unavailable
/// error (NOT silent local-only: silent is reserved for no-account, where
/// the user did nothing wrong).
nonisolated enum CloudSyncContainer {
    static let identifier = "iCloud.app.healthloom"
}

nonisolated enum CloudAccountState: Sendable, Equatable {
    case available
    case noAccount
    case undetermined
}

/// Seam for tests: the engine never touches `CKContainer`/`CKDatabase`
/// directly. Typed throws keep CloudKit out of the engine's vocabulary —
/// the live adapter maps `CKError`, the stub throws `CloudSyncError`.
/// One page of turn records: materialized records plus the opaque
/// cursor for the next page (`nil` = exhausted). `Sendable` so the
/// engine's cursor loop can hold it across awaits.
nonisolated struct CloudTurnPage: Sendable {
    var records: [CKRecord]
    var nextCursor: Data?
}

nonisolated protocol CloudDatabase: Sendable {
    nonisolated    func accountState() async -> CloudAccountState
    nonisolated    func fetchRecord(recordName: String) async throws(CloudSyncError) -> CKRecord?
    nonisolated    func saveRecord(_ record: CKRecord) async throws(CloudSyncError) -> CKRecord
    /// One page of turn records (round-6 item 4): the engine follows
    /// `nextCursor` until nil. `cursor` is an opaque token minted by a
    /// previous page (`nil` = first page) — Live archives the real
    /// `CKQueryCursor` (`NSSecureCoding`) into it; the stub uses page
    /// indexes. Never persisted: a token is valid only within the walk
    /// that minted it.
    nonisolated    func turnPage(cursor: Data?) async throws(CloudSyncError) -> CloudTurnPage
    /// Deletes one record by name; missing is success (idempotent —
    /// the wipe deletes by enumerated names, and a concurrent device
    /// may have removed one first).
    nonisolated    func deleteRecord(recordName: String) async throws(CloudSyncError)
}

nonisolated struct LiveCloudDatabase: CloudDatabase {
    private var database: CKDatabase {
        CKContainer(identifier: CloudSyncContainer.identifier).privateCloudDatabase
    }

    func accountState() async -> CloudAccountState {
        let status: CKAccountStatus
        do {
            status = try await CKContainer(identifier: CloudSyncContainer.identifier).accountStatus()
        } catch {
            return .undetermined
        }
        switch status {
        case CKAccountStatus.available: return .available
        case CKAccountStatus.noAccount, CKAccountStatus.restricted: return .noAccount
        // Both transient: queue silently, retry on a later sync.
        case CKAccountStatus.couldNotDetermine, CKAccountStatus.temporarilyUnavailable: return .undetermined
        @unknown default: return .undetermined
        }
    }

    func fetchRecord(recordName: String) async throws(CloudSyncError) -> CKRecord? {
        do {
            return try await database.record(for: CKRecord.ID(recordName: recordName))
        } catch {
            if (error as? CKError)?.code == .unknownItem {
                return nil
            }
            throw mapError(error)
        }
    }

    func saveRecord(_ record: CKRecord) async throws(CloudSyncError) -> CKRecord {
        do {
            return try await database.save(record)
        } catch {
            throw mapError(error)
        }
    }

    func turnPage(cursor: Data?) async throws(CloudSyncError) -> CloudTurnPage {
        // Page size bounds one round trip, not the walk: the engine
        // follows `nextCursor` until nil (round-6 item 4), so any
        // finite size is correct — 200 keeps single pages small
        // without chattering on large transcripts.
        // WP-91: pages exist only to delete, so they carry record IDs
        // and no fields -- no chat text comes back down from iCloud.
        let pageSize = 200
        let noFields: [CKRecord.FieldKey] = []
        let matches: [(CKRecord.ID, Result<CKRecord, Error>)]
        let queryCursor: CKQueryOperation.Cursor?
        do {
            if let cursor {
                // Round-8 item 4: a nil-unarchive FAILS LOUDLY (see
                // `CloudTurnCursorCodec`) — the old fall-through
                // restarted from a fresh query, fetching page 1 up to
                // 100× (20k duplicate work) while pages 2..n were never
                // reached; under `deleteAllCloudData` turns past 200
                // were never deleted while the ledger reported success.
                let resumed = try CloudTurnCursorCodec.decode(cursor)
                (matches, queryCursor) = try await database.records(continuingMatchFrom: resumed, desiredKeys: noFields, resultsLimit: pageSize)
            } else {
                let query = CKQuery(recordType: CloudRecordType.coachTurn, predicate: NSPredicate(value: true))
                (matches, queryCursor) = try await database.records(matching: query, desiredKeys: noFields, resultsLimit: pageSize)
            }
        } catch let syncError as CloudSyncError {
            throw syncError // our own loud failures keep their message
        } catch {
            throw mapError(error)
        }
        // Strict, not compactMap: a silently dropped turn is data loss by
        // another name — surface it instead. A `for` loop, not
        // `matches.map`, because legacy `rethrows` erases the closure's
        // typed error to `any Error`.
        var records: [CKRecord] = []
        records.reserveCapacity(matches.count)
        for (_, result) in matches {
            switch result {
            case .success(let record): records.append(record)
            case .failure(let error): throw mapError(error)
            }
        }
        let nextCursor: Data?
        do {
            nextCursor = try queryCursor.map(CloudTurnCursorCodec.encode)
        } catch {
            // A cursor that cannot round-trip must fail LOUDLY, never
            // restart the walk from scratch (which would re-pull and
            // re-process every page already consumed — and, worse, look
            // exactly like success).
            throw CloudSyncError.failed(CloudSyncCopy.cursorUnencodable)
        }
        return CloudTurnPage(records: records, nextCursor: nextCursor)
    }

    func deleteRecord(recordName: String) async throws(CloudSyncError) {
        do {
            try await database.deleteRecord(withID: CKRecord.ID(recordName: recordName))
        } catch {
            // Missing is success (idempotent wipe — see the protocol).
            if (error as? CKError)?.code == .unknownItem { return }
            throw mapError(error)
        }
    }

    /// CloudKit's own descriptions never reach the screen: they name record
    /// IDs and zone owners ("Error saving record <CKRecordID: 0x7a3…>;
    /// recordName=app-settings, zoneID=_defaultZone:__defaultOwner__>" --
    /// what TestFlight showed before WP-47). They go to the unified log;
    /// the user gets `CloudSyncCopy`, which keeps the code for diagnosis.
    private func mapError(_ error: Error) -> CloudSyncError {
        guard let ck = error as? CKError else {
            CloudSyncLog.logger.error("iCloud sync failed: \(error.localizedDescription, privacy: .private)")
            return .failed(CloudSyncCopy.unexpected)
        }
        CloudSyncLog.logger.error(
            "CloudKit error \(ck.code.rawValue, privacy: .public): \(ck.localizedDescription, privacy: .private)"
        )
        return CloudSyncCopy.error(for: ck.code)
    }
}

/// Where the live adapter's raw CloudKit errors go. The description is
/// `.private` (visible to a developer attached to the device, redacted in
/// shared logs) because it can carry record names; the code is public.
nonisolated enum CloudSyncLog {
    static let logger = Logger(subsystem: "app.healthloom", category: "cloudsync")
}

/// iCloud sync copy, one definition each (tests assert which one, never
/// the text). Every failure the user sees says their data is safe, because
/// it is: the local store is the source of truth.
nonisolated enum CloudSyncCopy {
    static let dataSafe = "Your data is safe on this device."
    static let unexpected = "iCloud sync failed unexpectedly."

    static func unavailable(code: Int) -> String {
        "iCloud account or container unavailable (\(Self.code(code)))."
    }

    /// Everything CloudKit refuses that isn't account or network -- among
    /// them "Cannot create new type … in production schema" before the
    /// schema is deployed (CloudKit/README.md).
    static func rejected(code: Int) -> String {
        "iCloud didn't accept the sync (\(Self.code(code)))."
    }

    /// A retryable failure. Cause-neutral (WP-101, stack review R2): the
    /// coach-chat purge retries too, and it isn't "unreachable".
    static func retrying(_ detail: String) -> String {
        "iCloud sync didn't finish — will retry (\(detail)). \(dataSafe)"
    }

    /// WP-91's purge of coach chats earlier builds uploaded, cut short. It
    /// runs on every sync, so these reach Settings' status; both retry.
    static let chatPurgeCancelled = "clearing old coach chats was interrupted"
    static let chatPurgeUnsettled = "iCloud kept listing more old coach chats to clear"

    /// A CloudKit error code as every message names it.
    static func code(_ code: Int) -> String {
        "CloudKit error \(code)"
    }

    /// A retry detail that names the cause when it is the connection
    /// (WP-103): "iCloud unreachable" used to say so for every failure.
    static func noConnection(code: Int) -> String {
        "no connection, \(Self.code(code))"
    }

    /// The purge's page cursor failing to round-trip (a sentence: the
    /// wipe's step list appends its advice after it).
    static let cursorUndecodable = "The iCloud page cursor couldn't be read."
    static let cursorUnencodable = "The iCloud page cursor couldn't be saved."

    /// Structural failures (retrying can't help).
    static let unexpectedData = "iCloud sync encountered unexpected data. Local data is unaffected."

    /// What every wipe failure tells the user to do: the wipe isn't
    /// retried for them.
    static let runWipeAgain = "Run the wipe again."
    /// A wipe that found a sync running (the engine's own status uses it
    /// too, defensively).
    static let wipeCollided = "Wipe collided with an in-flight sync. \(runWipeAgain)"

    /// A sync error as the wipe's iCloud step shows it (WP-103): the cause
    /// in plain words and what to do. The wipe isn't retried for the user,
    /// so it never says "will retry"; it never shows the error's enum
    /// form either (the step ledger used to read `retryable("CloudKit
    /// error 3")`).
    static func wipeStepDetail(for error: CloudSyncError) -> String {
        switch error {
        case .noAccount:
            // Also a Screen Time or MDM restriction (`accountState` maps
            // `.restricted` here too), so it doesn't claim "signed out".
            "iCloud isn't available to HealthLoom, so its data couldn't be deleted. Sign in to iCloud (or lift the restriction), then \(runWipeAgain.lowercased())"
        case .retryable(let detail):
            "iCloud didn't finish (\(detail)). \(runWipeAgain)"
        case .failed(let message):
            "\(message) \(runWipeAgain)"
        case .rejectedFields, .unknownRecordType, .newerSchema, .missingField:
            "iCloud returned unexpected data. \(runWipeAgain)"
        case .wipeBlockedBySync:
            wipeCollided
        }
    }

    static func surfaced(_ message: String) -> String {
        "\(message) \(dataSafe)"
    }

    /// Pure classification of a CloudKit code, so it's testable without
    /// CloudKit. Account and permission problems name the cause; transient
    /// ones retry; the rest are surfaced with their code.
    static func error(for code: CKError.Code) -> CloudSyncError {
        switch code {
        case .notAuthenticated, .permissionFailure:
            // Includes the portal-tick-missing case (container unknown to
            // the account).
            return .failed(unavailable(code: code.rawValue))
        case .networkFailure, .networkUnavailable:
            return .retryable(noConnection(code: code.rawValue))
        case .serviceUnavailable, .requestRateLimited, .zoneBusy, .operationCancelled:
            return .retryable(Self.code(code.rawValue))
        default:
            return .failed(rejected(code: code.rawValue))
        }
    }
}

/// The synced local state, minus the `updatedAt` stamps a snapshot takes
/// at read time: two reads of unchanged state compare equal.
nonisolated enum CloudSyncFingerprint {
    struct Preferences: Equatable, Sendable {
        var disabledTypeRawValues: [String]
        var preferAppleWatch: Bool
        var morningInsightsEnabled: Bool
        var lockScreenDetails: Bool
        var insightsViaCloud: Bool
        var lastRun: Date?
    }
}

/// What Settings shows. `pending` is 0 or 1 (a retry is owed, not
/// an op count — see the retry-flag note above); `failed` carries the
/// surfaced message. Local data is never at risk in any of these states
/// — the local store itself holds everything.
nonisolated enum CloudSyncStatus: Equatable, Sendable {
    case localOnly
    case syncing
    case synced(at: Date?, pending: Int)
    case failed(message: String)
}

extension Notification.Name {
    /// Posted (main actor) after a pull applies server state to local
    /// defaults — SettingsView's instances reload from the same keys.
    static let cloudSyncDidApply = Notification.Name("com.healthloom.cloudsync.didApply")
}

@MainActor
@Observable
final class CloudSyncEngine {
    private static let lastSyncKey = "com.healthloom.cloudsync.lastSync"
    private static let outboxKey = "com.healthloom.cloudsync.outbox"
    private static let appliedSettingsKey = "com.healthloom.cloudsync.appliedSettingsAt"
    private static let appliedPrefsKey = "com.healthloom.cloudsync.appliedPrefsAt"
    private static let seenSettingsKey = "com.healthloom.cloudsync.seenSettingsAt"
    private static let seenPrefsKey = "com.healthloom.cloudsync.seenPrefsAt"
    private static let settingsBaselineKey = "com.healthloom.cloudsync.settingsBaseline"
    private static let prefsBaselineKey = "com.healthloom.cloudsync.prefsBaseline"

    private let defaults: UserDefaults
    private let database: any CloudDatabase
    private let now: () -> Date

    /// Owner instances on the SHARED defaults — reads compose snapshots,
    /// pull-applies write through these same instances (so `didSet`
    /// persistence runs), and SettingsView's own instances reload from
    /// the keys on `.cloudSyncDidApply`.
    private let syncPreferences: SyncPreferences
    private let insightPrefs: InsightPreferences

    var status: CloudSyncStatus = .synced(at: nil, pending: 0)

    /// Retry intent, for tests (structural failures must NOT flag;
    /// retryable ones must). 0 or 1 — the old op count is gone with the
    /// op queue (round-10 item 10). Status already surfaces it to users.
    var pendingOutboxCount: Int { retryPending ? 1 : 0 }

    /// Quiesce probe (round-10 item 1): when a wipe has latched, EVERY
    /// trigger no-ops until relaunch (writes would resurrect cleared
    /// records/markers or go through the unlinked store handle).
    /// Injected (production reads `WipeQuiesce.isLatched`) so tests
    /// script it without touching the process-wide latch.
    private let isQuiesced: () -> Bool

    // MARK: WP-49: sync soon after a local change

    /// How long a local change waits before it syncs. Rapid edits (a run
    /// of toggles) coalesce into one sync; each new change restarts it.
    nonisolated static let changeDebounce: Duration = .seconds(5)

    /// Minimum gap between foreground-activation syncs. Only the iCloud
    /// sync sits behind this gate, and a sync with nothing to push is two
    /// record fetches plus the turn query, so a minute is cheap. It used
    /// to share the 15-minute background-planner interval, which left a
    /// change made on another device invisible here for up to 15 minutes.
    nonisolated static let foregroundMinInterval: TimeInterval = 60

    /// The sleeper seam (AGENTS.md §2: clock and sleeper are I/O
    /// boundaries), so tests drive the debounce without waiting.
    private let sleep: @Sendable (Duration) async throws -> Void
    private let debounce: Duration
    private var debounceTask: Task<Void, Never>?
    /// A change arrived while a sync was running. That sync may already
    /// have read the old state, so one more runs after it.
    private var resyncRequested = false
    /// What the last completed sync saw locally, per part. A change is
    /// only real when the current fingerprint differs from this.
    private var syncedPrefsFingerprint: CloudSyncFingerprint.Preferences?

    init(
        defaults: UserDefaults = .standard,
        database: any CloudDatabase,
        now: @escaping () -> Date = Date.init,
        isQuiesced: @escaping () -> Bool = { false },
        debounce: Duration = CloudSyncEngine.changeDebounce,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        self.database = database
        self.now = now
        self.syncPreferences = SyncPreferences(defaults: defaults)
        self.insightPrefs = InsightPreferences(defaults: defaults)
        self.isQuiesced = isQuiesced
        self.debounce = debounce
        self.sleep = sleep
        let pending = retryPending ? 1 : 0
        if pending > 0 {
            self.status = .synced(at: lastSync, pending: pending)
        } else if let last = lastSync {
            self.status = .synced(at: last, pending: 0)
        }
    }

    /// Full push + pull. Safe to call whenever (launch, Sync Now): the
    /// account gate runs first, and re-entrancy is a no-op.
    func syncNow() async {
        // Round-10 item 1: quiesced (wipe latched, relaunch pending) —
        // return before even claiming. A post-wipe sync would re-push
        // empty state, rewrite cleared markers, and read through the
        // unlinked store handle; the UI asks for relaunch instead.
        guard !isQuiesced() else { return }
        // Round-4-sync item 3: claim BEFORE the first await — guard and
        // claim are suspension-free on this actor, so no second caller
        // can slip between them. The old shape guarded, then awaited
        // `accountState`, then claimed: concurrent callers both passed
        // the guard and ran full duplicate push/pulls (AGENTS.md §2's
        // named TOCTOU shape).
        guard status != .syncing else { return }
        status = .syncing
        // WP-49: every path out of a sync this call claimed — success,
        // failure, no account, undetermined — records the baseline and
        // honours a change that arrived meanwhile.
        defer { finishSync() }
        switch await database.accountState() {
        case .noAccount:
            status = .localOnly
            return
        case .undetermined:
            retryPending = true
            refreshStatus()
            return
        case .available:
            break
        }
        // Round-6 item 6: the owner instances are built once in `init`
        // but Settings writes through its OWN instances — re-read live
        // before every sync or post-launch toggles stay invisible to
        // push until cold launch (and lose LWW races against a second
        // device that did push). Defaults stay the single source;
        // instances are views (same F1 posture as the insight runner).
        syncPreferences.reload()
        insightPrefs.reload()
        do {
            try await pushSingletons()
            try await pullSingletons()
            // WP-91: coach turns no longer sync; clear any in iCloud.
            _ = try await deleteServerTurns()
            retryPending = false
            lastSync = now()
            status = .synced(at: lastSync, pending: 0)
        } catch {
            // Every callee throws CloudSyncError, so `error` already is
            // one — no cast (the compiler proves it).
            handle(error)
        }
    }

    /// The baseline is what this sync left behind locally — including
    /// anything it just pulled — so the pull's own writes don't read as a
    /// new local change afterwards.
    private func finishSync() {
        syncedPrefsFingerprint = preferencesFingerprint()
        if resyncRequested {
            resyncRequested = false
            requestSync()
        }
    }

    // MARK: - WP-49: change-triggered sync

    /// Asks for a sync soon: after `debounce` with no further request.
    /// Called by `CloudSyncChangeMonitor` when app-owned data changed.
    /// Safe to call at any rate; each call restarts the wait.
    func requestSync() {
        guard !isQuiesced() else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self, sleep, debounce] in
            do {
                try await sleep(debounce)
            } catch {
                return // cancelled by a newer request or a flush
            }
            await self?.runRequestedSync()
        }
    }

    /// True while a change is waiting out its debounce.
    var hasPendingSync: Bool { debounceTask != nil }

    /// Runs a waiting sync now instead of after the debounce. The app
    /// calls this on entering the background, where a pending timer might
    /// never fire.
    func flushPendingSync() async {
        guard let task = debounceTask else { return }
        task.cancel()
        debounceTask = nil
        await syncNow()
    }

    private func runRequestedSync() async {
        debounceTask = nil
        guard status != .syncing else {
            resyncRequested = true
            return
        }
        await syncNow()
    }

    /// Preferences changed in `UserDefaults`. Cheap first: only the
    /// defaults-backed fields are read (no store fetch), and nothing is
    /// requested unless they differ from what the last sync saw — the
    /// engine's own watermark writes land in `UserDefaults` too.
    func noteLocalPreferencesChange() {
        guard !isQuiesced() else { return }
        let current = preferencesFingerprint()
        guard current != syncedPrefsFingerprint else { return }
        if status == .syncing {
            resyncRequested = true
            return
        }
        syncedPrefsFingerprint = current
        requestSync()
    }

    private func preferencesFingerprint() -> CloudSyncFingerprint.Preferences {
        syncPreferences.reload()
        insightPrefs.reload()
        let settings = readSettings()
        let prefs = readPrefs()
        return CloudSyncFingerprint.Preferences(
            disabledTypeRawValues: settings.disabledTypeRawValues,
            preferAppleWatch: settings.preferAppleWatch,
            morningInsightsEnabled: prefs.morningInsightsEnabled,
            lockScreenDetails: prefs.lockScreenDetails,
            insightsViaCloud: prefs.insightsViaCloud,
            lastRun: prefs.lastRun
        )
    }

    // MARK: - Push

    private func pushSingletons() async throws(CloudSyncError) {
        let settings = readSettings()
        let serverSettings = try await database.fetchRecord(recordName: CloudRecordType.settingsRecordName)
        let settingsDecision = Self.settingsPushDecision(server: serverSettings, snapshot: settings, previouslySeen: seenSettingsAt, serverOrderDate: serverSettings?.modificationDate)
        seenSettingsAt = settingsDecision.newSeen
        // WP-59: the server changed since we last saw it -- keep this
        // device's own edits instead of letting the pull discard them.
        var settingsToPush: SyncSettingsSnapshot? = settingsDecision.push ? settings : nil
        if !settingsDecision.push,
           let merged = Self.mergedSettings(server: serverSettings, local: settings, base: settingsBaseline, now: now())
        {
            applySettings(merged)
            settingsToPush = merged
        } else if !settingsDecision.push, let serverSettings,
                  let serverSnap = try? CloudRecordDecoder.settings(from: serverSettings),
                  SingletonMerge.sameContent(serverSnap, settings)
        {
            settingsBaseline = settings
        }
        if let settings = settingsToPush {
            let saved: CKRecord
            if let server = serverSettings {
                // Round-4-sync item 2: mutate the FETCHED record — it
                // carries the server change token. A fresh tagless build
                // saved over an existing record fails
                // serverRecordChanged, which the classifier treats as
                // non-retryable: every post-first push would fail
                // forever and settings/prefs would never sync again.
                try CloudRecordBuilder.update(server, with: settings)
                saved = try await database.saveRecord(server)
            } else {
                saved = try await database.saveRecord(try CloudRecordBuilder.record(for: settings))
            }
            // Round-8 item 6 (third-party r9: server-truth ordering): advance past
            // OUR OWN write — without this the next sync misreads our just-pushed
            // record as foreign-newer (server date vs epoch seen) and suppresses
            // the user's intervening local change one sync late (an
            // LWW race a second device always wins). The watermark takes the
            // SAVED record's server `modificationDate` when CloudKit provides one
            // (Live always does) and falls back to our own `updatedAt` only for
            // fabricated/stub records that carry no server metadata — so a
            // fast-clock device can never poison the watermark with a future-dated
            // local `now()` (third-party r9 clock-skew fix).
            seenSettingsAt = max(seenSettingsAt, saved.modificationDate ?? settings.updatedAt)
            settingsBaseline = settings
        }
        let localPrefs = readPrefs()
        let serverPrefs = try await database.fetchRecord(recordName: CloudRecordType.insightPrefsRecordName)
        let prefsDecision = Self.prefsPushDecision(server: serverPrefs, snapshot: localPrefs, previouslySeen: seenPrefsAt, serverOrderDate: serverPrefs?.modificationDate)
        seenPrefsAt = prefsDecision.newSeen
        var prefsToPush: InsightPrefsSnapshot? = prefsDecision.push ? localPrefs : nil
        if !prefsDecision.push,
           let merged = Self.mergedPrefs(server: serverPrefs, local: localPrefs, base: prefsBaseline, now: now())
        {
            applyPrefs(merged)
            prefsToPush = merged
        } else if !prefsDecision.push, let serverPrefs,
                  let serverSnap = try? CloudRecordDecoder.prefs(from: serverPrefs),
                  SingletonMerge.sameContent(serverSnap, localPrefs)
        {
            prefsBaseline = localPrefs
        }
        if let prefs = prefsToPush {
            let saved: CKRecord
            if let server = serverPrefs {
                try CloudRecordBuilder.update(server, with: prefs)
                saved = try await database.saveRecord(server)
            } else {
                saved = try await database.saveRecord(try CloudRecordBuilder.record(for: prefs))
            }
            seenPrefsAt = max(seenPrefsAt, saved.modificationDate ?? prefs.updatedAt)
            prefsBaseline = prefs
        }
    }

    /// What to push when the server moved on since we last saw it but this
    /// device still holds edits the server lacks (WP-59): the three-way
    /// merge against the last agreed content, stamped `now`. Nil means
    /// nothing of ours to keep -- no baseline yet, a newer-schema or
    /// malformed record, or the merge equals the server (the pull applies
    /// it). Without this a toggle made on a device that synced after
    /// another device's push was silently reverted by the pull.
    nonisolated static func mergedSettings(server: CKRecord?, local: SyncSettingsSnapshot, base: SyncSettingsSnapshot?, now: Date) -> SyncSettingsSnapshot? {
        guard let server, let base, let serverSnap = try? CloudRecordDecoder.settings(from: server) else { return nil }
        var merged = SingletonMerge.settings(base: base, local: local, server: serverSnap)
        guard !SingletonMerge.sameContent(merged, serverSnap) else { return nil }
        merged.updatedAt = now
        return merged
    }

    nonisolated static func mergedPrefs(server: CKRecord?, local: InsightPrefsSnapshot, base: InsightPrefsSnapshot?, now: Date) -> InsightPrefsSnapshot? {
        guard let server, let base, let serverSnap = try? CloudRecordDecoder.prefs(from: server) else { return nil }
        var merged = SingletonMerge.prefs(base: base, local: local, server: serverSnap)
        guard !SingletonMerge.sameContent(merged, serverSnap) else { return nil }
        merged.updatedAt = now
        return merged
    }

    /// Push unless the server holds state newer than we have ever seen
    /// (the pull phase owns that direction) or EQUAL content (saves a
    /// write on every clean sync; makes "no redundant saves" testable).
    /// Malformed server records are overwritten, never preserved.
    /// Pure decisions (round-4-sync item 12): each singleton owns its
    /// fetch + watermark — the old shared `recordName`-parameterized
    /// predicate hardcoded the SETTINGS watermark, so calling it with
    /// the prefs name would have suppressed settings pushes. There is
    /// no shared predicate left to miscall. Neither mutates state: they
    /// return the decision AND the advanced watermark; the caller
    /// assigns (a predicate with side effects is untestable).
    struct SingletonPushDecision: Equatable {
        var push: Bool
        var newSeen: Date
    }

    /// Server ordering date for LWW (third-party r9 clock-skew fix): CloudKit's
    /// server-stamped `modificationDate` when available (Live records always carry
    /// it), else the explicit test override, else the client-written `updatedAt`
    /// field. Ordering on client clocks alone lets a fast-clock device poison the
    /// seen watermark with a future `now()` and suppress every genuinely newer
    /// record from the other device; ordering on server truth is skew-immune.
    /// Tests drive the skew dimension through `serverOrderDate` (a fabricated
    /// `CKRecord` carries no server metadata, so the date must be injectable).
    nonisolated static func settingsPushDecision(server: CKRecord?, snapshot: SyncSettingsSnapshot, previouslySeen: Date, serverOrderDate: Date? = nil) -> SingletonPushDecision {
        guard let server else {
            return SingletonPushDecision(push: true, newSeen: previouslySeen)
        }
        do {
            let serverSnap = try CloudRecordDecoder.settings(from: server)
            let orderDate = serverOrderDate ?? server.modificationDate ?? serverSnap.updatedAt
            let newSeen = max(previouslySeen, orderDate)
            if orderDate > previouslySeen {
                return SingletonPushDecision(push: false, newSeen: newSeen)
            }
            return SingletonPushDecision(push: !SingletonMerge.sameContent(serverSnap, snapshot), newSeen: newSeen)
        } catch CloudSyncError.newerSchema {
            // Third-party r9 forward-safety: an older app must NEVER overwrite a
            // newer schema's record (the old `try?` collapsed this into the
            // "malformed → push:true" arm and destroyed v2 state). Skip the push;
            // advance the watermark only on server truth (never blindly), so the
            // record is not re-contended every sync yet never clobbered.
            // Catches: v1 device observing a v2 record must not push.
            if let orderDate = serverOrderDate ?? server.modificationDate {
                return SingletonPushDecision(push: false, newSeen: max(previouslySeen, orderDate))
            }
            return SingletonPushDecision(push: false, newSeen: previouslySeen)
        } catch {
            // Genuinely corrupt (missing field, unknown type): overwrite, never preserve.
            return SingletonPushDecision(push: true, newSeen: previouslySeen)
        }
    }

    nonisolated static func prefsPushDecision(server: CKRecord?, snapshot: InsightPrefsSnapshot, previouslySeen: Date, serverOrderDate: Date? = nil) -> SingletonPushDecision {
        guard let server else {
            return SingletonPushDecision(push: true, newSeen: previouslySeen)
        }
        do {
            let serverSnap = try CloudRecordDecoder.prefs(from: server)
            let orderDate = serverOrderDate ?? server.modificationDate ?? serverSnap.updatedAt
            let newSeen = max(previouslySeen, orderDate)
            if orderDate > previouslySeen {
                return SingletonPushDecision(push: false, newSeen: newSeen)
            }
            return SingletonPushDecision(push: !SingletonMerge.sameContent(serverSnap, snapshot), newSeen: newSeen)
        } catch CloudSyncError.newerSchema {
            if let orderDate = serverOrderDate ?? server.modificationDate {
                return SingletonPushDecision(push: false, newSeen: max(previouslySeen, orderDate))
            }
            return SingletonPushDecision(push: false, newSeen: previouslySeen)
        } catch {
            return SingletonPushDecision(push: true, newSeen: previouslySeen)
        }
    }

    // MARK: - Pull (last-write-wins)

    private func pullSingletons() async throws(CloudSyncError) {
        // Third-party r9: applied watermarks track the same server ordering date as
        // the seen watermarks (modificationDate-preferred, client-field fallback) —
        // a fast-clock peer's future-dated `updatedAt` field must not pin the applied
        // watermark in the future and suppress genuinely newer records. The pull
        // direction keeps `try?` decode-and-skip (newer-schema/malformed server
        // records are never applied) — forward-safety holds here; only the push
        // path needed distinct arms.
        if let server = try await database.fetchRecord(recordName: CloudRecordType.settingsRecordName),
           let snap = try? CloudRecordDecoder.settings(from: server)
        {
            let orderDate = server.modificationDate ?? snap.updatedAt
            if orderDate > appliedSettingsAt {
                // Content-equal (e.g. our own just-pushed write read back):
                // advance the watermark silently, no redundant apply.
                let current = readSettings()
                if !SingletonMerge.sameContent(snap, current) {
                    applySettings(snap)
                }
                appliedSettingsAt = orderDate
                settingsBaseline = snap
            }
        }
        if let server = try await database.fetchRecord(recordName: CloudRecordType.insightPrefsRecordName),
           let snap = try? CloudRecordDecoder.prefs(from: server)
        {
            let orderDate = server.modificationDate ?? snap.updatedAt
            if orderDate > appliedPrefsAt {
                let current = readPrefs()
                if !SingletonMerge.sameContent(snap, current) {
                    applyPrefs(snap)
                }
                appliedPrefsAt = orderDate
                prefsBaseline = snap
            }
        }
    }

    /// Page cap mirroring `PagePipeline.maxPages` (round-7 item 5 —
    /// SyncKit's type is internal, so the value is repeated here with
    /// the reference; drift intentionally impossible to miss).
    private static let turnPageCap = 100

    /// WP-91: deletes every coach-turn record in the private database and
    /// returns how many. Coach chats no longer sync -- assistant replies
    /// quote Apple Health values, and health data must not be stored in
    /// iCloud (App Store Guideline 5.1.3(ii)) -- so every sync runs this
    /// to clear what earlier builds uploaded, including turns a device
    /// still on an older build keeps pushing. Once clear, it costs one
    /// empty query. The wipe runs it too.
    ///
    /// Page-and-delete incrementally (round-8 item 5 + round-9 item 3:
    /// one page in memory, never accumulated). Bounded by the page cap:
    /// a fresh-but-unequal cursor per page would re-walk forever, so a
    /// cap-hit throws LOUDLY -- never silent truncation; the sync shows
    /// it and retries. Cancellation probe per page: the typed-throws
    /// boundary can't surface `CancellationError`, so a cancel maps to
    /// a loud retryable failure.
    private func deleteServerTurns() async throws(CloudSyncError) -> Int {
        var deleted = 0
        var cursor: Data? = nil
        var pages = 0
        while true {
            guard !Task.isCancelled else {
                throw CloudSyncError.retryable(CloudSyncCopy.chatPurgeCancelled)
            }
            guard pages < Self.turnPageCap else {
                throw CloudSyncError.retryable(CloudSyncCopy.chatPurgeUnsettled)
            }
            let page = try await database.turnPage(cursor: cursor)
            for record in page.records {
                try await database.deleteRecord(recordName: record.recordID.recordName)
                deleted += 1
            }
            pages += 1
            guard let next = page.nextCursor, next != cursor else { break }
            cursor = next
        }
        return deleted
    }

    /// Wipe step (round-6 item 1): deletes every app-owned server
    /// record, THEN resets local sync state. Order is load-bearing:
    /// server-first means a crash between leaves data deleted with
    /// stale watermarks (next sync re-pushes local state — fail-safe);
    /// watermarks-first would repull deleted data on relaunch,
    /// breaking the alert's "cannot be undone" promise.
    /// Returns the ATTEMPTED-record count for the wipe ledger
    /// (fix-round N2 — semantics stated exactly: a non-throwing
    /// delete is server-confirmed gone, and a missing record was
    /// already gone, so every counted name ends absent; but the
    /// function cannot distinguish "deleted" from "already
    /// missing", hence "cleared", not "deleted" — a throw fails
    /// the step loudly instead of short-counting).
    func deleteAllCloudData() async throws(CloudSyncError) -> Int {
        // Round-8 item 8: SAME exclusion claim as `syncNow` — a racing
        // scene-activation sync must not re-upload from the intact
        // local store mid-delete (the ledger would report cleared
        // while iCloud repopulates). Claim-or-throw: a busy engine
        // fails the wipe loudly (retry) instead of interleaving. The
        // reverse leg is `syncNow`'s own guard (a sync arriving
        // mid-wipe sees `.syncing` and returns — pinned by the
        // concurrent-sync test).
        guard status != .syncing else {
            throw CloudSyncError.wipeBlockedBySync
        }
        let priorStatus = status
        status = .syncing
        // Round-9 item 3 follow-up: restore-on-failure via `defer`,
        // not `catch { throw error }` — this toolchain types a bare
        // catch's `error` as `any Error`, which cannot rethrow through
        // the `throws(CloudSyncError)` boundary (and wrapping would
        // erase `wipeBlockedBySync` identity the parked-sync test
        // pins). Provably equivalent: restore runs iff the body
        // throws, before the original error propagates untouched.
        var succeeded = false
        defer { if !succeeded { status = priorStatus } }
        // WP-103 review F1: signed out, CloudKit answers every delete
        // `.notAuthenticated` ("account or container unavailable"), and
        // every rerun fails the same way. Say what's wrong instead. After
        // the claim above, so a sync can't slip in between the check and
        // the deletes.
        if await database.accountState() == .noAccount {
            throw CloudSyncError.noAccount
        }
        do {
            var deleted = 0
            for name in [
                CloudRecordType.settingsRecordName,
                CloudRecordType.insightPrefsRecordName,
            ] {
                try await database.deleteRecord(recordName: name)
                deleted += 1
            }
            // Every coach-turn record an earlier build uploaded.
            deleted += try await deleteServerTurns()
            resetSyncState()
            succeeded = true
            return deleted
        }
    }

    /// Clears every persisted sync marker (watermarks, retry flag,
    /// last sync) after a wipe. Private to the wipe path — normal syncs
    /// advance these, never clear them.
    private func resetSyncState() {
        retryPending = false
        lastSync = nil
        seenSettingsAt = Date(timeIntervalSince1970: 0)
        seenPrefsAt = Date(timeIntervalSince1970: 0)
        appliedSettingsAt = Date(timeIntervalSince1970: 0)
        appliedPrefsAt = Date(timeIntervalSince1970: 0)
        settingsBaseline = nil
        prefsBaseline = nil
        status = .synced(at: nil, pending: 0)
    }

    // MARK: - Local reads/writes (app-owned types only)

    private func readSettings() -> SyncSettingsSnapshot {
        SyncSettingsSnapshot(
            disabledTypeRawValues: syncPreferences.snapshotRawValues(),
            preferAppleWatch: defaults.bool(forKey: UserDefaultsWatchPriorityPreference.defaultsKey),
            updatedAt: now()
        )
    }

    private func readPrefs() -> InsightPrefsSnapshot {
        InsightPrefsSnapshot(
            morningInsightsEnabled: insightPrefs.morningInsightsEnabled,
            lockScreenDetails: insightPrefs.lockScreenDetails,
            insightsViaCloud: insightPrefs.insightsViaCloud,
            lastRun: insightPrefs.lastRun,
            updatedAt: now()
        )
    }

    private func applySettings(_ snap: SyncSettingsSnapshot) {
        syncPreferences.replaceDisabledTypes(with: snap.disabledTypeRawValues)
        defaults.set(snap.preferAppleWatch, forKey: UserDefaultsWatchPriorityPreference.defaultsKey)
        NotificationCenter.default.post(name: .cloudSyncDidApply, object: nil)
    }

    private func applyPrefs(_ snap: InsightPrefsSnapshot) {
        insightPrefs.morningInsightsEnabled = snap.morningInsightsEnabled
        insightPrefs.lockScreenDetails = snap.lockScreenDetails
        insightPrefs.insightsViaCloud = snap.insightsViaCloud
        insightPrefs.lastRun = snap.lastRun
        NotificationCenter.default.post(name: .cloudSyncDidApply, object: nil)
    }

    // MARK: - Retry flag + persisted state

    /// Whether a retry is owed (round-10 item 10: the `[CloudOutboxOp]`
    /// queue is gone — no op ever gated work, so the persisted shape is
    /// the honest Bool). Same defaults key (an unreadable legacy value
    /// reads back `false`, self-migrating; the flag only ever means
    /// "sync again soon").
    private var retryPending: Bool {
        get { defaults.bool(forKey: Self.outboxKey) }
        set { defaults.set(newValue, forKey: Self.outboxKey) }
    }

    private var lastSync: Date? {
        get {
            let interval = defaults.double(forKey: Self.lastSyncKey)
            return interval > 0 ? Date(timeIntervalSince1970: interval) : nil
        }
        set {
            defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Self.lastSyncKey)
        }
    }

    private var seenSettingsAt: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: Self.seenSettingsKey)) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: Self.seenSettingsKey) }
    }

    private var seenPrefsAt: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: Self.seenPrefsKey)) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: Self.seenPrefsKey) }
    }

    private var appliedSettingsAt: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: Self.appliedSettingsKey)) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: Self.appliedSettingsKey) }
    }

    private var appliedPrefsAt: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: Self.appliedPrefsKey)) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: Self.appliedPrefsKey) }
    }

    /// The singleton content this device and the server last agreed on
    /// (WP-59): what the three-way merge diffs each side against. Set on
    /// every push, pull and equal-content check; nil until the first.
    private var settingsBaseline: SyncSettingsSnapshot? {
        get {
            guard let stored = defaults.dictionary(forKey: Self.settingsBaselineKey),
                  let disabled = stored["disabled"] as? [String],
                  let preferAppleWatch = stored["preferAppleWatch"] as? Bool
            else { return nil }
            return SyncSettingsSnapshot(disabledTypeRawValues: disabled, preferAppleWatch: preferAppleWatch, updatedAt: .distantPast)
        }
        set {
            guard let newValue else { return defaults.removeObject(forKey: Self.settingsBaselineKey) }
            defaults.set(
                ["disabled": newValue.disabledTypeRawValues, "preferAppleWatch": newValue.preferAppleWatch],
                forKey: Self.settingsBaselineKey
            )
        }
    }

    private var prefsBaseline: InsightPrefsSnapshot? {
        get {
            guard let stored = defaults.dictionary(forKey: Self.prefsBaselineKey),
                  let enabled = stored["enabled"] as? Bool,
                  let lockScreen = stored["lockScreen"] as? Bool,
                  let viaCloud = stored["viaCloud"] as? Bool
            else { return nil }
            return InsightPrefsSnapshot(
                morningInsightsEnabled: enabled,
                lockScreenDetails: lockScreen,
                insightsViaCloud: viaCloud,
                lastRun: (stored["lastRun"] as? Double).map(Date.init(timeIntervalSince1970:)),
                updatedAt: .distantPast
            )
        }
        set {
            guard let newValue else { return defaults.removeObject(forKey: Self.prefsBaselineKey) }
            var stored: [String: Any] = [
                "enabled": newValue.morningInsightsEnabled,
                "lockScreen": newValue.lockScreenDetails,
                "viaCloud": newValue.insightsViaCloud,
            ]
            stored["lastRun"] = newValue.lastRun?.timeIntervalSince1970
            defaults.set(stored, forKey: Self.prefsBaselineKey)
        }
    }

    private func refreshStatus() {
        status = .synced(at: lastSync, pending: retryPending ? 1 : 0)
    }

    private func handle(_ error: CloudSyncError) {
        switch error {
        case .noAccount:
            status = .localOnly
        case .retryable(let message):
            retryPending = true
            status = .failed(message: CloudSyncCopy.retrying(message))
        case .failed(let message):
            status = .failed(message: CloudSyncCopy.surfaced(message))
        case .rejectedFields, .unknownRecordType, .newerSchema, .missingField:
            // Structural: retrying cannot help, and the local store is
            // untouched — surface, don't queue.
            status = .failed(message: CloudSyncCopy.unexpectedData)
        case .wipeBlockedBySync:
            // Unreachable through `syncNow` (only the wipe throws it,
            // and the wipe surfaces it via its own ledger) — defensive
            // arm so the switch stays exhaustive without a default.
            status = .failed(message: CloudSyncCopy.wipeCollided)
        }
    }
}
