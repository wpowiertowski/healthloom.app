// KeptFile.swift
//
// WP-179: health values the app keeps outside the store -- the Data tab's
// last numbers, the readiness scores, the run goals -- as small JSON files beside it, in the
// directory left out of backups (`CoreModel.productionStoreURL`). They were in
// the app's settings before, and settings are in every backup.

import CoreModel
import Foundation

struct KeptFile {
    let url: URL

    static let dataTabName = "DataTab.json"
    static let readinessScoresName = "ReadinessScores.json"
    static let runGoalsName = "RunGoals.json"

    // Once each: views build their owners on every render.
    static let dataTab = beside(dataTabName)
    static let readinessScores = beside(readinessScoresName)
    static let runGoals = beside(runGoalsName)

    private static func beside(_ name: String) -> KeptFile? {
        guard let store = try? CoreModel.productionStoreURL() else { return nil }
        return KeptFile(url: store.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory))
    }

    /// Nil when there is none, or none that can be read.
    func read<Value: Decodable>(_ type: Value.Type) -> Value? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func write(_ value: some Encodable) throws {
        try JSONEncoder().encode(value)
            .write(to: url, options: Self.options)
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Moves the JSON an earlier build kept in the app's settings here. A
    /// file already here is newer and stays; a failed write leaves the
    /// settings for the next launch.
    func takeOver(_ key: String, from defaults: UserDefaults = .standard) {
        guard let data = defaults.data(forKey: key) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            guard (try? data.write(to: url, options: Self.options)) != nil else { return }
        }
        defaults.removeObject(forKey: key)
    }

    private static let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
}
