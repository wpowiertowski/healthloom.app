// SavedKeys.swift
//
// WP-178: everything HealthLoom has in the Keychain, deleted together: by
// Disconnect & wipe, and on a fresh install. iOS keeps an app's Keychain when
// the app is deleted, so an install could find the Google sign-in and AI keys
// of the one before it, perhaps another person's.

import Foundation
import Secrets

enum SavedKeys {
    private static let knownInstallKey = "com.healthloom.install.known"

    /// All but the revocations Google hasn't confirmed: without the tokens they
    /// could never be finished (`GoogleAuthManager.finishPendingRevocation`).
    static let deletable = SecretKey.allCases.filter { $0 != .googlePendingRevocation }

    /// Tries every key, then throws the first failure, so one can't strand
    /// the rest.
    static func deleteAll(in keys: any CloudKeyStoring) async throws {
        var firstError: (any Error)?
        for key in deletable {
            do {
                try await keys.delete(key)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Deletes what an earlier install left; true if it did. Once per
    /// install, told by a mark that goes with the app, and never for one that has
    /// been set up. Only with the iPhone unlocked: before its first
    /// unlock the mark can't be read, and every install would look fresh.
    /// The Google sign-in is set aside first (`setGrantAside`, no network), to be
    /// ended at Google too.
    static func clearLeftovers(
        in keys: any CloudKeyStoring, defaults: UserDefaults = .standard, isOnboarded: Bool, isUnlocked: Bool,
        setGoogleAside: () async throws -> Void
    ) async -> Bool {
        guard isUnlocked, !defaults.bool(forKey: knownInstallKey) else { return false }
        if !isOnboarded {
            // Not marked after a failure: the next opening tries again.
            do {
                try await setGoogleAside()
                try await deleteAll(in: keys)
            } catch { return false }
        }
        defaults.set(true, forKey: knownInstallKey)
        return !isOnboarded
    }
}
