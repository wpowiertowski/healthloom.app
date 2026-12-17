// HealthAccessReportTests.swift
//
// WP-119: the Sync Log's Apple Health access check -- which types it flags
// and how it names them. The HealthKit queries behind it are a thin adapter
// (`HealthKitAuth.accessReport`) with nothing to test off a device.

import Testing
@testable import SyncKit

@Suite struct HealthAccessReportTests {
    private func entry(
        _ identifier: String, _ access: HealthAccessEntry.Access,
        _ permission: HealthAccessEntry.Permission, _ wouldAsk: HealthAccessEntry.WouldAsk
    ) -> HealthAccessEntry {
        HealthAccessEntry(typeIdentifier: identifier, access: access, permission: permission, wouldAsk: wouldAsk)
    }

    // catches: the report naming HealthKit's raw identifiers instead of the
    // names Apple Health shows, or mangling a name it doesn't recognize.
    @Test func typesAreNamedAsAppleHealthNamesThem() {
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierFlightsClimbed") == "Flights Climbed")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierRespiratoryRate") == "Respiratory Rate")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierVO2Max") == "VO2 Max")
        #expect(HealthAccessEntry.displayName(for: "HKCategoryTypeIdentifierSleepAnalysis") == "Sleep Analysis")
        #expect(HealthAccessEntry.displayName(for: "HKWorkoutTypeIdentifier") == "Workouts")
        #expect(HealthAccessEntry.displayName(for: "SomethingElse") == "SomethingElse")
    }

    // catches: the case the check exists for -- allowed in Settings, yet
    // HealthKit would still raise a sheet -- missed, or listed below
    // ordinary unanswered types; or a settled type flagged.
    @Test func allowedButStillAskedLeadsAndSettledTypesDont() {
        let report = HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [
            entry("HKQuantityTypeIdentifierStepCount", .write, .allowed, .no),
            entry("HKQuantityTypeIdentifierHeartRate", .read, .hidden, .yes),
            entry("HKQuantityTypeIdentifierBodyMass", .write, .notAsked, .yes),
            entry("HKQuantityTypeIdentifierFlightsClimbed", .write, .allowed, .yes),
            entry("HKQuantityTypeIdentifierHeight", .write, .denied, .no),
        ])
        #expect(report.needingAttention.map(\.typeIdentifier) == [
            "HKQuantityTypeIdentifierFlightsClimbed",
            "HKQuantityTypeIdentifierBodyMass",
            "HKQuantityTypeIdentifierHeartRate",
        ])
        #expect(report.settledCount == 2)
        #expect(report.needingAttention.first?.summary == "Flights Climbed (write): allowed, but Apple Health would still ask")
    }

    // catches: a type with no answer recorded passing as settled because
    // HealthKit's per-type request status said "unnecessary".
    @Test func anUnansweredTypeNeedsAttentionWhateverTheRequestStatus() {
        let unanswered = entry("HKQuantityTypeIdentifierRespiratoryRate", .write, .notAsked, .no)
        #expect(unanswered.needsAttention)
        #expect(unanswered.summary == "Respiratory Rate (write): never answered")
    }

    // catches: the export dropping the identifiers needed to look a type up,
    // or the whole-request answer the launch check acts on.
    @Test func theTextCarriesTheWholeAnswerAndEachIdentifier() {
        let report = HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [
            entry("HKQuantityTypeIdentifierFlightsClimbed", .write, .allowed, .yes),
            entry("HKQuantityTypeIdentifierStepCount", .write, .allowed, .no),
        ])
        #expect(report.text.contains("the whole request would ask: yes"))
        #expect(report.text.contains("[HKQuantityTypeIdentifierFlightsClimbed]"))
        #expect(report.text.contains("1 other type(s) answered"))
    }
}
