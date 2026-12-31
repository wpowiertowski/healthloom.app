// GoogleConsentCoordinator.swift
//
// WP-10 (implementation-plan.md): app-level seam over
// `GoogleAuthManager.beginConsent` so onboarding's Google-consent screen
// depends on a small, app-owned protocol rather than the concrete actor
// directly. This is what lets `-UITestStubGoogle` substitute a stub that
// never presents `ASWebAuthenticationSession` or touches the network
// (test-plan.md §5), while the real path (`LiveGoogleConsentCoordinator`)
// talks to the real Google Cloud iOS OAuth client (P-1.3,
// `AppEnvironment.googleAuthConfig`).
//
// Real API discovered here (progress.md's WP-04 entry,
// `GoogleAuthManager+Consent.swift`): `beginConsent` is `@MainActor`,
// iOS-only (`#if os(iOS)`), and requires an
// `ASWebAuthenticationPresentationContextProviding`; it throws typed
// `GoogleAuthError`, whose `.workspaceAccountUnsupported` /
// `.consentCancelled` cases are exactly the two non-generic-failure states
// architecture.md §6 and this WP's brief call out by name.

import AuthenticationServices
import CoreModel
import GoogleHealthClient
import SyncKit
import UIKit

/// Onboarding's narrow view of "sign in with Google" -- framed around the
/// exact states architecture.md §6 and implementation-plan.md WP-10 call
/// out: success, Workspace-account-unsupported, user-cancelled, or a generic
/// failure to render inline.
///
/// WP-115: every request takes a `GoogleDataAgreement` -- proof the user saw
/// Google's required data disclosure for exactly those scopes and tapped
/// Agree (`GoogleDataDisclosure.swift`). Nothing else can make one, so no
/// path can ask Google for a scope the user wasn't told about.
@MainActor
protocol GoogleConsentCoordinating: AnyObject {
    /// Full consent for the agreement's scopes (onboarding, Dashboard).
    func beginConsent(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult
    /// Consent only for whichever of the agreement's scopes the account
    /// hasn't granted; `.success` with no UI when nothing is missing.
    func ensure(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult
    /// The scopes in `requested` the account hasn't granted, in
    /// `GoogleDataType.Scope.allCases` order -- what a disclosure must list
    /// before `ensure`. Empty means no consent, and no disclosure, needed.
    func missingScopes(_ requested: [GoogleDataType.Scope]) async -> [GoogleDataType.Scope]
}

enum OnboardingConsentResult: Equatable, Sendable {
    case success
    case workspaceUnsupported
    case cancelled
    case failure(String)

    /// What went wrong, for an inline message where the user asked to
    /// connect (Data tab, Settings); `nil` when nothing did, or when the
    /// user declined (their answer, not an error). Redacted: a failure can
    /// carry text from Google's responses.
    var problem: String? {
        switch self {
        case .success, .cancelled:
            return nil
        case .workspaceUnsupported:
            return "Google Workspace (work or school) accounts aren't supported — use a personal account."
        case .failure(let message):
            return SyncLogRedactor.redact(message)
        }
    }
}

/// Real implementation: presents the actual `ASWebAuthenticationSession` via
/// `GoogleAuthManager.beginConsent(scopes:presentationContextProvider:)`
/// and maps its typed `GoogleAuthError` onto `OnboardingConsentResult`.
@MainActor
final class LiveGoogleConsentCoordinator: NSObject, GoogleConsentCoordinating {
    private let authManager: GoogleAuthManager
    private let connection: GoogleConnectionSetting

    init(authManager: GoogleAuthManager, connection: GoogleConnectionSetting = GoogleConnectionSetting()) {
        self.authManager = authManager
        self.connection = connection
    }

    func beginConsent(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        let result: OnboardingConsentResult
        do {
            try await authManager.beginConsent(scopes: agreement.scopes, presentationContextProvider: self)
            result = .success
        } catch {
            result = Self.result(for: error)
        }
        connection.record(result)
        return result
    }

    func ensure(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        let result: OnboardingConsentResult
        do {
            try await authManager.ensure(scopes: agreement.scopes, presentationContextProvider: self)
            result = .success
        } catch {
            result = Self.result(for: error)
        }
        connection.record(result)
        return result
    }

    func missingScopes(_ requested: [GoogleDataType.Scope]) async -> [GoogleDataType.Scope] {
        let missing = await authManager.missingHealthScopesAfterLoadingGrants(from: requested)
        return GoogleDataType.Scope.allCases.filter(missing.contains)
    }

    /// `GoogleAuthManager`'s consent calls are `throws(GoogleAuthError)`, so
    /// `error` is already typed -- no `as` cast needed.
    private static func result(for error: GoogleAuthError) -> OnboardingConsentResult {
        switch error {
        case .workspaceAccountUnsupported: return .workspaceUnsupported
        case .consentCancelled: return .cancelled
        case .differentAccount:
            return .failure("That's a different Google account. The data here is from the first one. To switch, use Disconnect & wipe in Settings, then connect the other account. During setup, choose Continue without Google to get there.")
        case .consentUnavailable: return .failure("Google's sign-in didn't open. Try again.")
        default: return .failure(error.description)
        }
    }
}

extension LiveGoogleConsentCoordinator: ASWebAuthenticationPresentationContextProviding {
    /// `ASWebAuthenticationSession` calls this on the main thread (Apple's
    /// documented behavior), but the protocol requirement itself is not
    /// actor-isolated -- with this app target's `SWIFT_DEFAULT_ACTOR_ISOLATION:
    /// MainActor` setting (project.yml), a plain implementation here would
    /// otherwise be implicitly MainActor-isolated and fail to satisfy the
    /// (non-isolated) protocol requirement. `MainActor.assumeIsolated` bridges
    /// the documented main-thread guarantee into this MainActor-isolated
    /// type without needing an `await` the synchronous protocol can't provide.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) {
                return keyWindow
            }
            // `ASPresentationAnchor()` (bare `UIWindow()`) is deprecated in
            // iOS 26 ("Use init(windowScene:) instead") -- fall back to a
            // fresh window on *some* connected scene rather than the
            // sceneless initializer. This only runs while the app is
            // foregrounded to present consent UI, so a connected scene is
            // always expected to exist.
            guard let scene = scenes.first else {
                preconditionFailure("No UIWindowScene available to anchor ASWebAuthenticationSession")
            }
            return UIWindow(windowScene: scene)
        }
    }
}

/// Stub used only under `-UITestStubGoogle` (LaunchConfiguration.swift):
/// always succeeds after a short, deterministic delay, never presents a web
/// view, never touches the network -- keeps the onboarding happy-path UI
/// test fast and hermetic (test-plan.md §5's explicit "stub layers" design).
/// It remembers what it "granted", as Google does, so `missingScopes` and
/// `ensure` behave like the real account: a granted scope isn't asked again.
@MainActor
final class StubGoogleConsentCoordinator: GoogleConsentCoordinating {
    private(set) var grantedScopes: Set<GoogleDataType.Scope> = []
    private let connection: GoogleConnectionSetting

    init(connection: GoogleConnectionSetting = GoogleConnectionSetting()) {
        self.connection = connection
    }

    func beginConsent(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        try? await Task.sleep(for: .milliseconds(200))
        grantedScopes.formUnion(agreement.scopes)
        connection.record(.success)
        return .success
    }

    func ensure(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        guard !(await missingScopes(agreement.scopes)).isEmpty else { return .success }
        return await beginConsent(agreement)
    }

    func missingScopes(_ requested: [GoogleDataType.Scope]) async -> [GoogleDataType.Scope] {
        GoogleDataType.Scope.allCases.filter { requested.contains($0) && !grantedScopes.contains($0) }
    }
}
