// RunGoalsTool.swift
//
// WP-156: the `runGoals` coach tool -- the first that changes something. It
// sets, reads or clears the pace and cadence goals the watch shows during a
// run. It changes nothing in Apple Health, and the chat shows the goals above
// the conversation the moment they change, with a way to clear them, so a
// goal never appears unseen. What the model passes is checked in
// RunGoalsRequest.swift; a slip comes back as words the model can act on.

import CoreModel
import Foundation
import FoundationModels

/// The app's run goals, as the tool reads and writes them.
public struct CoachRunGoals: Sendable {
    public let read: @MainActor @Sendable () -> RunGoals?
    public let write: @MainActor @Sendable (RunGoals?) -> Void
    /// The unit the user's runs are listed in: a pace is in it unless a unit
    /// is named.
    public let unit: @MainActor @Sendable () -> DistanceUnit
    /// What the user last wrote, newest first: where the unit of a pace is
    /// read from (`RunGoalsRequest`).
    public let recentMessages: @MainActor @Sendable () -> [String]

    public init(
        read: @escaping @MainActor @Sendable () -> RunGoals?,
        write: @escaping @MainActor @Sendable (RunGoals?) -> Void,
        unit: @escaping @MainActor @Sendable () -> DistanceUnit,
        recentMessages: @escaping @MainActor @Sendable () -> [String]
    ) {
        self.read = read
        self.write = write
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
        @Guide(description: "What to do: set new goals, clear them, or read the current ones.", .anyOf(["set", "clear", "read"]))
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
        "Sets, clears or reads the pace and cadence goals the user's Apple Watch shows during runs. Call it whenever the "
            + "user asks to set or change one, and set the figures they give at once, as given; the goal they don't mention "
            + "stays. Only when they leave the figures to you, base them on their recent runs from getWorkouts. An easier run "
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

    private func answer(_ arguments: Arguments) -> String {
        let unit = goals.unit()
        switch RunGoalsRequest(arguments, recentMessages: goals.recentMessages(), setting: unit) {
        case .read:
            return goals.read().map { "Current run goals: \($0.summary(unit: unit))." } ?? "No run goals are set."
        case .clear:
            goals.write(nil)
            return "Run goals cleared."
        case .set(let new):
            // What isn't mentioned stays: "add a cadence" is no reason to
            // lose the pace. Both parts passed the limits, so this can't fail.
            let current = goals.read()
            let all = RunGoals(pace: new.pace ?? current?.pace, cadence: new.cadence ?? current?.cadence) ?? new
            goals.write(all)
            return "Run goals set: \(all.summary(unit: unit)). The watch shows them on the next run."
        case .rejected(let reason):
            return "Nothing was changed. \(reason)"
        }
    }
}
