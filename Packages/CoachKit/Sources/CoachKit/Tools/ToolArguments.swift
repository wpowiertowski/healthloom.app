// ToolArguments.swift
//
// WP-24 (review round 2, #20): shared argument shapes so per-tool copies
// can't drift -- a bounds or wording fix lands once, for every tool that
// takes it.

import Foundation
import FoundationModels

/// Day-window arguments shared by the day-windowed tools (`getSteps`):
/// same field name, same guide text, same initializer.
@Generable
public nonisolated struct DaysArguments: Sendable {
    @Guide(description: "Number of days to summarize, 1 to 30.")
    public var days: Int

    public init(days: Int) {
        self.days = days
    }
}

/// `getWorkouts`'s arguments (WP-107): the day window, plus an optional
/// type, so "my runs" lists runs instead of the newest walks.
@Generable
public nonisolated struct WorkoutListArguments: Sendable {
    @Guide(description: "Number of days to summarize, 1 to 30.")
    public var days: Int

    @Guide(description: "Optional: list only this type of workout -- the type of workout as the workout summary names it (for example Running, Walking, Cycling). Leave empty for every type.")
    public var type: String?

    public init(days: Int, type: String? = nil) {
        self.days = days
        self.type = type
    }
}

/// A model's free-text argument with surrounding blanks trimmed; nil when
/// nothing is left, so a blank argument means "not given".
nonisolated func nonBlank(_ text: String?) -> String? {
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed?.isEmpty == false ? trimmed : nil
}
