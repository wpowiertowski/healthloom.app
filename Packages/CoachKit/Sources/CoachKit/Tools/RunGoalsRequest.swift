// RunGoalsRequest.swift
//
// WP-156: what the model asked of the `runGoals` tool, parsed and checked,
// purely. Two rules came from the real on-device model:
//
// - A range is read whole or not at all. An end that can't be read must not
//   leave the other standing as an exact goal.
// - The unit of a pace isn't the model's to guess (`PaceUnitRule`). Asked for
//   a pace per mile it dropped the unit, and later in that chat it called a
//   plain "5:10" miles.

import CoreModel
import Foundation

nonisolated enum RunGoalsRequest: Equatable {
    case read
    case clear
    case set(RunGoals)
    case rejected(String)

    /// `recentMessages` are the user's, newest first; `setting` is the unit
    /// their runs are listed in.
    init(_ arguments: RunGoalsTool.Arguments, recentMessages: [String], setting: DistanceUnit) {
        switch arguments.action?.lowercased() {
        case _ where arguments.onlyReads: self = .read
        case "clear": self = .clear
        case nil, "set": self = Self.set(arguments, recentMessages: recentMessages, setting: setting)
        default: self = .rejected("The action must be set, clear or read.")
        }
    }

    private static func set(_ arguments: RunGoalsTool.Arguments, recentMessages: [String], setting: DistanceUnit) -> RunGoalsRequest {
        let paceText = nonBlank(arguments.paceRange), cadenceText = nonBlank(arguments.cadenceRange)
        var pace: RunGoals.Band?
        var cadence: RunGoals.Band?
        if let paceText {
            guard let range = PaceRange(paceText) else {
                return .rejected("Give the pace range as minutes:seconds-minutes:seconds, then /mi or /km.")
            }
            let unit: DistanceUnit
            switch PaceUnitRule.unit(of: range, messages: recentMessages.map(PaceMentions.init), setting: setting) {
            case .known(let known): unit = known
            case .askUser: return .rejected("Ask the user whether that pace is per mile or per kilometer.")
            case .askModel: return .rejected("Give the pace range again with its unit after it, /mi or /km.")
            }
            let perKilometer = 1000 / unit.meters
            pace = RunGoals.Band(range.first * perKilometer, range.second * perKilometer)
            guard RunGoals(pace: pace, cadence: nil) != nil else {
                return .rejected("\(paceText) per \(unit.word) isn't a running pace. Ask the user what they meant.")
            }
        }
        if let cadenceText {
            cadence = cadenceBand(cadenceText)
            guard RunGoals(pace: nil, cadence: cadence) != nil else {
                return .rejected("Give the cadence range in steps per minute as lowest-highest, counting both feet "
                    + "(\(Int(RunGoals.cadenceLimits.lowerBound)) to \(Int(RunGoals.cadenceLimits.upperBound))).")
            }
        }
        guard let goals = RunGoals(pace: pace, cadence: cadence) else {
            return .rejected("Give a pace range, a cadence range, or both.")
        }
        return .set(goals)
    }

    /// "165-175", "165 to 175 spm", "170 steps/min".
    private static func cadenceBand(_ text: String) -> RunGoals.Band? {
        let range = /(\d{2,3})(?:\s*(?:-|–|—|to)\s*(\d{2,3}))?\s*(?:spm|steps?\s*(?:\/|per|a)\s*min(?:ute)?)?\.?/
        guard let match = text.lowercased().trimmingCharacters(in: .whitespaces).wholeMatch(of: range),
              let first = Double(match.1), let second = Double(match.2 ?? match.1)
        else { return nil }
        return RunGoals.Band(first, second)
    }
}

nonisolated extension RunGoalsTool.Arguments {
    /// Asked to read, or nothing at all. Figures without a word are a goal.
    var onlyReads: Bool {
        guard let action else { return nonBlank(paceRange) == nil && nonBlank(cadenceRange) == nil }
        return action.lowercased() == "read"
    }
}

/// The pace range the model passed: "5:20-5:40", "5:20–5:40 /km", "8:35 to
/// 9:07 min per mile", "5:30", "9-9:30" (a whole minute is :00). In seconds,
/// in whatever unit it is meant.
nonisolated private struct PaceRange {
    let first: Double
    let second: Double
    /// The unit written with it.
    let unit: DistanceUnit?

    init?(_ text: String) {
        let range = /(\d{1,2})(?::([0-5]\d))?([^\d:–—-]*?)(?:(?:-|–|—|\bto\b)\s*(\d{1,2})(?::([0-5]\d))?([^\d:–—-]*))?/
        guard let match = text.lowercased().trimmingCharacters(in: .whitespaces).wholeMatch(of: range) else { return nil }
        var units: Set<DistanceUnit> = []
        for words in [match.3, match.6 ?? ""].map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if words.wholeMatch(of: /(?:min(?:ute)?s?)?/) != nil { continue }
            guard let named = words.wholeMatch(of: /(?:min(?:ute)?s?)?\s*(?:\/|per|a)?\s*(k|kms?|kilomet(?:er|re)s?|mi|miles?)\.?/)
            else { return nil }
            units.insert(DistanceUnit(word: named.1))
        }
        guard units.count <= 1 else { return nil }
        unit = units.first
        first = paceSeconds(match.1, match.2)
        second = match.4.map { paceSeconds($0, match.5) } ?? first
        // "5:30-6" ends on the next minute; "5:10-15" means 5:15, or who knows.
        if match.2 != nil, match.4 != nil, match.5 == nil, second <= first || second - first >= 60 { return nil }
    }
}

/// Which unit a pace range is in. A wrong one asks the runner to jog or to
/// sprint, so clear words decide and anything else is a question.
nonisolated private enum PaceUnitRule {
    enum Answer {
        case known(DistanceUnit)
        /// Only the user can say.
        case askUser
        /// The figures are the model's own: it can.
        case askModel
    }

    /// `messages` are the user's, newest first.
    static func unit(of range: PaceRange, messages: [PaceMentions], setting: DistanceUnit) -> Answer {
        guard let source = messages.firstIndex(where: { $0.gives(range) }) else {
            // Not the user's figures: picked or converted by the model, which
            // knows the unit if it writes one.
            if let written = range.unit { return .known(written) }
            return messages.allSatisfy { $0.spokenOf.isSubset(of: [setting]) } ? .known(setting) : .askModel
        }
        // Said since: "no, per mile".
        if let said = messages[..<source].lazy.compactMap(\.stated).first { return .known(said) }
        // Said with the figures. One end alone can be a coincidence ("I ran
        // 5:30 per mile when young"), so it doesn't overrule the model's: if
        // they differ, that's a question.
        if let attached = messages[source].unit(of: range, bothEnds: range.unit != nil) { return .known(attached) }
        if let said = messages[source].stated { return .known(said) }
        // Hints: a "mile" somewhere in the words, the unit the model wrote.
        let spokenOf = messages[...source].reduce(into: Set<DistanceUnit>()) { $0.formUnion($1.spokenOf) }
        let hints = spokenOf.union([range.unit].compactMap(\.self))
        if hints.isSubset(of: [setting]) { return .known(setting) }
        if let written = range.unit, spokenOf == [written] { return .known(written) }
        return .askUser
    }
}

/// What a user's message says about paces.
nonisolated private struct PaceMentions {
    /// Its paces with the unit written with each: "8:35 to 9:07 per mile",
    /// "9-minute miles", "5:20/km". A distance is not a pace: "my 5 km run",
    /// "20 miles a week".
    private var units: [Double: DistanceUnit] = [:]
    /// Its clock figures, with a unit or not.
    private let figures: Set<Double>
    /// The unit it settles on beside its figures: "in miles", "no, per
    /// kilometer", or a few words with a unit in them ("I meant miles").
    let stated: DistanceUnit?
    /// Every unit it speaks of, short of a distance's.
    private(set) var spokenOf: Set<DistanceUnit> = []

    init(_ message: String) {
        let text = message.lowercased()
        // Clock figures take a unit right after them; whole minutes ("9") only
        // with "minute" or "per" between, or they are a distance.
        let clock = /(\d{1,2}):([0-5]\d)(?:\s*(?:-|–|—|to|and|or)\s*(\d{1,2}):([0-5]\d))?[\s-]*(?:min(?:ute)?s?)?[\s-]*(?:(?:per|\/|for\s+a|an?|each|every)\s*)?(?:1\s*)?(miles?|mi|kilomet(?:er|re)s?|kilos?|kms?|k)\b/
        let whole = /\b(\d{1,2})(?:\s*(?:-|–|—|to|and|or)\s*(\d{1,2})(?::([0-5]\d))?)?[\s-]*(?:min(?:ute)?s?[\s-]*(?:(?:per|\/|for\s+a|an?|each|every)\s*)?|(?:per|\/|for\s+a|an?|each|every)\s*)(?:1\s*)?(miles?|mi|kilomet(?:er|re)s?|kilos?|kms?|k)\b/
        let word = /(\d[\s-]*)?\b(miles?|mi|kilomet(?:er|re)s?|kilos?|kms?)\b/
        let statement = /(?:\bin|\bper|\/)\s*(?:1\s*)?(miles?|mi|kilomet(?:er|re)s?|kilos?|kms?)\b/

        var attached: [Range<String.Index>] = []
        figures = Set(text.matches(of: /(\d{1,2}):([0-5]\d)/).map { paceSeconds($0.1, $0.2) })
        for match in text.matches(of: clock) {
            let unit = DistanceUnit(word: match.5)
            units[paceSeconds(match.1, match.2)] = unit
            if let minutes = match.3 { units[paceSeconds(minutes, match.4)] = unit }
            attached.append(match.range)
        }
        for match in text.matches(of: whole) {
            let unit = DistanceUnit(word: match.4)
            // Not the seconds of a clock figure: "9:05 per mile" is no "5".
            let isSeconds = match.range.lowerBound > text.startIndex && text[text.index(before: match.range.lowerBound)] == ":"
            if !isSeconds { units[paceSeconds(match.1, nil)] = unit }
            if let minutes = match.2 { units[paceSeconds(minutes, match.3)] = unit }
            attached.append(match.range)
        }
        // The rest: units that belong to no figure and measure no distance.
        func isFree(_ range: Range<String.Index>) -> Bool { !attached.contains { $0.overlaps(range) } }
        let free = text.matches(of: word).filter { $0.1 == nil && isFree($0.range) }.map { DistanceUnit(word: $0.2) }
        // "How far was that in miles?" asks something else, and beside figures a
        // few words are about them, perhaps a distance ("ten km, 8:35-9:07").
        let isShort = figures.isEmpty && text.split(whereSeparator: \.isWhitespace).count <= 4
        let said = Set(isShort ? free : text.matches(of: statement).filter { isFree($0.range) }.map { DistanceUnit(word: $0.1) })
        stated = said.count == 1 && !text.contains("?") ? said.first : nil
        spokenOf = Set(units.values).union(free)
    }

    /// Whether either end of `range` is a figure in it.
    func gives(_ range: PaceRange) -> Bool {
        [range.first, range.second].contains { figures.contains($0) || units[$0] != nil }
    }

    /// The unit written with the ends of `range`; nil when they have none, or
    /// `bothEnds` must have the same one and don't.
    func unit(of range: PaceRange, bothEnds: Bool) -> DistanceUnit? {
        guard bothEnds else { return units[range.first] ?? units[range.second] }
        return units[range.first] == units[range.second] ? units[range.first] : nil
    }
}

nonisolated private func paceSeconds(_ minutes: Substring, _ seconds: Substring?) -> Double {
    (Double(minutes) ?? 0) * 60 + (seconds.flatMap { Double($0) } ?? 0)
}

nonisolated private extension DistanceUnit {
    /// From a word the patterns above matched: every kilometre one starts
    /// with a k.
    init(word: Substring) {
        self = word.hasPrefix("k") ? .kilometers : .miles
    }

    var word: String { self == .kilometers ? "kilometer" : "mile" }
}
