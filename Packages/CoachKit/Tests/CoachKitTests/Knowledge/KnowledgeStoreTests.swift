// KnowledgeStoreTests.swift
//
// WP-19 "Tests" line: correction pinning wins; staleness (`asOf`) propagation;
// plus integration coverage for `refresh()`'s persistence round-trip and the
// tool-facing summary API (step 4).

@testable import CoachKit
import CoreModel
import Foundation
import SwiftData
import SyncKit
import Testing

@MainActor
private func makeStore(readStore: MockHealthReadStore = MockHealthReadStore()) throws -> (KnowledgeStore, ModelContainer) {
    let container = try CoreModel.makeContainer(inMemory: true)
    let store = KnowledgeStore(
        modelContainer: container,
        healthReadStore: readStore,
        // Fixed, not the host's UserDefaults: workout counts fold by it.
        watchPriority: AlwaysOnWatchPriorityPreference(),
        removedActivities: NoRemovedActivities()
    )
    return (store, container)
}

@Suite("KnowledgeStore.refresh persistence")
@MainActor
struct KnowledgeStoreRefreshTests {
    // catches (WP-179): health facts saved after a wipe began, by a refresh
    // that started before it or after.
    @Test("a refresh saves nothing once a wipe has begun", arguments: [0, 1])
    func aWipeStopsARefresh(checksBeforeTheWipe: Int) async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let container = try CoreModel.makeContainer(inMemory: true)
        var checks = 0
        let store = KnowledgeStore(
            modelContainer: container, healthReadStore: readStore,
            watchPriority: AlwaysOnWatchPriorityPreference(), removedActivities: NoRemovedActivities(),
            isQuiesced: { checks += 1; return checks > checksBeforeTheWipe }
        )
        await #expect(throws: CancellationError.self) { _ = try await store.refresh() }
        #expect(checks == checksBeforeTheWipe + 1)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<KnowledgeProfile>()) == 0)
    }

    @Test("derived fields persist to the single KnowledgeProfile row")
    func persistsDerivedFields() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, container) = try makeStore(readStore: readStore)

        let now = Date()
        let profile = try await store.refresh(now: now)
        #expect(profile.sections.contains { $0.key == KnowledgeDerivation.stepsFieldKey })
        #expect(profile.updatedAt == now)

        // Re-fetch from a fresh context to confirm it actually persisted, not
        // just mutated the in-memory object `refresh()` handed back.
        let context = ModelContext(container)
        let reloaded = try context.fetch(FetchDescriptor<KnowledgeProfile>())
        #expect(reloaded.count == 1)
        #expect(reloaded[0].sections.contains { $0.key == KnowledgeDerivation.stepsFieldKey })
    }

    @Test("staleness: every field from one refresh cycle shares that cycle's asOf")
    func stalenessPropagation() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        readStore.workouts = [
            WorkoutRecord(id: UUID(), start: .now, end: .now.addingTimeInterval(1800), activityName: "Running", totalEnergyKilocalories: nil, totalDistanceMeters: nil, externalID: nil, isWalk: false),
        ]
        let (store, _) = try makeStore(readStore: readStore)

        let firstRun = Date(timeIntervalSince1970: 1_700_000_000)
        let profile = try await store.refresh(now: firstRun)
        #expect(profile.sections.allSatisfy { $0.asOf == firstRun })

        let secondRun = firstRun.addingTimeInterval(3600)
        let updated = try await store.refresh(now: secondRun)
        #expect(updated.sections.allSatisfy { $0.asOf == secondRun })
    }

    @Test("a correction field survives re-derivation for the same key")
    func correctionPinningWins() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, container) = try makeStore(readStore: readStore)

        // Seed a pre-existing profile with a user correction at the same key
        // `stepsField` would otherwise derive.
        let context = ModelContext(container)
        let correction = ProfileField(
            key: KnowledgeDerivation.stepsFieldKey,
            displayText: "Actually more like 9,500/day, my watch undercounts",
            source: KnowledgeStore.correctionSourceLabel,
            asOf: Date(timeIntervalSince1970: 0)
        )
        let seeded = KnowledgeProfile(sections: [correction])
        context.insert(seeded)
        try context.save()

        let profile = try await store.refresh(now: .now)
        let stepsField = profile.sections.first { $0.key == KnowledgeDerivation.stepsFieldKey }
        #expect(stepsField?.displayText == correction.displayText)
        #expect(stepsField?.source == KnowledgeStore.correctionSourceLabel)
        #expect(stepsField?.asOf == correction.asOf, "the correction's own asOf must not be overwritten")
    }

    @Test("duplicate correction-sourced keys degrade instead of crashing")
    func duplicateCorrectionKeysDoNotTrap() async throws {
        // Code review (2026-08-28) finding #1: nothing enforces at most one
        // correction field per key -- a hand-seeded profile (or a future
        // correction-UI bug) can produce two. `refresh()` must not trap.
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let first = ProfileField(
            key: KnowledgeDerivation.stepsFieldKey, displayText: "First correction",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        let second = ProfileField(
            key: KnowledgeDerivation.stepsFieldKey, displayText: "Second correction",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        context.insert(KnowledgeProfile(sections: [first, second]))
        try context.save()

        let profile = try await store.refresh(now: .now)
        let stepsField = profile.sections.first { $0.key == KnowledgeDerivation.stepsFieldKey }
        #expect(stepsField != nil, "must degrade to keeping one of the duplicates, never crash")
    }

    @Test("a correction for a key this cycle didn't derive anything for is still kept")
    func untouchedCorrectionSurvives() async throws {
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let goalField = ProfileField(
            key: "goal.dailySteps",
            displayText: "Goal: 12,000 steps/day",
            source: KnowledgeStore.correctionSourceLabel,
            asOf: .now
        )
        context.insert(KnowledgeProfile(sections: [goalField]))
        try context.save()

        let profile = try await store.refresh(now: .now)
        #expect(profile.sections.contains { $0.key == "goal.dailySteps" && $0.displayText == goalField.displayText })
    }

    @Test("duplicate untouched-correction keys (no derived counterpart) collapse to one, not both")
    func duplicateUntouchedCorrectionKeysDoNotDuplicate() async throws {
        // Code review (2026-09-01): `untouchedCorrections` used to re-filter
        // `profile.sections` directly with no dedup of its own, unlike the
        // `corrections` dictionary a few lines above it. Two correction-sourced
        // fields sharing a key this cycle never derives anything for (e.g. a
        // user goal) would both survive into `profile.sections` every cycle,
        // forever.
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let first = ProfileField(
            key: "goal.dailySteps", displayText: "First goal",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        let second = ProfileField(
            key: "goal.dailySteps", displayText: "Second goal",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        context.insert(KnowledgeProfile(sections: [first, second]))
        try context.save()

        let profile = try await store.refresh(now: .now)
        let matches = profile.sections.filter { $0.key == "goal.dailySteps" }
        #expect(matches.count == 1, "must degrade to keeping one of the duplicates, never both")
    }

    // catches (WP-182): ECG data an earlier build stored coming back into the
    // coach's profile.
    @Test("clinical LocalSample types stay out of the profile")
    func clinicalTypesStayOut() async throws {
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let payload = try! JSONSerialization.data(withJSONObject: ["values": [String: Double]()])
        context.insert(LocalSample(
            externalID: "ecg-1", dataType: GoogleDataType.electrocardiogram.rawValue,
            payloadJSON: payload, start: .now, end: .now, source: "Apple Watch"
        ))
        try context.save()

        let profile = try await store.refresh(now: .now)
        #expect(!profile.sections.contains { $0.isClinical || $0.key.hasPrefix("clinical.") })
    }

    // catches (WP-182): a correction of an ECG fact still on screen after the
    // refresh took the fact away: kept as an ordinary one, and sent.
    @Test("a correction of a clinical fact is neither sent nor kept")
    func clinicalCorrectionStaysOut() async throws {
        let (store, container) = try makeStore()
        try store.pinCorrection(displayText: "My ECG was fine", forKey: "clinical.electrocardiogram")
        let sections = try #require(try ModelContext(container).fetch(FetchDescriptor<KnowledgeProfile>()).first).sections
        #expect(sections.count == 1)
        #expect(sections.includedInAI().isEmpty)
        #expect(try await store.refresh(now: .now).sections.isEmpty)
    }

    @Test("an unlinked exercise sample far outside the 30-day workouts window is never counted")
    func oldUnlinkedExerciseSampleExcluded() async throws {
        // Code review (2026-08-28) findings #4/#10: `refresh()` used to fetch
        // every `LocalSample` ever stored, unfiltered, so an old orphaned
        // exercise session inflated the "last 30 days" workouts count
        // forever. The fetch is now bounded to the widest window any
        // derivation needs.
        let now = Date()
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let payload = try! JSONSerialization.data(withJSONObject: ["values": [String: Double]()])
        context.insert(LocalSample(
            externalID: "old-exercise-1", dataType: GoogleDataType.exercise.rawValue,
            payloadJSON: payload,
            start: now.addingTimeInterval(-400 * 86400), end: now.addingTimeInterval(-400 * 86400 + 1800),
            source: "Fitbit Air"
        ))
        try context.save()

        let profile = try await store.refresh(now: now)
        #expect(!profile.sections.contains { $0.key == KnowledgeDerivation.workoutsFieldKey })
    }
}

/// `KnowledgeProfile` (a `@Model` reference type) has its `Sendable`
/// conformance explicitly unavailable, so it can never be an `async let`/
/// `Task` result type (confirmed by direct compilation, same as
/// `KnowledgeStore.refresh(now:)`'s own internal locking couldn't be
/// `Task<KnowledgeProfile, Error>`-based for the same reason). This helper
/// discards the profile so the reentrancy test below can run two calls
/// concurrently via `async let` and check the *persisted* result afterward
/// instead.
@MainActor
private func refreshDiscardingResult(_ store: KnowledgeStore, now: Date) async throws {
    _ = try await store.refresh(now: now)
}

@Suite("KnowledgeStore.refresh reentrancy")
@MainActor
struct KnowledgeStoreReentrancyTests {
    @Test("overlapping calls always persist the later call's now last, never the earlier one")
    func laterCallWinsRegardlessOfCompletionOrder() async throws {
        // Code review (2026-08-28) finding #3. Delays only the *first*
        // `dailySteps` call (`nextDailyStepsDelayNanoseconds` self-resets) --
        // without the fix, the slow call started with `earlier` would still
        // be mid-flight when the fast call started with `later` finishes and
        // saves, and then finish afterward and overwrite it. With the fix,
        // the later call cannot even start its own read until the earlier
        // one has fully finished and released the lock.
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        readStore.nextDailyStepsDelayNanoseconds = 150_000_000
        let (store, container) = try makeStore(readStore: readStore)

        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = earlier.addingTimeInterval(3600)

        async let first: Void = refreshDiscardingResult(store, now: earlier)
        try await Task.sleep(nanoseconds: 20_000_000) // let the first call acquire the lock and start its slow read
        async let second: Void = refreshDiscardingResult(store, now: later)
        _ = try await (first, second)

        let context = ModelContext(container)
        let reloaded = try context.fetch(FetchDescriptor<KnowledgeProfile>())
        #expect(reloaded.first?.updatedAt == later)
    }
}

@Suite("KnowledgeStore tool-facing summaries")
@MainActor
struct KnowledgeStoreSummaryTests {
    @Test("stepsSummary reflects the most recent refresh, re-sliced to the requested window")
    func stepsSummary() async throws {
        let readStore = MockHealthReadStore()
        let now = Date()
        readStore.steps = [
            DailyQuantityValue(day: now, value: 10000),
            DailyQuantityValue(day: now.addingTimeInterval(-86400), value: 6000),
        ]
        let (store, _) = try makeStore(readStore: readStore)
        _ = try await store.refresh(now: now)
        #expect(store.stepsSummary(days: 30, locale: Locale(identifier: "en_US")).contains("8,000"))
    }

    @Test("summaries degrade to a plain sentence, never a crash, with no data")
    func noDataSentences() async throws {
        let (store, _) = try makeStore()
        _ = try await store.refresh(now: .now)
        #expect(store.stepsSummary(days: 7) == "No step data available for the last 7 days.")
        #expect(store.sleepSummary(nights: 7) == "No sleep data available for the last 7 nights.")
        #expect(store.vitalsSummary() == "No recent vitals available.")
    }

    @Test("a window wider than what refresh() cached never overstates the summary's label")
    func summariesClampToCachedWindow() async throws {
        // Code review (2026-09-01): `cachedSteps`/`cachedSleepSegments`/
        // `cachedWorkouts` only ever hold `stepsWindowDays`/`sleepWindowNights`/
        // `workoutsWindowDays` of data -- a caller-requested window wider than
        // that used to be a no-op over the cache yet still rendered a
        // wider-sounding label (e.g. "(90-day avg)") than the data underneath it.
        let readStore = MockHealthReadStore()
        let now = Date()
        readStore.steps = [DailyQuantityValue(day: now, value: 8000)]
        readStore.sleepSegments = [SleepStageSegment(start: now.addingTimeInterval(-3600), end: now, stage: .core)]
        readStore.workouts = [
            WorkoutRecord(id: UUID(), start: now, end: now.addingTimeInterval(1800), activityName: "Running", totalEnergyKilocalories: nil, totalDistanceMeters: nil, externalID: nil, isWalk: false),
        ]
        let (store, _) = try makeStore(readStore: readStore)
        _ = try await store.refresh(now: now)

        #expect(store.stepsSummary(days: 90).contains("(30-day avg)"))
        #expect(store.sleepSummary(nights: 90).contains("14-night avg"))
    }

    @Test("vitalsSummary combines resting HR and HRV text")
    func vitalsSummary() async throws {
        let readStore = MockHealthReadStore()
        let now = Date()
        readStore.restingHeartRate = [QuantityReading(date: now, value: 55)]
        readStore.heartRateVariability = [QuantityReading(date: now, value: 45)]
        let (store, _) = try makeStore(readStore: readStore)
        _ = try await store.refresh(now: now)
        let summary = store.vitalsSummary()
        #expect(summary.contains("Resting HR"))
        #expect(summary.contains("HRV"))
    }
}

@Suite("KnowledgeStore.readDataTypes")
struct ReadDataTypesTests {
    @Test("names exactly the five HealthKit-backed types WP-19 step 1 specifies")
    func exactReadSet() {
        #expect(Set(KnowledgeStore.readDataTypes) == [
            .steps, .dailyRestingHeartRate, .heartRateVariability, .sleep, .exercise,
        ])
    }

    @Test("never includes a .localOnly type -- those need no HK authorization")
    func excludesLocalOnly() {
        for type in KnowledgeStore.readDataTypes {
            if case .healthKit = type.writability {
                continue
            }
            Issue.record("\(type) is not HealthKit-writable but is in the HK read set")
        }
    }
}

@Suite("KnowledgeStore correction ordering")
@MainActor
struct KnowledgeStoreCorrectionOrderTests {
    @Test("standalone corrections persist in key-sorted order")
    func untouchedCorrectionsAreKeySorted() async throws {
        // `Dictionary.values` order is per-process random; these fields now
        // trim highest-priority with array-index tie-breaks, so hash order
        // would make the surviving correction vary across launches.
        let (store, container) = try makeStore()
        let context = ModelContext(container)
        let zebra = ProfileField(
            key: "user.zebra", displayText: "Zebra goal",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        let apple = ProfileField(
            key: "user.apple", displayText: "Apple goal",
            source: KnowledgeStore.correctionSourceLabel, asOf: .now
        )
        context.insert(KnowledgeProfile(sections: [zebra, apple]))
        try context.save()

        let profile = try await store.refresh(now: .now)
        #expect(profile.sections.map(\.key) == ["user.apple", "user.zebra"])
    }
}

@Suite("KnowledgeStore WP-30 exclusion durability + corrections")
@MainActor
struct KnowledgeStoreExclusionDurabilityTests {
    @Test("a toggled exclusion survives the next refresh")
    func exclusionSurvivesRefresh() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, _) = try makeStore(readStore: readStore)

        _ = try await store.refresh(now: .now)
        #expect(try store.isAnyExcludedFromAI([KnowledgeDerivation.stepsFieldKey]) == false)
        try store.setExcludedFromAI(true, forKey: KnowledgeDerivation.stepsFieldKey)
        _ = try await store.refresh(now: .now.addingTimeInterval(3600))
        #expect(try store.isAnyExcludedFromAI([KnowledgeDerivation.stepsFieldKey]) == true)
        // And toggling back on sticks too.
        try store.setExcludedFromAI(false, forKey: KnowledgeDerivation.stepsFieldKey)
        _ = try await store.refresh(now: .now.addingTimeInterval(7200))
        #expect(try store.isAnyExcludedFromAI([KnowledgeDerivation.stepsFieldKey]) == false)
    }

    // catches (WP-176): a fact the user turned off back with the coach after
    // a refresh that found no data for it (a locked iPhone, a week without
    // any), or its tool answering in between.
    @Test("a choice outlives the data it is about", arguments: [true, false])
    func choiceOutlivesItsData(isTurnedBackOn: Bool) async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, _) = try makeStore(readStore: readStore)
        let key = KnowledgeDerivation.stepsFieldKey

        _ = try await store.refresh(now: .now)
        try store.setExcludedFromAI(true, forKey: key)
        if isTurnedBackOn { try store.setExcludedFromAI(false, forKey: key) }
        readStore.steps = []
        let without = try await store.refresh(now: .now.addingTimeInterval(3600))
        #expect(!without.sections.contains { $0.key == key })
        #expect(try store.isAnyExcludedFromAI([key]) == !isTurnedBackOn)
        store.invalidateCachedExclusions()
        #expect(try store.isAnyExcludedFromAI([key]) == !isTurnedBackOn)
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let back = try await store.refresh(now: .now.addingTimeInterval(7200))
        #expect(back.sections.first { $0.key == key }?.excludedFromAI == !isTurnedBackOn)
    }

    // catches: a turned-off fact whose data is gone with no way to turn it
    // back on, a choice for one lost, or a correction to it sharing it again.
    @Test("without data, a choice can still be seen, made and undone")
    func choicesWithoutData() async throws {
        let readStore = MockHealthReadStore()
        let (store, container) = try makeStore(readStore: readStore)
        let (steps, sleep) = (KnowledgeDerivation.stepsFieldKey, KnowledgeDerivation.sleepDurationFieldKey)
        try store.setExcludedFromAI(true, forKey: steps)
        try store.setExcludedFromAI(true, forKey: sleep)
        try store.setExcludedFromAI(false, forKey: KnowledgeDerivation.workoutsFieldKey)
        func shown() throws -> [String] {
            let profile = try #require(try ModelContext(container).fetch(FetchDescriptor<KnowledgeProfile>()).first)
            return KnowledgeStore.keptWithoutData(in: profile).map(\.name)
        }
        #expect(try shown() == ["Sleep", "Steps"])
        try store.setExcludedFromAI(false, forKey: sleep)
        #expect(try !store.isAnyExcludedFromAI([sleep]))
        #expect(try shown() == ["Steps"])
        try store.pinCorrection(displayText: "~9,000 steps/day", forKey: steps)
        #expect(try store.isAnyExcludedFromAI([steps]))
        #expect(try shown().isEmpty)
    }

    // catches (WP-177): a readiness score made from a kept signal sent to the
    // model, which says as much about it.
    @Test("readiness inputs leave out what is kept from AI")
    func sharedReadinessInputs() throws {
        let (store, _) = try makeStore()
        let all = ReadinessInputs(
            hrvRatio: 1.1, restingHRDeltaBeatsPerMinute: -2, sleepHours: 7, sleepEfficiency: 0.9, priorDayStrain: 0.4
        )
        #expect(try store.sharedWithAI(all) == nil)
        func shared(without key: String) throws -> ReadinessInputs? {
            try store.setExcludedFromAI(true, forKey: key)
            defer { try? store.setExcludedFromAI(false, forKey: key) }
            return try store.sharedWithAI(all)
        }
        var expected = all
        expected.hrvRatio = nil
        #expect(try shared(without: KnowledgeDerivation.heartRateVariabilityFieldKey) == expected)
        expected = all
        expected.restingHRDeltaBeatsPerMinute = nil
        #expect(try shared(without: KnowledgeDerivation.restingHeartRateFieldKey) == expected)
        expected = all
        (expected.sleepHours, expected.sleepEfficiency) = (nil, nil)
        #expect(try shared(without: KnowledgeDerivation.sleepStageSplitFieldKey) == expected)
        expected = all
        expected.priorDayStrain = nil
        #expect(try shared(without: KnowledgeDerivation.workoutsFieldKey) == expected)
        #expect(try shared(without: KnowledgeDerivation.stepsFieldKey) == nil)
        // Kept, without a reading today: still not the phone's own score.
        try store.setExcludedFromAI(true, forKey: KnowledgeDerivation.heartRateVariabilityFieldKey)
        #expect(try store.sharedWithAI(ReadinessInputs(sleepHours: 7)) == ReadinessInputs(sleepHours: 7))
    }

    // catches: a fact without a name, which the You tab would leave out.
    @Test("every fact the profile can hold has a name")
    func everyFactHasAName() {
        let keys = [
            KnowledgeDerivation.stepsFieldKey, KnowledgeDerivation.restingHeartRateFieldKey,
            KnowledgeDerivation.heartRateVariabilityFieldKey, KnowledgeDerivation.sleepDurationFieldKey,
            KnowledgeDerivation.sleepStageSplitFieldKey, KnowledgeDerivation.workoutsFieldKey,
        ] + KnowledgeStore.localOnlyTypes.map {
            KnowledgeDerivation.activityKeyPrefix + $0.rawValue
        }
        let names = keys.map { KnowledgeDerivation.topicName(forKey: $0) }
        #expect(!names.contains(nil))
        #expect(Set(names).count == keys.count)
        #expect(KnowledgeDerivation.topicName(forKey: "user.goal") == nil)
    }

    // catches: a choice made before the choices were kept apart lost with
    // the update, for a fact turned off and for a clinical one turned on.
    @Test("choices made before are taken over")
    func olderChoicesAreTakenOver() async throws {
        let readStore = MockHealthReadStore()
        let (store, container) = try makeStore(readStore: readStore)
        let context = ModelContext(container)
        let steps = KnowledgeDerivation.stepsFieldKey
        context.insert(KnowledgeProfile(sections: [
            ProfileField(key: steps, displayText: "steps", source: "HealthKit", asOf: .now, excludedFromAI: true),
            ProfileField(key: "heart.ecg", displayText: "ecg", source: "HealthKit", asOf: .now, excludedFromAI: false, isClinical: true),
            ProfileField(key: "left.alone", displayText: "x", source: "HealthKit", asOf: .now),
        ]))
        try context.save()
        let profile = try await store.refresh(now: .now)
        #expect(profile.sections.isEmpty)
        #expect(profile.keptFromAI == [steps: true, "heart.ecg": false])
        #expect(try store.isAnyExcludedFromAI([steps]))
    }

    @Test("pinCorrection beats re-derivation and keeps the sharing posture")
    func pinCorrectionBeatsReDerivation() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, _) = try makeStore(readStore: readStore)

        _ = try await store.refresh(now: .now)
        try store.setExcludedFromAI(true, forKey: KnowledgeDerivation.stepsFieldKey)
        try store.pinCorrection(displayText: "~9,000 steps/day (my tracker)", forKey: KnowledgeDerivation.stepsFieldKey)
        let profile = try await store.refresh(now: .now.addingTimeInterval(3600))
        let field = profile.sections.first(where: { $0.key == KnowledgeDerivation.stepsFieldKey })
        #expect(field?.displayText == "~9,000 steps/day (my tracker)")
        #expect(field?.source == KnowledgeStore.correctionSourceLabel)
        #expect(field?.excludedFromAI == true)
    }

    @Test("pinCorrection creates a goal field for a key with no derivation")
    func pinCorrectionCreatesGoal() async throws {
        let (store, container) = try makeStore()
        try store.pinCorrection(displayText: "Run a marathon", forKey: "user.goal")
        let context = ModelContext(container)
        let reloaded = try context.fetch(FetchDescriptor<KnowledgeProfile>())
        #expect(reloaded.count == 1)
        let field = reloaded[0].sections.first(where: { $0.key == "user.goal" })
        #expect(field?.displayText == "Run a marathon")
        #expect(field?.excludedFromAI == false)
    }
}

@Suite("KnowledgeStore about-you fields")
struct KnowledgeStoreAboutYouTests {
    // catches: the next refresh() wiping what the user wrote (it rebuilds
    // every derived field), or the entry never reaching the coach.
    @Test("an entry survives refresh and reaches the coach's context")
    func survivesRefreshAndReachesContext() async throws {
        let readStore = MockHealthReadStore()
        readStore.steps = [DailyQuantityValue(day: .now, value: 8000)]
        let (store, container) = try makeStore(readStore: readStore)
        try store.setAboutYou("  Left knee: no long downhills  ", for: .injuries)
        let profile = try await store.refresh(now: .now)
        let field = try #require(profile.sections.first { $0.key == AboutYouField.injuries.key })
        #expect(field.displayText == "Left knee: no long downhills")
        #expect(field.excludedFromAI == false)
        let assembled = try ContextAssembler(modelContainer: container).assemble(for: .chat, tokenBudget: ContextAssembler.onDeviceTokenBudget, promptTokens: 10)
        #expect(assembled.context.fields.contains { $0.key == AboutYouField.injuries.key })
    }

    // catches: an unbounded entry crowding the health data out of the
    // context (user fields are the last trimmed).
    @Test("an entry is capped at maxLength")
    func capped() throws {
        let (store, container) = try makeStore()
        try store.setAboutYou(String(repeating: "a", count: AboutYouField.maxLength + 50), for: .goals)
        let profile = try #require(try ModelContext(container).fetch(FetchDescriptor<KnowledgeProfile>()).first)
        #expect(profile.sections.first { $0.key == AboutYouField.goals.key }?.displayText.count == AboutYouField.maxLength)
    }

    // catches: clearing a field leaving the old text with the coach, or
    // clearing one field touching the others.
    @Test("empty text removes only that entry")
    func emptyRemoves() throws {
        let (store, container) = try makeStore()
        try store.setAboutYou("Half marathon in May", for: .goals)
        try store.setAboutYou("Rowing, mornings", for: .activityPreferences)
        try store.setAboutYou("   ", for: .goals)
        let profile = try #require(try ModelContext(container).fetch(FetchDescriptor<KnowledgeProfile>()).first)
        #expect(!profile.sections.contains { $0.key == AboutYouField.goals.key })
        #expect(profile.sections.contains { $0.key == AboutYouField.activityPreferences.key })
    }
}

@Suite("KnowledgeStore.profileDataSent")
struct ProfileDataSentTests {
    // catches (stack review F2): the cloud-AI consent sheet's profile list
    // leaving out a type the profile summarizes (it named only "the profile
    // details you've entered" while steps, vitals, sleep, workouts and
    // Fitbit minutes went with every message), or naming one it doesn't:
    // no clinical type (WP-182).
    @Test func namesEveryTypeTheProfileReads() {
        let listed = KnowledgeStore.profileDataSent.map(\.type.rawValue)
        let read = (KnowledgeStore.readDataTypes + KnowledgeStore.localOnlyTypes).map(\.rawValue)
        #expect(listed.sorted() == read.sorted())
        for entry in KnowledgeStore.profileDataSent {
            #expect(!isClinicalType(entry.type), "\(entry.type)")
            #expect(!entry.data.isEmpty)
        }
    }
}
