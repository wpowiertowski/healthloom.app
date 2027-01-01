// ExportBuilderTests.swift
//
// WP-35 (implementation-plan.md) "Tests:" line: the export JSON schema
// snapshot. Exact-golden: fixed fixtures encode byte-identically (sorted
// keys, pretty printed, ISO-8601), so any schema drift fails loudly.
// Structural asserts pin the redaction-free guarantees beside it (payload
// text preserved verbatim, chat order kept, empty profile encodes null).

import CoreModel
import Foundation
import SwiftData
import Testing
@testable import HealthLoom

@Suite("ExportBuilder")
struct ExportBuilderTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static let end = Date(timeIntervalSince1970: 1_700_003_600)
    private static let now = Date(timeIntervalSince1970: 1_700_010_000)

    private static func sample() -> LocalSample {
        LocalSample(
            externalID: "fitbit-steps-1",
            dataType: "steps",
            payloadJSON: Data(#"{"steps":8240}"#.utf8),
            start: start,
            end: end,
            source: "Fitbit Air"
        )
    }

    private static func profile() -> KnowledgeProfile {
        KnowledgeProfile(
            sections: [ProfileField(
                key: "steps.dailyAverage30d",
                displayText: "~8,200 steps/day",
                source: "HealthKit",
                asOf: start
            )],
            updatedAt: end
        )
    }

    private static func turns() -> [ChatTurn] {
        [
            ChatTurn(role: "user", content: "How did I sleep?", createdAt: start),
            ChatTurn(role: "assistant", content: "Well.", provider: "onDevice", createdAt: end),
        ]
    }

    @Test("schema version stamps every document")
    func schemaVersion() {
        let document = ExportBuilder.build(samples: [], profile: nil, turns: [], now: Self.now)
        #expect(document.schemaVersion == ExportBuilder.schemaVersion)
        #expect(document.samples.isEmpty)
        #expect(document.profile == nil)
        #expect(document.chat.isEmpty)
    }

    @Test("payloads and order survive verbatim")
    func verbatim() throws {
        let document = ExportBuilder.build(
            samples: [Self.sample()], profile: Self.profile(), turns: Self.turns(), now: Self.now
        )
        #expect(document.samples.first?.payloadJSON == #"{"steps":8240}"#)
        #expect(document.chat.map(\.role) == ["user", "assistant"])
        #expect(document.profile?.sections.first?.key == "steps.dailyAverage30d")
        // Twice-encoded output is byte-identical (deterministic schema).
        #expect(try ExportBuilder.encode(document) == ExportBuilder.encode(document))
    }

    @Test("golden schema snapshot")
    func golden() throws {
        let document = ExportBuilder.build(
            samples: [Self.sample()], profile: Self.profile(), turns: Self.turns(), now: Self.now
        )
        let json = String(data: try ExportBuilder.encode(document), encoding: .utf8)
        #expect(json == Self.goldenJSON)
    }

    /// Seconds after `end`: none, one, one day, around a day's edges, several
    /// at once, more than a year apart.
    nonisolated private static let sampleEnds: [[Int]] = [
        [], [0], [0, 60], [0, 86_399, 86_400, 86_401, 172_800], Array(repeating: 0, count: 20), [0, 34_560_000, 34_646_401],
    ]

    // catches (WP-188): an export that isn't the one document any more now
    // that it is written in pieces -- a comma or an indent wrong, a day
    // missing or twice, a row at a day's edge lost, another order.
    @MainActor // the writer refuses to run on its thread
    @Test("the written file is the encoded document", arguments: sampleEnds)
    func writtenInPieces(ends: [Int]) async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let context = ModelContext(container)
        let samples = ends.enumerated().map { index, seconds in
            let sample = Self.sample()
            sample.externalID = String(format: "sample-%02d", index)
            sample.end = Self.end.addingTimeInterval(Double(seconds))
            sample.payloadJSON = Data("{\"note\":\"two\\nlines, \\\"samples\\\" : [\"}".utf8)
            sample.linkedWatchWorkoutUUID = index == 1 ? UUID() : nil
            return sample
        }
        let expected = try ExportBuilder.encode(ExportBuilder.build(
            samples: samples, profile: Self.profile(), turns: Self.turns(), now: Self.now
        ))
        // Newest first into the store: the file's order is its own.
        for sample in samples.reversed() { context.insert(sample) }
        context.insert(Self.profile())
        for turn in Self.turns() { context.insert(turn) }
        try context.save()

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await ExportWriter.write(from: container, now: Self.now, in: folder)
        #expect(String(data: try Data(contentsOf: url), encoding: .utf8) == String(data: expected, encoding: .utf8))
    }

    // Verified by eye on first record: sorted keys, ISO-8601 dates,
    // pretty printed. Any field addition/removal renames this text.
    private static let goldenJSON = """
    {
      "chat" : [
        {
          "content" : "How did I sleep?",
          "createdAt" : "2023-11-14T22:13:20Z",
          "provider" : "",
          "role" : "user"
        },
        {
          "content" : "Well.",
          "createdAt" : "2023-11-14T23:13:20Z",
          "provider" : "onDevice",
          "role" : "assistant"
        }
      ],
      "exportedAt" : "2023-11-15T01:00:00Z",
      "profile" : {
        "sections" : [
          {
            "asOf" : "2023-11-14T22:13:20Z",
            "displayText" : "~8,200 steps\\/day",
            "excludedFromAI" : false,
            "isClinical" : false,
            "key" : "steps.dailyAverage30d",
            "source" : "HealthKit"
          }
        ],
        "updatedAt" : "2023-11-14T23:13:20Z"
      },
      "samples" : [
        {
          "dataType" : "steps",
          "end" : "2023-11-14T23:13:20Z",
          "externalID" : "fitbit-steps-1",
          "payloadJSON" : "{\\"steps\\":8240}",
          "source" : "Fitbit Air",
          "start" : "2023-11-14T22:13:20Z"
        }
      ],
      "schemaVersion" : 1
    }
    """
}
