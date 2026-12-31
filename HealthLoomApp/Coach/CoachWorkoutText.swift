// CoachWorkoutText.swift
//
// WP-77: what the coach's workout tools answer -- the text the model reads
// (and the trace UI shows, D7). Pure: the consolidated Activities entries
// and the detail screen's series in, text out; `CoachWorkoutReader` does
// the reading, and leaves out what the coach may not see
// (`ActivityMetric.forCoach`), so these texts never say that something
// wasn't recorded, only that the coach can't see it. The overview names
// every other measurement with its per-device summary, and any one of them
// breaks down by distance and by minute. Routes never appear.
//
// Each answer is bounded (splits and buckets are capped), so it fits the
// on-device model's context; a larger model asks for more by calling again.

import CoreModel
import CoachKit
import Foundation

enum CoachWorkoutText {
    /// Rows in a distance split table or an overview's time table.
    static let maxSplits = 20
    /// Rows in a measurement's per-minute breakdown.
    static let maxBuckets = 60
    /// Rows in the overview's time table, when there's no distance to split by.
    static let maxOverviewBuckets = 12

    static let readAccessNote = "Some measurements (running power, stride length, ground contact time, vertical "
        + "oscillation and others) aren't readable yet: opening any activity in HealthLoom's Activities tab once "
        + "asks for access."

    // MARK: - List

    static let noWorkouts = "No workouts in the last \(GetWorkoutsTool.windowDays) days."

    /// The `count` most recent of `entries` (the coach's window, newest
    /// first), numbered from 1 -- the numbers `getWorkoutDetail` takes
    /// without a type.
    static func list(_ entries: [ActivityEntry], count: Int, units: UnitPreferences, calendar: Calendar, locale: Locale) -> String {
        guard !entries.isEmpty else { return noWorkouts }
        let listed = numbered(entries).prefix(count)
        var lines = ["Your \(listed.count) most recent workouts of every type (last \(GetWorkoutsTool.windowDays) days), newest "
            + "first, numbered across every type. Pass a type to getWorkouts for one type's workouts with their measurements, "
            + "or one of these numbers with no type to getWorkoutDetail for one workout in full."]
        lines += listed.map { number, entry in line(entry, number: number, units: units, calendar: calendar, locale: locale) }
        if entries.count > listed.count {
            lines.append("\(entries.count - listed.count) older not listed. Pass a type (for example Run) to list only that kind.")
        }
        return lines.joined(separator: "\n")
    }

    /// A list line: heading and the entry's own figures.
    private static func line(_ entry: ActivityEntry, number: Int, units: UnitPreferences, calendar: Calendar, locale: Locale) -> String {
        ([heading(entry, name: "\(number). \(entry.title)", calendar: calendar, locale: locale, withEnd: false)]
            + entry.figures(units: units, includingSupplement: false).map(figureText)).joined(separator: " \u{00B7} ")
    }

    /// Each entry with its number in the list of every type: its
    /// position, newest first.
    static func numbered(_ entries: [ActivityEntry]) -> [(number: Int, entry: ActivityEntry)] {
        entries.enumerated().map { ($0.offset + 1, $0.element) }
    }

    /// The words a model's workout `type` matches on, or nil when it names
    /// no type -- CoachKit's `WorkoutType`, the one definition the tools'
    /// clamp and labels use too (WP-108 review F2).
    static func typeWords(_ type: String?) -> Set<String>? {
        WorkoutType.words(type)
    }

    /// Whether `entry` is a workout of the type `words` name.
    static func matches(_ entry: ActivityEntry, words: Set<String>) -> Bool {
        WorkoutType.matches(title: entry.title, words: words)
    }

    /// No workout of `type`: what types there are, so the model can ask again.
    static func noneOfType(_ type: String, in entries: [ActivityEntry]) -> String {
        "No \(type) workouts in the last \(GetWorkoutsTool.windowDays) days. " + typesRecorded(in: entries)
    }

    /// "Types recorded: Walk (69), Run (7)." -- the titles to pass as a type.
    /// A title that names no type ("Workout", for kinds the app doesn't
    /// map) is left out: passed back, it would list everything (review R2-F2).
    static func typesRecorded(in entries: [ActivityEntry]) -> String {
        var counts: [String: Int] = [:]
        for entry in entries where typeWords(entry.title) != nil { counts[entry.title, default: 0] += 1 }
        guard !counts.isEmpty else { return "No named types recorded." }
        let types = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { "\(OutsideName.line($0.key)) (\($0.value))" }
            .joined(separator: ", ")
        return "Types recorded: \(types)."
    }

    // MARK: - One type, with measurements (WP-107/108)

    /// One listed workout of a type: its number within the type, entry and
    /// series (the measurements its averages come from).
    struct Compared {
        let number: Int
        let entry: ActivityEntry
        let series: [ActivityMetricSeries]
    }

    /// The workouts of the type `words` name, newest first.
    static func ofType(_ words: Set<String>, in entries: [ActivityEntry]) -> [ActivityEntry] {
        entries.filter { matches($0, words: words) }
    }

    /// The newest workouts of one type, numbered within it (1 is the most
    /// recent run), each with its own figures, the average of every sampled
    /// measurement per device and, on foot, the cadence each device's steps
    /// give -- what technique and form are read from. `total` is how many of
    /// the type the window holds.
    static func typedList(
        _ listed: [Compared], type: String, total: Int, units: UnitPreferences, needsReadAccess: Bool, calendar: Calendar,
        locale: Locale
    ) -> String {
        var lines = ["Your last \(listed.count) \"\(type)\" workout\(listed.count == 1 ? "" : "s") (last "
            + "\(GetWorkoutsTool.windowDays) days), newest first, numbered within the type: figures, then each measurement's "
            + "average per device. 1 is the most recent; pass type \"\(type)\" and a number to getWorkoutDetail for one in full."]
        for workout in listed {
            lines.append(line(workout.entry, number: workout.number, units: units, calendar: calendar, locale: locale))
            if let goals = goals(of: workout.entry, units: units, locale: locale) { lines.append("  " + goals) }
            var averages = workout.series.compactMap { averages(of: $0, locale: locale) }
            if workout.entry.family == .onFoot, let cadence = cadence(in: workout, locale: locale) {
                averages.append(cadence)
            }
            lines.append("  " + (averages.isEmpty ? "No measurements the coach can see beyond these figures." : averages.joined(separator: "; ")))
        }
        if total > listed.count {
            // Review F3: say how to reach them -- a typed list stops at six.
            let first = listed.count + 1
            let numbers = first == total ? "number \(total)" : "numbers \(first)\u{2013}\(total)"
            lines.append("\(total - listed.count) older \"\(type)\" workouts not listed: getWorkoutDetail with type \"\(type)\" "
                + "and \(numbers) reads them.")
        }
        if needsReadAccess { lines.append(readAccessNote) }
        return lines.joined(separator: "\n")
    }

    /// Review F6: a run records steps, not cadence, so cadence is each
    /// device's steps over the workout's minutes: "Cadence: Apple Watch 168
    /// steps/min".
    private static func cadence(in workout: Compared, locale: Locale) -> String? {
        let minutes = workout.entry.duration / 60
        guard minutes >= 1, let steps = workout.series.first(where: { $0.metric == .steps }) else { return nil }
        let values = steps.lines.compactMap { line -> String? in
            guard case .cumulative(let total) = line.summary, total > 0 else { return nil }
            return "\(ActivitySource(line.origin).label) \(Int((total / minutes).rounded())) steps/min"
        }
        return values.isEmpty ? nil : "Cadence: " + values.joined(separator: ", ")
    }

    /// "Heart rate: Apple Watch 156 bpm, Google Health 154 bpm" -- sampled
    /// measurements only: a total (steps, energy) has no average.
    private static func averages(of series: ActivityMetricSeries, locale: Locale) -> String? {
        let values = series.lines.compactMap { line -> String? in
            guard case .sampled(let average, _, _) = line.summary else { return nil }
            return "\(ActivitySource(line.origin).label) \(series.format(average, locale: locale))"
        }
        return values.isEmpty ? nil : "\(series.metric.title): " + values.joined(separator: ", ")
    }

    // MARK: - Plans (review F1: the reader's choices, pure and tested)

    /// What a `getWorkouts` call lists.
    enum ListPlan: Equatable {
        case noWorkouts
        /// The newest `count` of every type.
        case everyType(count: Int)
        /// A named type with no workouts; `noneOfType` says so.
        case noneOfType(String)
        /// The newest of a type, numbered within it, and how many there are.
        case ofType(String, picked: [Numbered], total: Int)
    }

    /// A workout with the number the tools give it (review R2-F1: the plan
    /// numbers a type's picks, so the list and `getWorkoutDetail` agree).
    struct Numbered: Equatable {
        let number: Int
        let entry: ActivityEntry
    }

    static func plan(type: String?, count: Int, entries: [ActivityEntry]) -> ListPlan {
        guard !entries.isEmpty else { return .noWorkouts }
        guard let type, let words = typeWords(type) else { return .everyType(count: count) }
        let all = ofType(words, in: entries)
        guard !all.isEmpty else { return .noneOfType(type) }
        let picked = all.prefix(count).enumerated().map { Numbered(number: $0.offset + 1, entry: $0.element) }
        return .ofType(type, picked: picked, total: all.count)
    }

    /// What a `getWorkoutDetail` call reads: the workout and its heading
    /// name ("Run 1", "Workout 3"), or the text saying there's none.
    enum DetailPlan: Equatable {
        case workout(ActivityEntry, name: String)
        case missing(String)
    }

    static func detailPlan(type: String?, number: Int, entries: [ActivityEntry]) -> DetailPlan {
        let words = typeWords(type)
        let named = words == nil ? nil : type
        if let entry = entry(number: number, type: words, in: entries) {
            return .workout(entry, name: "\(named ?? "Workout") \(number)")
        }
        guard let named, let words else { return .missing(noWorkout(number: number, type: nil, count: entries.count)) }
        let count = ofType(words, in: entries).count
        // Review F8: a type with none names the types there are.
        if count == 0, !entries.isEmpty { return .missing(noneOfType(named, in: entries)) }
        return .missing(noWorkout(number: number, type: named, count: count))
    }

    /// The workout a number names: within the type `words` name when given
    /// (1 is the most recent run, WP-108), else across every workout.
    static func entry(number: Int, type words: Set<String>?, in entries: [ActivityEntry]) -> ActivityEntry? {
        let pool = words.map { ofType($0, in: entries) } ?? entries
        return pool.indices.contains(number - 1) ? pool[number - 1] : nil
    }

    /// No workout `number` (of `type`, when given): how many there are.
    static func noWorkout(number: Int, type: String?, count: Int) -> String {
        let kind = type.map { "\($0) workouts" } ?? "workouts"
        guard count > 0 else { return "No \(kind) in the last \(GetWorkoutsTool.windowDays) days." }
        return "There's no \(type ?? "workout") \(number): getWorkouts numbers \(count) \(kind) in the last "
            + "\(GetWorkoutsTool.windowDays) days, 1 being the most recent."
    }

    // MARK: - Detail

    /// One workout: its overview, or -- when `measurement` names one it
    /// recorded -- that measurement's breakdown. `series` are in the units
    /// the figures show in. `name` heads it: "Workout 3" or "Run 1".
    static func detail(
        _ entry: ActivityEntry,
        name: String,
        series: [ActivityMetricSeries],
        units: UnitPreferences,
        measurement: String?,
        needsReadAccess: Bool,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        var lines = [
            heading(entry, name: "\(name): \(entry.title)", calendar: calendar, locale: locale, withEnd: true),
            entry.figures(units: units).map(figureText).joined(separator: " \u{00B7} "),
        ]
        if let goals = goals(of: entry, units: units, locale: locale) { lines.append(goals) }
        if let measurement {
            if let match = Self.series(named: measurement, in: series) {
                lines += breakdown(match, of: entry, series: series, locale: locale)
            } else {
                let recorded = series.map(\.metric.title).joined(separator: ", ")
                lines.append("The coach can't see a measurement called \"\(measurement)\" for it; the Activities tab may show one."
                    + (recorded.isEmpty ? "" : " It can see: \(recorded)."))
            }
        } else {
            lines += overview(of: entry, series: series, locale: locale)
        }
        if needsReadAccess { lines.append(readAccessNote) }
        return lines.joined(separator: "\n")
    }

    private static func overview(of entry: ActivityEntry, series: [ActivityMetricSeries], locale: Locale) -> [String] {
        guard !series.isEmpty else { return ["The coach can see no measurements of it beyond these figures; the Activities tab may show some."] }
        var lines = ["Measurements the coach can see (the Activities tab may show others; pass one as measurement for its breakdown by "
            + "distance and by minute):"]
        lines += series.map { "- \($0.metric.title) \u{2014} " + summaries($0, locale: locale) }
        let heartSeries = series.first { $0.metric == .heartRate }
        let heartRate = heartSeries?.lines.first
        if let splits = DistanceSplits(series: series) {
            lines.append("Splits (\(ActivitySource(splits.line.origin).label) \(splits.metric.title.lowercased())):")
            lines += splits.rows.map { row in
                var parts = [splits.pace(row, locale: locale)]
                if let heartSeries, let heartRate, let bpm = value(of: heartRate, metric: .heartRate, from: row.start, to: row.end) {
                    parts.append("heart rate \(heartSeries.format(bpm, locale: locale))")
                }
                return "- \(splits.label(row, locale: locale)): " + parts.joined(separator: " \u{00B7} ")
            }
        } else if let heartSeries, let heartRate {
            let buckets = TimeBuckets(start: entry.start, end: entry.end, maxRows: maxOverviewBuckets)
            lines.append("Heart rate every \(buckets.minutes) min (\(ActivitySource(heartRate.origin).label)):")
            lines += buckets.rows.compactMap { row in
                value(of: heartRate, metric: .heartRate, from: row.start, to: row.end).map {
                    "- \(buckets.label(row)): \(heartSeries.format($0, locale: locale))"
                }
            }
        }
        return lines
    }

    private static func breakdown(
        _ measured: ActivityMetricSeries, of entry: ActivityEntry, series: [ActivityMetricSeries], locale: Locale
    ) -> [String] {
        let metric = measured.metric
        var lines = ["\(metric.title) \u{2014} " + summaries(measured, locale: locale)]
        func row(_ label: String, from start: Date, to end: Date) -> String? {
            let values = measured.lines.compactMap { line in
                value(of: line, metric: metric, from: start, to: end).map { (line.origin, $0) }
            }
            guard !values.isEmpty else { return nil }
            let text = measured.lines.count == 1
                ? values.map { measured.format($0.1, locale: locale) }
                : values.map { "\(ActivitySource($0.0).label) \(measured.format($0.1, locale: locale))" }
            return "- \(label): " + text.joined(separator: ", ")
        }
        if let splits = DistanceSplits(series: series) {
            lines.append("By distance (\(ActivitySource(splits.line.origin).label) \(splits.metric.title.lowercased())):")
            lines += splits.rows.compactMap { row(splits.label($0, locale: locale), from: $0.start, to: $0.end) }
        }
        let buckets = TimeBuckets(start: entry.start, end: entry.end, maxRows: maxBuckets)
        lines.append(buckets.minutes == 1 ? "By minute:" : "Every \(buckets.minutes) min:")
        lines += buckets.rows.compactMap { row(buckets.label($0), from: $0.start, to: $0.end) }
        return lines
    }

    // MARK: - Pieces

    private static func heading(
        _ entry: ActivityEntry, name: String, calendar: Calendar, locale: Locale, withEnd: Bool
    ) -> String {
        var day = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute().locale(locale)
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        var when = entry.start.formatted(day)
        if withEnd {
            var time = Date.FormatStyle.dateTime.hour().minute().locale(locale)
            time.calendar = calendar
            time.timeZone = calendar.timeZone
            when += "\u{2013}" + entry.end.formatted(time)
        }
        return "\(OutsideName.line(name)) \u{2014} \(when) \u{00B7} \(OutsideName.line(entry.sourceLabel))"
    }

    /// WP-156: what the run was run against, so the coach can say how it
    /// went. Only runs recorded with goals set have any.
    private static func goals(of entry: ActivityEntry, units: UnitPreferences, locale: Locale) -> String? {
        entry.runGoals.map { "Goals you set for it: \($0.summary(unit: units.distance, locale: locale))." }
    }

    private static func figureText(_ figure: ActivityFigure) -> String {
        "\(figure.label) \(figure.value)"
    }

    private static func summaries(_ series: ActivityMetricSeries, locale: Locale) -> String {
        series.lines
            .map { "\(ActivitySource($0.origin).label): \(series.summaryText($0, locale: locale))" }
            .joined(separator: "; ")
    }

    /// The recorded series a model's measurement name means: the title or
    /// case name exactly (ignoring case, spaces and punctuation), else the
    /// first title containing it, or contained in it ("power" on a run).
    static func series(named name: String, in series: [ActivityMetricSeries]) -> ActivityMetricSeries? {
        func key(_ text: String) -> String { text.lowercased().filter(\.isLetter) }
        let wanted = key(name)
        guard !wanted.isEmpty else { return nil }
        return series.first { key($0.metric.title) == wanted || key($0.metric.rawValue) == wanted }
            ?? series.first { key($0.metric.title).contains(wanted) || wanted.contains(key($0.metric.title)) }
    }

    /// A line's value over `[start, end)`: the mean reading for a sampled
    /// metric (nil with none inside), the amount added for a cumulative one.
    static func value(of line: ActivitySeriesLine, metric: ActivityMetric, from start: Date, to end: Date) -> Double? {
        switch metric.style {
        case .sampled:
            let inside = line.points.filter { $0.date >= start && $0.date < end }.map(\.value)
            return inside.isEmpty ? nil : inside.reduce(0, +) / Double(inside.count)
        case .cumulative:
            return runningTotal(line.points, at: end) - runningTotal(line.points, at: start)
        }
    }

    /// A running total's value at `date`, interpolated between its points.
    static func runningTotal(_ points: [ActivitySeriesPoint], at date: Date) -> Double {
        guard let first = points.first, date > first.date else { return 0 }
        guard let after = points.firstIndex(where: { $0.date >= date }) else { return points.last?.value ?? 0 }
        let (a, b) = (points[after - 1], points[after])
        let span = b.date.timeIntervalSince(a.date)
        guard span > 0 else { return b.value }
        return a.value + (b.value - a.value) * date.timeIntervalSince(a.date) / span
    }

    /// When a running total first reaches `target`, interpolated; nil if it never does.
    static func time(_ points: [ActivitySeriesPoint], reaching target: Double) -> Date? {
        guard let after = points.firstIndex(where: { $0.value >= target }) else { return nil }
        guard after > 0 else { return points[after].date }
        let (a, b) = (points[after - 1], points[after])
        let rise = b.value - a.value
        guard rise > 0 else { return b.date }
        return a.date.addingTimeInterval(b.date.timeIntervalSince(a.date) * (target - a.value) / rise)
    }
}

/// Splits by distance, from the longest distance a device recorded: per
/// kilometre or mile (per 100 m or yd in the pool), in the series' own
/// units, widened to keep at most `CoachWorkoutText.maxSplits` rows. A
/// remainder under a tenth of a split joins the last one.
struct DistanceSplits {
    struct Row {
        let from: Double
        let to: Double
        let start: Date
        let end: Date
    }

    let series: ActivityMetricSeries
    let line: ActivitySeriesLine
    /// Split length, in the series' display unit.
    let length: Double
    let rows: [Row]

    var metric: ActivityMetric { series.metric }

    init?(series all: [ActivityMetricSeries]) {
        let candidates = all.filter { [.distance, .cyclingDistance, .swimmingDistance].contains($0.metric) }
        guard let best = candidates.compactMap({ candidate in candidate.lines.first.map { (candidate, $0) } })
            .max(by: { Self.meters($0.0, $0.1) < Self.meters($1.0, $1.1) }) else { return nil }
        let total = Self.total(best.1)
        let base = best.0.metric == .swimmingDistance ? 100.0 : 1.0
        guard total >= base else { return nil }
        let length = base * max(1, (total / base / Double(CoachWorkoutText.maxSplits)).rounded(.up))
        var rows: [Row] = []
        var from = 0.0
        var start = best.1.points.first?.date ?? .distantPast
        while from < total {
            var to = min(from + length, total)
            if total - to < length / 10 { to = total }
            let end = CoachWorkoutText.time(best.1.points, reaching: to) ?? best.1.points.last?.date ?? start
            rows.append(Row(from: from, to: to, start: start, end: end))
            (from, start) = (to, end)
        }
        self.series = best.0
        self.line = best.1
        self.length = length
        self.rows = rows
    }

    private static func total(_ line: ActivitySeriesLine) -> Double {
        if case .cumulative(let total) = line.summary { return total }
        return 0
    }

    /// A line's distance in metres, so a swim in yards and a run in miles
    /// compare by what was covered.
    private static func meters(_ series: ActivityMetricSeries, _ line: ActivitySeriesLine) -> Double {
        let perUnit = series.metric == .swimmingDistance ? series.units.pool.meters : series.units.distance.meters
        return total(line) * perUnit
    }

    /// "0–1 km", "0–1 mi", "200–300 yd".
    func label(_ row: Row, locale: Locale) -> String {
        "\(number(row.from, locale: locale))\u{2013}\(number(row.to, locale: locale)) \(series.unit)"
    }

    /// Pace per km or mile (per 100 m or yd swimming), or speed on a ride.
    func pace(_ row: Row, locale: Locale) -> String {
        let seconds = row.end.timeIntervalSince(row.start)
        let covered = row.to - row.from
        guard seconds > 0, covered > 0 else { return "no time recorded" }
        if metric == .cyclingDistance {
            return ActivityMetric.cyclingSpeed.format(covered / (seconds / 3600), units: series.units, locale: locale)
        }
        let per = metric == .swimmingDistance ? 100.0 : 1.0
        let pace = Int((seconds / covered * per).rounded())
        let unit = metric == .swimmingDistance ? "100 \(series.unit)" : series.unit
        return String(format: "%d:%02d", pace / 60, pace % 60) + " /\(unit)"
    }

    /// Whole lengths in the pool, up to two places otherwise; no unit.
    private func number(_ value: Double, locale: Locale) -> String {
        if metric == .swimmingDistance {
            return "\(Int(value.rounded()))"
        }
        return value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
    }
}

/// Equal time slices from the start, whole minutes long, at most `maxRows`.
struct TimeBuckets {
    struct Row {
        let index: Int
        let start: Date
        let end: Date
    }

    let minutes: Int
    let rows: [Row]

    init(start: Date, end: Date, maxRows: Int) {
        let duration = max(end.timeIntervalSince(start), 60)
        let minutes = max(1, Int((duration / 60 / Double(maxRows)).rounded(.up)))
        let count = Int((duration / Double(minutes * 60)).rounded(.up))
        self.minutes = minutes
        self.rows = (0..<count).map { index in
            Row(
                index: index,
                start: start.addingTimeInterval(Double(index * minutes * 60)),
                end: min(start.addingTimeInterval(Double((index + 1) * minutes * 60)), end)
            )
        }
    }

    func label(_ row: Row) -> String {
        "\(row.index * minutes)\u{2013}\((row.index + 1) * minutes) min"
    }
}
