// RunGoalsToolTests.swift (WP-156)

import CoreModel
import Foundation
import Testing
@testable import CoachKit

/// The app's side of the goals, in memory.
@MainActor
final class RunGoalsBox {
    var stored: RunGoals?
    var suggestion: RunGoalsChange?
    var unit = DistanceUnit.kilometers
    /// Newest first.
    var messages: [String] = []

    var goals: CoachRunGoals {
        CoachRunGoals(
            read: { self.stored }, suggestion: { self.suggestion }, suggest: { self.suggestion = $0 },
            unit: { self.unit }, recentMessages: { self.messages }
        )
    }

    /// The goals the coach suggests.
    var suggested: RunGoals? {
        if case .set(let goals) = suggestion { goals } else { nil }
    }
}

@Suite("Run goals tool")
@MainActor
struct RunGoalsToolTests {
    private let box = RunGoalsBox()
    private var tool: RunGoalsTool { RunGoalsTool(goals: box.goals) }

    // catches (WP-183): the coach changing the goals itself -- on its own, or
    // on words in a workout's name -- or telling the user that it did.
    @Test func itOnlySuggests() async throws {
        let before = RunGoals(pace: .init(300, 310), cadence: nil)
        box.stored = before
        let set = try await tool.call(arguments: .init(action: "set", paceRange: "5:20-5:40", cadenceRange: "165-175"))
        #expect(box.suggested == RunGoals(pace: .init(320, 340), cadence: .init(165, 175)))
        #expect(set.contains("5:20\u{2013}5:40 /km") && set.contains("Nothing has changed yet"))
        let read = try await tool.call(arguments: .init(action: "read"))
        #expect(read.contains("5:00\u{2013}5:10") && read.contains("not accepted yet: "))
        #expect(try await tool.call(arguments: .init(action: "clear")).contains("Nothing has changed yet"))
        #expect(box.suggestion == .clear)
        #expect(try await tool.call(arguments: .init(action: "read")).contains("Removing them is suggested"))
        #expect(box.stored == before)
    }

    // catches: "clear my goals", then "just 5:20 to 5:40", bringing back the
    // cadence the user had dropped.
    @Test func aClearedGoalStaysOutOfTheNextSuggestion() async throws {
        box.stored = RunGoals(pace: .init(300, 310), cadence: .init(165, 175))
        _ = try await tool.call(arguments: .init(action: "clear"))
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:20-5:40"))
        #expect(box.suggested == RunGoals(pace: .init(320, 340), cadence: nil))
    }

    // catches: a suggestion with nothing to change, or an older one left
    // waiting after the user went back on it.
    @Test func nothingToChangeIsNoSuggestion() async throws {
        #expect(try await tool.call(arguments: .init(action: "read")) == "No run goals are set.")
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:20-5:40"))
        #expect(try await tool.call(arguments: .init(action: "clear")) == "No run goals are set.")
        #expect(box.suggestion == nil)
        box.stored = RunGoals(pace: .init(320, 340), cadence: nil)
        _ = try await tool.call(arguments: .init(action: "clear"))
        #expect(try await tool.call(arguments: .init(action: "set", paceRange: "5:20-5:40")).contains("already"))
        #expect(box.suggestion == nil)
    }

    // catches: a mile pace stored as a kilometre one, which would ask a
    // runner in miles to run far too fast.
    @Test func milesAreConverted() async throws {
        box.unit = .miles
        let answer = try await tool.call(arguments: .init(action: "set", paceRange: "8:35-9:07"))
        let pace = try #require(box.suggested?.pace)
        #expect(pace.lower.rounded() == 320)
        #expect(pace.upper.rounded() == 340)
        #expect(answer.contains("8:35\u{2013}9:07 /mi"))
    }

    // catches: a slip by the model replacing good goals, or being answered
    // as if it had worked.
    @Test(arguments: [
        RunGoalsTool.Arguments(action: "set"),
        .init(action: "set", paceRange: " ", cadenceRange: ""),
        .init(action: "set", paceRange: "fast"),
        .init(action: "set", paceRange: "5:75"),
        .init(action: "set", paceRange: "1:05:20"),
        .init(action: "set", paceRange: "0:30-0:40"),
        .init(action: "set", paceRange: "5:20-5:30, then 5:00"),
        .init(action: "set", paceRange: "5:20-5:60"),
        .init(action: "set", paceRange: "5:20-40"),
        .init(action: "set", paceRange: "20-40"),
        .init(action: "set", paceRange: "5:10-15"),
        .init(action: "set", paceRange: "5:30-5"),
        .init(action: "set", paceRange: "105:20"),
        .init(action: "set", paceRange: "5:20 /km-8:40 /mi"),
        .init(action: "set", paceRange: "5:20-5:40", cadenceRange: "quick"),
        .init(action: "set", cadenceRange: "165-1755"),
        .init(action: "set", cadenceRange: "82-88"),
        .init(action: "set", cadenceRange: "quick"),
        .init(action: "set", paceRange: "5:20-5:40", cadenceRange: "16"),
        .init(action: "delete"),
    ]) func aSlipChangesNothing(arguments: RunGoalsTool.Arguments) async throws {
        let before = RunGoals(pace: .init(300, 310), cadence: nil)
        box.stored = before
        #expect(try await tool.call(arguments: arguments).hasPrefix("Nothing was changed."))
        #expect(box.stored == before)
        #expect(box.suggestion == nil)
    }

    // catches: a range written the ways models write one refused, or only one
    // end of it taken.
    @Test(arguments: ["5:20-5:40", "5:20\u{2013}5:40 /km", "5:20 to 5:40 min/km", " 5:40 - 5:20"])
    func rangesInAnyWriting(range: String) async throws {
        _ = try await tool.call(arguments: .init(action: "Set", paceRange: range, cadenceRange: "165 to 175 spm"))
        #expect(box.suggested == RunGoals(pace: .init(320, 340), cadence: .init(165, 175)))
    }

    // catches: a pace in the unit the user named stored in the one their app
    // is set to: "8-minute miles" become a jog, or a kilometre pace a sprint.
    @Test(arguments: [
        (DistanceUnit.kilometers, "8:35-9:07 /mi"), (.kilometers, "8:35-9:07 min/mile"), (.kilometers, "8:35 to 9:07 per mile"),
        (.miles, "5:20-5:40 /km"), (.miles, "5:20/km - 5:40/km"), (.miles, "5:20-5:40 min per kilometer"),
    ]) func aNamedUnitIsTheOneMeant(setting: DistanceUnit, range: String) async throws {
        box.unit = setting
        _ = try await tool.call(arguments: .init(action: "set", paceRange: range))
        let pace = try #require(box.suggested?.pace)
        #expect(pace.lower.rounded() == 320)
        #expect(pace.upper.rounded() == 340)
    }

    // Typed, and apart from the macro: as one literal in it, the compiler
    // gave up on the longest of these.
    private nonisolated static let paces: [(message: String, range: String, setting: DistanceUnit)] = [
        // Theirs, unit left out or wrong.
        ("Set my goal to 8:35 to 9:07 per mile", "8:35-9:07", .kilometers),
        ("8:35 to 9:07 a mile", "8:35-9:07", .kilometers),
        ("9:07 per mile at the slowest", "8:35-9:07", .kilometers),
        ("8:35-9:07/mi please", "8:35-9:07 /km", .kilometers),
        ("8:35 per mile (5:20/km), up to 9:07", "8:35-9:07", .kilometers),
        ("5:20-5:40 per km", "5:20-5:40", .miles),
        ("5:20/1km to 5:40", "5:20-5:40", .miles),
        // Converted.
        ("8:35 to 9:07 per mile", "5:20-5:40 /km", .kilometers),
        ("5:20-5:40 per km please", "8:35-9:07 /mi", .miles),
        // Another pace, or a distance.
        ("my 8:30 mile PR is old, 5:20-5:40 /km", "5:20-5:40 /km", .kilometers),
        ("For my 5 km run, 8:35 to 9:07", "8:35-9:07", .miles),
        ("For my 45 min 10k, 8:35 to 9:07", "8:35-9:07", .miles),
        ("10-km race at 8:35-9:07", "8:35-9:07", .miles),
        ("10-mile run at 5:20-5:40", "5:20-5:40 /km", .kilometers),
        ("I run 20 miles a week, set 5:20 to 5:40", "5:20-5:40", .kilometers),
        ("pace 5:20 to 5:40", "5:20-5:40", .kilometers),
        ("I ran 9:20 per mile. Set 5:20 to 5:40 /km", "5:20-5:40", .kilometers),
        // Said beside the figures, or hinted at and written by the model.
        ("In miles please, 8:35 to 9:07", "8:35-9:07", .kilometers),
        ("mile pace of 8:35 to 9:07", "8:35-9:07 /mi", .kilometers),
        ("8:35 to 9:07, that's miles", "8:35-9:07 /mi", .kilometers),
        ("min/mi: 8:35 to 9:07", "8:35-9:07", .kilometers),
    ]

    // catches: the user's own unit lost because the model left it out; a pace
    // the model converted converted again; or a distance, or another pace, in
    // the message taken for the goal's unit. All are 5:20 to 5:40 per km.
    @Test(arguments: paces) func theUnitOfAPace(message: String, range: String, setting: DistanceUnit) async throws {
        box.unit = setting
        box.messages = [message]
        _ = try await tool.call(arguments: .init(action: "set", paceRange: range))
        #expect(box.suggested?.pace?.lower.rounded() == 320)
        #expect(box.suggested?.pace?.upper.rounded() == 340)
    }

    // catches: whole-minute paces not recognised as the user's.
    @Test(arguments: ["I want 9 minute miles", "9min miles", "9 to 9:30 minute miles", "9 minutes per mile", "9-minute miles please"])
    func wholeMinutes(message: String) async throws {
        box.messages = [message]
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "9:00-9:30"))
        #expect(box.suggested?.pace?.lower.rounded() == 336)
    }

    // catches: the seconds of the user's pace taken for a whole-minute one,
    // which would put the coach's own 5:00 in miles.
    @Test func secondsAreNotAPace() async throws {
        box.messages = ["9:05 per mile felt easy, pick something faster"]
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:00-5:10 /km"))
        #expect(box.suggested?.pace == RunGoals.Band(300, 310))
    }

    private nonisolated static let corrections: [(messages: [String], range: String, setting: DistanceUnit)] = [
        (["yes please", "8:35 to 9:07 per mile"], "8:35-9:07", .kilometers),
        (["no, per mile", "set 8:35 to 9:07"], "8:35-9:07 /mi", .kilometers),
        (["I meant miles", "set 8:35 to 9:07"], "8:35-9:07", .kilometers),
        (["per km", "set 5:20 to 5:40"], "5:20-5:40", .miles),
        (["sorry, per km", "5:20 to 5:40 per mile"], "5:20-5:40", .miles),
        (["yes", "per mile", "8:35 to 9:07 per km"], "8:35-9:07", .kilometers),
        (["no, per mile", "per km", "8:35 to 9:07"], "8:35-9:07", .kilometers),
        // A question about something else is no correction.
        (["add a cadence of 170", "how many miles yesterday?", "5:20 to 5:40 per km"], "5:20-5:40 /km", .kilometers),
        (["5:20 to 5:40", "8:35 to 9:07 per mile"], "5:20-5:40", .kilometers),
        (["8:35 to 9:07 per mile", "8:35 to 9:07 per km"], "8:35-9:07", .kilometers),
    ]

    // catches: the unit forgotten once the user answers "yes", or a
    // correction of it ignored however often it is made. Newest first.
    @Test(arguments: corrections) func whatWasSaidSinceCounts(messages: [String], range: String, setting: DistanceUnit) async throws {
        box.unit = setting
        box.messages = messages
        _ = try await tool.call(arguments: .init(action: "set", paceRange: range))
        #expect(box.suggested?.pace?.lower.rounded() == 320)
        #expect(box.suggested?.pace?.upper.rounded() == 340)
    }

    private nonisolated static let unclear: [(messages: [String], range: String, answer: String)] = [
        // Theirs: only they can say.
        (["I usually run 8:30 per mile, set 5:15-5:25"], "5:15-5:25", "Ask the user"),
        (["set it to 5:10 to 5:25", "8:35 to 9:07 per mile"], "5:10-5:25 /mi", "Ask the user"),
        (["my miles were slow this week, set 5:20 to 5:40"], "5:20-5:40", "Ask the user"),
        (["5 miles at 8:35-9:07"], "8:35-9:07 /mi", "Ask the user"),
        (["5:20 to 5:40 with a walk break every mile"], "5:20-5:40", "Ask the user"),
        (["ten miles, 5:20-5:40"], "5:20-5:40", "Ask the user"),
        (["and 170", "how far did I run this week in miles?", "5:20 to 5:40"], "5:20-5:40 /km", "Ask the user"),
        (["5:20 to 5:40, in miles or in km?"], "5:20-5:40", "Ask the user"),
        // One end is theirs, in another unit: a coincidence or a slip.
        (["I ran 5:20 per mile when young, suggest goals"], "5:20-5:40 /km", "Ask the user"),
        // The model's own: it can.
        (["yes please", "I run 9-minute miles, suggest a tempo pace"], "8:00-8:15", "with its unit"),
        (["a bit faster", "8:35 to 9:07 per mile"], "8:20-8:50", "with its unit"),
        // Clear, but no pace.
        (["3:00 to 3:10 per mile"], "3:00-3:10", "per mile isn't"),
    ]

    // catches: a guess where the unit is unclear, or a refusal naming the
    // wrong unit.
    @Test(arguments: unclear) func anUnclearUnitIsAsked(messages: [String], range: String, answer: String) async throws {
        box.messages = messages
        #expect(try await tool.call(arguments: .init(action: "set", paceRange: range)).contains(answer))
        #expect(box.suggested == nil)
    }

    // catches: figures sent without an action refused, or taken for a look.
    @Test func anActionCanBeLeftOut() async throws {
        _ = try await tool.call(arguments: .init(paceRange: "5:20-5:40"))
        #expect(box.suggested?.pace == RunGoals.Band(320, 340))
        #expect(try await tool.call(arguments: .init()).hasPrefix("No run goals are set. Suggested"))
    }

    // catches: a new pace throwing away the cadence goal, or the reverse.
    @Test func settingOneKeepsTheOther() async throws {
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:20-5:40"))
        let answer = try await tool.call(arguments: .init(action: "set", cadenceRange: "165-175"))
        #expect(box.suggested == RunGoals(pace: .init(320, 340), cadence: .init(165, 175)))
        #expect(answer.contains("5:20") && answer.contains("165"))
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:00-5:10"))
        #expect(box.suggested == RunGoals(pace: .init(300, 310), cadence: .init(165, 175)))
    }

    // catches: goals changed by a reply the user had stopped.
    @Test func aStoppedReplyChangesNothing() async {
        let call = Task { [tool] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await tool.call(arguments: .init(action: "set", cadenceRange: "165-175"))
        }
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(box.suggested == nil)
    }

    // catches: a whole minute refused, or only the other end taken.
    @Test(arguments: [("5-5:30", 300.0, 330.0), ("5:30-6", 330.0, 360.0), ("5 to 6 min/km", 300.0, 360.0)])
    func wholeMinutesInARange(range: String, lower: Double, upper: Double) async throws {
        _ = try await tool.call(arguments: .init(action: "set", paceRange: range))
        #expect(box.suggested?.pace == RunGoals.Band(lower, upper))
    }

    // catches: a single figure, which someone can ask for, refused.
    @Test func aSingleFigureIsAGoal() async throws {
        _ = try await tool.call(arguments: .init(action: "set", paceRange: "5:30", cadenceRange: "170"))
        #expect(box.suggested == RunGoals(pace: .init(330, 330), cadence: .init(170, 170)))
    }
}
