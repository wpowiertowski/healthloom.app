// AppEnvironment.swift
//
// WP-10 (implementation-plan.md): wires CoreModel's `ModelContainer`,
// SyncKit's `HealthKitAuth`/`SyncEngine`, and GoogleHealthClient's
// `GoogleAuthManager` into one dependency-injection root, held in the
// SwiftUI environment (architecture.md §2's app-target row: "DI wiring").
// `@Observable` (not `ObservableObject`) per this app target's iOS
// 26/Swift 6.2 conventions -- `HealthLoomApp` injects one instance via
// `.environment(_:)`; every screen reads it back via
// `@Environment(AppEnvironment.self)`.
//
// Real API shapes discovered while writing this file -- see progress.md's
// WP-10 entry for the full account of what the plan's illustrative sketches
// got right/wrong:
//   - `HealthKitAuth` (SyncKit) exposes `isAvailable` / `writeStatus(for:)`
//     / the static `p0WriteTypes` constant -- used directly instead of
//     re-deriving the P0 set. Every Apple Health request goes through
//     `SyncPreferences.requestHealthSharing` (WP-122).
//   - `SyncEngine.syncAll(types:)` returns `[SyncOutcome]` and never throws
//     -- every per-type failure becomes an `.error` `SyncOutcome`, not a
//     thrown error, so onboarding/dashboard code never needs a catch here.
//   - `CoreModel.makeContainer(inMemory:)` is exactly as sketched in the plan.
//   - `GoogleHealthClient` (the data client struct) already conforms to
//     SyncKit's `GoogleReconcileClient` (`GoogleHealthClient+SyncEngine
//     .swift`), so the real, non-stubbed path needs no adapter at all.

import CoachKit
import CoreModel
import Foundation
import GoogleHealthClient
import Observation
import os
import Secrets
import SwiftData
import SyncKit
import UIKit

@MainActor
@Observable
final class AppEnvironment {
    /// Disconnect & wipe is running, or done and waiting for a restart: the
    /// shell hides its tabs (WP-190).
    var isWiping = false

    /// The four P0 data types this WP's onboarding/dashboard slice covers
    /// (implementation-plan.md WP-10 / architecture.md §1 phase goal).
    /// Mirrors `HealthKitAuth.p0WriteTypes` -- kept as its own constant here
    /// (rather than reaching into SyncKit for it) since this app-target list
    /// is also used for Google-scope derivation (`GoogleConsentView`), which
    /// has nothing to do with HealthKit.
    static let p0Types: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep]

    /// WP-14 (implementation-plan.md): the four `.localOnly`-writability
    /// types (architecture.md D2) that persist to `LocalSample` instead of
    /// HealthKit and render as "Not in Apple Health" dashboard rows
    /// (`LocalOnlyTypeRow.swift`) rather than `SyncTypeRow`'s `SyncState`-
    /// backed ones. A plain literal list, matching `p0Types`'s own
    /// convention, rather than deriving "every `.localOnly` `GoogleDataType`"
    /// from `GoogleDataType.writability` here: this WP's brief names exactly
    /// these four as P1's local-only scope, not "whatever CoreModel's table
    /// happens to mark `.localOnly` in the future" -- a fifth type appearing
    /// there later should be a deliberate app-target decision (does it get
    /// its own row? bucketed with these four?), not something that silently
    /// starts appearing here. SyncKit's `isClinicalType(_:)` (Routing/
    /// ClinicalClassification.swift) is the one piece of this WP that *is*
    /// table-driven/derived, per its own doc comment -- the clinical-vs-not
    /// split within this fixed four-type list is exactly the kind of fact
    /// that should never be hand-duplicated.
    ///
    /// WP-115: only the ones HealthLoom still syncs -- ECG and irregular
    /// rhythm notifications left with their scopes
    /// (`SyncPreferences.requestedScopes`), and a row for data the app no
    /// longer fetches would sit at "No data" for good.
    static let p1LocalOnlyTypes: [GoogleDataType] = [
        .electrocardiogram, .activeZoneMinutes, .activeMinutes, .irregularRhythmNotification,
    ].filter(SyncPreferences.syncableTypes.contains)

    /// The coach tiers live in a production build. WP-85: Claude is live
    /// (BYO key, consent-gated like every off-device tier). WP-125: PCC goes
    /// live with its entitlement (`PCCEntitlement.isGranted`). WP-115:
    /// Google's data disclosure promises that the coach's
    /// data reaches a cloud AI provider only after the user chooses it and
    /// agrees (`GoogleDataDisclosure.uses`), so every off-device tier here
    /// must ask for consent naming its destination (`TierConsentCopy`) -- a
    /// test checks each one. Name a new provider in the privacy policy too.
    static let productionLiveTiers: Set<ModelTier> =
        PCCEntitlement.isGranted ? [.onDevice, .privateCloudCompute, .claude] : [.onDevice, .claude]

    /// The off-device tiers the live coach factory serves (WP-125): Claude
    /// always, the Apple cloud only while entitled -- an unentitled build
    /// keeps it fail-closed, never one prompt away from a crash.
    static func liveCoachProviders(
        keys: any CloudKeyStoring,
        settings: TierSettingsStore
    ) -> [ModelTier: CoachSessionFactory.Provider] {
        var providers: [ModelTier: CoachSessionFactory.Provider] = [.claude: claudeProvider(keys: keys, settings: settings)]
        if PCCEntitlement.isGranted {
            providers[.privateCloudCompute] = CoachSessionFactory.Provider(
                configuration: { "" },
                build: { _, instructions, tools in PCCCoachSession(instructions: instructions, tools: tools) }
            )
        }
        return providers
    }

    /// WP-15 (implementation-plan.md): every type the historical-backfill
    /// walk covers -- deliberately the broad P1 set, not just `p0Types`:
    /// `SyncPreferences.syncableTypes`, the one list background sync and
    /// Settings use too (WP-62; each used to derive its own copy).
    static let backfillTypes: [GoogleDataType] = SyncPreferences.syncableTypes

    let modelContainer: ModelContainer
    /// True when the on-disk store failed to open and the app is running
    /// on a throwaway in-memory store (round-6 item 3): NOTHING persists
    /// — the UI must say so (DashboardView banners it) instead of
    /// reporting success while discarding the session.
    let isStoreEphemeral: Bool
    let cloudSync: CloudSyncEngine
    /// WP-49: requests a sync when app-owned data changes. Started by the
    /// app on activation, never under `-UITest*`.
    let cloudSyncMonitor: CloudSyncChangeMonitor

    /// Last foreground reconcile (round-10 item 7): mirrors
    /// `BackgroundSyncConfiguration.minInterval` — every foreground
    /// transition reconciled unconditionally (fetches + an uncapped
    /// transcript walk), so rapid app-switching burned quota and
    /// pulled up to 20k records per flip. In-memory (a fresh launch
    /// always reconciles once — data may be stale; only rapid
    /// re-foregrounds skip).
    private(set) var lastForegroundReconcile: Date?

    /// The Google Cloud iOS OAuth client (P-1.3), project "HealthLoom",
    /// bundle `app.healthloom`. Not a secret: it ships in the binary and
    /// shows in the consent URL, and Google only honours it for this bundle
    /// and the project's listed test users while the app is in Testing.
    /// The redirect scheme derives from it (`GoogleAuthConfig.iOSClient`)
    /// and must match `project.yml`'s `CFBundleURLSchemes` --
    /// `GoogleOAuthClientTests` checks the built Info.plist.
    nonisolated static let googleAuthConfig = GoogleAuthConfig.iOSClient(
        clientID: "675860065452-jm69qublifqtsv0v45hnetk5nhpt5nu9.apps.googleusercontent.com"
    )

    /// Pure gate for the foreground trigger (unit-pinned; the call
    /// site stamps via `noteForegroundReconcile`).
    /// WP-49: the interval is `CloudSyncEngine.foregroundMinInterval`
    /// (a minute). This gate guards only the iCloud sync; it used to borrow
    /// the 15-minute background-planner interval, which hid another
    /// device's changes for up to 15 minutes.
    nonisolated static func foregroundReconcileDue(
        now: Date,
        last: Date?,
        minInterval: TimeInterval = CloudSyncEngine.foregroundMinInterval
    ) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= minInterval
    }

    /// Records a foreground reconcile (and reports whether one was
    /// due — the trigger fires `syncNow` only on `true`).
    func foregroundReconcileIfDue(now: Date = Date()) -> Bool {
        guard Self.foregroundReconcileDue(now: now, last: lastForegroundReconcile) else {
            return false
        }
        lastForegroundReconcile = now
        return true
    }

    /// WP-181: what an earlier build kept in the app's settings, which are in
    /// every backup. At launch, and again at each opening in case that failed:
    /// always before a sync, which would bring deleted workouts back.
    static func moveListsOutOfSettings() {
        StoredRemovedActivities().takeOver()
        KeptFile.runGoals?.takeOver(RunGoalsStore.retiredDefaultsKey)
    }

    /// WP-179: a phone set up from a backup has the app's settings but not
    /// its store, which backups leave out. What the settings say was already
    /// fetched into it isn't there, and would never be fetched again.
    static func forgetAMissingStore(at store: URL?, defaults: UserDefaults = .standard) {
        guard let store, !FileManager.default.fileExists(atPath: store.path) else { return }
        UserDefaultsBackfillHorizonRecordStore.removeAll(from: defaults)
    }

    /// Opens the store, falling back LOUDLY (round-6 item 3) — decided:
    /// launch on a memory store (availability) + published flag + fault
    /// log (honesty), never a silent discard and never a hard crash on
    /// a transient failure (lock contention, brief disk hiccup). Only a
    /// TOTAL failure (memory open throws too) still traps — nothing can
    /// run at all then. Seamed (`opener`) so tests drive the failure.
    /// Returns the container plus whether it is ephemeral.
    static func openModelContainer(
        useInMemory: Bool,
        opener: @Sendable @MainActor (Bool) throws -> ModelContainer = CoreModel.makeContainer
    ) throws -> (ModelContainer, Bool) {
        do {
            return (try opener(useInMemory), false)
        } catch {
            Logger(subsystem: "app.healthloom", category: "store").fault(
                "On-disk store failed to open (\(String(describing: error), privacy: .public)) — continuing EPHEMERAL; data will not persist. Restart the app."
            )
            return (try opener(true), true)
        }
    }
    let tipStore: TipStore
    let healthKitAuth: HealthKitAuth
    let googleAuthManager: GoogleAuthManager
    let syncEngine: SyncEngine
    /// WP-53: the manual Sync Now run over `syncEngine`, owned here so it
    /// outlives the Data tab's view rebuilds (see ForegroundSync.swift).
    let foregroundSync: ForegroundSync
    let consentCoordinator: any GoogleConsentCoordinating
    /// WP-115: Google's required data disclosure, asked for by every consent
    /// path outside onboarding and shown by RootView as a sheet.
    let googleDisclosure = GoogleDisclosurePresenter()
    /// WP-99: reads the Fitbit lines kept out of Apple Health for the
    /// activity detail's comparison plot, through the same client sync uses.
    let googleActivityReader: GoogleActivityReader
    let launchConfiguration: LaunchConfiguration
    /// WP-15: chunked, resumable historical backfill (architecture.md D5).
    /// Shares this same `reconcileClient`/`HealthKitWriter()`/`modelContainer`
    /// with `syncEngine` above (dedupe/idempotency depends on both pipelines
    /// writing through the same `HealthKitWriter`/HK store, architecture.md
    /// D4 -- see `Packages/SyncKit/Sources/SyncKit/Backfill/BackfillCoordinator.swift`'s
    /// header), and `syncEngine` itself as the `BackfillBusyProbe` (WP-15
    /// step 2's "suspend during foreground incremental sync" rule, via
    /// `SyncEngine.isBusy(for:)` / `SyncEngine+BackfillBusyProbe.swift`'s
    /// zero-code conformance). Coordination point (flagged per the WP-15
    /// handoff brief): this is a new, additive stored property on
    /// `AppEnvironment` -- WP-16/WP-17 were not expected to touch this file,
    /// but if a concurrent edit lands here too, this property and its one
    /// init-time construction line are the only WP-15 footprint to
    /// reconcile.
    let backfillCoordinator: BackfillCoordinator
    /// WP-18 (implementation-plan.md): the ring-buffer sync-run log
    /// (SyncKit/Diagnostics/SyncLogStore.swift) backing `SettingsView`'s new
    /// "Sync Log" viewer. **Coordination point, flagged per the handoff
    /// protocol** (mirroring WP-15's own note above for its
    /// `backfillCoordinator` property): this is a new, additive stored
    /// property plus one new `runRecorder:` argument on the existing
    /// `SyncEngine(...)` construction below -- WP-18's own brief names this
    /// file's edit as the natural DI-wiring point for the one hook it adds
    /// to `SyncEngine.swift` (an optional `runRecorder:` parameter,
    /// defaulting to `nil` -- see that file's doc comment), since every
    /// other production consumer of `SyncEngine` (`syncEngine.sync(type:)`/
    /// `.syncAll(types:)` from `DashboardView`, `HealthLoomApp`'s background
    /// handler) is either out of this WP's scope or fenced off entirely.
    /// `SyncLogStore()`'s default `FileSyncLogPersistence` persists under
    /// `Application Support/HealthLoom/SyncLog.json` (a sibling of
    /// `CoreModel.store`, never inside its schema -- see
    /// `SyncLogPersistence.swift`'s header for why a second SwiftData model
    /// wasn't used instead).
    let syncLogStore: SyncLogStore
    /// WP-25 (implementation-plan.md): the Coach tab's view model, owning
    /// the conversation stack (one factory per app lifetime -- its cached
    /// conversation session is the WP-22 "transcript is the memory" rule).
    /// The only coach piece that stays stored: the store/manager/
    /// assembler/factory are `init`-time locals, since nothing outside this
    /// initializer reads them (review minor). Additive properties only --
    /// the WP-15/WP-18 coordination-point convention.
    let coachChatViewModel: CoachChatViewModel
    /// WP-26 (implementation-plan.md): the prompt editor's manager. Stored
    /// (not an `init` local) because `SettingsView` builds the editor from
    /// it -- the consumer round-2's review anticipated when it made the
    /// other coach pieces locals.
    let promptManager: PromptManager
    /// WP-30 (implementation-plan.md): the knowledge profile store backing
    /// the You tab (profile list, exclusion toggles, correction pins).
    /// Promoted from `init` local to stored (same additive-property
    /// convention as WP-15/WP-18) because `YouView` builds its view model
    /// from it.
    let knowledgeStore: KnowledgeStore
    /// History-observed refresh trigger (round-10 item 3; `nil` when
    /// observation is unavailable — same posture as no trigger at all).
    /// Held (not just constructed): `withObservationTracking` goes quiet
    /// if the trigger deallocates.
    #if compiler(>=6.4)
    let refreshTrigger: KnowledgeRefreshTrigger?

    /// History-observed refresh construction (round-10 item 3 +
    /// fix N1; `nil` when observation is unavailable OR under UI
    /// tests). Factored (not inline in `init`) so tests drive the
    /// real factory method against in-memory deps — BOTH legs pinned
    /// (presence AND the UITest-nil gate), firing excepted
    /// (`HistoryObserver` offers no seam). The gate lives HERE (not
    /// at the call site) so it can't be bypassed by a second caller.
    @MainActor
    static func makeRefreshTrigger(
        modelContainer: ModelContainer,
        knowledgeStore: KnowledgeStore,
        isUITest: Bool,
        isAIOn: @escaping @MainActor () -> Bool = { true }
    ) -> KnowledgeRefreshTrigger? {
        guard !isUITest else { return nil }
        return try? KnowledgeRefreshTrigger(
            modelContainer: modelContainer,
            // The profile is the coach's. And a locked iPhone reads nothing
            // from Apple Health: a refresh would only drop facts.
            canRefresh: { isAIOn() && UIApplication.shared.isProtectedDataAvailable },
            onNeedsRefresh: { [weak knowledgeStore] in Task { _ = try? await knowledgeStore?.refresh() } }
        )
    }
    #endif
    /// The chat session factory, shared by the chat view model and the
    /// prompt editor (which busts the cached conversation on every
    /// successful write -- round-2 #1).
    let coachSessionFactory: CoachSessionFactory
    /// WP-29 (implementation-plan.md): tier preferences (consent dates,
    /// row toggles, model overrides) backing the AI Models screen and the
    /// chat tier slot. Single instance shared by both, so a toggle flipped
    /// in Settings re-renders the slot without a relaunch.
    let tierSettingsStore: TierSettingsStore
    /// WP-29: the sync bridge `ModelCatalog`'s gating closures read
    /// through (see `CloudGateCache`). Filled at launch and after every
    /// settings mutation (via `AIModelsViewModel.refresh()`).
    let gateCache: CloudGateCache
    /// WP-29: provider-key storage (live Keychain; in-memory under the AI
    /// Models UI-test scenario for determinism).
    let cloudKeys: any CloudKeyStoring
    /// WP-29: 1-token key validation (live HTTPS; stubbed under the UI-test
    /// scenario).
    let keyValidator: any CloudKeyValidating
    /// WP-29: the tier table with app wiring (Keychain reads via the gate
    /// cache, `AvailabilityGate` for on-device, live PCC reads). The chat
    /// tier slot and the AI Models rows read this same instance's gate.
    let modelCatalog: ModelCatalog
    /// WP-79: the units each measurement shows in, chosen in Settings. The
    /// app root hands its preferences to every view (`\.unitPreferences`);
    /// the coach's workout answers read them at call time.
    let unitSettings: UnitSettings
    /// WP-156: the coach's run goals, and the link that sends them and the
    /// units to the watch.
    let runGoals: RunGoalsStore
    let watchLink: WatchLink
    /// WP-81: the Data tab's last known numbers, shown at launch while the
    /// fresh ones load. Memory-only under `-UITest*`, so no launch inherits
    /// another's.
    let dataTabValues: DataTabValues
    /// WP-34 (implementation-plan.md): morning-insight preferences + the
    /// notification seam. The notifier is stubbed under
    /// `-UITestStubNotifications` (grants on request) and starts denied
    /// under `-UITestNotificationsDenied`, so the permission flow is
    /// deterministic in UI tests.
    let insightPreferences = InsightPreferences()
    let insightNotifier: any InsightNotifying
    /// WP-34: the tier a morning insight would be served on now, or nil when
    /// none may serve. Read live on each call. The runner routes with this
    /// closure, and Today calls it to say why no insight is coming, so the
    /// two can't disagree. It reads `insightsViaCloud` through
    /// `insightPreferences`, which callers reload first.
    let morningInsightTier: () async -> ModelTier?
    /// The on-device model's live availability: the checker chat and the
    /// insight route read. Today names the cause when nothing routes.
    let coachAvailability: any CoachAvailabilityChecking
    init(launchConfiguration: LaunchConfiguration = .current) {
        self.launchConfiguration = launchConfiguration
        // Round-2 item 7: the catalogue stub sequence (if any) rides in
        // the store so Settings' `.task` needs no branching.
        self.tipStore = TipStore(uiTestStubs: launchConfiguration.tipsStub)

        // WP-33: UI-test launches can ask for a clean Today-panel metric
        // order (see LaunchConfiguration.resetTodayMetrics's doc comment).
        if launchConfiguration.resetTodayMetrics {
            TodayMetricPreferences.reset()
        }
        // Onboarding-skip-Google: a persisted skip outlives UI-test launches (same
        // rule as `resetTodayMetrics` above) — the skip test's cleanup relaunch
        // passes `-UITestResetGoogleSkip` so later suites never inherit it.
        if launchConfiguration.resetGoogleSkip {
            GoogleConnectionSetting().clearSkipped()
        }

        if !launchConfiguration.isUITest {
            Self.forgetAMissingStore(at: try? CoreModel.productionStoreURL())
            Self.moveListsOutOfSettings()
        }
        let container: ModelContainer
        let ephemeral: Bool
        do {
            (container, ephemeral) = try Self.openModelContainer(
                useInMemory: launchConfiguration.useInMemoryContainer
            )
        } catch {
            // Total failure (even memory will not open): nothing can
            // run at all — trap loudly, never limp along storeless.
            fatalError("CoreModel.makeContainer failed even in-memory: \(error)")
        }
        self.modelContainer = container
        self.isStoreEphemeral = ephemeral
        // iCloud sync (private DB: settings and insight prefs; WP-91: coach
        // turns no longer sync, and every sync deletes any left in iCloud).
        // Live CloudKit adapter; hermetic stub injected in tests. Launch
        // auto-sync is gated on `!isUITest` at the call site
        // (HealthLoomApp root `.task`) so UI tests never touch CloudKit.
        // Round-10 item 1: every writer trigger reads the wipe latch
        // (quiesced until relaunch) — engine, insight host, and
        // backfill loop alike.
        self.cloudSync = CloudSyncEngine(
            database: LiveCloudDatabase(),
            isQuiesced: { WipeQuiesce.isLatched }
        )
        self.cloudSyncMonitor = CloudSyncChangeMonitor(engine: cloudSync)
        InsightRunnerHost.quiesceCheck = { WipeQuiesce.isLatched }
        self.healthKitAuth = HealthKitAuth()
        let unitSettings = UnitSettings()
        self.unitSettings = unitSettings
        // A UI test gets goals of its own, so no launch inherits another's.
        let runGoals = RunGoalsStore(file: launchConfiguration.isUITest ? nil : .runGoals)
        self.runGoals = runGoals
        let tierSettings = TierSettingsStore()
        // The coach's goals, so with AI off the watch has none. They come
        // back with it.
        self.watchLink = WatchLink {
            WatchSettings(units: unitSettings.preferences, goals: tierSettings.isAIOn ? runGoals.goals : nil)
        }
        if !launchConfiguration.isUITest { watchLink.start() }
        self.dataTabValues = DataTabValues(file: launchConfiguration.isUITest ? nil : .dataTab)

        let authManager = GoogleAuthManager(
            config: Self.googleAuthConfig,
            httpSession: URLSessionHTTPSession(),
            tokenStore: KeychainStore()
        )
        self.googleAuthManager = authManager

        let reconcileClient: any GoogleReconcileClient
        if launchConfiguration.stubGoogle {
            reconcileClient = StubGoogleReconcileClient(volume: launchConfiguration.stubGoogleVolume)
            self.consentCoordinator = StubGoogleConsentCoordinator()
        } else {
            reconcileClient = GoogleHealthClient(httpSession: URLSessionHTTPSession(), auth: authManager)
            self.consentCoordinator = LiveGoogleConsentCoordinator(authManager: authManager)
        }
        self.googleActivityReader = GoogleActivityReader(client: reconcileClient)

        // WP-18: UI-test/preview runs already force an in-memory
        // `ModelContainer` above (never touching the real on-disk store) --
        // mirror that same choice here so those runs never write a real
        // `SyncLog.json` to this Mac/simulator's Application Support either.
        let syncLogStore = SyncLogStore(
            persistence: launchConfiguration.useInMemoryContainer ? NullSyncLogPersistence() : FileSyncLogPersistence()
        )
        self.syncLogStore = syncLogStore

        // WP-12b: watch-priority conflict resolution (architecture.md D13),
        // installed in the `conflictFilter:` seam WP-09 left on both
        // pipelines. One shared coverage provider (a read-only HealthKit
        // query source), but **one resolver per pipeline** -- the resolver
        // holds per-run drain state (deferred-session links, suppressed
        // counts), and `SyncEngine` runs can overlap `BackfillCoordinator`
        // chunks, so sharing one instance would cross-contaminate their
        // drains (WatchConflictResolver.swift's header documents this rule).
        // Each resolver deletes conflicts through the same `HealthKitWriter`
        // its pipeline writes through, keeping D4's idempotency story in one
        // place. `UserDefaultsWatchPriorityPreference` reads the same key
        // `SettingsView`'s "Prefer workouts already in Apple Health" toggle
        // writes (`WatchPriorityPreferences`, Settings/) -- default ON.
        let watchCoverageProvider = HealthKitWatchCoverageProvider()

        let syncWriter = HealthKitWriter()
        let syncEngine = SyncEngine(
            client: reconcileClient,
            writer: syncWriter,
            modelContainer: container,
            conflictFilter: RemovedActivityFilter(
                after: WatchConflictResolver(
                    coverageProvider: watchCoverageProvider,
                    writer: syncWriter,
                    preference: UserDefaultsWatchPriorityPreference()
                ),
                removed: StoredRemovedActivities(),
                watchPriority: UserDefaultsWatchPriorityPreference()
            ),
            runRecorder: SyncEngineLogRecorder(store: syncLogStore),
            // Third-party r9: post-wipe Sync Now no-ops (a foreground sync would
            // resurrect wiped HealthKit samples and write through the unlinked
            // store handle). Same latch every other writer trigger reads.
            isQuiesced: { WipeQuiesce.isLatched }
        )
        self.syncEngine = syncEngine
        // WP-89: Sync Now continues in the background under iOS's
        // continued-processing task. UI tests keep UIKit's assertion: the
        // simulator refuses the task, and the run must not wait on it.
        self.foregroundSync = ForegroundSync(
            engine: syncEngine,
            backgroundTime: launchConfiguration.isUITest ? .system : .continuedSync
        )

        // WP-15: same reconcile client + a fresh HealthKitWriter (its own
        // `HKHealthStore` wrapper, but the same underlying store -- HK
        // access isn't instance-scoped) + the same container, so both
        // pipelines dedupe against the exact same HealthKit data per
        // architecture.md D4. `syncEngine` doubles as the `BackfillBusyProbe`
        // (zero-code conformance, `SyncEngine+BackfillBusyProbe.swift`).
        let backfillWriter = HealthKitWriter()
        self.backfillCoordinator = BackfillCoordinator(
            types: Self.backfillTypes,
            client: reconcileClient,
            writer: backfillWriter,
            modelContainer: container,
            conflictFilter: RemovedActivityFilter(
                after: WatchConflictResolver(
                    coverageProvider: watchCoverageProvider,
                    writer: backfillWriter,
                    preference: UserDefaultsWatchPriorityPreference()
                ),
                removed: StoredRemovedActivities(),
                watchPriority: UserDefaultsWatchPriorityPreference()
            ),
            // Round-4-sync item 4: the coordinator consults the live
            // Settings toggles per chunk (same `filteredForSync` source
            // as the foreground sync) — a mid-walk toggle takes effect
            // without rebuilding anything.
            disabledTypes: { SyncPreferences().disabledTypes },
            busyProbe: syncEngine,
            // Round-10 item 1: no new loops once a wipe has latched
            // (a running loop is stopped by the wipe's quiesce step), and
            // none for someone who goes without Google (WP-178).
            isQuiesced: { WipeQuiesce.isLatched || GoogleConnectionSetting.isSkippedNow }
        )

        if launchConfiguration.stubGoogleVolume {
            StubGoogleReconcileClient.seedHistory(in: container)
        }
        if launchConfiguration.seedDashboardData {
            // The seeded activities come back even if an earlier test
            // removed them (WP-168).
            try? FileManager.default.removeItem(at: StoredRemovedActivities.fileURL)
            Self.seedDashboardFixtures(in: container)
        }

        // WP-30 F3: scrub only rides with the scripted coach (the one
        // consumer), never standalone — the flag must not be able to wipe
        // a real on-disk transcript via a stray launch argument.
        if launchConfiguration.scrubChat && launchConfiguration.scriptedCoach {
            Self.scrubChatHistory(in: container)
        }

        // WP-25: production chat stack. `HealthKitReadStore()` takes its own
        // `HKHealthStore` (its documented posture); authorization for the
        // read set stays with the app's existing HealthKit screens, and
        // `refresh()` simply reads empty until granted.
        let knowledgeStore = KnowledgeStore(
            modelContainer: container,
            healthReadStore: HealthKitReadStore(),
            isQuiesced: { WipeQuiesce.isLatched }
        )
        self.knowledgeStore = knowledgeStore
        // Round-10 item 3: the trigger that feeds non-Coach users —
        // sync writes (`SyncState`/`LocalSample` history) refresh the
        // profile WITHOUT opening chat, so insights and the You tab
        // stop starving. Trigger-only (no launch refresh): a launch
        // read would run pre-authorization (empty) and burn launch
        // budget; the trigger fires exactly when sync lands data.
        // `try?`: a trigger that can't observe degrades to today's
        // posture (Coach warm-up still refreshes), never a launch
        // failure. Pinned present (not firing — `HistoryObserver`
        // offers no seam) by the test below.
        // Not created under UI tests (proven by YouTab failure): UI
        // flows never sync (nothing to observe) and seed hermetic
        // fixtures — any observer fire rebuilds the profile from
        // derivation and drops non-correction fixture fields, so
        // observation actively fights fixture determinism there.
        #if compiler(>=6.4)
        self.refreshTrigger = Self.makeRefreshTrigger(
            modelContainer: container,
            knowledgeStore: knowledgeStore,
            isUITest: launchConfiguration.isUITest,
            isAIOn: { tierSettings.isAIOn }
        )
        #endif
        if launchConfiguration.seedYouTab {
            Self.seedYouTabFixtures(in: container)
        }
        let promptManager = PromptManager(modelContainer: container)
        self.promptManager = promptManager
        let contextAssembler = ContextAssembler(modelContainer: container)

        // WP-29 tier wiring. The UI-test scenario scripts every gate input
        // (PCC + Claude rows live, stubbed availability/quota/validator,
        // in-memory keys, scrubbed preferences + scenario seed) so the
        // consent/key flows are deterministic on a simulator where the real
        // gates never pass; production reads the live stores.
        // `UserDefaults.standard` outlives UI-test launches: a tier one
        // test picked must not become the next test's serving tier, nor AI
        // turned off by one stay off for the rest.
        if launchConfiguration.isUITest {
            tierSettings.setChatTier(nil)
            tierSettings.setAIOn(true)
        }
        self.tierSettingsStore = tierSettings
        let gates = CloudGateCache()
        self.gateCache = gates
        let cloudKeys: any CloudKeyStoring
        let keyValidator: any CloudKeyValidating
        let modelCatalog: ModelCatalog
        if let scenario = launchConfiguration.aiModelsScenario {
            TierSettingsStore.resetAll()
            // The store above was built before the wipe, so its F1 mirrors
            // still hold pre-reset values — resync before seeding.
            tierSettings.resyncFromDefaults()
            cloudKeys = InMemoryCloudKeyStore()
            switch scenario {
            case .clean:
                keyValidator = StubCloudKeyValidator(result: .valid)
            case .invalidKey:
                keyValidator = StubCloudKeyValidator(result: .invalidKey)
            case .pccOn:
                keyValidator = StubCloudKeyValidator(result: .valid)
                tierSettings.recordConsent(for: .privateCloudCompute)
                tierSettings.setTurnedOn(true, for: .privateCloudCompute)
            }
            modelCatalog = ModelCatalog(
                onDeviceAvailable: { true },
                isAIOn: { tierSettings.isAIOn },
                hasConsent: { gates.hasConsent($0) },
                hasKey: { gates.hasKey($0) },
                pccAvailable: { true },
                pccQuota: { .ok },
                liveTiers: [.onDevice, .privateCloudCompute, .claude]
            )
            // Seed the cache from the (just-scrubbed, maybe seeded)
            // preferences so the first render agrees with the gate.
            for tier in ModelTier.allCases {
                gates.setConsent(tierSettings.hasConsent(for: tier), for: tier)
            }
        } else {
            cloudKeys = KeychainStore()
            keyValidator = LiveCloudKeyValidator()
            // WP-29 F2: consent is synchronously readable (`UserDefaults`),
            // so seed it inline before the catalog exists — the chat tier
            // slot can render on the first frame without waiting for the
            // `Task` below. Only the Keychain presence reads (async) stay
            // in the fire-and-forget fill; the settings screen re-fills on
            // every appear via `AIModelsViewModel.refresh()`.
            for tier in ModelTier.allCases {
                gates.setConsent(tierSettings.hasConsent(for: tier), for: tier)
            }
            modelCatalog = ModelCatalog.live(
                isAIOn: { tierSettings.isAIOn },
                hasConsent: { gates.hasConsent($0) },
                hasKey: { gates.hasKey($0) },
                liveTiers: Self.productionLiveTiers
            )
            // Fill Keychain presence for readers that never visit the
            // settings screen (the chat tier slot).
            let fillKeys = cloudKeys
            let fillGates = gates
            Task {
                await Self.fillKeyPresence(keys: fillKeys, gates: fillGates)
            }
        }
        self.cloudKeys = cloudKeys
        self.keyValidator = keyValidator
        self.modelCatalog = modelCatalog

        // Both selections switch on the one precomputed mode (round-2
        // #11) -- no re-derived flag precedence here. The scripted double
        // is a plain always-compiled type (the `StubGoogleReconcileClient`
        // precedent), so selection is purely runtime, identical in Debug
        // and Release.
        let coachSessionFactory: CoachSessionFactory
        // Tiers the factory serves (the chat orchestrator's map holds only
        // these). Claude and, while entitled, the Apple cloud are wired in
        // the live mode only (WP-125, `liveCoachProviders`): the UI-test modes
        // script on-device and leave every cloud tier fail-closed.
        let wiredCoachTiers: Set<ModelTier>
        let availabilityChecker: any CoachAvailabilityChecking
        switch launchConfiguration.coachSessionMode {
        case .live:
            let providers = Self.liveCoachProviders(keys: cloudKeys, settings: tierSettings)
            coachSessionFactory = CoachSessionFactory(providers: providers)
            wiredCoachTiers = Set(providers.keys).union([.onDevice])
            availabilityChecker = LiveCoachAvailabilityChecker()
        case .scripted(let ending):
            // Round-10 item 11: tier-AWARE scripted factory — on-device
            // answers scripted (provider stamps honestly); every other
            // tier fail-closes exactly like production's default factory
            // (the old tier-blind shape answered PCC/Claude turns
            // on-device and persisted a false cloud provider).
            coachSessionFactory = CoachSessionFactory(build: { tier, _, _ in
                if tier == .onDevice {
                    return UITestScriptedCoachSession(ending: ending)
                }
                return UnwiredTierSession(tier: tier)
            })
            wiredCoachTiers = [.onDevice]
            availabilityChecker = FixedCoachAvailabilityChecker(availability: .available)
        case .forced(let availability):
            coachSessionFactory = CoachSessionFactory()
            wiredCoachTiers = [.onDevice]
            availabilityChecker = FixedCoachAvailabilityChecker(availability: availability)
        }
        self.coachSessionFactory = coachSessionFactory
        self.coachAvailability = availabilityChecker
        self.coachChatViewModel = CoachChatViewModel(deps: CoachChatViewModel.Dependencies(
            container: container,
            store: knowledgeStore,
            prompts: promptManager,
            assembler: contextAssembler,
            factory: coachSessionFactory,
            wiredTiers: wiredCoachTiers,
            availability: availabilityChecker,
            tierSettings: tierSettings,
            tierCatalog: modelCatalog,
            workouts: CoachWorkoutReader(
                healthKitAuth: healthKitAuth, modelContainer: container, units: { [unitSettings] in unitSettings.preferences },
                isKeptFromAI: { try knowledgeStore.isAnyExcludedFromAI($0) }
            ).queries,
            runGoals: runGoals,
            units: { [unitSettings] in unitSettings.preferences }
        ))

        // WP-34: notification seam + shared morning-insight runner. The
        // route closure reads live gates on every call (evaluated at
        // scheduling AND re-evaluated at dispatch inside the runner) —
        // PCC needs the catalog gate, consent cache, and the separate
        // cloud opt-in; on-device needs live availability.
        if launchConfiguration.denyNotifications {
            self.insightNotifier = StubInsightNotifier(status: .denied)
        } else if launchConfiguration.stubNotifications {
            self.insightNotifier = StubInsightNotifier(status: .notDetermined)
        } else {
            self.insightNotifier = LiveInsightNotifier()
        }
        // WP-34 CI fix (PR #26): the runner stays out of UI-test launches
        // entirely. Proven by device log: it fired on every scene
        // activation under `-UITest*` flags, and past the once-daily gate
        // (CI wall-clock ≥5am + leftover opt-in from an earlier suite) it
        // does model-availability + HealthKit work on MainActor — starving
        // animation-driven assertions on loaded machines. Unit tests cover
        // the runner scripted; a future generated-insight UI test seeds
        // `DerivedInsight` rows instead of running generation.
        let insightPrefs = self.insightPreferences
        let insightNotify = self.insightNotifier
        let routeInsightTier: () async -> ModelTier? = {
            InsightTierRouter.route(
                isAIOn: tierSettings.isAIOn,
                // Round-7 item 2: AND the AI-Models row toggle —
                // catalog-only input served PCC after switch-off.
                pccRowOn: tierSettings.isTurnedOn(.privateCloudCompute),
                pccTierEnabled: modelCatalog.isEnabled(.privateCloudCompute),
                viaCloudOptIn: insightPrefs.insightsViaCloud,
                pccQuotaExhausted: { if case .exhausted = modelCatalog.pccQuota() { true } else { false } }(),
                onDeviceAvailable: await availabilityChecker.current() == .available
            )
        }
        self.morningInsightTier = routeInsightTier
        if launchConfiguration.isUITest {
            return
        }
        InsightRunnerHost.runner = MorningInsightRunner(deps: MorningInsightRunner.Dependencies(
            container: container,
            prefs: insightPrefs,
            notifier: insightNotify,
            factory: coachSessionFactory,
            assembler: contextAssembler,
            promptManager: promptManager,
            history: ReadinessScoreHistory(),
            availability: availabilityChecker,
            catalog: modelCatalog,
            routeTier: routeInsightTier,
            readInputs: {
                let provider = ReadinessInputsProvider()
                return ReadinessInputsProvider.assemble(await provider.aggregates())
            },
            sharedWithAI: { try knowledgeStore.sharedWithAI($0) },
            isWiping: { WipeQuiesce.isLatched },
            now: Date.init,
            calendar: .current
        ))
    }

    /// One-shot Keychain-presence fill (WP-29 F2: consent is seeded
    /// synchronously in `init`; only this async half runs in the launch
    /// `Task`). `static` (not instance) so the launch `Task` in `init`
    /// doesn't capture a half-initialized `self` -- it takes only what it
    /// reads.
    /// The Claude tier's session source (WP-85). Its configuration is the
    /// model the AI Models row shows (`CloudModelOptions.resolvedModelID`,
    /// the same resolution as the picker), so a model change starts a new
    /// conversation session on that model. The key is read when the session
    /// first answers (`ClaudeCoachSession`).
    private static func claudeProvider(
        keys: any CloudKeyStoring,
        settings: TierSettingsStore
    ) -> CoachSessionFactory.Provider {
        CoachSessionFactory.Provider(
            configuration: {
                CloudModelOptions.resolvedModelID(stored: settings.modelOverride(for: .claude), for: .claude)
                    ?? CloudModelOptions.claudeDefault
            },
            build: { modelID, instructions, tools in
                ClaudeCoachSession(keys: keys, modelID: modelID, instructions: instructions, tools: tools)
            }
        )
    }

    /// WP-178, at every opening: what an earlier install left in the Keychain
    /// goes, and a sign-out Google hasn't confirmed is tried again.
    func settleSavedKeys() async {
        guard !launchConfiguration.isUITest else { return }
        let isCleared = await SavedKeys.clearLeftovers(
            in: cloudKeys, isOnboarded: OnboardingCompletion().isCompleted,
            isUnlocked: UIApplication.shared.isProtectedDataAvailable,
            setGoogleAside: { [googleAuthManager] in try await googleAuthManager.setGrantAside() }
        )
        if isCleared { await Self.fillKeyPresence(keys: cloudKeys, gates: gateCache) }
        _ = try? await googleAuthManager.finishPendingRevocation()
        await googleAuthManager.learnAccountID()
    }

    private static func fillKeyPresence(
        keys: any CloudKeyStoring,
        gates: CloudGateCache
    ) async {
        for tier in ModelTier.allCases {
            if let secretKey = tier.secretKey {
                let present = (try? await keys.get(secretKey)) != nil
                gates.setKeyPresent(present, for: tier)
            }
        }
    }

    /// Deletes every stored chat turn and context snapshot (test-only
    /// hermetic-transcript hook for `-UITestScrubChat`; see the flag's doc
    /// comment — never called in production).
    private static func scrubChatHistory(in container: ModelContainer) {
        let context = ModelContext(container)
        for turn in (try? context.fetch(FetchDescriptor<ChatTurn>())) ?? [] {
            context.delete(turn)
        }
        for snapshot in (try? context.fetch(FetchDescriptor<ContextSnapshot>())) ?? [] {
            context.delete(snapshot)
        }
        try? context.save()
    }

    /// Fresh You-tab view model per presentation (an in-flight correction
    /// draft from a previous visit must never reappear).
    func youViewModel() -> YouViewModel {
        YouViewModel(deps: YouViewModel.Dependencies(
            container: modelContainer, store: knowledgeStore, factory: coachSessionFactory, isAIOn: tierSettingsStore.isAIOn
        ))
    }

    /// Seeds one `KnowledgeProfile` spanning every render state the WP-30
    /// You-tab UI test asserts on: a derived non-clinical field (toggleable),
    /// a derived clinical field (excluded by default, D8), and a pinned user
    /// correction — plus one insight and two chat turns so the Forget tests
    /// have something to clear. Used only under `-UITestYouTab`, never in
    /// production. Keys are stable (not HealthKit-derived) so assertions
    /// don't depend on simulator HealthKit data.
    private static func seedYouTabFixtures(in container: ModelContainer) {
        let context = ModelContext(container)
        context.insert(KnowledgeProfile(sections: [
            ProfileField(
                key: "steps.dailyAverage",
                displayText: "~8,200 steps/day (30-day avg)",
                source: "HealthKit",
                asOf: Date().addingTimeInterval(-3600)
            ),
            ProfileField(
                key: "heart.ecg",
                displayText: "Sinus rhythm on latest ECG",
                source: "Apple Watch",
                asOf: Date().addingTimeInterval(-7200),
                isClinical: true
            ),
            ProfileField(
                key: "user.goal",
                displayText: "Run a marathon",
                source: KnowledgeStore.correctionSourceLabel,
                asOf: Date().addingTimeInterval(-86400)
            ),
        ]))
        context.insert(DerivedInsight(
            text: "Walking consistency is strong.",
            sourceProvider: "onDevice",
            sourceFields: ["steps.dailyAverage"]
        ))
        context.insert(ChatTurn(role: "user", content: "seeded hello"))
        context.insert(ChatTurn(role: "assistant", content: "seeded reply", provider: "onDevice"))
        try? context.save()
    }

    /// Fresh settings-screen view model per presentation (sheet state must
    /// not survive dismissal -- a half-entered key draft from a previous
    /// visit must never reappear).
    func aiModelsViewModel() -> AIModelsViewModel {
        AIModelsViewModel(deps: AIModelsViewModel.Dependencies(
            catalog: modelCatalog,
            settings: tierSettingsStore,
            gates: gateCache,
            keys: cloudKeys,
            validator: keyValidator,
            factory: coachSessionFactory,
            onAITurnedOn: { [knowledgeStore, launchConfiguration] in
                // Nothing kept the profile current while AI was off. A UI
                // test's has facts of its own, which a refresh would drop.
                guard !launchConfiguration.isUITest else { return }
                Task { _ = try? await knowledgeStore.refresh() }
            }
        ))
    }

    /// Seeds `SyncState` rows spanning every render state the WP-10 dashboard
    /// UI test asserts on (ok / error / idle-never-synced -- implementation
    /// -plan.md WP-10's "Tests" line), plus (WP-14) `LocalSample` rows for
    /// the four P1 local-only types so `DashboardUITests` can assert the
    /// "Not in Apple Health" / clinical badges against a seeded container
    /// without a real (or even stubbed) sync ever running -- used only under
    /// `-UITestSeedData` (LaunchConfiguration.swift), never in production.
    private static func seedDashboardFixtures(in container: ModelContainer) {
        let context = ModelContext(container)
        context.insert(SyncState(
            dataType: GoogleDataType.steps.rawValue,
            lastSyncedAt: Date().addingTimeInterval(-9 * 60),
            lastStatus: "ok",
            itemCount: 4213
        ))
        context.insert(SyncState(
            dataType: GoogleDataType.heartRate.rawValue,
            lastSyncedAt: Date().addingTimeInterval(-9 * 60),
            lastStatus: "ok",
            itemCount: 812
        ))
        context.insert(SyncState(
            dataType: GoogleDataType.weight.rawValue
            // lastStatus defaults to "idle", lastSyncedAt stays nil -- never synced.
        ))
        context.insert(SyncState(
            dataType: GoogleDataType.sleep.rawValue,
            lastSyncedAt: Date().addingTimeInterval(-3600),
            lastStatus: "error",
            lastError: "Google 429: rate limited - will retry automatically",
            itemCount: 12
        ))

        // WP-14: one seeded `LocalSample` per local-only type HealthLoom
        // syncs -- Active Zone Minutes and Active Minutes (WP-115: ECG and
        // irregular rhythm are no longer requested) -- so `DashboardUITests`
        // can assert the "Not in Apple Health" rows render off a real
        // `@Query` over `LocalSample`, not a mock.
        context.insert(LocalSample(
            externalID: "seed-azm-1",
            dataType: GoogleDataType.activeZoneMinutes.rawValue,
            payloadJSON: Data("{}".utf8),
            start: Date().addingTimeInterval(-600 - 1800),
            end: Date().addingTimeInterval(-600),
            source: "Fitbit Air"
        ))
        context.insert(LocalSample(
            externalID: "seed-activemin-1",
            dataType: GoogleDataType.activeMinutes.rawValue,
            payloadJSON: Data("{}".utf8),
            start: Date().addingTimeInterval(-300 - 900),
            end: Date().addingTimeInterval(-300),
            source: "Fitbit Air"
        ))

        // WP-12b: one deferred Fitbit exercise session (architecture.md
        // D13.2) so `ActivitiesUITests` can assert the consolidated
        // Activities entry renders from a seeded container. The linked
        // watch workout deliberately does NOT exist in the (empty
        // simulator) HealthKit store -- exercising the view's documented
        // unlinked-session fallback (ActivitiesModels.swift's header). The
        // payload mirrors `SharedLocalPayload`'s persisted shape (the
        // unified local-sample payload — see PagePipeline.swift):
        // `sessionPayload` is the base64 of the Google Exercise session
        // JSON (`ExerciseSessionDecoding.swift`'s wire shape).
        let seedExerciseSession = Data(
            #"{"exerciseType":"RUNNING","displayName":"Run","metricsSummary":{"distanceMillimeters":8000000.0,"caloriesKcal":520.0}}"#.utf8
        )
        context.insert(LocalSample(
            externalID: "seed-exercise-1",
            dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: Data(
                #"{"sessionPayload":"\#(seedExerciseSession.base64EncodedString())"}"#.utf8
            ),
            start: Date().addingTimeInterval(-2 * 3600 - 40 * 60),
            end: Date().addingTimeInterval(-2 * 3600),
            source: "Fitbit Air",
            linkedWatchWorkoutUUID: UUID()
        ))

        try? context.save()
    }
}
