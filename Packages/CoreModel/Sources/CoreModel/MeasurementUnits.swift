// MeasurementUnits.swift
//
// The units HealthLoom shows each kind of measurement in (WP-79), shared by
// the iPhone app and the watch app (WP-157). Values are stored in their
// canonical unit (kilograms, metres, kilocalories, centimetres); these types
// only convert and label at display. The user's own choices live in the
// iPhone app's `UnitSettings`.

import Foundation

nonisolated public enum WeightUnit: String, CaseIterable, Codable, Sendable {
    case kilograms
    case pounds

    public var symbol: String { self == .kilograms ? "kg" : "lb" }
    public var spokenName: String { self == .kilograms ? "kilograms" : "pounds" }

    public func value(kilograms: Double) -> Double {
        self == .kilograms ? kilograms : kilograms / 0.453_592_37
    }
}

nonisolated public enum DistanceUnit: String, CaseIterable, Codable, Sendable {
    case kilometers
    case miles

    /// Metres in one unit.
    public var meters: Double { self == .kilometers ? 1000 : 1609.344 }
    public var symbol: String { self == .kilometers ? "km" : "mi" }
    public var spokenName: String { self == .kilometers ? "kilometers" : "miles" }
    public var speedSymbol: String { self == .kilometers ? "km/h" : "mph" }

    /// Height climbed goes with the road unit: metres, or feet with miles.
    public var climbSymbol: String { self == .kilometers ? "m" : "ft" }
    public var climbSpokenName: String { self == .kilometers ? "meters" : "feet" }
    public func climb(meters: Double) -> Double { self == .kilometers ? meters : meters / 0.3048 }
    /// A jump's height or length, in the same units. Metres to a tenth: a
    /// foot is already finer than either is known.
    public func jump(meters: Double, locale: Locale = .current, fractionDigits: Int = 1) -> String {
        let digits = self == .kilometers ? fractionDigits : 0
        return climb(meters: meters).formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }
}

/// Pool lengths: swims count metres or yards, whatever the road unit.
nonisolated public enum PoolDistanceUnit: String, CaseIterable, Codable, Sendable {
    case meters
    case yards

    /// Metres in one unit.
    public var meters: Double { self == .meters ? 1 : 0.9144 }
    public var symbol: String { self == .meters ? "m" : "yd" }
    public var spokenName: String { self == .meters ? "meters" : "yards" }
}

nonisolated public enum EnergyUnit: String, CaseIterable, Codable, Sendable {
    case kilocalories
    case kilojoules

    public var symbol: String { self == .kilocalories ? "kcal" : "kJ" }
    public var spokenName: String { self == .kilocalories ? "kilocalories" : "kilojoules" }

    public func value(kilocalories: Double) -> Double {
        self == .kilocalories ? kilocalories : kilocalories * 4.184
    }
}

/// Running form's short lengths: stride in metres or feet, vertical
/// oscillation in centimetres or inches -- one choice for both.
nonisolated public enum BodyLengthUnit: String, CaseIterable, Codable, Sendable {
    case metric
    case imperial

    public var strideSymbol: String { self == .metric ? "m" : "ft" }
    public var oscillationSymbol: String { self == .metric ? "cm" : "in" }

    public func stride(meters: Double) -> Double { self == .metric ? meters : meters / 0.3048 }
    public func oscillation(centimeters: Double) -> Double { self == .metric ? centimeters : centimeters / 2.54 }
}

/// One unit per kind of measurement.
nonisolated public struct UnitPreferences: Codable, Equatable, Sendable {
    public var weight: WeightUnit
    public var distance: DistanceUnit
    public var pool: PoolDistanceUnit
    public var energy: EnergyUnit
    public var bodyLength: BodyLengthUnit

    public init(weight: WeightUnit, distance: DistanceUnit, pool: PoolDistanceUnit, energy: EnergyUnit, bodyLength: BodyLengthUnit) {
        self.weight = weight
        self.distance = distance
        self.pool = pool
        self.energy = energy
        self.bodyLength = bodyLength
    }

    public static let metric = UnitPreferences(weight: .kilograms, distance: .kilometers, pool: .meters, energy: .kilocalories, bodyLength: .metric)
    public static let imperial = UnitPreferences(weight: .pounds, distance: .miles, pool: .yards, energy: .kilocalories, bodyLength: .imperial)

    /// What the region measures in: US customary, the UK's miles on
    /// metric everything else, or metric.
    public static func regionDefault(for locale: Locale) -> UnitPreferences {
        switch locale.measurementSystem {
        case .us: return .imperial
        case .uk: return UnitPreferences(weight: .kilograms, distance: .miles, pool: .meters, energy: .kilocalories, bodyLength: .metric)
        default: return .metric
        }
    }
}
