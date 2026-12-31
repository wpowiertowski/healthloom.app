// SavedKeysTests.swift (WP-178)

import Foundation
import GoogleHealthClient
import Secrets
import Testing
@testable import HealthLoom

@MainActor
@Suite("Saved keys") struct SavedKeysTests {
    private func filled() -> InMemoryCloudKeyStore {
        InMemoryCloudKeyStore(values: Dictionary(uniqueKeysWithValues: SecretKey.allCases.map { ($0, "x") }))
    }

    private func left(in keys: InMemoryCloudKeyStore) async throws -> [SecretKey] {
        var left: [SecretKey] = []
        for key in SecretKey.allCases where try await keys.get(key) != nil { left.append(key) }
        return left
    }

    // catches: a new install starting with the Google sign-in and AI keys of
    // the one before it; an update, or a locked iPhone, signing the user out;
    // or a sign-in made in this install deleted at a later opening.
    @Test("only a fresh install clears what was left, once")
    func freshInstall() async throws {
        let ephemeral = try EphemeralDefaults(prefix: "savedkeys")
        func clear(_ keys: InMemoryCloudKeyStore, isOnboarded: Bool, isUnlocked: Bool = true) async -> Bool {
            await SavedKeys.clearLeftovers(in: keys, defaults: ephemeral.defaults, isOnboarded: isOnboarded, isUnlocked: isUnlocked)
        }
        let keys = filled()
        #expect(await !clear(keys, isOnboarded: false, isUnlocked: false))
        #expect(try await left(in: keys) == SecretKey.allCases)
        #expect(await clear(keys, isOnboarded: false))
        #expect(try await left(in: keys) == [.googlePendingRevocation])
        // Signed in since, the app opened again before onboarding is over.
        try await keys.set("new", for: .googleRefreshToken)
        #expect(await !clear(keys, isOnboarded: false))
        #expect(try await keys.get(.googleRefreshToken) == "new")

        let updated = try EphemeralDefaults(prefix: "savedkeys")
        let theirs = filled()
        #expect(await !SavedKeys.clearLeftovers(in: theirs, defaults: updated.defaults, isOnboarded: true, isUnlocked: true))
        #expect(try await left(in: theirs) == SecretKey.allCases)
    }

    // catches: the wipe calling an unconfirmed sign-out done, or saying it in
    // the error's code words.
    @Test("a wipe says when Google hasn't confirmed")
    func unconfirmedRevocation() async throws {
        let keys = filled()
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { throw GoogleAuthError.revocationFailed(status: 503) },
                deleteAllKeys: { try await SavedKeys.deleteAll(in: keys) },
                deleteHealthKit: { [:] }, deleteCloudKit: { 0 }, deleteStore: { [] }, resetDefaults: {}
            ),
            includeHealthKit: false
        )
        await coordinator.run()
        #expect(coordinator.failedSteps == [.revokeGoogle])
        #expect(coordinator.states[.revokeGoogle] == .failed(WipeCoordinator.notRevoked))
        #expect(try await left(in: keys) == [.googlePendingRevocation])
    }

    // catches: the wipe promising to ask Google again when nothing is kept to
    // ask with.
    @Test func aSignInThatCannotBeReadSaysSo() async {
        let coordinator = WipeCoordinator(
            deps: WipeCoordinator.Dependencies(
                revokeGoogle: { throw GoogleAuthError.tokenStorageFailure },
                deleteAllKeys: {}, deleteHealthKit: { [:] }, deleteCloudKit: { 0 }, deleteStore: { [] }, resetDefaults: {}
            ),
            includeHealthKit: false
        )
        await coordinator.run()
        #expect(coordinator.states[.revokeGoogle] == .failed(WipeCoordinator.notAsked))
    }
}
