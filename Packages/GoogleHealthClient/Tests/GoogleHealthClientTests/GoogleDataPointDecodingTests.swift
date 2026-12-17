// GoogleDataPointDecodingTests.swift
//
// WP-51: decoding the real Google Health API v4 response -- `dataPoints[]`
// of typed union members (`heartRate: {sampleTime, beatsPerMinute}` ...).
// Fixtures under Fixtures/GoogleHealth follow the published reference; each
// records its provenance in a `_comment`. The contract that matters is the
// output: the value names and units TypeMapper reads (`bpm`, `count`,
// `mass` in kg ...), which these tests pin per type.

import CoreModel
import Foundation
import Testing
@testable import GoogleHealthClient

@Suite("GoogleDataPoint decoding")
struct GoogleDataPointDecodingTests {
    private static func date(_ string: String) throws -> Date {
        try #require(ISO8601Formatting.date(from: string))
    }

    // catches: any synced type's response fields or units drifting from what
    // TypeMapper reads -- the pre-WP-51 client read a flat `value{}` that
    // the real API never sends. One row per fixture, values in the units
    // TypeMapper expects.
    @Test("each fixture decodes to TypeMapper's value names and units", arguments: [
        ("steps", GoogleDataType.steps, ["count": 482.0]),
        ("floors", .floors, ["count": 6]),
        ("distance", .distance, ["distance": 15]),
        ("active-energy-burned", .activeEnergyBurned, ["kcal": 312.5]),
        ("heart-rate", .heartRate, ["bpm": 58]),
        ("daily-resting-heart-rate", .dailyRestingHeartRate, ["bpm": 52]),
        ("heart-rate-variability", .heartRateVariability, ["rmssd_ms": 38.2]),
        ("oxygen-saturation", .oxygenSaturation, ["percentage": 97]),
        ("respiratory-rate", .respiratoryRateSleepSummary, ["breathsPerMinute": 14.5]),
        ("vo2-max", .vo2Max, ["value": 42.3]),
        ("run-vo2-max", .runVO2Max, ["value": 45.1]),
        ("weight", .weight, ["mass": 70.5]),
        ("height", .height, ["meters": 1.78]),
        ("body-fat", .bodyFat, ["percentage": 22]),
        ("blood-glucose-mgdl", .bloodGlucose, ["mg_per_dl": 98]),
        ("core-body-temperature", .coreBodyTemperature, ["celsius": 37.1]),
        ("hydration-log", .hydrationLog, ["liters": 0.5]),
        ("nutrition-log", .nutritionLog, ["energy_kcal": 650, "carbs_g": 70, "fat_g": 22, "protein_g": 35]),
        ("nutrition-log-partial", .nutritionLog, ["energy_kcal": 120, "protein_g": 18]),
    ])
    func decodesToTypeMapperContract(fixture: String, type: GoogleDataType, expected: [String: Double]) async throws {
        let page = try TestClientFactory.inertClient().decodePage(await Fixture.data(fixture), type: type)
        let first = try #require(page.points.first, "\(fixture): no points")
        #expect(first.dataType == type)
        #expect(first.values.count == expected.count, "\(fixture): \(first.values.keys.sorted())")
        for (key, value) in expected {
            let actual = try #require(first.values[key], "\(fixture): missing \(key)")
            #expect(abs(actual - value) < 1e-9, "\(fixture).\(key) = \(actual)")
        }
    }

    // catches: interval times not read from `interval`, and a steps bucket
    // losing its bounds or picking up a payload it shouldn't carry.
    @Test func stepsIntervalsAndSource() async throws {
        let page = try TestClientFactory.inertClient().decodePage(await Fixture.data("steps"), type: .steps)
        #expect(page.nextPageToken == nil)
        #expect(page.points.count == 2)
        let first = try #require(page.points.first)
        #expect(first.start == (try Self.date("2026-07-01T00:00:00Z")))
        #expect(first.end == (try Self.date("2026-07-01T01:00:00Z")))
        #expect(first.sessionPayload == nil)
        // Reconciled points carry no `dataSource`; they're labelled honestly.
        #expect(first.source.platform == "Google Health")
        #expect(first.source.deviceDisplayName == nil)
    }

    // catches: an instant sample read as a window (sampleTime → start == end).
    @Test func sampleTimeIsAnInstant() async throws {
        let page = try TestClientFactory.inertClient().decodePage(await Fixture.data("heart-rate"), type: .heartRate)
        let first = try #require(page.points.first)
        #expect(first.start == (try Self.date("2026-07-01T07:30:00Z")))
        #expect(first.start == first.end)
    }

    // catches: the wearer's UTC offset dropped (a night slept abroad would be
    // judged on the phone's current clock), or a malformed or absurd offset
    // accepted (WP-65).
    @Test func sampleTimeCarriesItsUTCOffset() throws {
        let page = try TestClientFactory.inertClient().decodePage(Data("""
        {"dataPoints": [
          {"heartRateVariability": {"sampleTime": {"physicalTime": "2026-09-28T07:50:00Z", "utcOffset": "-14400s"},
            "rootMeanSquareOfSuccessiveDifferencesMilliseconds": 61}},
          {"heartRateVariability": {"sampleTime": {"physicalTime": "2026-09-28T07:55:00Z", "utcOffset": "banana"},
            "rootMeanSquareOfSuccessiveDifferencesMilliseconds": 62}},
          {"heartRateVariability": {"sampleTime": {"physicalTime": "2026-09-28T08:00:00Z", "utcOffset": "90000s"},
            "rootMeanSquareOfSuccessiveDifferencesMilliseconds": 63}},
          {"heartRateVariability": {"sampleTime": {"physicalTime": "2026-09-28T08:05:00Z"},
            "rootMeanSquareOfSuccessiveDifferencesMilliseconds": 64}}
        ]}
        """.utf8), type: .heartRateVariability)
        #expect(page.points.map(\.utcOffset) == [-14_400, nil, nil, nil])
    }

    // catches: a daily summary not spanning its civil day in the user's zone.
    @Test func dailySummarySpansItsCivilDay() async throws {
        var config = GoogleHealthClientConfig()
        config.civilTimeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let client = TestClientFactory.inertClient(config: config)
        let page = try client.decodePage(await Fixture.data("daily-resting-heart-rate"), type: .dailyRestingHeartRate)
        let first = try #require(page.points.first)
        #expect(first.start == (try Self.date("2026-07-01T07:00:00Z")))
        #expect(first.end == (try Self.date("2026-07-02T07:00:00Z")))
    }

    // catches: a daily summary's ID changing with the phone's zone, so the
    // same day is written to Apple Health again after a flight (WP-127).
    @Test func dailySummaryIDIsItsCivilDateInAnyZone() async throws {
        func ids(in zone: String) async throws -> [String] {
            var config = GoogleHealthClientConfig()
            config.civilTimeZone = try #require(TimeZone(identifier: zone))
            return try TestClientFactory.inertClient(config: config)
                .decodePage(await Fixture.data("daily-resting-heart-rate"), type: .dailyRestingHeartRate)
                .points.map(\.id)
        }
        let losAngeles = try await ids(in: "America/Los_Angeles")
        let warsaw = try await ids(in: "Europe/Warsaw")
        #expect(losAngeles == warsaw)
        #expect(losAngeles.first == "daily_resting_heart_rate/2026-07-01")
    }

    // catches: daily summaries no longer told apart from interval types, so
    // the existence query stops reaching a copy written in another zone.
    @Test func onlyTheDailySummaryIsADailySummary() {
        #expect(GoogleDataType.allCases.filter(\.isDailySummary) == [.dailyRestingHeartRate])
    }

    // A pin, on purpose: the default is the behaviour (a zone that follows
    // the phone can't be driven from a test).
    // catches: the client keeping the zone the app was launched in.
    @Test func theDefaultCivilZoneFollowsThePhone() {
        #expect(GoogleHealthClientConfig().civilTimeZone == .autoupdatingCurrent)
    }

    // catches: the reader of a derived ID drifting from `pointID`, which
    // writes it -- the watch-conflict cleanup would stop recognising the
    // points a window returns again (WP-131).
    @Test func aDerivedIDGivesBackItsPointsInterval() async throws {
        let client = TestClientFactory.inertClient()
        let steps = try client.decodePage(await Fixture.data("steps"), type: .steps)
        for point in steps.points {
            let interval = GoogleHealthClient.interval(ofDerivedID: point.id)
            #expect(interval?.start == point.start)
            #expect(interval?.end == point.end)
        }
        // With a discriminator, and times before 1970.
        let zone = GoogleHealthClient.interval(ofDerivedID: "active_zone_minutes/1000-2000/FAT_BURN")
        #expect(zone?.start == Date(timeIntervalSince1970: 1))
        #expect(zone?.end == Date(timeIntervalSince1970: 2))
        let early = GoogleHealthClient.interval(ofDerivedID: "steps/-2000--1000")
        #expect(early?.start == Date(timeIntervalSince1970: -2))
        #expect(early?.end == Date(timeIntervalSince1970: -1))
        // Not derived from an interval: an API name, a daily summary's date,
        // an unknown type.
        for id in [
            "users/me/dataTypes/sleep/dataPoints/1111", "daily_resting_heart_rate/2026-07-01",
            "steps-0001", "steps/12-", "strides/1000-2000",
        ] {
            #expect(GoogleHealthClient.interval(ofDerivedID: id) == nil)
        }
    }

    // catches: the session's typed object not reaching the session decoders
    // (they read stages from `sessionPayload`), or its API name not used as
    // the ID when the API provides one.
    @Test func sleepSessionKeepsItsTypedObject() async throws {
        let page = try TestClientFactory.inertClient().decodePage(await Fixture.data("sleep"), type: .sleep)
        let point = try #require(page.points.first)
        #expect(point.id == "users/me/dataTypes/sleep/dataPoints/1111111111111111111")
        #expect(point.start == (try Self.date("2026-07-08T23:15:00Z")))
        #expect(point.end == (try Self.date("2026-07-09T06:45:00Z")))
        #expect(point.values.isEmpty)
        let payload = try #require(point.sessionPayload)
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let stages = try #require(object["stages"] as? [[String: Any]])
        #expect(stages.count == 5)
        #expect(stages.first?["type"] as? String == "AWAKE")
    }

    // catches: garbage bodies surfacing as anything but a typed error.
    @Test func malformedJSONThrowsTypedError() {
        #expect(throws: GoogleHealthClientError.decodingFailed("invalid JSON")) {
            try TestClientFactory.inertClient().decodePage(Data("{not valid json".utf8), type: .steps)
        }
    }

    // catches: a point without its union object decoding to an empty sample
    // instead of a named reason in the Sync Log.
    @Test func missingUnionObjectNamesIt() {
        let body = Data(#"{"dataPoints":[{"dataPointName":""}]}"#.utf8)
        #expect(throws: GoogleHealthClientError.decodingFailed("steps: missing steps")) {
            try TestClientFactory.inertClient().decodePage(body, type: .steps)
        }
    }

    // catches: a renamed value field (the pre-WP-51 bug class) writing empty
    // samples silently -- it must name what it expected, never a value.
    @Test func unrecognisedValueFieldsNameTheExpectedKeys() {
        let body = Data(#"{"dataPoints":[{"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:30:00Z"},"bpm":"58"}}]}"#.utf8)
        #expect(throws: GoogleHealthClientError.decodingFailed("heart_rate: none of bpm found")) {
            try TestClientFactory.inertClient().decodePage(body, type: .heartRate)
        }
    }

    // catches: one point without its values failing the page -- and with the
    // cursor held, every later run of the type (WP-126).
    @Test func onePointWithoutValuesDecodesBesideTheRest() throws {
        let body = Data(#"""
        {"dataPoints":[
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:30:00Z"},"beatsPerMinute":"58"}},
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:31:00Z"}}}
        ]}
        """#.utf8)
        let page = try TestClientFactory.inertClient().decodePage(body, type: .heartRate)
        #expect(page.points.map(\.values) == [["bpm": 58], [:]])
    }

    // catches: the page judged by its first point -- the same stop, for a
    // page that opens with the point that has no values.
    @Test func aPageOpeningWithAPointWithoutValuesDecodes() throws {
        let body = Data(#"""
        {"dataPoints":[
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:30:00Z"}}},
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:31:00Z"},"beatsPerMinute":"58"}}
        ]}
        """#.utf8)
        let page = try TestClientFactory.inertClient().decodePage(body, type: .heartRate)
        #expect(page.points.map(\.values) == [[:], ["bpm": 58]])
    }

    // catches: a renamed field reported only on a one-point page, so a
    // normal page of renamed points syncs as "ok" with every point skipped.
    @Test func aPageOfRenamedPointsNamesTheExpectedKeys() {
        let body = Data(#"""
        {"dataPoints":[
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:30:00Z"},"bpm":"58"}},
        {"heartRate":{"sampleTime":{"physicalTime":"2026-07-01T07:31:00Z"},"bpm":"59"}}
        ]}
        """#.utf8)
        #expect(throws: GoogleHealthClientError.decodingFailed("heart_rate: none of bpm found")) {
            try TestClientFactory.inertClient().decodePage(body, type: .heartRate)
        }
    }

    // catches: a type that keeps its payload excused from the check though
    // its one value is all it carries -- renamed, Active Zone Minutes would
    // sync as "ok" and overwrite the stored rows with empty ones.
    @Test func renamedActiveZoneMinutesNameTheExpectedKey() {
        let body = Data(#"""
        {"dataPoints":[{"activeZoneMinutes":{"interval":{"startTime":"2026-07-01T07:00:00Z","endTime":"2026-07-01T07:01:00Z"},"heartRateZone":"FAT_BURN","zoneMinutes":"1"}}]}
        """#.utf8)
        #expect(throws: GoogleHealthClientError.decodingFailed("active_zone_minutes: none of minutes found")) {
            try TestClientFactory.inertClient().decodePage(body, type: .activeZoneMinutes)
        }
    }

    // catches: a session with no distance and no calories (logged by hand,
    // yoga) read as unrecognised fields; it is a whole session (WP-126).
    @Test func anExerciseSessionWithoutMetricsDecodes() throws {
        let body = Data(#"""
        {"dataPoints":[{"exercise":{"interval":{"startTime":"2026-07-01T07:00:00Z","endTime":"2026-07-01T08:00:00Z"},"exerciseType":"YOGA"}}]}
        """#.utf8)
        let page = try TestClientFactory.inertClient().decodePage(body, type: .exercise)
        #expect(page.points.map(\.values) == [[:]])
        let payload = try #require(page.points.first?.sessionPayload)
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(object["exerciseType"] as? String == "YOGA")
    }

    // catches: a missing time field decoding to a zero date.
    @Test func missingTimeFieldNamesIt() {
        let body = Data(#"{"dataPoints":[{"weight":{"weightGrams":70500}}]}"#.utf8)
        #expect(throws: GoogleHealthClientError.decodingFailed("weight: missing sampleTime.physicalTime")) {
            try TestClientFactory.inertClient().decodePage(body, type: .weight)
        }
    }
}
