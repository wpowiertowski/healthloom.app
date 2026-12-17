// HealthAccessReport.swift
//
// WP-119: what HealthKit says about each type HealthLoom asks Apple Health
// for -- a diagnostic, shown in the Sync Log. Pure values, no HealthKit:
// `HealthKitAuth.accessReport` (the thin adapter) fills them in.
//
// Why it exists: the launch catch-up (RootView) raises the permission sheet
// whenever HealthKit reports the request set as never asked
// (`statusForAuthorizationRequest == .shouldRequest`). On the owner's phone it
// kept raising a sheet for Flights Climbed and Respiratory Rate although both
// were allowed in Settings. One status for the whole set can't say which type
// HealthKit counts as unasked; one entry per type can.

import Foundation

nonisolated public struct HealthAccessEntry: Sendable, Equatable, Identifiable {
    /// Whether HealthLoom asks to write the type or to read it.
    public enum Access: String, Sendable, Equatable {
        case write
        case read
    }

    /// What HealthKit reports about the user's answer. HealthKit hides read
    /// permission from apps on purpose, so a read entry is always `.hidden`.
    public enum Permission: String, Sendable, Equatable {
        case allowed
        case denied
        case notAsked
        case hidden
    }

    /// Whether HealthKit would show a sheet if asked about this type alone.
    public enum WouldAsk: String, Sendable, Equatable {
        case yes
        case no
        case unknown
    }

    /// HealthKit's identifier, e.g. `HKQuantityTypeIdentifierFlightsClimbed`.
    public let typeIdentifier: String
    public let access: Access
    public let permission: Permission
    public let wouldAsk: WouldAsk

    public init(typeIdentifier: String, access: Access, permission: Permission, wouldAsk: WouldAsk) {
        self.typeIdentifier = typeIdentifier
        self.access = access
        self.permission = permission
        self.wouldAsk = wouldAsk
    }

    public var id: String { "\(access.rawValue):\(typeIdentifier)" }

    /// The type would bring the sheet back: HealthKit would ask about it, or
    /// has no answer recorded for it.
    public var needsAttention: Bool { wouldAsk == .yes || permission == .notAsked }

    /// The case the report exists for: the user allowed the type, yet
    /// HealthKit would still ask about it.
    public var allowedButStillAsked: Bool { permission == .allowed && wouldAsk == .yes }

    /// "Flights Climbed" from `HKQuantityTypeIdentifierFlightsClimbed`; the
    /// workout type reads "Workouts". Unknown shapes come back unchanged.
    public var displayName: String { Self.displayName(for: typeIdentifier) }

    static let identifierPrefixes = [
        "HKQuantityTypeIdentifier", "HKCategoryTypeIdentifier", "HKCorrelationTypeIdentifier",
        "HKDataTypeIdentifier", "HKWorkoutTypeIdentifier",
    ]

    static func displayName(for identifier: String) -> String {
        if identifier == "HKWorkoutTypeIdentifier" { return "Workouts" }
        guard let prefix = identifierPrefixes.first(where: identifier.hasPrefix) else { return identifier }
        let name = identifier.dropFirst(prefix.count)
        guard !name.isEmpty else { return identifier }
        // Split CamelCase: a capital after a lowercase letter or digit starts a word.
        var words = ""
        var previous: Character?
        for character in name {
            if character.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                words.append(" ")
            }
            words.append(character)
            previous = character
        }
        return words
    }

    /// One line for the Sync Log.
    public var summary: String {
        let direction = access == .write ? "write" : "read"
        if allowedButStillAsked {
            return "\(displayName) (\(direction)): allowed, but Apple Health would still ask"
        }
        switch permission {
        case .notAsked: return "\(displayName) (\(direction)): never answered"
        case .denied: return "\(displayName) (\(direction)): not allowed"
        case .allowed, .hidden:
            switch wouldAsk {
            case .yes: return "\(displayName) (\(direction)): Apple Health would ask"
            case .no: return "\(displayName) (\(direction)): answered"
            case .unknown: return "\(displayName) (\(direction)): Apple Health can't say"
            }
        }
    }
}

nonisolated public struct HealthAccessReport: Sendable, Equatable {
    /// HealthKit's answer for the whole request set -- what the launch
    /// catch-up acts on.
    public let wholeRequestWouldAsk: HealthAccessEntry.WouldAsk
    public let entries: [HealthAccessEntry]

    public init(wholeRequestWouldAsk: HealthAccessEntry.WouldAsk, entries: [HealthAccessEntry]) {
        self.wholeRequestWouldAsk = wholeRequestWouldAsk
        self.entries = entries
    }

    /// The types that would bring the sheet back: allowed-but-asked first,
    /// then writes before reads, then by name.
    public var needingAttention: [HealthAccessEntry] {
        entries.filter(\.needsAttention).sorted { lhs, rhs in
            if lhs.allowedButStillAsked != rhs.allowedButStillAsked { return lhs.allowedButStillAsked }
            if lhs.access != rhs.access { return lhs.access == .write }
            return lhs.displayName < rhs.displayName
        }
    }

    /// How many types HealthKit has settled.
    public var settledCount: Int { entries.count - needingAttention.count }

    /// The report as plain text, for the Sync Log's export.
    public var text: String {
        var lines = ["Apple Health access: the whole request would ask: \(wholeRequestWouldAsk.rawValue)"]
        lines += needingAttention.map { "  \($0.summary) [\($0.typeIdentifier)]" }
        lines.append("  \(settledCount) other type(s) answered")
        return lines.joined(separator: "\n")
    }
}
