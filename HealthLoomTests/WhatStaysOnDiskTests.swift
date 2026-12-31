// WhatStaysOnDiskTests.swift
//
// WP-179: health data stays out of backups, network caches, and the picture
// iOS keeps for the app switcher.

import CoreModel
import Foundation
import SyncKit
import Testing
import UIKit
@testable import HealthLoom

@MainActor
@Suite("What stays on disk")
struct WhatStaysOnDiskTests {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // catches: the values kept beside the store left behind by the wipe, or
    // the wipe failing on them as files it doesn't know.
    @Test func theKeptValuesAreBesideTheStoreAndInTheWipe() throws {
        let wiped = Set(try StoreDeleter.storeFileURLs().map(\.path))
        for file in [KeptFile.dataTab, KeptFile.readinessScores, KeptFile.runGoals] {
            #expect(wiped.contains(try #require(file).url.path))
        }
        let store = try CoreModel.productionStoreURL()
        #expect(wiped.contains(StoredRemovedActivities.fileURL.path))
        #expect(StoredRemovedActivities.fileURL.deletingLastPathComponent().path == store.deletingLastPathComponent().path)
    }

    // catches (WP-181): the run goals lost with the update, left in the
    // settings, and so in backups, or an old set written over a newer one.
    @Test func theRunGoalsMoveOnce() throws {
        let ephemeral = try EphemeralDefaults(prefix: "takeover")
        let settings = ephemeral.defaults
        let key = RunGoalsStore.retiredDefaultsKey
        let old = RunGoals(pace: .init(320, 340), cadence: nil)
        settings.set(try JSONEncoder().encode(old), forKey: key)

        KeptFile(url: URL(fileURLWithPath: "/no/such/directory/goals.json")).takeOver(key, from: settings)
        #expect(settings.data(forKey: key) != nil)

        let file = temporaryKeptFile()
        defer { file.delete() }
        file.takeOver(key, from: settings)
        #expect(RunGoalsStore(file: file).goals == old)
        #expect(settings.data(forKey: key) == nil)

        settings.set(try JSONEncoder().encode(RunGoals(pace: nil, cadence: .init(165, 175))), forKey: key)
        file.takeOver(key, from: settings)
        #expect(RunGoalsStore(file: file).goals == old)
        #expect(settings.data(forKey: key) == nil)
    }

    // catches: the store's directory going into backups.
    @Test func theStoreIsLeftOutOfBackups() throws {
        let directory = try CoreModel.productionStoreURL().deletingLastPathComponent()
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    // catches: a phone set up from a backup, which has the settings but not
    // the store, taking its history for fetched and never fetching it.
    @Test func aMissingStoreHasNoFetchedHistory() throws {
        let ephemeral = try EphemeralDefaults(prefix: "restored")
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appending(path: "CoreModel.store")
        let records = UserDefaultsBackfillHorizonRecordStore(defaults: ephemeral.defaults)
        records.setCompletedHorizon(.year1, for: .steps)
        records.setRestartPending(true, for: .sleep)
        ephemeral.defaults.set(true, forKey: "other")

        try Data().write(to: store)
        AppEnvironment.forgetAMissingStore(at: store, defaults: ephemeral.defaults)
        #expect(records.completedHorizon(for: .steps) == .year1)

        try FileManager.default.removeItem(at: store)
        AppEnvironment.forgetAMissingStore(at: store, defaults: ephemeral.defaults)
        #expect(records.completedHorizon(for: .steps) == nil)
        #expect(!records.isRestartPending(for: .sleep))
        #expect(ephemeral.defaults.bool(forKey: "other"))
    }

    // catches: an earlier build's cached replies (health data, with the
    // sign-in token beside them) staying on the phone, or the shared cache
    // filling again.
    @Test func theSharedCacheIsEmptiedAndOff() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "other"] {
            try Data("x".utf8).write(to: directory.appending(path: name))
        }
        let bodies = directory.appending(path: "fsCachedData", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bodies, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: bodies.appending(path: "body"))

        NetworkCache.turnOff(directory: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["other"])
        #expect(URLCache.shared.diskCapacity == 0)
        #expect(URLCache.shared.memoryCapacity == 0)
    }

    // catches: the app switcher's picture showing health numbers -- no cover
    // in the background, one under a sheet, or one left on screen.
    @Test func theAppIsCoveredWhileInTheBackground() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let center = NotificationCenter()
        let cover = PrivacyCover()
        cover.start(center: center)
        func covers() -> [UIWindow] { scene.windows.filter { $0.windowLevel > .alert && !$0.isHidden } }
        let before = covers().count

        center.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        center.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        #expect(covers().count == before + 1)
        let window = try #require(covers().last)
        #expect(window.bounds.size == scene.screen.bounds.size)
        #expect(window.rootViewController?.view.backgroundColor?.cgColor.alpha == 1)

        center.post(name: UIScene.willEnterForegroundNotification, object: scene)
        #expect(covers().count == before)

        // Started in the background.
        center.post(name: UIScene.willConnectNotification, object: scene)
        #expect(covers().count == before + 1)
        center.post(name: UIScene.didActivateNotification, object: scene)
        #expect(covers().count == before)
    }
}
