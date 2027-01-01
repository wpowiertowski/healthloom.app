// StoreProtectionTests.swift
//
// Round-6 items 3, 12, 13: the store/data-protection trio.
// - Item 3: an on-disk open failure falls back LOUDLY (ephemeral +
//   flagged), never silently discarding the session.
// - Item 12: the store-file protection DECISION is pinned (named
//   constant — enforcement is iOS-only, unobservable on macOS and,
//   empirically, the simulator; devices enforce).
// - Item 13: staged exports are sealed while the phone is locked
//   (pinned), and staging sweeps stale copies first (observed).

import CoreModel
import Foundation
import SwiftData
import Testing
@testable import HealthLoom

@Suite("Store fallback and staged-export protection")
@MainActor
struct StoreProtectionTests {
    struct OpenBoom: Error {}

    @Test("store open failure falls back ephemeral and flagged")
    func openFailureIsLoud() throws {
        // Round-6 item 3: a throwing on-disk opener must NEVER surface
        // as a quiet healthy store — the tuple reports ephemeral, and
        // the flag is what the UI banners. (The opener succeeds for
        // in-memory — only the on-disk path fails here.)
        let (container, ephemeral) = try AppEnvironment.openModelContainer(
            useInMemory: false,
            opener: { inMemory in
                guard inMemory else { throw OpenBoom() }
                return try CoreModel.makeContainer(inMemory: true)
            }
        )
        #expect(ephemeral)
        // The fallback container is usable (launch survives)…
        _ = ModelContext(container)
        // …while the happy path reports non-ephemeral.
        let (_, clean) = try AppEnvironment.openModelContainer(
            useInMemory: true,
            opener: { inMemory in try CoreModel.makeContainer(inMemory: inMemory) }
        )
        #expect(!clean)
    }

    @Test("total failure propagates (nothing can run)")
    func totalFailurePropagates() {
        // Both opens throw: the error propagates to the call site,
        // which traps (a dead store cannot launch — verified by
        // review of the init path; this pins the propagation).
        #expect(throws: OpenBoom.self) {
            try AppEnvironment.openModelContainer(useInMemory: false, opener: { _ in throw OpenBoom() })
        }
    }

    /// A folder of the test's own: the sweeps delete every export in theirs.
    private func exportFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("staged exports are sealed while the phone is locked")
    func stagedExportIsProtected() {
        // Round-6 item 13: pins the DECISION (see the item-12 note
        // above on why the class itself is unobservable off-device).
        #expect(ExportBuilder.stagedProtection == .completeUnlessOpen)
    }

    @Test("staging sweeps stale copies and writes content")
    func stagingSweepsAndWrites() throws {
        // The OBSERVABLE half of item 13 (runs everywhere): a stale
        // staged file is gone after staging, and the staged bytes are
        // exactly the encoded payload.
        let folder = try exportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stale = folder.appending(path: "healthloom-export-stale.json", directoryHint: .notDirectory)
        try Data("stale".utf8).write(to: stale, options: .atomic)
        let payload = Data("payload".utf8)
        let url = try ExportBuilder.stageForSharing(in: folder) { output in
            try output(payload.prefix(3))
            try output(payload.dropFirst(3))
        }
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(try Data(contentsOf: url) == payload)
    }

    // catches (WP-188): half an export left behind when the write fails.
    @Test("a failed write leaves no file")
    func failedWriteLeavesNothing() throws {
        let folder = try exportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: OpenBoom.self) {
            _ = try ExportBuilder.stageForSharing(in: folder) { output in
                try output(Data("half".utf8))
                throw OpenBoom()
            }
        }
        #expect(try StoreDeleter.deleteExportFiles(in: folder).isEmpty)
    }

    // catches (WP-188): an export reading on through years of history after
    // Settings is left.
    @Test("a cancelled export stops at the next day")
    func cancelledExportStops() async throws {
        let container = try CoreModel.makeContainer(inMemory: true)
        let context = ModelContext(container)
        for day in 0..<5 {
            let end = Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86_400)
            context.insert(LocalSample(
                externalID: "\(day)", dataType: "active-minutes", payloadJSON: Data("{}".utf8), start: end, end: end, source: "Fitbit Air"
            ))
        }
        try context.save()
        var days = 0
        let export = Task {
            try ExportWriter.eachDay(in: container) { _ in
                days += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await export.value }
        #expect(days == 1)
    }

    // catches (WP-188): the file of an export cancelled when everything was
    // already written.
    @Test("an export cancelled at the end leaves no file")
    func cancelledAtTheEndLeavesNothing() async throws {
        let folder = try exportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let export = Task {
            try ExportBuilder.stageForSharing(in: folder) { output in
                try output(Data("all".utf8))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await export.value }
        #expect(try StoreDeleter.deleteExportFiles(in: folder).isEmpty)
    }

    // catches (WP-188): an export left behind by a closed Settings sweeping
    // away the one prepared since.
    @Test("a cancelled export leaves the next one's file alone")
    func cancelledExportDoesNotSweep() async throws {
        let folder = try exportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try ExportBuilder.stageForSharing(in: folder) { try $0(Data("next".utf8)) }
        let container = try CoreModel.makeContainer(inMemory: true)
        let left = Task { try await ExportWriter.write(from: container, in: folder) }
        left.cancel()
        await #expect(throws: CancellationError.self) { try await left.value }
        #expect(FileManager.default.fileExists(atPath: next.path))
    }

    @Test("dismissal sweep empties the staged inventory")
    func dismissalSweepEmptiesInventory() throws {
        // Round-10 item 15: the staged file must not survive past
        // dismissal — the view sweeps on disappear + re-prepare via
        // `deleteExportFiles`. Stage, sweep, prove the inventory empty.
        let folder = try exportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try ExportBuilder.stageForSharing(in: folder) { try $0(Data("payload".utf8)) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        _ = try StoreDeleter.deleteExportFiles(in: folder)
        let remaining = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(remaining.isEmpty)
    }
}
