// HealthAccessReportTests.swift
//
// WP-119: the Sync Log's Apple Health access check -- which types it shows,
// in what order, how it names them and what it concludes. The HealthKit
// queries behind it are a thin adapter (`HealthKitAuth.accessReport`) with
// nothing to test off a device.

import Testing
@testable import SyncKit

@Suite struct HealthAccessReportTests {
    private func entry(
        _ identifier: String, _ access: HealthAccessEntry.Access,
        _ permission: HealthAccessEntry.Permission, _ wouldAsk: HealthAccessEntry.WouldAsk,
        _ request: HealthAccessEntry.Request = .sheet
    ) -> HealthAccessEntry {
        HealthAccessEntry(typeIdentifier: identifier, access: access, permission: permission, wouldAsk: wouldAsk, request: request)
    }

    // catches (review F4): the report naming a type differently from Apple
    // Health's settings, which the owner compares it with -- the RMSSD type
    // is "Recovery HRV" there -- or mangling a name it doesn't recognize.
    @Test func typesAreNamedAsAppleHealthNamesThem() {
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD") == "Recovery HRV")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierBodyMass") == "Weight")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierStepCount") == "Steps")
        #expect(HealthAccessEntry.displayName(for: "HKWorkoutTypeIdentifier") == "Workouts")
        #expect(HealthAccessEntry.displayName(for: "HKWorkoutRouteTypeIdentifier") == "Workout Routes")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierFlightsClimbed") == "Flights Climbed")
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierRespiratoryRate") == "Respiratory Rate")
        #expect(HealthAccessEntry.displayName(for: "SomethingElse") == "SomethingElse")
        // A digit ends a word too (review N4: VO2 Max is an override now).
        #expect(HealthAccessEntry.displayName(for: "HKQuantityTypeIdentifierLevel2Max") == "Level2 Max")
    }

    // catches: the case the check exists for -- allowed in Settings, yet
    // HealthKit would still raise a sheet -- missed or listed below other
    // types; a read listed before a write (the sheet's read, "Blood Oxygen",
    // sorts before the write, "Weight", by name, so only the writes-first
    // rule orders them -- review F6); the activity detail's read listed
    // before the sheet's ("Active Energy" sorts before "Blood Oxygen", so
    // only the sheet-first rule orders them -- review N3); or a settled
    // type listed.
    @Test func theOrderPutsTheSuspectsFirstAndLeavesSettledTypesOut() {
        let report = HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [
            entry("HKQuantityTypeIdentifierStepCount", .write, .allowed, .no),
            entry("HKQuantityTypeIdentifierActiveEnergyBurned", .read, .hidden, .yes, .activityDetail),
            entry("HKQuantityTypeIdentifierOxygenSaturation", .read, .hidden, .yes),
            entry("HKQuantityTypeIdentifierBodyMass", .write, .notAsked, .yes),
            entry("HKQuantityTypeIdentifierRespiratoryRate", .write, .allowed, .yes),
        ])
        #expect(report.needingAttention.map(\.id) == [
            "sheet:write:HKQuantityTypeIdentifierRespiratoryRate",
            "sheet:write:HKQuantityTypeIdentifierBodyMass",
            "sheet:read:HKQuantityTypeIdentifierOxygenSaturation",
            "activityDetail:read:HKQuantityTypeIdentifierActiveEnergyBurned",
        ])
        #expect(report.settledCount == 1)
        #expect(report.needingAttention.first?.allowedButStillAsked == true)
    }

    // catches (review F2): a type HealthKit can't answer for, or a write the
    // user didn't allow, passing as "answered"; an unanswered type passing
    // because its own request status said "unnecessary".
    @Test func unknownDeniedAndUnansweredTypesAreShown() {
        #expect(entry("HKQuantityTypeIdentifierHeight", .read, .hidden, .unknown).needsAttention)
        #expect(entry("HKQuantityTypeIdentifierHeight", .write, .denied, .no).needsAttention)
        #expect(entry("HKQuantityTypeIdentifierHeight", .write, .notAsked, .no).needsAttention)
        #expect(!entry("HKQuantityTypeIdentifierHeight", .write, .allowed, .no).needsAttention)
        #expect(!entry("HKQuantityTypeIdentifierHeight", .read, .hidden, .no).needsAttention)
    }

    // catches (review F2): the whole request asking while no single type
    // would reading as "every type answered" -- the screen contradicting
    // itself -- and the plain cases mislabeled.
    @Test func theVerdictFollowsTheWholeRequestAndTheTypes() {
        let settled = entry("HKQuantityTypeIdentifierStepCount", .write, .allowed, .no)
        let asks = entry("HKQuantityTypeIdentifierFlightsClimbed", .write, .allowed, .yes)
        #expect(HealthAccessReport(wholeRequestWouldAsk: .no, entries: [settled]).verdict == .allAnswered)
        #expect(HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [settled]).verdict == .onlyTogether)
        #expect(HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [asks]).verdict == .sheetWouldShow)
        #expect(HealthAccessReport(wholeRequestWouldAsk: .no, entries: [asks]).verdict == .sheetWouldNotShow)
        #expect(HealthAccessReport(wholeRequestWouldAsk: .unknown, entries: [settled]).verdict == .unknown)
    }

    // catches (review N1): a type that can't raise the launch sheet -- a
    // write the user turned off, one HealthKit can't answer for, or the
    // activity detail's read -- taken as its cause, which hid the "no single
    // type explains it" case for anyone who denied a type or never opened
    // an activity.
    @Test func onlyTheSheetsOwnSuspectsDecideTheVerdict() {
        let report = HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [
            entry("HKQuantityTypeIdentifierHeight", .write, .denied, .no),
            entry("HKQuantityTypeIdentifierBodyFatPercentage", .read, .hidden, .unknown),
            entry("HKQuantityTypeIdentifierFlightsClimbed", .read, .hidden, .yes, .activityDetail),
        ])
        #expect(report.verdict == .onlyTogether)
        #expect(report.needingAttention.count == 3)
        #expect(report.text.contains("1 type couldn't be checked."))
    }

    // catches: the saved launch report dropping the verdict, a type's line
    // or the identifier needed to look it up.
    @Test func theTextCarriesTheVerdictEachLineAndEachIdentifier() {
        let report = HealthAccessReport(wholeRequestWouldAsk: .yes, entries: [
            entry("HKQuantityTypeIdentifierFlightsClimbed", .write, .allowed, .yes),
            entry("HKQuantityTypeIdentifierStepCount", .write, .allowed, .no),
        ])
        let lines = report.text.split(separator: "\n").map(String.init)
        guard let flagged = report.needingAttention.first else {
            Issue.record("Flights Climbed should be flagged")
            return
        }
        #expect(lines.first == HealthAccessReport.Verdict.sheetWouldShow.text)
        #expect(lines.contains { $0.hasPrefix(flagged.summary) && $0.hasSuffix("[HKQuantityTypeIdentifierFlightsClimbed]") })
        #expect(lines.count == 3)
    }
}

#if canImport(HealthKit)
import HealthKit

@Suite struct HealthAccessReadableAloneTests {
    // catches (WP-119): asking HealthKit about the workout route type on its
    // own -- HealthKit raises an exception for a route requested without its
    // workout type, and the access check crashed the app on its first run.
    @Test func aWorkoutRouteIsAskedAboutWithItsWorkoutType() {
        let route = HKSeriesType.workoutRoute()
        #expect(HealthKitAuth.readableAlone(route) == [route, HKObjectType.workoutType()])
        let steps = HKQuantityType(.stepCount)
        #expect(HealthKitAuth.readableAlone(steps) == [steps])
        // Review N2: the same for a write, should a route ever join a share set.
        #expect(HealthKitAuth.shareableAlone(route) == [route, HKObjectType.workoutType()])
        #expect(HealthKitAuth.shareableAlone(steps) == [steps])
    }
}
#endif
