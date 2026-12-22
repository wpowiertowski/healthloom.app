// UnitPreferences.swift
//
// WP-79: the units HealthLoom shows each kind of measurement in, chosen one
// by one in Settings (kg or lb, km or mi, ...). Every stored value stays in
// its canonical unit (kilograms, metres, kilocalories, centimetres); the
// unit types (CoreModel's MeasurementUnits.swift, shared with the watch app)
// only convert and label at display. A unit the user never picked
// follows the region (`regionDefault`), so it tracks a region change until
// the user chooses. Device-local, like the other display settings.

import CoreModel
import Foundation
import Observation
import SwiftUI

/// The chosen units, shared by every screen (and the coach's workout
/// answers) so a change shows everywhere at once.
@MainActor
@Observable
final class UnitSettings {
    private let defaults: UserDefaults
    private let locale: Locale
    private(set) var preferences: UnitPreferences

    init(defaults: UserDefaults = .standard, locale: Locale = .autoupdatingCurrent) {
        self.defaults = defaults
        self.locale = locale
        self.preferences = Self.load(defaults: defaults, locale: locale)
    }

    /// Chooses one kind's unit; the others keep theirs.
    func set<Unit: RawRepresentable<String>>(_ keyPath: WritableKeyPath<UnitPreferences, Unit>, to unit: Unit) {
        guard let key = Self.keys[keyPath] else { return }
        defaults.set(unit.rawValue, forKey: key)
        preferences[keyPath: keyPath] = unit
    }

    static let keys: [PartialKeyPath<UnitPreferences>: String] = [
        \UnitPreferences.weight: "units.weight",
        \UnitPreferences.distance: "units.distance",
        \UnitPreferences.pool: "units.pool",
        \UnitPreferences.energy: "units.energy",
        \UnitPreferences.bodyLength: "units.bodyLength",
    ]

    private static func load(defaults: UserDefaults, locale: Locale) -> UnitPreferences {
        let region = UnitPreferences.regionDefault(for: locale)
        func stored<Unit: RawRepresentable<String>>(_ keyPath: KeyPath<UnitPreferences, Unit>) -> Unit {
            guard let key = keys[keyPath], let raw = defaults.string(forKey: key), let unit = Unit(rawValue: raw) else {
                return region[keyPath: keyPath]
            }
            return unit
        }
        return UnitPreferences(
            weight: stored(\.weight),
            distance: stored(\.distance),
            pool: stored(\.pool),
            energy: stored(\.energy),
            bodyLength: stored(\.bodyLength)
        )
    }

    // MARK: - Settings rows (`ThemedSegmentedRow`)

    static let weightOptions: [(value: WeightUnit, title: String)] = WeightUnit.allCases.map { ($0, $0.symbol) }
    static let distanceOptions: [(value: DistanceUnit, title: String)] = DistanceUnit.allCases.map { ($0, $0.symbol) }
    static let poolOptions: [(value: PoolDistanceUnit, title: String)] = PoolDistanceUnit.allCases.map { ($0, $0.symbol) }
    static let energyOptions: [(value: EnergyUnit, title: String)] = EnergyUnit.allCases.map { ($0, $0.symbol) }
    static let bodyLengthOptions: [(value: BodyLengthUnit, title: String)] = BodyLengthUnit.allCases.map {
        ($0, "\($0.strideSymbol), \($0.oscillationSymbol)")
    }
}

extension EnvironmentValues {
    /// The chosen units, set once at the app root from `UnitSettings`;
    /// views read this rather than the store, so previews and snapshots
    /// can pin their own.
    @Entry var unitPreferences: UnitPreferences = .regionDefault(for: .current)
}
