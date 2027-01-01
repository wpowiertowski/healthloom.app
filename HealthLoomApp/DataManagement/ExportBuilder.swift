// ExportBuilder.swift
//
// WP-35 (implementation-plan.md): user-initiated JSON export of
// `LocalSample` + knowledge profile + chat. Pure builder (AGENTS.md §2:
// pure core, thin adapters): models in, versioned `ExportDocument` out —
// the share sheet lives in the view, the SwiftData fetch in `ExportWriter`.
// Payloads stay UTF-8 JSON text (lossless, human-readable); undecodable
// payload bytes fall back to a placeholder rather than failing the whole
// export. Dates ISO-8601, keys sorted: byte-stable output the schema
// snapshot test pins exactly.

import CoreModel
import Foundation
import SwiftData

nonisolated enum ExportBuilder {
    /// Schema version of `ExportDocument`. Bump on any field change, with
    /// a migration note here — importers key off this, not app version.
    static let schemaVersion = 1

    nonisolated struct SampleRecord: Codable, Equatable {
        var externalID: String
        var dataType: String
        var start: Date
        var end: Date
        var source: String
        var payloadJSON: String
        var linkedWatchWorkoutUUID: UUID?
    }

    nonisolated struct ProfileRecord: Codable, Equatable {
        var sections: [ProfileField]
        var updatedAt: Date
    }

    nonisolated struct ChatRecord: Codable, Equatable {
        var role: String
        var content: String
        var provider: String
        var createdAt: Date
    }

    nonisolated struct ExportDocument: Codable, Equatable {
        var schemaVersion: Int
        var exportedAt: Date
        var samples: [SampleRecord]
        var profile: ProfileRecord?
        var chat: [ChatRecord]
    }

    static func build(
        samples: [LocalSample],
        profile: KnowledgeProfile?,
        turns: [ChatTurn],
        now: Date
    ) -> ExportDocument {
        ExportDocument(
            schemaVersion: schemaVersion,
            exportedAt: now,
            samples: samples.map(record),
            profile: profile.map { ProfileRecord(sections: $0.sections, updatedAt: $0.updatedAt) },
            chat: turns.map {
                ChatRecord(role: $0.role, content: $0.content, provider: $0.provider, createdAt: $0.createdAt)
            }
        )
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }

    static func encode(_ document: ExportDocument) throws -> Data {
        try makeEncoder().encode(document)
    }

    static func record(_ sample: LocalSample) -> SampleRecord {
        SampleRecord(
            externalID: sample.externalID,
            dataType: sample.dataType,
            start: sample.start,
            end: sample.end,
            source: sample.source,
            payloadJSON: String(data: sample.payloadJSON, encoding: .utf8)
                ?? "<non-UTF8 payload, \(sample.payloadJSON.count) bytes>",
            linkedWatchWorkoutUUID: sample.linkedWatchWorkoutUUID
        )
    }

    /// The same bytes as `encode`, with the samples given a batch at a time
    /// (WP-188): they are a row a minute for as far back as the import went,
    /// millions of them in "All available history", and built in memory the
    /// export froze the app or ran it out of memory. Write what `append`
    /// returns for each batch, in order, then what `finish` does.
    nonisolated struct Stream {
        private let encoder = makeEncoder()
        /// The document without samples, and where in it they go.
        private let empty: Data
        private let slot: Range<Data.Index>
        private var hasSamples = false

        /// How the encoder writes the member without any.
        private static let emptySamples = "  \"samples\" : [\n\n  ]"

        init(profile: KnowledgeProfile?, turns: [ChatTurn], now: Date) throws {
            empty = try encode(build(samples: [], profile: profile, turns: turns, now: now))
            guard let slot = empty.range(of: Data(Self.emptySamples.utf8), options: .backwards) else {
                throw CocoaError(.coderInvalidValue)
            }
            self.slot = slot
        }

        mutating func append(_ batch: [SampleRecord]) throws -> Data {
            var chunk = Data()
            for record in batch {
                chunk.append(hasSamples ? Data(",\n".utf8) : empty[..<slot.lowerBound] + Data("  \"samples\" : [\n".utf8))
                hasSamples = true
                // Two levels in, as the encoder indents them. A line break
                // inside a string is escaped, so every one here is layout.
                for (index, line) in try encoder.encode(record).split(separator: UInt8(ascii: "\n")).enumerated() {
                    chunk.append(Data((index == 0 ? "    " : "\n    ").utf8))
                    chunk.append(line)
                }
            }
            return chunk
        }

        func finish() -> Data {
            hasSamples ? Data("\n  ]".utf8) + empty[slot.upperBound...] : empty
        }
    }

    /// Creates an export file for the share sheet (round-6 item 13): sweeps
    /// previous ones first (F3 — so a stale UNPROTECTED export from an older
    /// build never lingers past the next export or wipe). `write` fills it;
    /// when that throws, or the task is cancelled by the end, nothing of it
    /// stays. `directory` nil is the sandbox's tmp, which the sweeps cover.
    static func stageForSharing(in directory: URL? = nil, _ write: ((Data) throws -> Void) throws -> Void) throws -> URL {
        // Before the sweep: an export left behind by a closed Settings must
        // not delete the next one's file.
        try Task.checkCancellation()
        try StoreDeleter.deleteExportFiles(in: directory)
        // Its own name, so that it removes its own file too.
        let url = (directory ?? FileManager.default.temporaryDirectory).appending(
            path: "healthloom-export-\(UUID().uuidString).json",
            directoryHint: .notDirectory
        )
        guard FileManager.default.createFile(
            atPath: url.path, contents: nil, attributes: [.protectionKey: stagedProtection]
        ) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try write { try file.write(contentsOf: $0) }
            try file.synchronize()
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// Sealed while the phone is locked, like `complete`, but a file that is
    /// open stays writable, so a long export goes on through a lock. Not
    /// raised to `complete` at the end: that needs the phone unlocked. Named
    /// so that tests pin the decision anywhere (enforcement is iOS-only).
    static let stagedProtection = FileProtectionType.completeUnlessOpen
}

/// Writes the export (WP-188). Not a `@ModelActor`: called from the main
/// actor, that runs on the main thread. `@concurrent` never does.
nonisolated enum ExportWriter {
    /// The staged file; throws, leaving none, when it can't be written or
    /// the task is cancelled.
    @concurrent
    static func write(from container: ModelContainer, now: Date = Date(), in directory: URL? = nil) async throws -> URL {
        dispatchPrecondition(condition: .notOnQueue(.main)) // see `LocalKnowledgeReader`
        let context = ModelContext(container)
        let profile = try context.fetch(FetchDescriptor<KnowledgeProfile>()).first
        let turns = try context.fetch(FetchDescriptor<ChatTurn>(sortBy: [SortDescriptor(\.createdAt)]))
        return try ExportBuilder.stageForSharing(in: directory) { output in
            var stream = try ExportBuilder.Stream(profile: profile, turns: turns, now: now)
            try eachDay(in: container) { try output(stream.append($0)) }
            try output(stream.finish())
        }
    }

    /// The samples by when they ended, oldest first, a day of them at a time.
    /// Not one snapshot: a sample whose end a running sync moves meanwhile
    /// can be missed or come twice, and one an import adds behind the day
    /// being read is left out.
    /// Internal for the cancellation test.
    static func eachDay(in container: ModelContainer, _ body: ([ExportBuilder.SampleRecord]) throws -> Void) throws {
        var from = Date.distantPast
        while let start = try firstEnd(from: from, in: container) {
            try Task.checkCancellation()
            let until = start.addingTimeInterval(24 * 3600)
            try autoreleasepool {
                // A context of its own: one keeps every row it has read.
                let rows = try ModelContext(container).fetch(FetchDescriptor<LocalSample>(
                    predicate: #Predicate { $0.end >= start && $0.end < until },
                    sortBy: [SortDescriptor(\.end), SortDescriptor(\.externalID)]
                ))
                try body(rows.map(ExportBuilder.record))
            }
            from = until
        }
    }

    private static func firstEnd(from: Date, in container: ModelContainer) throws -> Date? {
        var first = FetchDescriptor<LocalSample>(predicate: #Predicate { $0.end >= from }, sortBy: [SortDescriptor(\.end)])
        first.fetchLimit = 1
        return try ModelContext(container).fetch(first).first?.end
    }
}
