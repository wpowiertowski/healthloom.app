// MotionTraceStoreTests.swift
//
// The watch's motion recordings on the iPhone.

import CoreModel
import Foundation
import Testing
@testable import HealthLoom

@Suite struct MotionTraceStoreTests {
    private let start = Date(timeIntervalSince1970: 1_798_300_000)

    private static func withStore(_ body: (MotionTraceStore, _ inbox: URL) throws -> Void) throws {
        let root = URL.temporaryDirectory.appending(path: "traces-\(UUID().uuidString)")
        let inbox = root.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(MotionTraceStore(folder: root.appending(path: "Kept")), inbox)
    }

    private static func receive(_ start: Date, _ text: String = "x", part: Int = 1, in inbox: URL) throws -> URL {
        let file = inbox.appending(path: MotionTraceFile.name(forWorkoutStarting: start, part: part))
        try Data(text.utf8).write(to: file)
        return file
    }

    // catches: a recording lost once the system clears its inbox, shown on
    // another workout, or a second delivery failing on the first.
    @Test func aReceivedRecordingBelongsToItsWorkout() throws {
        try Self.withStore { store, inbox in
            try store.keep(try Self.receive(start, "first", in: inbox))
            try store.keep(try Self.receive(start, "again", in: inbox))
            try store.keep(try Self.receive(start + 3600, in: inbox))
            // Parts can arrive in any order.
            for part in [11, 2] { try store.keep(try Self.receive(start, "\(part)", part: part, in: inbox)) }
            let parts = store.parts(forWorkoutStarting: start + 0.4)
            #expect(try parts.map { try String(contentsOf: $0, encoding: .utf8) } == ["again", "2", "11"])
            #expect(store.parts(forWorkoutStarting: start + 60).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).isEmpty)
        }
    }

    // catches: a recording left behind with its workout deleted, or every one
    // deleted with it.
    @Test func deletingOneLeavesTheOthers() throws {
        try Self.withStore { store, inbox in
            try store.keep(try Self.receive(start, in: inbox))
            try store.keep(try Self.receive(start + 3600, in: inbox))
            try store.delete(forWorkoutStarting: start)
            try store.delete(forWorkoutStarting: start) // already gone
            #expect(store.parts(forWorkoutStarting: start).isEmpty)
            #expect(store.parts(forWorkoutStarting: start + 3600).count == 1)
        }
    }

    // catches: another file taken in as a recording.
    @Test func anythingElseIsLeftAlone() throws {
        try Self.withStore { store, inbox in
            let file = inbox.appending(path: "other.txt")
            try Data().write(to: file)
            try store.keep(file)
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
}
