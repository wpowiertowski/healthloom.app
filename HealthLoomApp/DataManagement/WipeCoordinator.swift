// WipeCoordinator.swift
//
// WP-35 (implementation-plan.md): Settings → "Disconnect & wipe".
// Ordered steps, every step attempted even after a failure (a wipe that
// stops at the first error strands half-deleted state with no report —
// privacy prefers best-effort-complete plus an honest per-step ledger).
//
// Order is load-bearing: revoke FIRST (it needs the token), keychain
// second (kills the token and every provider key — WP-29's per-provider
// removal already exists in AI Models for single keys; this is the
// all-keys counterpart), HealthKit third (needs no secrets), iCloud
// fourth (server records before local watermarks — round-6 item 1),
// store files fifth (the open container is invalid afterwards — the UI
// gates on completion and asks for relaunch), UserDefaults last (kills
// the onboarding flag -- `OnboardingCompletion`, WP-50 -- so relaunch
// starts clean).
//
// `@Observable` drives the progress UI; every I/O boundary is an
// injected closure (AGENTS.md §2), so the full wipe runs in tests against
// scripted doubles — including the real Keychain, which can't run in the
// unsigned test process (WP-03 note), via `InMemoryCloudKeyStore`.

import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import Secrets
import SyncKit

@MainActor
@Observable
final class WipeCoordinator {
    enum Step: String, CaseIterable, Identifiable {
        case revokeGoogle
        case keychain
        case healthKit
        case cloudKit
        case store
        case defaults

        var id: String { rawValue }

        var title: String {
            switch self {
            case .revokeGoogle: return "Revoking Google access"
            case .keychain: return "Deleting saved keys"
            case .healthKit: return "Deleting Apple Health data"
            case .cloudKit: return "Deleting iCloud data"
            case .store: return "Deleting app data"
            case .defaults: return "Resetting settings"
            }
        }
    }

    enum StepState: Equatable {
        case pending
        case running
        case done(detail: String)
        case failed(String)
    }

    struct Dependencies {
        /// Quiesces every writer trigger for the wipe duration AND after
        /// (round-10 item 1: one-way latch — background/foreground work
        /// must not resurrect cleared records or write through the
        /// unlinked store handle). Runs FIRST, before revoke. Defaulted
        /// no-op so scripted test doubles that don't probe ordering keep
        /// compiling. (No property-level default: this struct carries an
        /// explicit init — see below — and a default in both places is a
        /// double-initialization error. The default lives on the init
        /// parameter.)
        /// Third-party r9: `async` (was `() -> Void`) — the quiesce step must
        /// AWAIT `BackfillCoordinator.stop()`'s "no loop is running"
        /// postcondition. The old fire-and-forget `Task { await stop() }` let an
        /// in-flight chunk keep writing HealthKit samples and store rows while
        /// the wipe deleted them. A `Void` type structurally cannot await; the
        /// `await` here is the fix. Sync closures still convert implicitly.
        let quiesceWriters: () async -> Void
        /// Google token revocation. Throws on transport/endpoint failure;
        /// `.nothingStored` is success (never consented / already wiped).
        let revokeGoogle: () async throws -> RevocationOutcome
        /// Deletes every SecretKey (idempotent-when-absent per contract).
        let deleteAllKeys: () async throws -> Void
        /// App-written HealthKit deletion (live or stubbed deleter).
        /// Skipped entirely when the user opts out. Throws when the wipe
        /// set itself can't be derived (unknown mapping) — failing the
        /// step loudly instead of wiping an unknown subset. Calls its
        /// second argument with a line for the step row as it goes, and ends early,
        /// with what it has done, when its task is cancelled (WP-190).
        let deleteHealthKit: (AppDataScope, @escaping (String) -> Void) async throws -> HealthKitWipe
        /// iCloud private-DB deletion (round-6 item 1): server records
        /// go BEFORE local watermarks reset (the engine orders it) so a
        /// relaunch cannot repull wiped data. Returns the deleted-record
        /// count for the ledger.
        let deleteCloudKit: () async throws -> Int
        /// Removes the store files. Returns removed URLs for the ledger.
        let deleteStore: () throws -> [URL]
        /// Resets persisted preferences.
        let resetDefaults: () -> Void

        /// Explicit init (round-10 item 1 toolchain note): this
        /// toolchain's memberwise initializer EXCLUDES defaulted
        /// properties (probe-proven), so the defaulted `quiesceWriters`
        /// needs a hand-written init to stay both defaulted and
        /// passable.
        init(
            quiesceWriters: @escaping () async -> Void = {},
            revokeGoogle: @escaping () async throws -> RevocationOutcome,
            deleteAllKeys: @escaping () async throws -> Void,
            deleteHealthKit: @escaping (AppDataScope, @escaping (String) -> Void) async throws -> HealthKitWipe,
            deleteCloudKit: @escaping () async throws -> Int,
            deleteStore: @escaping () throws -> [URL],
            resetDefaults: @escaping () -> Void
        ) {
            self.quiesceWriters = quiesceWriters
            self.revokeGoogle = revokeGoogle
            self.deleteAllKeys = deleteAllKeys
            self.deleteHealthKit = deleteHealthKit
            self.deleteCloudKit = deleteCloudKit
            self.deleteStore = deleteStore
            self.resetDefaults = resetDefaults
        }
    }

    private(set) var states: [Step: StepState] = Dictionary(
        uniqueKeysWithValues: Step.allCases.map { ($0, .pending) }
    )
    private(set) var isRunning = false
    private(set) var isFinished = false
    /// How far the Apple Health step is, while it runs.
    private(set) var healthKitProgress: String?
    /// The user asked the Apple Health step to end (`stopDeletingHealthKit`).
    private(set) var isStoppingHealthKit = false
    /// Nothing HealthLoom saved is left there: all of it was chosen, and all
    /// of it went. One limit: a type this install never asked about counts as
    /// empty, though an install before it may have written some.
    private(set) var healthKitIsEmpty = false
    private var healthKitTask: Task<HealthKitWipe, Error>?

    /// Ends the Apple Health step after the request under way; the steps
    /// after it still run, so the wipe ends in a clean state. With years of
    /// history the step takes minutes, and closing the app was the only way
    /// out of it (WP-190).
    func stopDeletingHealthKit() {
        guard healthKitTask != nil else { return }
        isStoppingHealthKit = true
        healthKitTask?.cancel()
    }

    var failedSteps: [Step] {
        Step.allCases.filter {
            if case .failed = states[$0] { return true }
            return false
        }
    }

    private let deps: Dependencies
    private let healthKitScope: AppDataScope?

    /// `healthKitScope` nil leaves Apple Health alone.
    init(deps: Dependencies, healthKitScope: AppDataScope?) {
        self.deps = deps
        self.healthKitScope = healthKitScope
    }

    /// Runs every step, recording each outcome. Never throws — failure is
    /// data (per-step rows), not control flow.
    func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer {
            isRunning = false
            isFinished = true
        }

        // 0. Quiesce first of all (round-10 item 1, third-party r9: awaited):
        // from here until relaunch, no trigger may write — racing writers would
        // resurrect records mid-wipe and write through the unlinked
        // store handle after it. Awaited so a draining backfill loop is actually
        // stopped before revoke/keychain/HealthKit steps run.
        await deps.quiesceWriters()

        // 1. Revoke first: the only step that needs a live secret.
        await perform(.revokeGoogle) {
            let outcome = try await self.deps.revokeGoogle()
            return outcome == .revoked ? "access revoked" : "not connected"
        }

        // 2. Keychain: Google tokens + every provider key (WP-29 rows
        // cover single-key removal; this clears all of them).
        await perform(.keychain) {
            try await self.deps.deleteAllKeys()
            return "all keys deleted"
        }

        // 3. HealthKit (optional): app-written samples only.
        if let healthKitScope {
            await perform(.healthKit) {
                let task = Task {
                    try await self.deps.deleteHealthKit(healthKitScope) { self.healthKitProgress = $0 }
                }
                self.healthKitTask = task
                defer {
                    self.healthKitTask = nil
                    self.healthKitProgress = nil
                }
                let wipe = try await task.value
                if !wipe.failures.isEmpty {
                    throw Self.partialError(for: wipe)
                }
                guard wipe.isComplete else {
                    return "stopped after \(wipe.deleted.formatted()) sample(s); the rest stays in Apple Health"
                }
                self.healthKitIsEmpty = healthKitScope == .all
                return "\(wipe.deleted.formatted()) sample(s) deleted"
            }
        } else {
            states[.healthKit] = .done(detail: "kept in Apple Health")
        }

        // 4. iCloud (round-6 item 1): server records, then watermarks
        // (the engine's `deleteAllCloudData` orders it) — without this
        // the wiped transcript/settings pull straight back on relaunch,
        // breaking the alert's "cannot be undone" promise.
        // "Cleared", not "deleted" (fix-round N2): the count is
        // attempted names, each ending absent (deleted or already
        // missing) — the function cannot tell which.
        await perform(.cloudKit) {
            let cleared = try await self.deps.deleteCloudKit()
            return "\(cleared) iCloud record(s) cleared"
        }

        // 5. Store files (container invalid afterwards by design).
        await perform(.store) {
            let removed = try self.deps.deleteStore()
            return "\(removed.count) file(s) removed"
        }

        // 6. Defaults last (kills `OnboardingCompletion` + toggles for the
        // relaunch).
        await perform(.defaults) {
            self.deps.resetDefaults()
            return "settings reset"
        }
    }

    static let notRevoked =
        "Google didn't confirm. HealthLoom no longer uses the sign-in and tries again each time you open it. To be sure, remove HealthLoom from your Google account's connections."

    static let notAsked =
        "The saved sign-in couldn't be changed, so Google may not have been told. Remove HealthLoom from your Google account's connections."

    private static func partialError(for wipe: HealthKitWipe) -> WipeError {
        var locked: [String] = [], refused: [String] = []
        for (type, error) in wipe.failures {
            let name = HealthKitSourceDeleter.displayName(for: type)
            if (error as? HealthKitWriterError) == .protectedDataUnavailable { locked.append(name) } else { refused.append(name) }
        }
        return .healthKitPartial(
            deleted: wipe.deleted, locked: locked.sorted(), refused: refused.sorted(), isStopped: !wipe.isComplete
        )
    }

    private func perform(_ step: Step, work: () async throws -> String) async {
        states[step] = .running
        do {
            states[step] = .done(detail: try await work())
        } catch let wipeError as WipeError {
            // Human retry guidance, never enum-debug (F5).
            states[step] = .failed(wipeError.stepDetail)
        } catch GoogleAuthError.tokenStorageFailure {
            states[step] = .failed(Self.notAsked)
        } catch is GoogleAuthError {
            // Only the Google step throws one. Its token is out of use here.
            states[step] = .failed(Self.notRevoked)
        } catch let cloudError as CloudSyncError {
            // WP-103: the iCloud step in the same words, not the enum.
            states[step] = .failed(CloudSyncCopy.wipeStepDetail(for: cloudError))
        } catch {
            // Round-10 item 6: redacted (D11) — a raw
            // `String(describing:)` can carry bearer tokens or
            // authenticated URLs into the step ledger (same surface
            // SyncEngine redacts at its catch).
            states[step] = .failed(SyncLogRedactor.redact(String(describing: error)))
        }
    }
}

/// Wipe-local errors. Log-safe by construction (counts and type display
/// names only, never payloads or tokens). The partial case renders
/// directly into the step row — human retry guidance, never enum-debug.
/// One-way wipe latch (round-10 item 1): set when a wipe STARTS, never
/// cleared except by relaunch. Every writer trigger (foreground syncNow,
/// insight runner, backfill loop, BG handler) checks it and no-ops —
/// otherwise background+foreground work recreates iCloud records,
/// defaults markers, and store rows WITHOUT relaunch, or writes through
/// the SQLite handle on the unlinked store file. Lock-guarded statics
/// (the `EphemeralDefaultsJanitor` precedent): readable from any
/// isolation, including the nonisolated BG launch handler that cannot
/// capture `AppEnvironment`. Production closures read it; tests inject
/// scripted closures and never touch the static (plus `resetForTesting`
/// for the latch's own unit test).

enum WipeQuiesce {
    // `nonisolated` throughout (the `BackgroundSync` precedent): this
    // latch is read from nonisolated contexts (notably the BG launch
    // handler), and this target defaults to MainActor isolation.
    nonisolated private static let lock = NSLock()
    // `nonisolated(unsafe)` + lock discipline (the janitor precedent):
    // the compiler can't see the locking, so the unsafety is stated
    // and the discipline is reviewed, not inferred.
    nonisolated(unsafe) private static var latched = false

    nonisolated static func latch() {
        lock.withLock { latched = true }
    }

    nonisolated static var isLatched: Bool {
        lock.withLock { latched }
    }

    /// Test-only reset (the latch's own unit test; production never
    /// clears — only relaunch does).
    nonisolated static func resetForTesting() {
        lock.withLock { latched = false }
    }
}

enum WipeError: Error, Equatable {
    /// Types whose deletion the phone's lock ended, and types HealthKit
    /// refused or couldn't answer for.
    case healthKitPartial(deleted: Int, locked: [String], refused: [String], isStopped: Bool)

    var stepDetail: String {
        switch self {
        case .healthKitPartial(let deleted, let locked, let refused, let isStopped):
            var text = "Deleted \(deleted.formatted()) sample(s)"
            var advice: [String] = []
            if !locked.isEmpty {
                text += "; the phone was locked during \(Self.listed(locked))"
                advice.append("keep the phone unlocked")
            }
            if !refused.isEmpty {
                text += "; couldn't verify \(Self.listed(refused))"
                advice.append("re-enable HealthKit access")
            }
            if isStopped { text += ". Stopped before the rest" }
            let first = advice.joined(separator: ", ")
            return "\(text). \(first.prefix(1).uppercased())\(first.dropFirst()) and run again."
        }
    }

    private static func listed(_ names: [String]) -> String {
        names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
    }
}
