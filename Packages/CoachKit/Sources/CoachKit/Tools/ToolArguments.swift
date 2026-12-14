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

/// `getWorkouts`'s arguments (WP-108): a type and how many. No day window:
/// the on-device model read "my last 4 runs" as four days.
@Generable
public nonisolated struct WorkoutListArguments: Sendable {
    @Guide(description: "Optional: only this type of workout (for example Run, Walk, Ride, Swim, Strength Training). Leave empty for every type.")
    public var type: String?

    @Guide(description: "How many of the most recent workouts to list, 1 to 12 (up to 6 of one type). \"My last 4 runs\" is type Run, count 4.")
    public var count: Int

    public init(type: String? = nil, count: Int) {
        self.type = type
        self.count = count
    }
}

/// A model's free-text argument with surrounding blanks trimmed; nil when
/// nothing is left, so a blank argument means "not given".
nonisolated func nonBlank(_ text: String?) -> String? {
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed?.isEmpty == false ? trimmed : nil
}
