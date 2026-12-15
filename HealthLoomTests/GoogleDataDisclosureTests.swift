// GoogleDataDisclosureTests.swift
//
// WP-115: Google's required data disclosure -- its copy, the funnel every
// consent path outside onboarding goes through, and the scopes HealthLoom
// asks Google for.

import CoachKit
import CoreModel
import Foundation
import SyncKit
import Testing
@testable import HealthLoom

/// A consent seam whose account is missing exactly `missing`. It records
/// what it was asked, so a test can see whether Google would have been
/// asked at all.
@MainActor
private final class MissingScopesCoordinator: GoogleConsentCoordinating {
    let missing: [GoogleDataType.Scope]
    private(set) var asked: [[GoogleDataType.Scope]] = []
    private(set) var agreements: [GoogleDataAgreement] = []

    init(missing: [GoogleDataType.Scope]) {
        self.missing = missing
    }

    func beginConsent(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        agreements.append(agreement)
        return .success
    }

    func ensure(_ agreement: GoogleDataAgreement) async -> OnboardingConsentResult {
        agreements.append(agreement)
        return .success
    }

    func missingScopes(_ requested: [GoogleDataType.Scope]) async -> [GoogleDataType.Scope] {
        asked.append(requested)
        return GoogleDataType.Scope.allCases.filter { requested.contains($0) && missing.contains($0) }
    }
}

@MainActor
private func waitForRequest(_ presenter: GoogleDisclosurePresenter) async -> GoogleDisclosurePresenter.Request? {
    for _ in 0..<1_000 {
        if let request = presenter.request { return request }
        await Task.yield()
    }
    return nil
}

/// Whether an ask has returned, readable while it is still pending.
@MainActor
private final class Returned {
    var value = false
}

/// What RootView's sheet does when the user taps Not now: answer, then the
/// sheet finishes closing.
@MainActor
private func decline(_ presenter: GoogleDisclosurePresenter) {
    presenter.answer(nil)
    presenter.sheetDidClose()
}

@Suite("Google data disclosure")
@MainActor
struct GoogleDataDisclosureTests {
    // pin -- catches: the disclosure losing a use Google's policy needs named --
    // the copy into Apple Health, the in-app analysis, or the cloud AI
    // providers the coach can send data to and the user action that gates
    // it.
    @Test func theDisclosureNamesEveryUseAndWhereElseDataCanGo() {
        #expect(GoogleDataDisclosure.lead.contains("Apple Health"))
        #expect(GoogleDataDisclosure.lead.contains("AI coach"))
        let uses = GoogleDataDisclosure.uses.joined(separator: " ")
        #expect(uses.contains("Apple Health"))
        #expect(uses.contains("cloud AI provider"))
        #expect(uses.contains("agree"))
        #expect(uses.contains("Read-only"))
    }

    // pin -- catches: a Limited Use statement citing the wrong Google policy (the
    // live privacy page cited the API Services policy, not the Health API
    // one), or a link that isn't Google's Health API policy page.
    @Test func theLimitedUseStatementNamesTheHealthAPIPolicy() {
        #expect(GoogleDataDisclosure.limitedUse.contains("Google Health API Developer and User Data Policy"))
        #expect(GoogleDataDisclosure.limitedUse.contains("Limited Use"))
        #expect(GoogleDataDisclosure.healthAPIPolicy.absoluteString == "https://developers.google.com/health/policies/health-api-developer-user-data-policy")
    }

    // pin -- catches: the consent button reading as a plain sign-in, not
    // the affirmative agreement the policy asks for.
    @Test func theButtonIsAnAgreement() {
        #expect(GoogleDataDisclosure.agreeTitle.hasPrefix("Agree"))
    }

    // catches: a disclosure (and a Google sheet) shown when the account has
    // already granted everything, e.g. Settings' "refresh access" with
    // nothing to refresh.
    @Test(.timeLimit(.minutes(1))) func nothingMissingAsksNothing() async {
        let presenter = GoogleDisclosurePresenter()
        let coordinator = MissingScopesCoordinator(missing: [])
        let result = await presenter.requestAccess(to: [.sleep, .nutrition], via: coordinator)
        #expect(result == .success)
        #expect(presenter.request == nil)
        #expect(coordinator.asked == [[.sleep, .nutrition]])
        #expect(coordinator.agreements.isEmpty)
    }

    // catches: the disclosure listing the whole request instead of what is
    // missing (it would describe scopes Google won't ask for), or a decline
    // that still reaches Google.
    @Test(.timeLimit(.minutes(1))) func theDisclosureListsWhatIsMissingAndADeclineAsksGoogleNothing() async {
        let presenter = GoogleDisclosurePresenter()
        let coordinator = MissingScopesCoordinator(missing: [.nutrition])
        let access = Task { await presenter.requestAccess(to: [.sleep, .nutrition], via: coordinator) }
        let request = await waitForRequest(presenter)
        #expect(request?.scopes == [.nutrition])
        decline(presenter)
        #expect(await access.value == .cancelled)
        #expect(presenter.request == nil)
        #expect(coordinator.agreements.isEmpty)
    }

    // catches: a second consent request stranding the first one's caller
    // (its spinner never stops) instead of declining it.
    @Test(.timeLimit(.minutes(1))) func aSecondAskDeclinesTheFirst() async {
        let presenter = GoogleDisclosurePresenter()
        let first = Task { await presenter.ask(scopes: [.sleep]) }
        _ = await waitForRequest(presenter)
        let second = Task { await presenter.ask(scopes: [.nutrition]) }
        #expect(await first.value == nil)
        let request = await waitForRequest(presenter)
        #expect(request?.scopes == [.nutrition])
        decline(presenter)
        #expect(await second.value == nil)
    }

    // catches (WP-115 review F2): the ask returning while the disclosure
    // sheet is still closing -- Google's sign-in would then start presenting
    // over a dismissing sheet, which iOS can refuse.
    @Test(.timeLimit(.minutes(1))) func anAnswerWaitsForTheSheetToClose() async {
        let presenter = GoogleDisclosurePresenter()
        let returned = Returned()
        let ask = Task {
            let agreement = await presenter.ask(scopes: [.sleep])
            returned.value = true
            return agreement
        }
        _ = await waitForRequest(presenter)
        presenter.answer(nil)
        #expect(presenter.request == nil)
        for _ in 0..<100 { await Task.yield() }
        #expect(!returned.value)
        presenter.sheetDidClose()
        #expect(await ask.value == nil)
        #expect(returned.value)
    }

    // catches: the old sheet's close (SwiftUI dismisses it when a newer
    // request replaces it) answering the newer request.
    @Test(.timeLimit(.minutes(1))) func aCloseWhileANewerRequestShowsIsIgnored() async {
        let presenter = GoogleDisclosurePresenter()
        let first = Task { await presenter.ask(scopes: [.sleep]) }
        _ = await waitForRequest(presenter)
        let secondReturned = Returned()
        let second = Task {
            let agreement = await presenter.ask(scopes: [.nutrition])
            secondReturned.value = true
            return agreement
        }
        #expect(await first.value == nil)
        _ = await waitForRequest(presenter)
        presenter.sheetDidClose()
        for _ in 0..<100 { await Task.yield() }
        #expect(!secondReturned.value)
        #expect(presenter.request?.scopes == [.nutrition])
        decline(presenter)
        #expect(await second.value == nil)
    }

    // catches: declining the disclosure or Google's own sheet showing an
    // error, a real failure showing nothing, or a failure shown without
    // redaction (a token in Google's response text reaching the screen).
    @Test func onlyARealFailureIsAProblem() {
        #expect(OnboardingConsentResult.success.problem == nil)
        #expect(OnboardingConsentResult.cancelled.problem == nil)
        #expect(OnboardingConsentResult.workspaceUnsupported.problem != nil)
        let leaked = "exchange failed for ya29.a0AfH6SMBx3kL9qZ0rT7wYv2pQe8nS4uVt6jK1mN5"
        let problem = OnboardingConsentResult.failure(leaked).problem
        #expect(problem != nil)
        #expect(problem?.contains("ya29.") == false)
    }
}

@Suite("Requested Google scopes")
struct RequestedGoogleScopesTests {
    // catches (WP-115 review F4): the disclosure's list of what HealthLoom
    // reads drifting from what it syncs -- a type added to, or dropped from,
    // `syncableTypes` under a scope. When this fails, update
    // `GoogleDataDisclosure.examples(for:)` to match, then this list.
    @Test func whatTheDisclosureListsIsWhatIsSynced() {
        let synced = Dictionary(grouping: SyncPreferences.syncableTypes, by: \.scope)
            .mapValues { Set($0.map(\.rawValue)) }
        #expect(synced == [
            .activityAndFitness: [
                "active_energy_burned", "active_minutes", "active_zone_minutes", "distance",
                "exercise", "floors", "run_vo2_max", "steps", "vo2_max",
            ],
            .healthMetrics: [
                "blood_glucose", "body_fat", "core_body_temperature", "daily_resting_heart_rate",
                "heart_rate", "heart_rate_variability", "height", "oxygen_saturation",
                "respiratory_rate_sleep_summary", "weight",
            ],
            .sleep: ["sleep"],
            .nutrition: ["hydration_log", "nutrition_log"],
        ])
    }

    // catches (WP-115 review F4): an off-device coach tier going live
    // without a consent sheet naming its destination, or usable without the
    // user's consent -- the disclosure promises Google-derived data reaches
    // a cloud AI provider only after the user chooses it and agrees to what
    // it receives. (No live cloud tier at all is fine: the loop is empty.)
    @Test @MainActor func everyLiveCloudTierAsksConsentNamingItsDestination() {
        let withoutConsent = ModelCatalog.live(
            hasConsent: { _ in false },
            hasKey: { _ in true },
            liveTiers: AppEnvironment.productionLiveTiers
        )
        for tier in AppEnvironment.productionLiveTiers where !tier.runsOnDevice {
            let destination = TierConsentCopy.forTier(tier)?.destination ?? ""
            #expect(!destination.isEmpty, "\(tier) has no consent sheet naming where data goes")
            #expect(!withoutConsent.isEnabled(tier), "\(tier) is usable without consent")
        }
    }

    // catches: ECG or irregular-rhythm scopes requested again -- in a
    // consent, a sync, a Settings toggle or a Data tab row -- after the owner
    // dropped them for v1 (WP-115).
    @Test func ecgAndIrregularRhythmAreNeitherRequestedNorSynced() {
        #expect(!SyncPreferences.requestedScopes.contains(.ecg))
        #expect(!SyncPreferences.requestedScopes.contains(.irn))
        #expect(!SyncPreferences.syncableTypes.contains(.electrocardiogram))
        #expect(!SyncPreferences.syncableTypes.contains(.irregularRhythmNotification))
        #expect(SyncPreferences.syncableTypes.allSatisfy { SyncPreferences.requestedScopes.contains($0.scope) })
        #expect(AppEnvironment.p1LocalOnlyTypes == [.activeZoneMinutes, .activeMinutes])
    }
}
