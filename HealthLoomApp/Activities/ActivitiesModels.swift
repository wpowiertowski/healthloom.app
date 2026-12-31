// ActivitiesModels.swift
//
// WP-12b (implementation-plan.md) step 5 / architecture.md D13.2: the pure
// data shapes + consolidation logic behind the Activities view -- one entry
// per real-world activity: a watch workout is primary with its linked
// Fitbit session's fields inline as a supplement ("supplement, never
// duplicate"), a Fitbit-only workout (imported by HealthLoom as an
// `HKWorkout`) is a full entry of its own, a session whose link is missing
// or stale folds into the readable workout the sync resolver's own rule
// matches it to, and a session belonging to no readable workout (read
// access denied, the workout deleted from Apple Health after deferral, or
// workouts turned off in Health settings) still renders standalone rather
// than vanishing.
//
// Everything in this file is HealthKit-free on purpose: `WorkoutSummary` is
// built *from* `HKWorkout` by `ActivitiesProvider` (the one HealthKit-
// touching file in this folder), so `consolidate(_:supplements:)` and the
// `LocalSample` payload decoding are plain-value logic `HealthLoomTests`
// can drive without an HK store -- the same pure/impure split SyncKit uses
// throughout (MappedDecision vs MappedObject, WatchCoverageIndex vs
// WatchCoverageProvider).

import CoreModel
import Foundation
import SyncKit

/// Which kind of activity an entry is, coarsely -- enough to give each kind
/// its own concrete field on the duration bar (D16.8). The title always
/// names the activity; the family only tells kinds apart at a glance.
enum ActivityFamily: Hashable, CaseIterable {
    /// Running, walking, hiking.
    case onFoot
    /// Swimming, whose distances are in pool lengths' units.
    case water
    /// Surfing, kiting and foiling.
    case surfing
    /// Cycling, rowing, elliptical, stair climbing -- sustained cardio.
    case endurance
    /// Strength, yoga, core, HIIT, and anything unrecognized.
    case training

    /// Fitbit-only sessions carry the API's `Exercise.ExerciseType` enum
    /// ("RUNNING", "SWIMMING_POOL", ...). SyncKit already classifies it into
    /// workout buckets (`TypeMapper.workoutActivityType`, the one table), so
    /// the family derives from the bucket rather than a second enum table.
    /// HealthKit workouts don't come through here -- `ActivitiesProvider`
    /// assigns their family from the real `HKWorkoutActivityType`.
    init(googleExerciseType type: String?) {
        switch TypeMapper.workoutActivityType(forGoogleExerciseType: type) {
        case .running, .walking, .hiking: self = .onFoot
        case .swimming: self = .water
        case .cycling, .rowing, .elliptical, .stairClimbing: self = .endurance
        case .traditionalStrengthTraining, .yoga, .highIntensityIntervalTraining,
             .coreTraining, .other:
            self = .training
        }
    }
}

/// Where a swim happened, from the workout's own metadata.
enum SwimLocation: Hashable {
    case pool
    case openWater

    var label: String {
        switch self {
        case .pool: return "Pool"
        case .openWater: return "Open water"
        }
    }
}

/// Where an activity's data came from, named the same way everywhere in
/// Activities -- rows, the detail header, its figures and chart legends:
/// Google Health for anything from the Google feed (its sessions, and the
/// Fitbit samples and workouts HealthLoom wrote to Apple Health), Apple
/// Watch for the watch, and Apple Health for any other app that saves
/// there (a Hydrow rower).
nonisolated enum ActivitySource: Hashable, Sendable {
    case googleHealth
    case appleWatch
    case appleHealth

    var label: String {
        switch self {
        case .googleHealth: return "Google Health"
        case .appleWatch: return "Apple Watch"
        case .appleHealth: return "Apple Health"
        }
    }

    /// The label, then what recorded it when that says more
    /// ("Apple Health \u{00B7} Hydrow").
    func label(detail: String?) -> String {
        guard let detail, !detail.isEmpty, detail != label else { return label }
        return "\(label) \u{00B7} \(detail)"
    }

    /// A HealthKit sample's origin: HealthLoom's own writes came from the
    /// Google feed.
    init(_ origin: SleepOrigin) {
        switch origin {
        case .fitbit: self = .googleHealth
        case .appleWatch: self = .appleWatch
        case .otherApp: self = .appleHealth
        }
    }
}

/// One HealthKit workout, reduced to what the Activities view renders.
struct WorkoutSummary: Identifiable, Hashable {
    let uuid: UUID
    let activityName: String
    let family: ActivityFamily
    let start: Date
    let end: Date
    /// `HKSource.name` -- e.g. "Workout" (Apple's watch app), "HealthLoom".
    let sourceName: String
    /// The Google session ID HealthLoom stamped on the workout when it
    /// imported it (`MappedMetadata.externalIDKey`); nil for a workout
    /// anything else recorded. The same ID as that session's
    /// `LocalSample.externalID`.
    let externalID: String?
    /// Source device is an Apple Watch (same classification rule as
    /// SyncKit's `ProductTypeWorkoutSourceClassifier`).
    let isAppleWatch: Bool
    /// The workout's own statistics and metadata, when it recorded them --
    /// nil means "not recorded", never zero.
    var distanceMeters: Double? = nil
    var averageHeartRate: Double? = nil
    var swimLocation: SwimLocation? = nil
    /// WP-156: the coach's goals the watch app showed during it.
    var runGoals: RunGoals? = nil
    /// WP-158: the exercises and sets counted on the watch.
    var strengthSets: StrengthSets? = nil
    /// WP-164: metres per second, from the watch's GPS.
    var topSpeed: Double? = nil
    /// WP-174: a kite session's jumps, counted on the watch.
    var kiteJumps: KiteJumps? = nil
    /// HealthKit's type is `.walking` (WP-113's short-walk rule). No
    /// default: a construction site that forgot it would silently turn the
    /// rule off (review F4).
    var isWalk: Bool
    /// HealthLoom's watch app recorded it, so HealthLoom can delete it
    /// (WP-168).
    var isHealthLoomRecording: Bool

    var id: UUID { uuid }

    /// This app wrote it ⇒ an imported Fitbit-only activity, not a watch
    /// recording. Derived from `externalID`, so the two can't disagree.
    var isHealthLoomImport: Bool { externalID != nil }

    /// A Fitbit walk under 10 minutes HealthLoom imported before WP-113
    /// dropped them: hidden (`ShortFitbitWalk`). A watch or another app's
    /// short walk is never touched.
    var isDroppedShortWalk: Bool {
        ShortFitbitWalk.isDroppedImport(externalID: externalID, walking: isWalk, start: start, end: end)
    }

    /// A HealthLoom import is a Google session; otherwise the watch or the
    /// app that saved it.
    var source: ActivitySource {
        if isHealthLoomImport { return .googleHealth }
        return isAppleWatch ? .appleWatch : .appleHealth
    }

    /// "Apple Watch \u{00B7} <watch>", "Apple Health \u{00B7} Hydrow", or
    /// "Google Health" alone -- for an import, `sourceName` is HealthLoom,
    /// the writer rather than the source.
    var sourceLabel: String {
        source == .googleHealth ? source.label : source.label(detail: sourceName)
    }
}

/// One `.exercise` `LocalSample` row (a Fitbit session WP-12b's resolver
/// deferred to a watch workout, architecture.md D13.2), decoded to what the
/// Activities view renders.
struct FitbitActivitySupplement: Identifiable, Hashable {
    let externalID: String
    let start: Date
    let end: Date
    /// Human-readable source label ("Fitbit Air").
    let source: String
    let linkedWatchWorkoutUUID: UUID?
    let activityName: String?
    /// The raw `Exercise.ExerciseType` value, for classification.
    let exerciseType: String?
    let distanceMeters: Double?
    let energyKilocalories: Double?

    var id: String { externalID }

    /// A Fitbit walk under 10 minutes (WP-113, `ShortFitbitWalk`): hidden.
    var isDroppedShortWalk: Bool {
        ShortFitbitWalk.isDropped(googleExerciseType: exerciseType, start: start, end: end)
    }

    /// Google Health, plus the device when the session names one.
    var sourceLabel: String { ActivitySource.googleHealth.label(detail: source) }

    /// Decodes via the shared `LocalSample.decodedExercisePayload` (CoreModel
    /// -- code review 2026-08-28 finding #14: this was a hand-duplicated copy
    /// of the same decode contract CoachKit's `KnowledgeStore` also needs;
    /// both now call the one shared implementation). Every level degrades to
    /// `nil` rather than failing -- the row still renders with dates and
    /// source alone.
    init(sample: LocalSample) {
        self.externalID = sample.externalID
        self.start = sample.start
        self.end = sample.end
        self.source = sample.source
        self.linkedWatchWorkoutUUID = sample.linkedWatchWorkoutUUID

        let fields = sample.decodedExercisePayload
        self.activityName = fields.activityName
        self.exerciseType = fields.exerciseType
        self.distanceMeters = fields.distanceMeters
        self.energyKilocalories = fields.energyKilocalories
    }
}

/// One consolidated Activities-view entry (architecture.md D13.2's "one
/// consolidated activity").
struct ActivityEntry: Identifiable, Hashable {
    enum Kind: Hashable {
        /// A workout read from HealthKit -- watch-recorded, or a Fitbit-only
        /// activity HealthLoom itself imported.
        case workout(WorkoutSummary)
        /// A Google session that belongs to none of the readable workouts
        /// (see this file's header) -- rendered standalone so the activity
        /// never silently disappears.
        case unlinkedFitbitSession
    }

    let id: String
    let kind: Kind
    let title: String
    let start: Date
    let end: Date
    /// "Apple Watch · Workout", "Fitbit Air", ...
    let sourceLabel: String
    /// The linked Fitbit session's fields, shown inline under a watch
    /// workout ("+ 8.0 km · 520 kcal · Fitbit Air") -- D13.2's supplement,
    /// never a second entry.
    let supplement: FitbitActivitySupplement?
    let family: ActivityFamily
    /// The entry's OWN measurements: the workout's statistics, or -- for a
    /// standalone Fitbit session -- that session's fields. A linked
    /// supplement's figures stay on the supplement (D13.2), never here.
    var distanceMeters: Double? = nil
    var averageHeartRate: Double? = nil
    var swimLocation: SwimLocation? = nil
    /// WP-156: the coach's goals for this run, when it had any.
    var runGoals: RunGoals? = nil
    /// WP-158: the exercises and sets of a strength session counted on the watch.
    var strengthSets: StrengthSets? = nil
    /// WP-164: metres per second, from the watch's GPS.
    var topSpeed: Double? = nil
    /// WP-174: a kite session's jumps, counted on the watch.
    var kiteJumps: KiteJumps? = nil
    /// WP-168: every Google session that is a copy of this activity
    /// (`RemovedActivities.isCopy`): removing it removes them all. One that
    /// recorded more is folded under it, but isn't among them.
    var sessionIDs: Set<String> = []

    var duration: TimeInterval { end.timeIntervalSince(start) }

    /// Swims measure distance in pool lengths (metres or yards).
    var isSwim: Bool { family == .water }

    /// Whole minutes, never "0 min" for a real entry.
    var durationText: String {
        "\(max(1, Int(duration / 60))) min"
    }

    /// The row's badges, in reading order: duration always, then only what
    /// was actually recorded (D16's rule: no field the data can't back).
    func badges(units: UnitPreferences) -> [String] {
        var badges = [durationText]
        if let distanceMeters, distanceMeters > 0 {
            badges.append(ActivityFormat.distance(distanceMeters, units: units, inPool: isSwim))
        }
        if let averageHeartRate, averageHeartRate > 0 {
            badges.append("\(Int(averageHeartRate.rounded())) bpm")
        }
        if let swimLocation {
            badges.append(swimLocation.label)
        }
        return badges
    }
}

/// One labelled figure on the activity detail's summary panel (WP-73).
struct ActivityFigure: Equatable {
    let label: String
    let value: String
}

extension ActivityEntry {
    /// The detail screen's summary: the badges' readings, labelled, then
    /// the linked session's own figures under Google Health's name --
    /// still a supplement (D13.2), never merged into the workout's.
    /// `includingSupplement: false` gives the entry's own figures only --
    /// the coach's workout lists, which keep each line short for the
    /// on-device model (WP-107 review F4).
    func figures(units: UnitPreferences, includingSupplement: Bool = true) -> [ActivityFigure] {
        var figures = [ActivityFigure(label: "Duration", value: ActivityFormat.totalDuration(duration))]
        if let distanceMeters, distanceMeters > 0 {
            figures.append(ActivityFigure(label: "Distance", value: ActivityFormat.distance(distanceMeters, units: units, inPool: isSwim)))
        }
        if let topSpeed {
            figures.append(ActivityFigure(label: "Top speed", value: ActivityFormat.speed(topSpeed, units: units)))
        }
        if let kiteJumps {
            figures.append(ActivityFigure(label: "Jumps", value: "\(kiteJumps.count)"))
            figures.append(ActivityFigure(label: "Highest jump", value: ActivityFormat.jumpHeight(kiteJumps.highest, units: units)))
            figures.append(ActivityFigure(label: "Longest in the air", value: ActivityFormat.airTime(kiteJumps.longestAirTime)))
        }
        if let strengthSets {
            figures.append(ActivityFigure(label: "Exercises", value: strengthSets.summary))
        }
        if let averageHeartRate, averageHeartRate > 0 {
            figures.append(ActivityFigure(label: "Avg heart rate", value: "\(Int(averageHeartRate.rounded())) bpm"))
        }
        if let swimLocation {
            figures.append(ActivityFigure(label: "Location", value: swimLocation.label))
        }
        if includingSupplement, let supplement {
            if let distance = supplement.distanceMeters, distance > 0 {
                figures.append(ActivityFigure(
                    label: "\(ActivitySource.googleHealth.label) distance",
                    value: ActivityFormat.distance(distance, units: units, inPool: isSwim)
                ))
            }
            if let energy = supplement.energyKilocalories, energy > 0 {
                figures.append(ActivityFigure(label: "\(ActivitySource.googleHealth.label) energy", value: ActivityFormat.energy(energy, units: units)))
            }
        }
        return figures
    }
}

enum ActivityFormat {
    /// In the user's units (WP-79): a swim in pool lengths ("1,500 m",
    /// "1,640 yd"); otherwise "6.2 km" (whole metres under a kilometre,
    /// "850 m") or "3.9 mi" (two places under a mile, "0.53 mi").
    static func distance(_ meters: Double, units: UnitPreferences, inPool: Bool, locale: Locale = .current) -> String {
        if inPool {
            let lengths = (meters / units.pool.meters).rounded()
            return "\(lengths.formatted(.number.precision(.fractionLength(0)).locale(locale))) \(units.pool.symbol)"
        }
        switch units.distance {
        case .kilometers:
            return meters < 1000
                ? "\(Int(meters.rounded())) m"
                : String(format: "%.1f km", locale: locale, meters / 1000)
        case .miles:
            let miles = meters / units.distance.meters
            return String(format: miles < 1 ? "%.2f mi" : "%.1f mi", locale: locale, miles)
        }
    }

    /// "38.2 km/h", "23.7 mph".
    static func speed(_ metersPerSecond: Double, units: UnitPreferences, locale: Locale = .current) -> String {
        let value = metersPerSecond * 3600 / units.distance.meters
        return "\(value.formatted(.number.precision(.fractionLength(1)).locale(locale))) \(units.distance.speedSymbol)"
    }

    /// "4.1 m", "13 ft".
    static func jumpHeight(_ meters: Double, units: UnitPreferences, locale: Locale = .current) -> String {
        "\(units.distance.jump(meters: meters, locale: locale)) \(units.distance.climbSymbol)"
    }

    /// "22 m", "72 ft": to a whole one, which is more than GPS knows.
    static func jumpDistance(_ meters: Double, units: UnitPreferences, locale: Locale = .current) -> String {
        "\(units.distance.jump(meters: meters, locale: locale, fractionDigits: 0)) \(units.distance.climbSymbol)"
    }

    /// "3.5 s".
    static func airTime(_ seconds: TimeInterval, locale: Locale = .current) -> String {
        "\(seconds.formatted(.number.precision(.fractionLength(1)).locale(locale))) s"
    }

    /// "412 kcal", "1,724 kJ".
    static func energy(_ kilocalories: Double, units: UnitPreferences, locale: Locale = .current) -> String {
        let value = units.energy.value(kilocalories: kilocalories).rounded()
        return "\(value.formatted(.number.precision(.fractionLength(0)).locale(locale))) \(units.energy.symbol)"
    }

    /// "3 h 49 m", or "49 m" under an hour -- the summary line's total.
    static func totalDuration(_ interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        let hours = minutes / 60
        return hours > 0 ? "\(hours) h \(minutes % 60) m" : "\(minutes) m"
    }
}

/// The Activities header line ("7 sessions · 3 h 49 m · 10 days").
struct ActivitySummary: Equatable {
    let sessions: Int
    let totalDuration: TimeInterval
    /// Days from the oldest listed session's day through today, inclusive:
    /// the span the list actually covers, whatever the query window.
    let days: Int

    init(entries: [ActivityEntry], now: Date = Date(), calendar: Calendar = .current) {
        sessions = entries.count
        totalDuration = entries.reduce(0) { $0 + $1.duration }
        if let oldest = entries.map(\.start).min() {
            let span = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: oldest),
                to: calendar.startOfDay(for: now)
            ).day ?? 0
            days = max(1, span + 1)
        } else {
            days = 0
        }
    }

    var parts: [String] {
        [
            sessions == 1 ? "1 session" : "\(sessions) sessions",
            ActivityFormat.totalDuration(totalDuration),
            days == 1 ? "1 day" : "\(days) days",
        ]
    }

    /// The entry whose bar is full.
    static func longest(in entries: [ActivityEntry]) -> ActivityEntry? {
        entries.max { $0.duration < $1.duration }
    }

    /// Each entry's duration as a fraction of the longest listed -- the
    /// duration bar's length (the mockup's "duration as field").
    static func durationFraction(of entry: ActivityEntry, in entries: [ActivityEntry]) -> Double {
        guard let longest = longest(in: entries)?.duration, longest > 0 else { return 0 }
        return min(max(entry.duration / longest, 0), 1)
    }
}

enum ActivityConsolidator {
    /// One entry per activity: every readable workout becomes an entry, with
    /// the Google sessions that belong to it attached as the inline
    /// supplement; every other session becomes a standalone entry. Newest
    /// first.
    ///
    /// Which workout a session belongs to is SyncKit's
    /// `SessionWorkoutMatcher` -- the same rule the coach counts workouts
    /// by, so the two never disagree about a second activity.
    /// `foldsByCoverage` is the watch-priority setting (see the matcher).
    static func consolidate(
        workouts allWorkouts: [WorkoutSummary],
        supplements allSupplements: [FitbitActivitySupplement],
        removed: RemovedActivities,
        policy: WatchConflictPolicy = .default,
        foldsByCoverage: Bool
    ) -> [ActivityEntry] {
        // WP-113: a Fitbit walk under 10 minutes is dropped altogether -- the
        // workout HealthLoom imported before the rule, and its stored
        // session alike (dropping only the workout would bring the session
        // back as a standalone entry).
        // WP-168: what the user removed is dropped the same way.
        let workouts = allWorkouts.filter {
            !$0.isDroppedShortWalk && !removed.containsWorkout($0.uuid, externalID: $0.externalID)
        }
        let supplements = allSupplements.filter { !$0.isDroppedShortWalk }
        let matcher = SessionWorkoutMatcher(
            workouts: workouts.map {
                SessionWorkoutMatcher.Workout(uuid: $0.uuid, start: $0.start, end: $0.end, externalID: $0.externalID)
            },
            policy: policy,
            foldsByCoverage: foldsByCoverage
        )

        // Several sessions can belong to one workout: Google Health can hold
        // two copies of one activity (a Hydrow row the tracker also logged),
        // and the resolver defers both to the same Apple Health workout.
        // They are one activity, so the workout's entry shows the most
        // complete of them and the rest fold away -- rendering the others
        // standalone listed the same row twice.
        func isRemoved(_ session: FitbitActivitySupplement) -> Bool {
            removed.containsSession(
                session.externalID, linkedWorkoutUUID: session.linkedWatchWorkoutUUID,
                start: session.start, end: session.end, foldsByCoverage: foldsByCoverage
            )
        }
        var byWorkout: [UUID: [FitbitActivitySupplement]] = [:]
        var byUnreadableWorkout: [UUID: [FitbitActivitySupplement]] = [:]
        var standalone: [FitbitActivitySupplement] = []
        for supplement in supplements {
            // A readable link always attaches, whatever recorded the
            // workout: the link is ground truth, while `isAppleWatch` is a
            // source-name heuristic that diverges from the classifier
            // whenever `productType` is nil at read time.
            switch matcher.placement(
                externalID: supplement.externalID,
                linkedWorkoutUUID: supplement.linkedWatchWorkoutUUID,
                start: supplement.start,
                end: supplement.end
            ) {
            case .importedAsWorkout:
                continue
            case .workout(let uuid):
                byWorkout[uuid, default: []].append(supplement)
            // WP-168: only a session that belongs to no workout still there
            // can be a removed one's; it may be another recording's copy too.
            case .unreadableWorkout(let uuid):
                if !isRemoved(supplement) { byUnreadableWorkout[uuid, default: []].append(supplement) }
            case .standalone:
                if !isRemoved(supplement) { standalone.append(supplement) }
            }
        }
        let supplementsByWorkoutUUID = byWorkout.compactMapValues(mostComplete)

        var entries: [ActivityEntry] = workouts.map { workout in
            ActivityEntry(
                id: workout.uuid.uuidString,
                kind: .workout(workout),
                title: workout.activityName,
                start: workout.start,
                end: workout.end,
                sourceLabel: workout.sourceLabel,
                supplement: supplementsByWorkoutUUID[workout.uuid],
                family: workout.family,
                distanceMeters: workout.distanceMeters,
                averageHeartRate: workout.averageHeartRate,
                swimLocation: workout.swimLocation,
                runGoals: workout.runGoals,
                strengthSets: workout.strengthSets,
                topSpeed: workout.topSpeed,
                kiteJumps: workout.kiteJumps,
                sessionIDs: Set((byWorkout[workout.uuid] ?? []).filter {
                    RemovedActivities.isCopy(sessionFrom: $0.start, to: $0.end, ofWorkoutFrom: workout.start, to: workout.end)
                }.map(\.externalID))
            )
        }

        // Linked to a workout we couldn't read and matching none we can --
        // surface it standalone (header note), once per workout, so copies
        // of an unreadable workout still show once.
        let groups = standalone.map { [$0] } + byUnreadableWorkout.values
        entries.append(contentsOf: groups.compactMap { copies in
            guard let supplement = mostComplete(copies) else { return nil }
            // Standalone: the session's own distance is the ENTRY's
            // distance (it used to be dropped here, so an 8 km Fitbit run
            // rendered as "40 min" alone).
            return ActivityEntry(
                id: supplement.externalID,
                kind: .unlinkedFitbitSession,
                title: supplement.activityName ?? "Activity",
                start: supplement.start,
                end: supplement.end,
                sourceLabel: supplement.sourceLabel,
                supplement: nil,
                family: ActivityFamily(googleExerciseType: supplement.exerciseType),
                distanceMeters: supplement.distanceMeters,
                sessionIDs: Set(copies.map(\.externalID))
            )
        })

        // Round-7 item 12: deterministic tiebreak. `byUnreadableWorkout`
        // iterates in per-process hash order, so equal-start entries
        // reordered across launches (snapshot flake — the same
        // nondeterminism `KnowledgeStore` sorted away at :359-361).
        // Start dominates; external ID breaks ties, deterministically.
        return entries.sorted {
            if $0.start != $1.start { return $0.start > $1.start }
            return $0.id > $1.id
        }
    }

    /// The session that says the most about one activity: the one with more
    /// recorded figures (distance, energy), then the longer one, then the
    /// lowest external ID so the pick never depends on fetch order.
    static func mostComplete(_ sessions: [FitbitActivitySupplement]) -> FitbitActivitySupplement? {
        func rank(_ session: FitbitActivitySupplement) -> (Int, TimeInterval) {
            let figures = [session.distanceMeters, session.energyKilocalories].compactMap { $0 }.count
            return (figures, session.end.timeIntervalSince(session.start))
        }
        return sessions.min { lhs, rhs in
            let (l, r) = (rank(lhs), rank(rhs))
            if l != r { return l > r }
            return lhs.externalID < rhs.externalID
        }
    }

    /// Chronological day grouping for the view's sections (D13.2's
    /// "chronological, grouped by day"), newest day first.
    static func groupedByDay(
        _ entries: [ActivityEntry],
        calendar: Calendar = .current
    ) -> [(day: Date, entries: [ActivityEntry])] {
        let grouped = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.start) }
        return grouped
            .map { (day: $0.key, entries: $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.day > $1.day }
    }
}
