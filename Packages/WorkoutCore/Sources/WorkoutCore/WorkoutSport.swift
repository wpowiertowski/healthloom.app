// WorkoutSport.swift
//
// The sports the watch app records.

nonisolated public enum WorkoutSport: String, CaseIterable, Identifiable, Sendable {
    case running
    case strength
    case poolSwimming
    /// Kite and foil surfing.
    case kiteFoil

    public var id: Self { self }

    public var title: String {
        switch self {
        case .running: "Run"
        case .strength: "Strength"
        case .poolSwimming: "Swim"
        case .kiteFoil: "Kite / Foil"
        }
    }

    /// Whether the screen gets wet, and needs Water Lock.
    public var isInWater: Bool {
        switch self {
        case .poolSwimming, .kiteFoil: true
        case .running, .strength: false
        }
    }
}
