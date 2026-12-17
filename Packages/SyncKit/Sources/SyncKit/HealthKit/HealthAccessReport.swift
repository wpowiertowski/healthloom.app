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

    /// Which of HealthLoom's two permission requests asks for the type: the
    /// sheet (onboarding, Settings, the launch catch-up) or the activity
    /// detail's own read request (`ActivityDetailProvider.readTypes`).
    /// Review F3: a type the sheet asks to write but only the detail asks to
    /// read (Flights Climbed, Respiratory Rate) is the lead suspect.
    public enum Request: String, Sendable, Equatable {
        case sheet
        case activityDetail
    }

    /// HealthKit's identifier, e.g. `HKQuantityTypeIdentifierFlightsClimbed`.
    public let typeIdentifier: String
    public let access: Access
    public let permission: Permission
    public let wouldAsk: WouldAsk
    public let request: Request

    init(typeIdentifier: String, access: Access, permission: Permission, wouldAsk: WouldAsk, request: Request = .sheet) {
        self.typeIdentifier = typeIdentifier
        self.access = access
        self.permission = permission
        self.wouldAsk = wouldAsk
        self.request = request
    }

    public var id: String { "\(request.rawValue):\(access.rawValue):\(typeIdentifier)" }

    /// Worth showing: HealthKit would ask about it, has no answer for it,
    /// can't say (review F2: an unknown is not "answered"), or reports a
    /// write the user didn't allow -- the "Settings says otherwise" case.
    public var needsAttention: Bool {
        wouldAsk != .no || permission == .notAsked || permission == .denied
    }

    /// Could raise the launch sheet: in the sheet's own request, and
    /// HealthKit would ask about it or has no answer for it. A denied write,
    /// an unknown, or an activity-detail type is worth showing but can't
    /// (review N1), so the verdict reads only these.
    public var couldRaiseLaunchSheet: Bool {
        request == .sheet && (wouldAsk == .yes || permission == .notAsked)
    }

    /// The case the report exists for: the user allowed the type, yet
    /// HealthKit would still ask about it.
    public var allowedButStillAsked: Bool { permission == .allowed && wouldAsk == .yes }

    /// The name Apple Health's settings show for the type where it differs
    /// from the identifier (review F4: the owner compares this list with
    /// Settings → Health), else a readable form of HealthKit's identifier
    /// ("Flights Climbed" from `HKQuantityTypeIdentifierFlightsClimbed`).
    public var displayName: String { Self.displayName(for: typeIdentifier) }

    /// Apple Health's names for the identifiers HealthLoom asks about whose
    /// readable form differs. iOS 27 names the RMSSD type "Recovery HRV".
    static let appleHealthNames: [String: String] = [
        "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD": "Recovery HRV",
        "HKQuantityTypeIdentifierHeartRateVariabilitySDNN": "Heart Rate Variability",
        "HKQuantityTypeIdentifierBodyMass": "Weight",
        "HKQuantityTypeIdentifierStepCount": "Steps",
        "HKQuantityTypeIdentifierOxygenSaturation": "Blood Oxygen",
        "HKQuantityTypeIdentifierBasalEnergyBurned": "Resting Energy",
        "HKQuantityTypeIdentifierActiveEnergyBurned": "Active Energy",
        "HKQuantityTypeIdentifierDistanceWalkingRunning": "Walking + Running Distance",
        "HKQuantityTypeIdentifierDistanceCycling": "Cycling Distance",
        "HKQuantityTypeIdentifierDistanceSwimming": "Swimming Distance",
        "HKQuantityTypeIdentifierDistanceRowing": "Rowing Distance",
        "HKQuantityTypeIdentifierVO2Max": "Cardio Fitness",
        "HKQuantityTypeIdentifierDietaryWater": "Water",
        "HKCategoryTypeIdentifierSleepAnalysis": "Sleep",
        "HKWorkoutTypeIdentifier": "Workouts",
        "HKWorkoutRouteTypeIdentifier": "Workout Routes",
    ]

    static let identifierPrefixes = [
        "HKQuantityTypeIdentifier", "HKCategoryTypeIdentifier", "HKCorrelationTypeIdentifier",
        "HKDataTypeIdentifier", "HKWorkoutTypeIdentifier",
    ]

    static func displayName(for identifier: String) -> String {
        if let name = appleHealthNames[identifier] { return name }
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
        let direction = (access == .write ? "write" : "read") + (request == .activityDetail ? ", activity detail" : "")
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

    init(wholeRequestWouldAsk: HealthAccessEntry.WouldAsk, entries: [HealthAccessEntry]) {
        self.wholeRequestWouldAsk = wholeRequestWouldAsk
        self.entries = entries
    }

    /// The types worth showing: allowed-but-asked first, then the sheet's
    /// request before the activity detail's, writes before reads, by name.
    public var needingAttention: [HealthAccessEntry] {
        entries.filter(\.needsAttention).sorted { lhs, rhs in
            if lhs.allowedButStillAsked != rhs.allowedButStillAsked { return lhs.allowedButStillAsked }
            if lhs.request != rhs.request { return lhs.request == .sheet }
            if lhs.access != rhs.access { return lhs.access == .write }
            return lhs.displayName < rhs.displayName
        }
    }

    /// How many types HealthKit has settled.
    public var settledCount: Int { entries.count - needingAttention.count }

    /// What the report says overall -- one source for the Sync Log and the
    /// saved launch report. Review F2: the whole request asking while no
    /// single type would is its own finding, not "all answered".
    public var verdict: Verdict {
        switch (wholeRequestWouldAsk, !entries.contains(where: \.couldRaiseLaunchSheet)) {
        case (.no, true): return .allAnswered
        case (.yes, true): return .onlyTogether
        case (.yes, false): return .sheetWouldShow
        case (.no, false): return .sheetWouldNotShow
        case (.unknown, _): return .unknown
        }
    }

    public enum Verdict: String, Sendable, Equatable {
        case allAnswered
        case onlyTogether
        case sheetWouldShow
        case sheetWouldNotShow
        case unknown

        public var text: String {
            switch self {
            case .allAnswered:
                return "Apple Health has an answer for every type. No permission sheet should appear."
            case .onlyTogether:
                return "At launch, HealthLoom would show the permission sheet, but no single type in it would ask on its own."
            case .sheetWouldShow:
                return "At launch, HealthLoom would show the permission sheet."
            case .sheetWouldNotShow:
                return "At launch, HealthLoom would not show the permission sheet."
            case .unknown:
                return "Apple Health couldn't say whether the permission sheet would show."
            }
        }
    }

    /// The report as plain text: the launch catch-up saves it the moment it
    /// decides to show the sheet (review F1), and the Sync Log shows it.
    public var text: String {
        var lines = [verdict.text]
        lines += needingAttention.map { "\($0.summary) [\($0.typeIdentifier)]" }
        let unknown = entries.filter { $0.wouldAsk == .unknown }.count
        if unknown > 0 {
            lines.append(unknown == 1 ? "1 type couldn't be checked." : "\(unknown) types couldn't be checked.")
        }
        lines.append(settledCount == 1 ? "1 other type answered." : "\(settledCount) other types answered.")
        return lines.joined(separator: "\n")
    }
}
