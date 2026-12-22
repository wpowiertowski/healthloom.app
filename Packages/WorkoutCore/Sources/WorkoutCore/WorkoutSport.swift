// WorkoutSport.swift
//
// The sports the watch app records. Pool swimming joins with WP-159: a pool
// swim needs its lap length before it starts, and a guessed one would save
// wrong laps and distance to Apple Health.

nonisolated public enum WorkoutSport: String, CaseIterable, Identifiable, Sendable {
    case running
    case strength

    public var id: Self { self }

    public var title: String {
        switch self {
        case .running: "Run"
        case .strength: "Strength"
        }
    }
}
