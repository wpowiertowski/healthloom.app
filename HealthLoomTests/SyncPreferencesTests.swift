// SyncPreferencesTests.swift
//
// WP-17 (implementation-plan.md) "Tests" line: "scope-computation from
// toggle set (pure function); disabled type skipped by `syncAll`." Both
// targets are pure static functions on `SyncPreferences`
// (`HealthLoomApp/Settings/SyncPreferences.swift`) -- tested here directly,
// with no `UserDefaults` involved at all. A second group of tests covers the
// `UserDefaults`-backed instance API itself, using a bound
// `EphemeralDefaults` holder per test so nothing here ever touches
// `UserDefaults.standard` (the real app's defaults).

import Testing
import Foundation
import GoogleHealthClient
import HealthKit
import CoachKit
import CoreModel
@testable import HealthLoom
@testable import SyncKit

@Suite("SyncPreferences - pure functions")
struct SyncPreferencesPureFunctionTests {
    @Test func filterEnabledExcludesDisabledType() async throws {
        let types: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep]
        let disabled: Set<GoogleDataType> = [.weight]

        let result = SyncPreferences.filterEnabled(types, disabled: disabled)

        #expect(result == [.steps, .heartRate, .sleep])
    }

    @Test func filterEnabledWithNothingDisabledReturnsAllTypes() async throws {
        let types: [GoogleDataType] = [.steps, .heartRate, .weight, .sleep]

        let result = SyncPreferences.filterEnabled(types, disabled: [])

        #expect(result == types)
    }

    @Test func filterEnabledWithEverythingDisabledReturnsEmpty() async throws {
        let types: [GoogleDataType] = [.steps, .heartRate]

        let result = SyncPreferences.filterEnabled(types, disabled: [.steps, .heartRate])

        #expect(result.isEmpty)
    }

    @Test func filterEnabledIgnoresDisabledTypesNotInTheInputList() async throws {
        // A disabled type that isn't part of the candidate list at all (e.g.
        // the user disabled `.bodyFat` but this call site only ever syncs
        // the P0 four) must not affect the result.
        let types: [GoogleDataType] = [.steps, .heartRate]

        let result = SyncPreferences.filterEnabled(types, disabled: [.bodyFat])

        #expect(result == types)
    }

    @Test func requiredScopesUnionsAcrossEnabledTypes() async throws {
        // steps -> activityAndFitness, heartRate/weight -> healthMetrics,
        // sleep -> sleep (CoreModel's `GoogleDataType.scope`).
        let enabled: Set<GoogleDataType> = [.steps, .heartRate, .weight, .sleep]

        let scopes = SyncPreferences.requiredScopes(for: enabled)

        #expect(scopes == [.activityAndFitness, .healthMetrics, .sleep])
    }

    @Test func requiredScopesDeduplicatesSameScopeTypes() async throws {
        // heartRate and weight are both `.healthMetrics` -- the union must
        // collapse to one entry, not two.
        let enabled: Set<GoogleDataType> = [.heartRate, .weight]

        let scopes = SyncPreferences.requiredScopes(for: enabled)

        #expect(scopes == [.healthMetrics])
    }

    @Test func requiredScopesOfEmptySetIsEmpty() async throws {
        #expect(SyncPreferences.requiredScopes(for: []).isEmpty)
    }

    // catches: connect asking for fewer scopes than Sync Now reads -- the
    // P0-only request left nutrition reads 403ing (WP-52) -- or for a scope
    // HealthLoom no longer requests (WP-115), and a scope order that shifts
    // between calls.
    @Test func consentScopesCoverEverySyncableTypeInAStableOrder() {
        let scopes = SyncPreferences.consentScopes(for: SyncPreferences.syncableTypes)
        #expect(scopes == GoogleDataType.Scope.allCases.filter(SyncPreferences.requestedScopes.contains))
        #expect(scopes == [.activityAndFitness, .healthMetrics, .sleep, .nutrition])
        #expect(SyncPreferences.consentScopes(for: [.sleep, .steps]) == [.activityAndFitness, .sleep])
    }

    // catches: syncing types Google never returns -- food and total
    // calories logged a red "notAvailableFromGoogle" error on every run --
    // or background sync / the history import keeping their own list that
    // still includes them.
    @Test func syncableTypesLeaveOutWhatGoogleCantReturn() {
        #expect(!SyncPreferences.syncableTypes.contains(.food))
        #expect(!SyncPreferences.syncableTypes.contains(.totalCalories))
        #expect(SyncPreferences.syncableTypes.allSatisfy { $0.isReadableFromGoogle })
        #expect(SyncPreferences.syncableTypes.contains(.heartRateVariability))
        #expect(AppEnvironment.backfillTypes == SyncPreferences.syncableTypes)
    }

    @Test func syncableTypesExcludesEverySkipType() async throws {
        let skipTypes = GoogleDataType.allCases.filter { $0.writability == .skip }

        for type in skipTypes {
            #expect(!SyncPreferences.syncableTypes.contains(type))
        }
        // Sanity: this isn't a vacuous check -- there really are `.skip`
        // types in CoreModel's table (per progress.md's WP-02 entry).
        #expect(!skipTypes.isEmpty)
    }

    // catches: a type HealthLoom can sync, under a scope it requests, left
    // out of the one list (no toggle, never synced).
    @Test func syncableTypesIncludesEveryHealthKitAndLocalOnlyType() async throws {
        for type in GoogleDataType.allCases
        where type.writability != .skip && type.isReadableFromGoogle && SyncPreferences.requestedScopes.contains(type.scope) {
            #expect(SyncPreferences.syncableTypes.contains(type))
        }
    }
}

@Suite("SyncPreferences - instance / UserDefaults persistence")
@MainActor
struct SyncPreferencesInstanceTests {
    /// Every test binds its own `EphemeralDefaults` holder (pre-cleaned
    /// suite, post-cleaned at deinit, janitor-backed at exit) — uniform
    /// with every other suite site (round-2 item 14).
    // Round-2 item 14: uniform ownership — the holder IS the cleanup
    // (pre-clean at init, post-clean at deinit, janitor at exit). The old
    // tuple-with-closure said "cleanup ordering is explicit"; the
    // explicitness that matters is the BINDING (holder alive for the
    // whole test), which `let ephemeral` gives.
    private func makeEphemeralDefaults() throws -> EphemeralDefaults {
        try EphemeralDefaults(prefix: "syncpreferences")
    }

    @Test func freshInstanceHasEveryTypeEnabled() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let preferences = SyncPreferences(defaults: defaults)

        for type in SyncPreferences.syncableTypes {
            #expect(preferences.isEnabled(type))
        }
        #expect(preferences.disabledTypes.isEmpty)
    }

    @Test func disablingATypePersistsAndIsReflectedByIsEnabled() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let preferences = SyncPreferences(defaults: defaults)

        preferences.setEnabled(false, for: .weight)

        #expect(!preferences.isEnabled(.weight))
        #expect(preferences.isEnabled(.steps))
        #expect(preferences.disabledTypes == [.weight])
    }

    @Test func disabledStatePersistsAcrossInstancesOverTheSameDefaults() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let first = SyncPreferences(defaults: defaults)
        first.setEnabled(false, for: .sleep)

        let second = SyncPreferences(defaults: defaults)

        #expect(!second.isEnabled(.sleep))
    }

    @Test func reEnablingRemovesFromDisabledSet() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let preferences = SyncPreferences(defaults: defaults)
        preferences.setEnabled(false, for: .heartRate)
        #expect(!preferences.isEnabled(.heartRate))

        preferences.setEnabled(true, for: .heartRate)

        #expect(preferences.isEnabled(.heartRate))
        #expect(preferences.disabledTypes.isEmpty)
    }

    @Test func filteredForSyncConsultsCurrentDisabledSet() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let preferences = SyncPreferences(defaults: defaults)
        preferences.setEnabled(false, for: .weight)

        let result = preferences.filteredForSync([.steps, .heartRate, .weight, .sleep])

        #expect(result == [.steps, .heartRate, .sleep])
    }

    @Test func requiredScopesToEnableReturnsTheTypesOwnScope() async throws {
        let ephemeral = try makeEphemeralDefaults()
        let defaults = ephemeral.defaults
        let preferences = SyncPreferences(defaults: defaults)

        #expect(preferences.requiredScopes(toEnable: .sleep) == [.sleep])
        #expect(preferences.requiredScopes(toEnable: .steps) == [.activityAndFitness])
    }

    @Test func separateInstancesOverDifferentDefaultsDoNotInterfere() async throws {
        let ephemeralA = try makeEphemeralDefaults()
        let ephemeralB = try makeEphemeralDefaults()
        let defaultsA = ephemeralA.defaults
        let defaultsB = ephemeralB.defaults

        let a = SyncPreferences(defaults: defaultsA)
        let b = SyncPreferences(defaults: defaultsB)

        a.setEnabled(false, for: .steps)

        #expect(!a.isEnabled(.steps))
        #expect(b.isEnabled(.steps))
    }
}

@Suite("SyncPreferences manual sync list")
@MainActor
struct ManualSyncTypesTests {
    @Test func shareSheetsUseFunnelsNeverLiterals() throws {
        // Round-9 items 2+13 (grep pin): both share sheets must route
        // through the funnels — a literal `p0Types` share (or an
        // inline read list) re-strands types the funnel covers.
        var readRefs = 0
        var requestRefs = 0
        for directory in ["HealthLoomApp/Onboarding", "HealthLoomApp/Settings"] {
            for source in try scanSources(in: directory) {
                #expect(
                    !source.code.contains("share: AppEnvironment.p0Types"),
                    "\(source.file) regressed to a p0Types share"
                )
                #expect(
                    !source.code.contains("read: ["),
                    "\(source.file) carries an inline read list"
                )
                readRefs += source.code.components(separatedBy: "healthKitReadTypes").count - 1
                requestRefs += source.code.components(separatedBy: "healthSharingRequest.read").count - 1
            }
        }
        // WP-119 review F7: the read list is defined once and held by the
        // one request definition (`healthSharingRequest`), which the sheet,
        // the launch check and the access report all read. More legitimate
        // uses must not break this; removals do.
        #expect(readRefs >= 2)
        #expect(requestRefs >= 3)
    }

    // catches (WP-122): a second Apple Health request coming back. The
    // activity detail's read-only request turned Flights Climbed's and
    // Respiratory Rate's write permission -- asked in the sheet -- to "not
    // allowed", so the sheet returned after every build. Every request goes
    // through `requestHealthSharing`, both directions at once; nothing in
    // the app asks for one direction alone or calls HealthKit's request
    // itself. (A call split across lines after `(` would slip past the
    // plain-text match; none exists, and the review would catch one.)
    @Test func theAppAsksAppleHealthThroughOneRequest() throws {
        var requestSites: [String] = []
        for source in try scanSources(in: "HealthLoomApp") {
            for banned in [".requestRead(", ".requestWrite(", "requestAuthorization(toShare"] {
                #expect(!source.code.contains(banned), "\(source.file) calls \(banned)")
            }
            if source.code.contains(".requestShareAndRead(") {
                requestSites.append(source.file)
            }
        }
        #expect(requestSites.map { URL(fileURLWithPath: $0).lastPathComponent } == ["SyncPreferences.swift"])
    }

    // catches (WP-169): the watch app asking about a type in one direction
    // where the iPhone asks in two, or about one the iPhone never asks for.
    // The two apps share their answers, so either would undo an answer given
    // on the other and bring its sheet back.
    @Test func theWatchAsksForNothingTheIPhoneDoesNot() throws {
        let request = SyncPreferences.healthSharingRequest
        let (share, read) = try HealthKitAuth().shareAndReadRequest(
            share: request.share, read: request.read, includingWorkoutShare: request.includingWorkoutShare,
            extraRead: request.extraRead
        )
        let types = WatchHealthRequest.share.union(WatchHealthRequest.read)
        #expect(!types.isEmpty)
        for type in types {
            #expect(WatchHealthRequest.share.contains(type) == share.contains(type), "write \(type)")
            #expect(WatchHealthRequest.read.contains(type) == read.contains(type), "read \(type)")
        }
        let asking = try scanSources(in: "HealthLoomWatch").filter { $0.code.contains("requestAuthorization(") }
        #expect(asking.map { URL(fileURLWithPath: $0.file).lastPathComponent } == ["WatchPermissions.swift"])
        #expect(asking.first?.code.contains(
            "requestAuthorization(toShare: WatchHealthRequest.share, read: WatchHealthRequest.read)"
        ) == true)
    }

    // catches (WP-122): the activity detail's reads left out of the one
    // request, so opening an activity would need a sheet of its own.
    @Test func theOneRequestCarriesTheActivityDetailsReads() {
        #expect(SyncPreferences.healthSharingRequest.extraRead == ActivityDetailProvider.readTypes)
    }

    // catches (WP-122 review F1): the coach's profile reading a type the one
    // request never asks to read -- it would read nothing, and the fix
    // would be tempted back to a read-only request of its own.
    @Test func theOneRequestCoversTheCoachsReads() {
        #expect(Set(KnowledgeStore.readDataTypes).isSubset(of: Set(SyncPreferences.healthSharingRequest.read)))
    }

    @Test func readSetCoversTopWeightedSignals() {
        // Round-10 item 2: resting HR + HRV feed the top readiness
        // weights — a future edit dropping them from the read set
        // silently starves the engine (share is not read).
        #expect(SyncPreferences.healthKitReadTypes.contains(.dailyRestingHeartRate))
        #expect(SyncPreferences.healthKitReadTypes.contains(.heartRateVariability))
    }

    @Test func shareRequestCoversFullWritableSet() throws {
        // Round-8 item 1: the share funnel resolves (no throw — a
        // naive all-syncable funnel would break on `.localOnly`
        // types, which have no HealthKit mapping) and covers the
        // pipeline-written spot checks; local-only rows are excluded
        // from the request itself.
        let types = SyncPreferences.healthKitWritableTypes
        #expect(!types.contains(.electrocardiogram)) // localOnly: no HK destination
        #expect(types.contains(.sleep)) // sanity: P0 survives
        let resolved = try HealthKitAuth().authorizedShareTypes(sharing: types, includingWorkoutShare: false)
        for identifier in [
            HKQuantityTypeIdentifier.flightsClimbed,
            HKQuantityTypeIdentifier.restingHeartRate,
            HKQuantityTypeIdentifier.oxygenSaturation,
            HKQuantityTypeIdentifier.vo2Max,
            HKQuantityTypeIdentifier.bodyFatPercentage,
        ] {
            let sampleType = try #require(HKObjectType.quantityType(forIdentifier: identifier))
            #expect(resolved.contains(sampleType), "share set missing \(identifier.rawValue)")
        }
    }

    @Test func manualListCoversEnabledNonP0AndDropsDisabled() async throws {
        // Round-6 item 9: manual Sync Now covers every SYNCABLE type
        // (not just P0) minus disabled. Borrows the real standard key
        // with save/restore (see BackgroundSyncTests' header — nothing
        // else in this target touches it).
        let saved = SyncPreferences().disabledTypes
        defer {
            let restore = SyncPreferences()
            for type in GoogleDataType.allCases {
                restore.setEnabled(!saved.contains(type), for: type)
            }
        }
        // All enabled: a non-P0 syncable row is present…
        var list = SyncPreferences.manualSyncTypes()
        // …and Today's four lead (WP-117 F5: the production call, not just
        // the helper).
        #expect(Array(list.prefix(AppEnvironment.p0Types.count)) == AppEnvironment.p0Types)
        #expect(list.contains(.bodyFat))
        #expect(list.contains(.steps))
        #expect(list == SyncPreferences.filterEnabled(list, disabled: []))
        // …disabling it drops exactly it.
        SyncPreferences().setEnabled(false, for: .bodyFat)
        list = SyncPreferences.manualSyncTypes()
        #expect(!list.contains(.bodyFat))
        #expect(list.contains(.steps))
    }
}
