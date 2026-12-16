// GoogleConsentView.swift
//
// WP-10 (implementation-plan.md): onboarding step 3 of 4 -- calls
// `AppEnvironment.consentCoordinator.beginConsent(_:)`
// (`GoogleConsentCoordinator.swift`), which is either the real
// `LiveGoogleConsentCoordinator` (presents `ASWebAuthenticationSession` via
// `GoogleAuthManager.beginConsent`) or, under `-UITestStubGoogle`, the
// hermetic `StubGoogleConsentCoordinator` -- this view has no idea which one
// it's talking to, by design.
//
// Scopes requested: `SyncPreferences.consentScopes()`, the scope families of
// every type Sync Now walks (WP-52).
//
// WP-115: the step shows Google's required data disclosure for exactly
// those scopes, and its Agree button is the consent request -- the
// agreement it makes is what `beginConsent(_:)` takes.

import CoreModel
import SwiftUI

struct GoogleConsentView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    var onWorkspaceUnsupported: () -> Void
    var onSuccess: () -> Void
    /// Secondary escape hatch (onboarding-skip-Google): testers/users without a
    /// Google account proceed without OAuth. Reports intent only — the caller
    /// persists the skip (`GoogleConnectionSetting`) and routes forward.
    var onSkip: () -> Void = {}

    @State private var isConsenting = false
    @State private var errorMessage: String?

    var body: some View {
        OnboardingScaffold(
            step: .google,
            symbol: "person.badge.key",
            title: "Connect Google",
            message: "Use the personal Google account linked to your Fitbit or Pixel Watch. Google Workspace (work or school) accounts aren't supported."
        ) {
            disclosure.text
                .padding(.top, 20)
            if let errorMessage {
                OnboardingErrorPanel(
                    message: errorMessage,
                    accessibilityIdentifier: "onboarding.google.error"
                )
                .padding(.top, 20)
            }
        } actions: {
            disclosure.agreeButton(
                style: .onboarding,
                isLoading: isConsenting,
                accessibilityIdentifier: "onboarding.google.signIn",
                onAgree: beginConsent
            )
            .disabled(isConsenting)
            OnboardingSecondaryButton(
                title: "Continue without Google",
                accessibilityIdentifier: "onboarding.google.skip",
                action: onSkip
            )
            .disabled(isConsenting)
        }
        // No container-level identifier -- see WelcomeView.swift's note:
        // it would override the more specific `onboarding.google.signIn`/
        // `.error` identifiers, which are passed into the themed components
        // above and applied directly to their own leaf views.
    }

    /// The disclosure for the scopes this step asks for.
    private var disclosure: GoogleDisclosure { GoogleDisclosure(scopes: SyncPreferences.consentScopes()) }

    private func beginConsent(_ agreement: GoogleDataAgreement) {
        isConsenting = true
        errorMessage = nil
        Task {
            let result = await appEnvironment.consentCoordinator.beginConsent(agreement)
            isConsenting = false
            switch result {
            case .success:
                onSuccess()
            case .workspaceUnsupported:
                onWorkspaceUnsupported()
            case .cancelled, .failure:
                // One redacted wording for every consent screen (WP-115).
                errorMessage = result.problem
            }
        }
    }
}

#Preview {
    GoogleConsentView(onWorkspaceUnsupported: {}, onSuccess: {})
        .environment(AppEnvironment())
}
