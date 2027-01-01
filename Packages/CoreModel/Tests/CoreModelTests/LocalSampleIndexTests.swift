// LocalSampleIndexTests.swift
//
// WP-185: an index only helps if the store on the phone has it. SwiftData
// builds indexes for a new store, and for an existing one only when it
// migrates.

import Foundation
import SQLite3
import SwiftData
import Testing
@testable import CoreModel

@Suite("LocalSample indexes")
struct LocalSampleIndexTests {
    private static let start = Date(timeIntervalSince1970: 1_780_000_000)

    /// The columns of each index SwiftData made for the store at `url`.
    private static func indexes(at url: URL) throws -> Set<String> {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        // Read-write: a WAL store without its side files can't be opened
        // read-only. The wait is for SwiftData's own connection.
        try #require(sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        sqlite3_busy_timeout(database, 5000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = """
        SELECT (SELECT group_concat(name) FROM pragma_index_info(m.name)) FROM sqlite_master m
        WHERE type = 'index' AND tbl_name = 'ZLOCALSAMPLE' AND sql LIKE 'CREATE INDEX%'
        """
        try #require(sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK)
        var found: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { found.insert(String(cString: text)) }
        }
        return found
    }

    // catches: indexes only a new install gets, and a migration that loses
    // or changes rows. `BeforeIndexes.store` was made by a program built
    // from the models as they were before WP-185: the old model in this
    // process would not do, SwiftData mixes up two models of one name.
    @Test("a store from before the indexes gets them and keeps its rows")
    func existingStoreIsMigrated() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "CoreModel.store")
        let fixture = try #require(Bundle.module.url(forResource: "BeforeIndexes", withExtension: "store", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: fixture, to: url)
        #expect(try Self.indexes(at: url).isEmpty)

        let schema = Schema(CoreModel.modelTypes)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<LocalSample>(sortBy: [SortDescriptor(\.start)]))
        #expect(rows.map(\.externalID) == ["active-minutes/0", "active-minutes/1", "active-minutes/2"])
        #expect(rows.allSatisfy { $0.dataType == "active-minutes" && $0.source == "Fitbit Air" })
        #expect(rows.map(\.payloadJSON) == (0..<3).map { Data("{\"v\":\($0)}".utf8) })
        #expect(rows.map(\.start) == (0..<3).map { Self.start.addingTimeInterval(Double($0) * 60) })
        #expect(rows.map(\.end) == (1...3).map { Self.start.addingTimeInterval(Double($0) * 60) })
        #expect(rows.map(\.linkedWatchWorkoutUUID) == [nil, UUID(uuidString: "6F0E3E1C-0000-4000-8000-000000000001"), nil])
        #expect(try context.fetch(FetchDescriptor<ChatTurn>()).map(\.content) == ["Hello"])
        #expect(try Self.indexes(at: url) == ["ZDATATYPE,ZSTART", "ZDATATYPE,ZEND", "ZEND"])
    }
}
