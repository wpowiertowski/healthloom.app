// LocalSampleIndexTests.swift
//
// WP-185: the lookups that grow with the history each have their index.

import Foundation
import SQLite3
import SwiftData
import Testing
@testable import CoreModel

@Suite("LocalSample indexes")
struct LocalSampleIndexTests {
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

    // catches: an index lost from the model -- nothing else would fail, the
    // lookups only get slower with every month of history.
    @Test("a new store has an index for each lookup")
    func newStoreIsIndexed() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "CoreModel.store")
        let schema = Schema(CoreModel.modelTypes)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)]
        )
        #expect(try Self.indexes(at: url) == ["ZDATATYPE,ZSTART", "ZDATATYPE,ZEND", "ZEND"])
        withExtendedLifetime(container) {}
    }
}
