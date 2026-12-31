// OnboardingSkipGoogleTests.swift
//
// Onboarding-skip-Google: unit pins for the skip flag (single source of truth) and
// background-sync quiescence without credentials. The flow copy and the end-to-end
// skip path ride in `OnboardingUITests.testOnboardingSkipGooglePath` (needs a
// launched app); `FirstSyncView`'s skipped branch is declarative (no logic to unit
// test beyond "never starts a sync", which the UI test proves by reaching Continue
// with no progress shown).

import CoreModel
import Foundation
import GoogleHealthClient
import HealthKit
import SwiftData
import SyncKit
import Testing
@testable import HealthLoom

@Suite("GoogleConnectionSetting persistence")
struct GoogleConnectionSettingTests {
    private func makeDefaults() throws -> EphemeralDefaults {
        try EphemeralDefaults(prefix: "skipgoogle")
    }

    @Test func skipRoundTripsAndStartsClear() throws {
        // Catches: the skip must be explicit and persisted (single source) — a fresh
        // domain reads clear, set reads set, clear reads clear again.
        let ephemeral = try makeDefaults()
        let setting = GoogleConnectionSetting(defaults: ephemeral.defaults)
        #expect(setting.isSkipped == false)
        setting.setSkipped()
        #expect(setting.isSkipped == true)
        // A fresh instance over the same defaults sees it (no reload protocol).
        #expect(GoogleConnectionSetting(defaults: ephemeral.defaults).isSkipped == true)
        setting.clearSkipped()
        #expect(GoogleConnectionSetting(defaults: ephemeral.defaults).isSkipped == false)
    }

    // catches (WP-178): a sign-in left in the Keychain used in the background
    // before setup is done, or for someone who goes without Google.
    @Test func backgroundSyncNeedsSetupAndGoogle() throws {
        let ephemeral = try makeDefaults()
        #expect(!GoogleConnectionSetting.allowsBackgroundSync(defaults: ephemeral.defaults))
        OnboardingCompletion(defaults: ephemeral.defaults).markCompleted()
        #expect(GoogleConnectionSetting.allowsBackgroundSync(defaults: ephemeral.defaults))
        GoogleConnectionSetting(defaults: ephemeral.defaults).setSkipped()
        #expect(!GoogleConnectionSetting.allowsBackgroundSync(defaults: ephemeral.defaults))
    }

    @Test func skipKeyIsIsolatedFromSyncPreferences() throws {
        // Catches: literal drift — the skip key must not collide with the disabled-types
        // key (a collision would wipe toggles on clear, or misread them as skipped).
        let ephemeral = try makeDefaults()
        let prefs = SyncPreferences(defaults: ephemeral.defaults)
        prefs.setEnabled(false, for: .steps)
        GoogleConnectionSetting(defaults: ephemeral.defaults).setSkipped()
        GoogleConnectionSetting(defaults: ephemeral.defaults).clearSkipped()
        #expect(SyncPreferences(defaults: ephemeral.defaults).isEnabled(.steps) == false)
    }
}

/// Minimal recording reconcile client (local to this file — `BGStubReconcileClient`
/// is file-private to `BackgroundSyncTests.swift`).
private final class SkipRecordingReconcileClient: GoogleReconcileClient, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [GoogleDataType] = []

    nonisolated func reconcile(
        type: GoogleDataType,
        since: Date,
        until: Date,
        pageToken: String?
    ) async throws(GoogleHealthClientError) -> Page {
        lock.withLock { calls.append(type) }
        return Page(points: [], nextPageToken: nil)
    }
}

@Suite("BackgroundSync credentials quiescence")
@MainActor
struct BackgroundSyncQuiescenceTests {
    @Test func noCredentialsStaysQuiet() async throws {
        // Catches: without a stored refresh token (skipped or never-consented), a
        // background wake must return [] with zero pulls — the old path minted
        // per-type `.unauthorized` error rows every wake.
        let container = try CoreModel.makeContainer(inMemory: true)
        let client = SkipRecordingReconcileClient()
        let context = BackgroundSyncLaunchContext(
            modelContainer: container,
            syncEngine: SyncEngine(
                client: client,
                writer: HealthKitWriter(),
                modelContainer: container
            ),
            syncableTypes: [.steps, .heartRate],
            hasGoogleCredentials: { false }
        )
        let outcomes = await HealthLoomBackgroundSync.run(context: context)
        #expect(outcomes.isEmpty)
        #expect(client.calls.isEmpty)
        #expect(HealthLoomBackgroundSync.backgroundTaskSucceeded(outcomes))
    }

    @Test func credentialsPresentRunsNormally() async throws {
        // Pin: the gate passes through when credentials exist — a `.localOnly` type
        // upserts with no HealthKit store touch, so this needs no health store double.
        let container = try CoreModel.makeContainer(inMemory: true)
        let client = SkipRecordingReconcileClient()
        let context = BackgroundSyncLaunchContext(
            modelContainer: container,
            syncEngine: SyncEngine(
                client: client,
                writer: HealthKitWriter(),
                modelContainer: container
            ),
            syncableTypes: [.electrocardiogram],
            hasGoogleCredentials: { true }
        )
        let outcomes = await HealthLoomBackgroundSync.run(context: context)
        // One request per day of the window (WP-52), every one for ECG.
        #expect(Set(client.calls) == [.electrocardiogram])
        #expect(outcomes.map(\.dataType) == [.electrocardiogram])
    }
}

@Suite("First sync step")
struct FirstSyncStepTests {
    // catches: the Health-access hint missing after a first sync that
    // stopped on Apple Health permission (WP-88), or shown when nothing did.
    @Test func theHealthHintFollowsANeedsPermissionType() {
        let ok = SyncState(dataType: GoogleDataType.steps.rawValue, lastStatus: SyncStatus.ok.rawValue)
        let failed = SyncState(dataType: GoogleDataType.sleep.rawValue, lastStatus: SyncStatus.error.rawValue)
        let needs = SyncState(dataType: GoogleDataType.weight.rawValue, lastStatus: SyncStatus.needsPermission.rawValue)
        #expect(!FirstSyncView.anyNeedsPermission([]))
        #expect(!FirstSyncView.anyNeedsPermission([ok, failed]))
        #expect(FirstSyncView.anyNeedsPermission([ok, needs]))
    }
}

@Suite("First sync step, review fixes")
struct FirstSyncReviewTests {
    // catches (WP-117 review F2): a first sync where a type failed or was
    // stopped reading as plain "done", or the note shown when all finished.
    @Test func theDidntFinishNoteFollowsAnErrorOrAStop() {
        let ok = SyncState(dataType: GoogleDataType.steps.rawValue, lastStatus: SyncStatus.ok.rawValue)
        let needs = SyncState(dataType: GoogleDataType.weight.rawValue, lastStatus: SyncStatus.needsPermission.rawValue)
        let failed = SyncState(dataType: GoogleDataType.sleep.rawValue, lastStatus: SyncStatus.error.rawValue)
        let stopped = SyncState(dataType: GoogleDataType.heartRate.rawValue, lastStatus: SyncStatus.cancelled.rawValue)
        #expect(!FirstSyncView.anyDidntFinish([ok, needs]))
        #expect(FirstSyncView.anyDidntFinish([ok, failed]))
        #expect(FirstSyncView.anyDidntFinish([ok, stopped]))
    }

    // catches (WP-117 review F1): a successful consent leaving an earlier
    // onboarding skip in place -- the first sync after connecting Google
    // was then gated as "Google skipped" -- or a failed or declined consent
    // clearing it.
    @Test @MainActor func onlyASuccessfulConsentClearsTheSkip() throws {
        let ephemeral = try EphemeralDefaults(prefix: "skiprecord")
        let connection = GoogleConnectionSetting(defaults: ephemeral.defaults)
        connection.setSkipped()
        for result: OnboardingConsentResult in [.cancelled, .workspaceUnsupported, .failure("no")] {
            connection.record(result)
            #expect(connection.isSkipped)
        }
        connection.record(.success)
        #expect(!connection.isSkipped)
    }

    // catches (WP-117 review F5): the first sync -- and every Sync Now --
    // reaching steps, heart rate, weight and sleep only after the rest of
    // the catalogue, leaving Today empty for most of a long first run.
    @Test @MainActor func theTypesTodayLeadsWithSyncFirst() {
        let types = SyncPreferences.firstThe(AppEnvironment.p0Types, of: SyncPreferences.syncableTypes)
        #expect(Array(types.prefix(AppEnvironment.p0Types.count)) == AppEnvironment.p0Types)
        #expect(Set(types) == Set(SyncPreferences.syncableTypes))
        #expect(types.count == SyncPreferences.syncableTypes.count)
        #expect(SyncPreferences.firstThe([.steps, .electrocardiogram], of: [.sleep, .steps]) == [.steps, .sleep])
    }
}
