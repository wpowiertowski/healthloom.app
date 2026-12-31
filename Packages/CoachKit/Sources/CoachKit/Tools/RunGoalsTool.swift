// RunGoalsTool.swift
//
// WP-156: the `runGoals` coach tool. It reads the pace and cadence goals the
// watch shows during a run, and suggests new ones or clearing them. It
// changes nothing itself (WP-183): the chat shows the suggestion above the
// conversation, and only the user's tap there makes it so. What the model passes is checked in
// RunGoalsRequest.swift; a slip comes back as words the model can act on.

import CoreModel
import Foundation
import FoundationModels

/// What the coach suggests for the run goals.
nonisolated public enum RunGoalsChange: Equatable, Sendable {
    case set(RunGoals)
    case clear
}

/// The app's run goals, as the tool reads them and suggests others.
public struct CoachRunGoals: Sendable {
    public let read: @MainActor @Sendable () -> RunGoals?
    /// What waits for the user's answer.
    public let suggestion: @MainActor @Sendable () -> RunGoalsChange?
    /// Replaces it; nil withdraws it.
    public let suggest: @MainActor @Sendable (RunGoalsChange?) -> Void
    /// The unit the user's runs are listed in: a pace is in it unless a unit
    /// is named.
    public let unit: @MainActor @Sendable () -> DistanceUnit
    /// What the user last wrote, newest first: where the unit of a pace is
    /// read from (`RunGoalsRequest`).
    public let recentMessages: @MainActor @Sendable () -> [String]

    public init(
        read: @escaping @MainActor @Sendable () -> RunGoals?,
        suggestion: @escaping @MainActor @Sendable () -> RunGoalsChange?,
        suggest: @escaping @MainActor @Sendable (RunGoalsChange?) -> Void,
        unit: @escaping @MainActor @Sendable () -> DistanceUnit,
        recentMessages: @escaping @MainActor @Sendable () -> [String]
    ) {
        self.read = read
        self.suggestion = suggestion
        self.suggest = suggest
        self.unit = unit
        self.recentMessages = recentMessages
    }
}

@MainActor
public struct RunGoalsTool: Tool, Sendable {
    @Generable
    public nonisolated struct Arguments: Sendable {
        // Optional, though always wanted: a call without a required field fails
        // the whole reply. That is the likely cause of two failed replies from
        // the on-device model, gone since (WP-156).
        @Guide(description: "What to do: suggest new goals (set), suggest removing them (clear), or read the current ones.", .anyOf(["set", "clear", "read"]))
        public var action: String?

        // One field per range, not one per end: the on-device model left out
        // the second end while telling the user it had set both (WP-156). No
        // example figures in these guides: it quoted them as the user's goals.
        @Guide(description: "For set: the pace range, fastest to slowest, as minutes:seconds-minutes:seconds, then /mi or /km. When the user gives figures, use theirs without converting them. Leave empty to leave the pace goal as it is.")
        public var paceRange: String?

        @Guide(description: "For set: the cadence range in steps per minute, both feet, as lowest-highest. Leave empty to leave the cadence goal as it is.")
        public var cadenceRange: String?

        public init(action: String? = nil, paceRange: String? = nil, cadenceRange: String? = nil) {
            self.action = action
            self.paceRange = paceRange
            self.cadenceRange = cadenceRange
        }
    }

    public typealias Output = String

    public nonisolated var name: String { "runGoals" }

    public nonisolated var description: String {
        "Suggests or reads the pace and cadence goals the user's Apple Watch shows during runs. The user accepts a "
            + "suggestion with a tap above the chat; until then nothing changes. Call it whenever the user asks to set or "
            + "change one, with the figures they give, as given; the goal they don't mention stays. Only when they leave the figures to you, base them on their recent runs from getWorkouts. An easier run "
            + "is slower at nearly the same cadence. Clear only when they ask to clear or remove their goals."
    }

    private let goals: CoachRunGoals

    public init(goals: CoachRunGoals) {
        self.goals = goals
    }

    public nonisolated func call(arguments: Arguments) async throws -> String {
        // The user pressed stop: what they no longer asked for isn't done.
        try Task.checkCancellation()
        return await answer(arguments)
    }

    private static let waits = "The user accepts or declines this above the chat. Nothing has changed yet: say that you suggested it."

    private func answer(_ arguments: Arguments) -> String {
        let unit = goals.unit()
        switch RunGoalsRequest(arguments, recentMessages: goals.recentMessages(), setting: unit) {
        case .read:
            let current = goals.read().map { "Current run goals: \($0.summary(unit: unit))." } ?? "No run goals are set."
            return switch goals.suggestion() {
            case .set(let suggested): current + " Suggested, not accepted yet: \(suggested.summary(unit: unit))."
            case .clear: current + " Removing them is suggested, not accepted yet."
            case nil: current
            }
        case .clear:
            guard goals.read() != nil else {
                goals.suggest(nil)
                return "No run goals are set."
            }
            goals.suggest(.clear)
            return "Suggested removing the run goals. " + Self.waits
        case .set(let new):
            // What isn't mentioned stays: "add a cadence" is no reason to
            // lose the pace. Both parts passed the limits, so this can't fail.
            // A suggestion still waiting counts as said, a clearing too.
            let current = switch goals.suggestion() {
            case .set(let suggested): suggested
            case .clear: RunGoals?.none
            case nil: goals.read()
            }
            let all = RunGoals(pace: new.pace ?? current?.pace, cadence: new.cadence ?? current?.cadence) ?? new
            guard all != goals.read() else {
                goals.suggest(nil)
                return "These are the run goals already: \(all.summary(unit: unit))."
            }
            goals.suggest(.set(all))
            return "Suggested run goals: \(all.summary(unit: unit)). " + Self.waits
        case .rejected(let reason):
            return "Nothing was changed. \(reason)"
        }
    }
}
