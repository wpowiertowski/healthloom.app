// WorkoutType.swift
//
// WP-107/108: a model's free-text workout type ("runs", "my Cycling
// workouts", "all") as the words it matches workout titles on. One
// definition for the workout tools' clamp and labels and the app's
// matching, so a generic type can't be clamped as one type and listed as
// every type (WP-108 review F2).

import Foundation

nonisolated public enum WorkoutType {
    /// Words a type names nothing with, as written: "my running workouts"
    /// is running, and "all" is every type.
    static let genericWords: Set<String> = [
        "all", "any", "every", "my", "the", "of", "recent", "last", "type", "types", "kind", "kinds", "workout", "workouts",
        "session", "sessions", "activity", "activities", "exercise", "exercises",
    ]

    /// Different words for one kind, by root: the context names a ride
    /// "Cycling" (`HealthReadStore`) while the Activities tab titles it
    /// "Ride" (`ActivitiesProvider`), and a model may say "bike" or "jog".
    static let synonyms: [String: String] = [
        "cycl": "ride", "cycle": "ride", "bik": "ride", "bike": "ride", "jogg": "run", "jog": "run", "hik": "hike",
        // One HealthKit type; the tab titles it "Kite / Foil" or "Surfing" (WP-164).
        "kit": "surf", "kite": "surf", "foil": "surf", "wing": "surf",
        "kitesurf": "surf", "kiteboard": "surf", "kitefoil": "surf", "windsurf": "surf", "windfoil": "surf",
        "wingfoil": "surf", "wingsurf": "surf", "hydrofoil": "surf",
    ]

    /// A type that names a kind of workout, as given, or nil for one that
    /// doesn't ("all", "my workouts", blank) -- which means every type.
    static func named(_ type: String?) -> String? {
        words(type) == nil ? nil : type?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The words a model's workout `type` matches on -- each word's root,
    /// synonyms folded, generic words dropped -- or nil when it names no
    /// type ("", "all", "workouts"), which means every workout.
    public static func words(_ type: String?) -> Set<String>? {
        let named = splitWords(type ?? "").filter { !genericWords.contains($0) }
        return named.isEmpty ? nil : Set(named.map(kindWord))
    }

    /// Whether a workout `title` and `words` name the same kind: all of one
    /// side's words in the other's -- "runs" finds Run and Outdoor Run, never
    /// Rowing, and "Strength Training" never finds Core Training (review
    /// R2-F1: a shared "training" alone isn't the same kind).
    public static func matches(title: String, words: Set<String>) -> Bool {
        let title = kindWords(title)
        return words.isSubset(of: title) || title.isSubset(of: words)
    }

    private static func kindWords(_ text: String) -> Set<String> {
        Set(splitWords(text).map(kindWord))
    }

    private static func splitWords(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }

    /// A word's root with synonyms folded: "Cycling" and "Ride" are "ride".
    private static func kindWord(_ word: String) -> String {
        let root = root(word)
        return synonyms[root] ?? root
    }

    /// A word's root: "-ing" or a plural "s" off, then a doubled final
    /// consonant halved ("running" -> "runn" -> "run").
    static func root(_ word: String) -> String {
        var root = word
        if root.hasSuffix("ing"), root.count > 5 {
            root.removeLast(3)
        } else if root.hasSuffix("s"), root.count > 3 {
            root.removeLast()
        }
        if let last = root.last, root.dropLast().last == last, !"aeiou".contains(last) { root.removeLast() }
        return root
    }
}
