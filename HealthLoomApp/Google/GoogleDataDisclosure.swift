// GoogleDataDisclosure.swift
//
// WP-115: the in-app disclosure Google's Health API policy requires before
// every request for consent. The policy (Google Health API Developer and
// User Data Policy, effective 2026-03-24) wants it inside the app, in normal
// use, describing the data accessed and how it is used or shared, and
// immediately preceding a consent request that takes an affirmative action.
// A privacy-policy link alone doesn't count.
//
// What the types enforce: every Google consent request in the app
// (`GoogleConsentCoordinating.beginConsent(_:)` and `.ensure(_:)`) takes a
// `GoogleDataAgreement`, which only a `GoogleDisclosure`'s Agree button can
// make (its initializer is `fileprivate`). A `GoogleDisclosure` builds its
// text and its button from the same `scopes`, so Google is only ever asked
// for scopes a disclosure listed. What they can't enforce: that a screen
// shows `disclosure.text` beside `disclosure.agreeButton`. Both places that
// use it do, and `testGoogleDisclosurePrecedesEveryConsent` checks both.
//
// Two presentations, one copy (`GoogleDataDisclosure`):
//   - onboarding's Connect Google step shows it inline;
//   - every other path (Dashboard's Connect Google, Settings' connect,
//     refresh access and data-type toggles) awaits
//     `GoogleDisclosurePresenter.ask(scopes:)`, which RootView shows as a
//     sheet (`GoogleDisclosureSheet`).

import CoreModel
import SwiftUI

// MARK: - Copy

/// The disclosure's words: one definition, referenced by both presentations
/// and by the tests.
enum GoogleDataDisclosure {
    static let title = "Before you connect Google"

    /// Google's recommended shape: "{App} collects health and fitness data to
    /// enable {feature}, {feature}, and {feature}."
    static let lead = "HealthLoom collects health and fitness data from your Google account to copy it into Apple Health, show your daily summaries, readiness and trends, and answer your questions in the optional AI coach."

    static let readsHeading = "What HealthLoom reads"

    /// The `openid email` sign-in scopes: the account check, nothing kept.
    static let accountLine = "Your Google account's email address, only to check it's a personal account"
    static let usesHeading = "How it's used"

    /// One line per use. The coach line says where else this data can go --
    /// a cloud AI provider -- and the user action it takes. It names no
    /// vendor (owner, 2026-12-15: more providers will come): each provider's
    /// own consent sheet in Settings names its destination before anything
    /// is sent (`TierConsentCopy`), and the privacy policy lists them.
    static let uses: [String] = [
        "Copied into Apple Health on this iPhone, where you decide which other apps can read it.",
        "Shown in HealthLoom: your summaries, readiness, trends and activities.",
        "The AI coach runs on this iPhone. The data it looks up goes to a cloud AI provider only if you choose one in Settings and agree to what it receives.",
        "Read-only: HealthLoom never changes your Google data, has no servers of its own, and never uses your data for ads or sells it.",
    ]

    /// The Limited Use statement the Health API policy asks apps to make.
    static let limitedUse = "HealthLoom's use of information received from the Google Health API adheres to the Google Health API Developer and User Data Policy, including the Limited Use requirements."

    static let healthAPIPolicyTitle = "Google Health API data policy"
    static let healthAPIPolicy = URL(string: "https://developers.google.com/health/policies/health-api-developer-user-data-policy")!

    /// Affirmative action: the consent this button starts is the agreement.
    static let agreeTitle = "Agree & Connect Google"
    static let declineTitle = "Not now"

    /// What HealthLoom reads under `scope`, as the user sees it: the scope's
    /// name and the data types HealthLoom syncs from it.
    static func readLine(for scope: GoogleDataType.Scope) -> String {
        "\(scope.displayName): \(examples(for: scope))"
    }

    private static func examples(for scope: GoogleDataType.Scope) -> String {
        switch scope {
        case .activityAndFitness:
            return "steps, distance, floors, active energy, active minutes, VO2 max and workouts"
        case .healthMetrics:
            return "heart rate, heart rate variability, resting heart rate, blood oxygen, respiratory rate, body temperature, weight, height, body fat and blood glucose"
        case .sleep:
            return "sleep sessions and stages"
        case .nutrition:
            return "meals, nutrients and water"
        // Not requested since WP-115 (`SyncPreferences.requestedScopes`);
        // named here so the switch stays exhaustive and a future request
        // still discloses them.
        case .ecg:
            return "ECG recordings"
        case .irn:
            return "irregular rhythm notifications"
        }
    }
}

extension GoogleDataType.Scope {
    /// The scope family's name, as Settings' sections and the disclosure
    /// show it.
    var displayName: String {
        switch self {
        case .activityAndFitness: return "Activity & Fitness"
        case .healthMetrics: return "Health Metrics"
        case .sleep: return "Sleep"
        case .nutrition: return "Nutrition"
        case .ecg: return "ECG"
        case .irn: return "Irregular Rhythm Notifications"
        }
    }
}

// MARK: - Agreement

/// Proof that the user tapped Agree on a disclosure listing `scopes`. Only
/// `GoogleDisclosure.agreeButton` (this file) can make one, and every consent
/// request takes one, so the scopes Google is asked for are always scopes a
/// disclosure listed.
struct GoogleDataAgreement: Sendable {
    let scopes: [GoogleDataType.Scope]

    fileprivate init(scopes: [GoogleDataType.Scope]) {
        self.scopes = scopes
    }
}

// MARK: - Views

/// One disclosure for one set of scopes: its text and its Agree button are
/// both built from `scopes`, so the agreement the button makes covers exactly
/// what the text listed. Show `text` beside `agreeButton` -- see the header.
struct GoogleDisclosure {
    let scopes: [GoogleDataType.Scope]

    /// Lead, what's read, how it's used, the Limited Use statement and both
    /// policies.
    var text: some View {
        GoogleDisclosureText(scopes: scopes)
    }

    /// The one control that makes a `GoogleDataAgreement`.
    func agreeButton(
        style: GoogleDisclosureAgreeButton.Style = .sheet,
        isLoading: Bool = false,
        accessibilityIdentifier: String = "google.disclosure.agree",
        onAgree: @escaping (GoogleDataAgreement) -> Void
    ) -> GoogleDisclosureAgreeButton {
        GoogleDisclosureAgreeButton(
            scopes: scopes, style: style, isLoading: isLoading,
            accessibilityIdentifier: accessibilityIdentifier, onAgree: onAgree
        )
    }
}

private struct GoogleDisclosureText: View {
    let scopes: [GoogleDataType.Scope]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(GoogleDataDisclosure.lead)
                .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("google.disclosure.lead")

            section(
                GoogleDataDisclosure.readsHeading,
                lines: scopes.map(GoogleDataDisclosure.readLine(for:)) + [GoogleDataDisclosure.accountLine]
            )
                .accessibilityIdentifier("google.disclosure.reads")
            section(GoogleDataDisclosure.usesHeading, lines: GoogleDataDisclosure.uses)
                .accessibilityIdentifier("google.disclosure.uses")

            Text(GoogleDataDisclosure.limitedUse)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Link(AppLinks.privacyPolicyTitle, destination: AppLinks.privacyPolicy)
                    .accessibilityIdentifier("google.disclosure.privacyPolicy")
                Link(GoogleDataDisclosure.healthAPIPolicyTitle, destination: GoogleDataDisclosure.healthAPIPolicy)
                    .accessibilityIdentifier("google.disclosure.healthAPIPolicy")
            }
            .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .footnote))
            .foregroundStyle(Theme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ heading: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("·")
                        .accessibilityHidden(true)
                    Text(line)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(Theme.font(Theme.Step.body, .regular, relativeTo: .callout))
                .foregroundStyle(Theme.ink)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Made only by `GoogleDisclosure.agreeButton` (its initializer is private
/// to this file), so its scopes are always a disclosure's.
struct GoogleDisclosureAgreeButton: View {
    enum Style {
        /// Onboarding's full-width primary button.
        case onboarding
        /// A sheet's prominent system button.
        case sheet
    }

    private let scopes: [GoogleDataType.Scope]
    private let style: Style
    private let isLoading: Bool
    /// Onboarding passes its own, which its UI tests tap.
    private let accessibilityIdentifier: String
    private let onAgree: (GoogleDataAgreement) -> Void

    fileprivate init(
        scopes: [GoogleDataType.Scope], style: Style, isLoading: Bool,
        accessibilityIdentifier: String, onAgree: @escaping (GoogleDataAgreement) -> Void
    ) {
        self.scopes = scopes
        self.style = style
        self.isLoading = isLoading
        self.accessibilityIdentifier = accessibilityIdentifier
        self.onAgree = onAgree
    }

    var body: some View {
        switch style {
        case .onboarding:
            OnboardingPrimaryButton(
                title: GoogleDataDisclosure.agreeTitle,
                isLoading: isLoading,
                accessibilityIdentifier: accessibilityIdentifier,
                action: agree
            )
        case .sheet:
            Button(GoogleDataDisclosure.agreeTitle, action: agree)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(accessibilityIdentifier)
        }
    }

    private func agree() {
        onAgree(GoogleDataAgreement(scopes: scopes))
    }
}

// MARK: - Sheet presentation

/// Asks for the disclosure outside onboarding. A consent path awaits
/// `ask(scopes:)`; RootView shows `GoogleDisclosureSheet` while a request is
/// pending. The user's answer -- Agree (an agreement), or Not now / swipe-down
/// (`nil`) -- closes the sheet, and the ask returns once it has closed
/// (`sheetDidClose`, from RootView's `onDismiss`): Google's sign-in sheet
/// must not start presenting over a sheet that is still animating away.
@MainActor
@Observable
final class GoogleDisclosurePresenter {
    struct Request: Identifiable {
        let id = UUID()
        let scopes: [GoogleDataType.Scope]
    }

    private(set) var request: Request?
    private var continuation: CheckedContinuation<GoogleDataAgreement?, Never>?
    /// The answer, held until the sheet has closed.
    private var pendingAnswer: GoogleDataAgreement?

    /// Shows the disclosure for `scopes` and returns the agreement, or `nil`
    /// when the user declines. Only one consent can be in flight: a newer ask
    /// declines an unanswered one at once.
    func ask(scopes: [GoogleDataType.Scope]) async -> GoogleDataAgreement? {
        resume(with: nil)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.request = Request(scopes: scopes)
        }
    }

    /// The user answered: the sheet closes, and the ask returns when it has.
    /// One answer per request -- a late one (a swipe after Agree) is ignored.
    func answer(_ agreement: GoogleDataAgreement?) {
        guard request != nil else { return }
        pendingAnswer = agreement
        request = nil
    }

    /// The sheet finished closing. Ignored while a newer request is showing.
    func sheetDidClose() {
        guard request == nil else { return }
        resume(with: pendingAnswer)
    }

    private func resume(with agreement: GoogleDataAgreement?) {
        let pending = continuation
        continuation = nil
        pendingAnswer = nil
        pending?.resume(returning: agreement)
    }
}

struct GoogleDisclosureSheet: View {
    let request: GoogleDisclosurePresenter.Request
    let presenter: GoogleDisclosurePresenter

    var body: some View {
        NavigationStack {
            ScrollView {
                let disclosure = GoogleDisclosure(scopes: request.scopes)
                VStack(alignment: .leading, spacing: 16) {
                    disclosure.text
                    disclosure.agreeButton { agreement in
                        presenter.answer(agreement)
                    }
                    Button(GoogleDataDisclosure.declineTitle, role: .cancel) {
                        presenter.answer(nil)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("google.disclosure.decline")
                }
                .padding(20)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("google.disclosure.sheet")
            }
            .navigationTitle(GoogleDataDisclosure.title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - The consent funnel outside onboarding

extension GoogleDisclosurePresenter {
    /// Connect Google from the Data tab: the disclosure for all of `scopes`,
    /// then Google's full consent (account chooser included), as before
    /// WP-115 -- a refresh token left over from an earlier install must not
    /// connect silently. `.cancelled` when the user doesn't agree.
    func requestFullConsent(
        to scopes: [GoogleDataType.Scope],
        via coordinator: any GoogleConsentCoordinating
    ) async -> OnboardingConsentResult {
        guard let agreement = await ask(scopes: scopes) else { return .cancelled }
        return await coordinator.beginConsent(agreement)
    }

    /// The incremental path (Settings): find what the account hasn't granted,
    /// show the disclosure for exactly that, then ask Google for it.
    /// `.success` with no UI at all when nothing is missing; `.cancelled`
    /// when the user doesn't agree.
    func requestAccess(
        to scopes: [GoogleDataType.Scope],
        via coordinator: any GoogleConsentCoordinating
    ) async -> OnboardingConsentResult {
        let missing = await coordinator.missingScopes(scopes)
        guard !missing.isEmpty else { return .success }
        guard let agreement = await ask(scopes: missing) else { return .cancelled }
        return await coordinator.ensure(agreement)
    }
}
