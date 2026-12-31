// AIModelsViewModelTests.swift
//
// WP-29 (implementation-plan.md): the enable-flow truth table -- blocked
// without consent, blocked without key, invalid/transport keys never
// stored, key delete and consent withdrawal drop the effective state while
// the toggle preference survives, and toggle-off keeps consent + key for
// cheap re-enable. Ephemeral `UserDefaults` suites + in-memory keys +
// stub validator: no Keychain, no network.

import CoachKit
import Foundation
import Secrets
import Testing

@testable import HealthLoom

@MainActor
/// Attributable test-shape failure (round-7 item 15).
private enum AIModelsTestError: Error {
    case missingOption(String)
}

struct AIModelsViewModelTests {
    // Round-3 item 10: throwing factory — a `try!` here would trap
    // the whole xctest process on the (impossible) failure. Call sites
    // pay one `try` each instead.
    private func makeSuite() throws -> EphemeralDefaults {
        try EphemeralDefaults(prefix: "aimodels")
    }

    /// Row lookup that FAILS the test instead of trapping (round-7 item
    /// 15): every `first(where:)!` in this file routes through here, so
    /// a missing row records an attributable issue, never a fatal error.
    private func row(_ tier: ModelTier, in viewModel: AIModelsViewModel) throws -> AIModelsViewModel.TierRow {
        try #require(
            viewModel.rows().first(where: { $0.tier == tier }),
            "missing settings row for \(tier)"
        )
    }

    /// Indexed access that FAILS instead of trapping (round-7 item 15):
    /// the model-option `[1]` subscripts route through here.
    private func element<T>(_ array: [T], _ index: Int, what: String) throws -> T {
        guard array.indices.contains(index) else {
            throw AIModelsTestError.missingOption(what)
        }
        return array[index]
    }

    /// Catalog with scripted gate inputs; consent/key read the test's
    /// settings + key store through the same gate-cache shape production
    /// uses, so these tests exercise the real wiring (not a parallel
    /// reimplementation of the gate).
    private func makeViewModel(
        suite: UserDefaults,
        keys: InMemoryCloudKeyStore = InMemoryCloudKeyStore(),
        validatorResult: CloudKeyValidation = .valid,
        liveTiers: Set<ModelTier> = [.onDevice, .privateCloudCompute, .claude],
        pccAvailable: Bool = true,
        factory: CoachSessionFactory = CoachSessionFactory(build: { _, _, _ in TestCoachSession() })
    ) -> (AIModelsViewModel, TierSettingsStore, CloudGateCache) {
        let settings = TierSettingsStore(defaults: suite)
        let gates = CloudGateCache()
        let catalog = ModelCatalog(
            onDeviceAvailable: { true },
            isAIOn: { settings.isAIOn },
            hasConsent: { gates.hasConsent($0) },
            hasKey: { gates.hasKey($0) },
            pccAvailable: { pccAvailable },
            pccQuota: { .ok },
            liveTiers: liveTiers
        )
        let viewModel = AIModelsViewModel(deps: AIModelsViewModel.Dependencies(
            catalog: catalog,
            settings: settings,
            gates: gates,
            keys: keys,
            validator: StubCloudKeyValidator(result: validatorResult),
            factory: factory
        ))
        return (viewModel, settings, gates)
    }

    // catches (WP-176): a tier still answering with AI off, the choices below
    // the switch lost by it, or the switch forgotten at the next launch.
    @Test("the main switch turns every tier off and keeps their choices")
    func mainSwitch() async throws {
        let ephemeral = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral.defaults)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        viewModel.acceptConsent()
        #expect(viewModel.isAIOn)
        #expect(viewModel.rows().filter(\.effectivelyOn).map(\.tier) == [.onDevice, .privateCloudCompute])

        viewModel.setAIOn(false)
        #expect(viewModel.rows().allSatisfy { !$0.effectivelyOn && $0.availability == .unavailable(reason: TierAvailability.aiOff) })
        #expect(viewModel.coachSwitchOffer == nil)
        #expect(!TierSettingsStore(defaults: ephemeral.defaults).isAIOn)
        #expect(settings.isTurnedOn(.privateCloudCompute) && settings.hasConsent(for: .privateCloudCompute))

        viewModel.setAIOn(true)
        #expect(viewModel.rows().filter(\.effectivelyOn).map(\.tier) == [.onDevice, .privateCloudCompute])
        #expect(TierSettingsStore(defaults: ephemeral.defaults).isAIOn)
    }

    // catches (WP-177): a conversation going on with a key that was deleted or
    // replaced, or with a tier whose consent was withdrawn; a reply still
    // looking things up for it; or another tier's conversation lost with it.
    @Test("a key or consent taken back ends that tier's conversation and reply")
    func takingBackEndsTheConversation() async throws {
        let ephemeral = try makeSuite()
        let factory = CoachSessionFactory(build: { _, _, _ in TestCoachSession() })
        var stopped: [ModelTier?] = []
        factory.onStopReply { tier, _ in stopped.append(tier) }
        let (viewModel, _, _) = makeViewModel(suite: ephemeral.defaults, factory: factory)
        func session(_ tier: ModelTier) -> any CoachSession {
            factory.makeSession(for: .conversation, instructions: "p", tier: tier)
        }
        let onDevice = session(.onDevice)
        func isForgotten(after change: () async -> Void) async -> Bool {
            let before = session(.claude)
            await change()
            return session(.claude) !== before
        }
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .claude)
        viewModel.acceptConsent()
        viewModel.keyDraft = "sk-ant-a"
        #expect(await isForgotten { await viewModel.saveKey() })
        #expect(await isForgotten { await viewModel.deleteKey(for: .claude) })
        #expect(await isForgotten { viewModel.withdrawConsent(for: .claude) })
        #expect(stopped == [.claude, .claude, .claude])
        // Off stops the reply; the conversation is there when it's on again.
        #expect(await !isForgotten { viewModel.setTurnedOn(false, for: .claude) })
        #expect(await !isForgotten { viewModel.setAIOn(false) })
        #expect(stopped.suffix(2) == [.claude, nil])
        #expect(session(.onDevice) === onDevice)
    }

    // catches: the profile staying as old as the switch-off once AI is back.
    @Test("turning AI on refreshes the profile, once")
    func turningOnRefreshes() throws {
        let ephemeral = try makeSuite()
        var refreshes = 0
        let settings = TierSettingsStore(defaults: ephemeral.defaults)
        let viewModel = AIModelsViewModel(deps: AIModelsViewModel.Dependencies(
            catalog: ModelCatalog(onDeviceAvailable: { true }, isAIOn: { settings.isAIOn }), settings: settings,
            gates: CloudGateCache(), keys: InMemoryCloudKeyStore(), validator: StubCloudKeyValidator(result: .valid),
            factory: CoachSessionFactory(build: { _, _, _ in TestCoachSession() }),
            onAITurnedOn: { refreshes += 1 }
        ))
        for isOn in [true, false, false, true, true] { viewModel.setAIOn(isOn) }
        #expect(refreshes == 1)
    }

    // catches: the Coach tab left without a coach, or You gone with it, where
    // what the coach knew is erased.
    @Test("AI off takes the Coach tab away, and only it")
    func coachTab() {
        #expect(HomeTab.shown(isAIOn: true) == HomeTab.allCases)
        #expect(HomeTab.shown(isAIOn: false) == [.today, .you, .data, .activities, .settings])
    }

    @Test("PCC enable without consent presents the sheet and stays off")
    func pccBlockedWithoutConsent() async throws {
        let ephemeral1 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral1.defaults)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        #expect(viewModel.sheet == .consent(.privateCloudCompute))
        #expect(!settings.isTurnedOn(.privateCloudCompute))
        #expect(!(try row(.privateCloudCompute, in: viewModel).effectivelyOn))
    }

    @Test("declining consent leaves the tier off with nothing recorded")
    func dismissConsentStaysOff() async throws {
        let ephemeral2 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral2.defaults)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        viewModel.dismissSheet()
        #expect(viewModel.sheet == nil)
        #expect(!settings.hasConsent(for: .privateCloudCompute))
        #expect(!settings.isTurnedOn(.privateCloudCompute))
    }

    @Test("accepting consent records a timestamp and flips PCC on (no key needed)")
    func acceptConsentEnablesPCC() async throws {
        let ephemeral3 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral3.defaults)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        viewModel.acceptConsent()
        #expect(viewModel.sheet == nil)
        #expect(settings.consentDate(for: .privateCloudCompute) != nil)
        let row = try row(.privateCloudCompute, in: viewModel)
        #expect(row.effectivelyOn)
        #expect(row.availability == .available)
    }

    @Test("Claude enable walks consent then key entry, storing only after validation")
    func claudeConsentThenKeyFlow() async throws {
        let keys = InMemoryCloudKeyStore()
        let ephemeral4 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral4.defaults, keys: keys)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .claude)
        #expect(viewModel.sheet == .consent(.claude))
        viewModel.acceptConsent()
        // Consent done, key missing: key sheet, still off, nothing stored.
        #expect(viewModel.sheet == .keyEntry(.claude))
        #expect(!settings.isTurnedOn(.claude))
        #expect(try await keys.get(.claudeAPIKey) == nil)
        // Valid ping stores and enables.
        viewModel.keyDraft = "sk-ant-test"
        await viewModel.saveKey()
        #expect(viewModel.sheet == nil)
        #expect(try await keys.get(.claudeAPIKey) == "sk-ant-test")
        #expect(try row(.claude, in: viewModel).effectivelyOn)
    }

    @Test("a rejected key is never stored and the tier stays off")
    func invalidKeyStoresNothing() async throws {
        let keys = InMemoryCloudKeyStore()
        let ephemeral5 = try makeSuite()
        let (viewModel, _, _) = makeViewModel(
            suite: ephemeral5.defaults, keys: keys, validatorResult: .invalidKey)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .claude)
        viewModel.acceptConsent()
        viewModel.keyDraft = "sk-ant-wrong"
        await viewModel.saveKey()
        #expect(viewModel.sheet == .keyEntry(.claude), "sheet stays open for correction")
        #expect(viewModel.keyError == KeyCheckCopy.invalidKey(.anthropic))
        #expect(try await keys.get(.claudeAPIKey) == nil)
        #expect(!(try row(.claude, in: viewModel).effectivelyOn))
    }

    @Test("a transport failure is not reported as an invalid key and stores nothing")
    func transportErrorStoresNothing() async throws {
        let keys = InMemoryCloudKeyStore()
        let ephemeral6 = try makeSuite()
        let (viewModel, _, _) = makeViewModel(
            suite: ephemeral6.defaults, keys: keys,
            validatorResult: .transportError("offline"))
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .claude)
        viewModel.acceptConsent()
        viewModel.keyDraft = "sk-ant-maybe"
        await viewModel.saveKey()
        #expect(viewModel.keyError == KeyCheckCopy.unreachable("offline", .anthropic))
        #expect(viewModel.keyError != KeyCheckCopy.invalidKey(.anthropic))
        #expect(try await keys.get(.claudeAPIKey) == nil)
    }

    @Test("a refused check shows the reason's hint and the provider's message, and stores nothing")
    func refusedCheckStoresNothing() async throws {
        let keys = InMemoryCloudKeyStore()
        let ephemeral = try makeSuite()
        let message = "Your credit balance is too low to access the Anthropic API."
        let body = try JSONSerialization.data(withJSONObject: [
            "type": "error",
            "error": ["type": "invalid_request_error", "message": message],
        ])
        let refusal = KeyCheckRefusal(statusCode: 400, body: body)
        let (viewModel, _, _) = makeViewModel(
            suite: ephemeral.defaults, keys: keys, validatorResult: .refused(refusal))
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .claude)
        viewModel.acceptConsent()
        viewModel.keyDraft = "sk-ant-no-credit"
        await viewModel.saveKey()
        #expect(viewModel.sheet == .keyEntry(.claude), "sheet stays open")
        #expect(viewModel.keyError == KeyCheckCopy.refused(refusal, .anthropic))
        #expect(try await keys.get(.claudeAPIKey) == nil)
        #expect(!(try row(.claude, in: viewModel).effectivelyOn))
    }

    @Test("refusal copy leads with the reason's hint, carries the provider's message and code, and ends not-stored")
    func refusedCopyShape() throws {
        let body = try JSONSerialization.data(withJSONObject: ["error": ["message": "API disabled"]])
        let lines = KeyCheckCopy.refused(KeyCheckRefusal(statusCode: 403, body: body), .google)
            .split(separator: "\n").map(String.init)
        #expect(lines.first == KeyCheckCopy.hint(for: .permission, .google))
        #expect(lines.dropFirst().first?.contains("API disabled") == true)
        #expect(lines.dropFirst().first?.contains("403") == true)
        #expect(lines.last == KeyCheckCopy.notStored)
        // No provider message: the code still shows.
        let bare = KeyCheckCopy.refused(KeyCheckRefusal(statusCode: 503, body: Data()), .anthropic)
        #expect(bare.contains("503"))
        #expect(bare.hasPrefix(KeyCheckCopy.hint(for: .providerOutage, .anthropic)))
    }

    @Test("the key sheet names the issuer's key for key-gated tiers")
    func keySheetNamesProvider() {
        #expect(KeyCheckCopy.provider(for: .claude) == .anthropic)
        #expect(KeyCheckCopy.provider(for: .gemini) == .google)
        #expect(KeyCheckCopy.provider(for: .onDevice) == nil)
        #expect(KeyCheckCopy.title(for: .claude) == KeyCheckCopy.Provider.anthropic.keyName)
        #expect(KeyCheckCopy.intro(for: .gemini).contains(KeyCheckCopy.Provider.google.console))
    }

    @Test("key deletion drops the effective state but keeps toggle + consent")
    func keyDeleteDisablesTier() async throws {
        let keys = InMemoryCloudKeyStore(values: [.claudeAPIKey: "sk-ant-test"])
        let ephemeral7 = try makeSuite()
        let (viewModel, settings, gates) = makeViewModel(suite: ephemeral7.defaults, keys: keys)
        settings.recordConsent(for: .claude)
        settings.setTurnedOn(true, for: .claude)
        await viewModel.refresh()
        #expect(try row(.claude, in: viewModel).effectivelyOn)
        await viewModel.deleteKey(for: .claude)
        let row = try row(.claude, in: viewModel)
        #expect(!row.effectivelyOn)
        // WP-29 F3: assert *which* blocker via the now-public constant.
        #expect(row.availability == .unavailable(reason: TierAvailability.needsKey))
        // Preference + consent survive: re-entering a key re-enables
        // without re-consenting.
        #expect(settings.isTurnedOn(.claude))
        #expect(settings.hasConsent(for: .claude))
        #expect(!gates.hasKey(.claude))
    }

    @Test("withdrawing consent drops the effective state")
    func withdrawConsentDisables() async throws {
        let ephemeral8 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral8.defaults)
        settings.recordConsent(for: .privateCloudCompute)
        settings.setTurnedOn(true, for: .privateCloudCompute)
        await viewModel.refresh()
        #expect(try row(.privateCloudCompute, in: viewModel).effectivelyOn)
        viewModel.withdrawConsent(for: .privateCloudCompute)
        let row = try row(.privateCloudCompute, in: viewModel)
        #expect(!row.effectivelyOn)
        #expect(row.availability == .unavailable(reason: TierAvailability.needsConsent))
    }

    // catches (WP-109): a cloud tier turned on -- directly, after consent,
    // or after its key is saved -- left unused by a coach still on
    // On-device with nothing saying so; the offer switching nothing, or
    // lingering after the tier is turned off or the offer declined.
    @Test("turning a cloud tier on offers it to the coach, on every path")
    func turningOnOffersTheTierToTheCoach() async throws {
        let ephemeral = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral.defaults, keys: InMemoryCloudKeyStore())
        await viewModel.refresh()

        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        #expect(viewModel.coachSwitchOffer == nil)
        viewModel.acceptConsent()
        #expect(viewModel.coachSwitchOffer == .privateCloudCompute)
        viewModel.useOfferedTierForCoach()
        #expect(settings.chatTier == .privateCloudCompute)
        #expect(viewModel.coachSwitchOffer == nil)

        // Already the coach's tier: no offer.
        viewModel.setTurnedOn(false, for: .privateCloudCompute)
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        #expect(viewModel.coachSwitchOffer == nil)

        viewModel.setTurnedOn(true, for: .claude)
        viewModel.acceptConsent()
        #expect(viewModel.coachSwitchOffer == nil)
        viewModel.keyDraft = "sk-ant-test"
        await viewModel.saveKey()
        #expect(viewModel.coachSwitchOffer == .claude)
        viewModel.setTurnedOn(false, for: .claude)
        #expect(viewModel.coachSwitchOffer == nil)

        viewModel.setTurnedOn(true, for: .claude)
        #expect(viewModel.coachSwitchOffer == .claude)
        viewModel.dismissCoachSwitchOffer()
        #expect(viewModel.coachSwitchOffer == nil)
        #expect(settings.chatTier == .privateCloudCompute)
    }

    // catches (WP-109 review F1): the offer left up after its tier can't
    // answer -- key deleted, consent withdrawn -- so Use saves a pick that
    // can't serve; and an offer for On-device (review M12).
    @Test("the offer lasts only while its tier can answer")
    func offerNeedsAServingTier() async throws {
        let keys = InMemoryCloudKeyStore(values: [.claudeAPIKey: "sk-ant-test"])
        let ephemeral = try makeSuite()
        let (viewModel, settings, gates) = makeViewModel(suite: ephemeral.defaults, keys: keys)
        settings.recordConsent(for: .claude)
        gates.setConsent(true, for: .claude)
        await viewModel.refresh()
        viewModel.setTurnedOn(true, for: .onDevice)
        #expect(viewModel.coachSwitchOffer == nil)

        viewModel.setTurnedOn(true, for: .claude)
        #expect(viewModel.coachSwitchOffer == .claude)
        await viewModel.deleteKey(for: .claude)
        #expect(viewModel.coachSwitchOffer == nil)
        viewModel.useOfferedTierForCoach()
        #expect(settings.chatTier == nil)

        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        viewModel.acceptConsent()
        #expect(viewModel.coachSwitchOffer == .privateCloudCompute)
        viewModel.withdrawConsent(for: .privateCloudCompute)
        #expect(viewModel.coachSwitchOffer == nil)
    }

    @Test("toggle-off keeps consent and key; re-enable skips both sheets")
    func toggleOffKeepsCredentials() async throws {
        let keys = InMemoryCloudKeyStore(values: [.claudeAPIKey: "sk-ant-test"])
        let ephemeral9 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral9.defaults, keys: keys)
        settings.recordConsent(for: .claude)
        settings.setTurnedOn(true, for: .claude)
        await viewModel.refresh()
        viewModel.setTurnedOn(false, for: .claude)
        #expect(!(try row(.claude, in: viewModel).effectivelyOn))
        #expect(settings.hasConsent(for: .claude))
        #expect(try await keys.get(.claudeAPIKey) != nil)
        // Re-enable: gate already passes, no sheets.
        viewModel.setTurnedOn(true, for: .claude)
        #expect(viewModel.sheet == nil)
        #expect(viewModel.sheet == nil)
        #expect(try row(.claude, in: viewModel).effectivelyOn)
    }

    @Test("model override round-trips; non-keyed tiers have no options")
    func modelPicker() async throws {
        let ephemeral10 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral10.defaults)
        await viewModel.refresh()
        let claude = try row(.claude, in: viewModel)
        #expect(claude.modelID == CloudModelOptions.claudeDefault)
        let claudeSecond = try element(CloudModelOptions.claudeOptions, 1, what: "claudeOptions[1]")
        viewModel.setModel(claudeSecond, for: .claude)
        #expect(settings.modelOverride(for: .claude) == claudeSecond)
        #expect(try row(.claude, in: viewModel).modelID == claudeSecond)
        // WP-85: a stored pick the table no longer offers (a Claude 4.x ID
        // from before the package table) reads as the default, not as a
        // value the picker can't select. Catches the row showing, and
        // dispatch using, a retired model.
        settings.setModelOverride("claude-haiku-4-5-20251001", for: .claude)
        #expect(try row(.claude, in: viewModel).modelID == CloudModelOptions.claudeDefault)
        // WP-29 F5: the Gemini row is deferred, not absent — pin its
        // default/options so the undeferral has a failing-then-passing twin.
        let gemini = try row(.gemini, in: viewModel)
        #expect(gemini.modelID == CloudModelOptions.geminiDefault)
        #expect(gemini.modelOptions == CloudModelOptions.geminiOptions)
        let geminiSecond = try element(CloudModelOptions.geminiOptions, 1, what: "geminiOptions[1]")
        viewModel.setModel(geminiSecond, for: .gemini)
        #expect(try row(.gemini, in: viewModel).modelID == geminiSecond)
        #expect(try row(.onDevice, in: viewModel).modelOptions.isEmpty)
        #expect(try row(.privateCloudCompute, in: viewModel).modelOptions.isEmpty)
    }

    // catches (WP-94, review F6): AI Models listing tiers that "ship in a
    // later update" (read as unfinished by App Review), or hiding a live
    // tier.
    @Test("the screen lists live tiers only")
    func onlyLiveTiersAreListed() async throws {
        let ephemeral = try makeSuite()
        let (viewModel, _, _) = makeViewModel(suite: ephemeral.defaults, liveTiers: [.onDevice, .claude])
        await viewModel.refresh()
        #expect(viewModel.visibleRows().map(\.tier) == [.onDevice, .claude])
        #expect(viewModel.rows().count == ModelTier.allCases.count, "the gates still see every tier")
    }

    @Test("a non-live tier cannot start the enable flow (F3 decision a)")
    func nonLiveTierStaysOff() async throws {
        let ephemeral11 = try makeSuite()
        let (viewModel, settings, _) = makeViewModel(suite: ephemeral11.defaults, liveTiers: [.onDevice])
        await viewModel.refresh()
        let row = try row(.claude, in: viewModel)
        #expect(!row.isLive)
        #expect(row.availability == .unavailable(reason: TierAvailability.notLive))
        viewModel.setTurnedOn(true, for: .claude)
        #expect(viewModel.sheet == nil, "no consent sheet for a tier that cannot serve")
        #expect(!settings.isTurnedOn(.claude))
        #expect(!settings.hasConsent(for: .claude))
        // WP-29 F9 side door: direct key entry is a no-op for non-live rows.
        viewModel.beginKeyEntry(for: .claude)
        #expect(viewModel.sheet == nil, "no key sheet for a tier that cannot serve")
    }

    @Test("consent copy exists for every off-device tier and none for on-device")
    func consentCopyCoverage() {
        #expect(TierConsentCopy.forTier(.onDevice) == nil)
        for tier in ModelTier.allCases where tier.requiresConsent {
            let copy = TierConsentCopy.forTier(tier)
            #expect(copy != nil)
            #expect(!(copy?.destination.isEmpty ?? true))
            #expect(!(copy?.forgetNote.isEmpty ?? true))
        }
        let destinations = Set(ModelTier.allCases.compactMap { TierConsentCopy.forTier($0)?.destination })
        #expect(destinations.count == 3, "each off-device tier names its own destination")
    }

    // catches (WP-93, review F3): the consent sheet understating what a
    // cloud tier receives -- the old "profile fields and messages" while
    // every health tool ran -- or a tool's data left out of it.
    @Test("consent copy names every kind of health data the coach sends")
    func consentCopyNamesHealthData() {
        for tier in ModelTier.allCases where tier.requiresConsent {
            let leaves = TierConsentCopy.forTier(tier)?.dataLeaves ?? ""
            #expect(leaves.hasPrefix(TierConsentCopy.offDeviceData), "\(tier)")
            #expect(leaves.contains("Apple Health and Google Health"))
            // The only one a morning insight can go to (`InsightTierRouter`).
            #expect(leaves.contains("readiness score") == (tier == .privateCloudCompute))
            for entry in CoachTools.healthDataSent {
                #expect(leaves.contains(entry.data), "\(tier) leaves out \(entry.tool)")
            }
            // Stack review F2: the profile's summaries go with every
            // message too -- named, clinical ones as opt-in.
            for entry in KnowledgeStore.profileDataSent {
                #expect(leaves.contains(entry.data), "\(tier) leaves out the profile's \(entry.type)")
            }
            #expect(leaves.contains("only if you include them"))
        }
    }

    // catches (stack review F5): after the wording changed, a Claude the
    // user had turned on still showing ON while its consent no longer
    // counts -- the first tap turned it off, and only a second one asked
    // for the new consent.
    @Test("a tier whose consent lapsed shows off, and turning it on asks")
    func lapsedConsentShowsOffAndAsks() async throws {
        let ephemeral = try makeSuite()
        let suite = ephemeral.defaults
        let (viewModel, settings, _) = makeViewModel(suite: suite)
        settings.setTurnedOn(true, for: .privateCloudCompute)
        suite.set(Date.now.timeIntervalSince1970, forKey: TierSettingsStore.consentKey(for: .privateCloudCompute))
        suite.set(TierConsentCopy.version - 1, forKey: TierSettingsStore.consentVersionKey(for: .privateCloudCompute))
        settings.resyncFromDefaults()
        await viewModel.refresh()

        #expect(!(try row(.privateCloudCompute, in: viewModel).isTurnedOn))
        viewModel.setTurnedOn(true, for: .privateCloudCompute)
        #expect(viewModel.sheet == .consent(.privateCloudCompute))
        viewModel.acceptConsent()
        #expect(try row(.privateCloudCompute, in: viewModel).isTurnedOn)
    }

    // catches (WP-93): someone who agreed to the old, narrower wording
    // still counted as consented -- Claude keeps receiving health data
    // they were never told about -- or a fresh consent not sticking.
    @Test("consent given to older wording doesn't count until given again")
    func consentFromOlderWordingAsksAgain() throws {
        let ephemeral = try makeSuite()
        let suite = ephemeral.defaults
        // A pre-versioning consent: a date, no version.
        suite.set(Date(timeIntervalSince1970: 1_790_000_000).timeIntervalSince1970, forKey: TierSettingsStore.consentKey(for: .claude))
        let settings = TierSettingsStore(defaults: suite)
        #expect(!settings.hasConsent(for: .claude))
        // An older version counts as no consent too.
        suite.set(TierConsentCopy.version - 1, forKey: TierSettingsStore.consentVersionKey(for: .claude))
        settings.resyncFromDefaults()
        #expect(!settings.hasConsent(for: .claude))

        settings.recordConsent(for: .claude)
        #expect(settings.hasConsent(for: .claude))
        #expect(TierSettingsStore(defaults: suite).hasConsent(for: .claude), "survives a relaunch")
        settings.withdrawConsent(for: .claude)
        #expect(!TierSettingsStore(defaults: suite).hasConsent(for: .claude))
    }

    @Test("store defaults, record/withdraw, and resetAll")
    func settingsStore() throws {
        let ephemeral12 = try makeSuite()
        let suite = ephemeral12.defaults
        let settings = TierSettingsStore(defaults: suite)
        #expect(settings.isTurnedOn(.onDevice))
        #expect(!settings.isTurnedOn(.privateCloudCompute))
        #expect(!settings.hasConsent(for: .claude))
        settings.recordConsent(for: .claude)
        #expect(settings.hasConsent(for: .claude))
        settings.setTurnedOn(true, for: .claude)
        // WP-86: the chat tier persists across instances (a relaunch).
        settings.setChatTier(.claude)
        #expect(TierSettingsStore(defaults: suite).chatTier == .claude)
        TierSettingsStore.resetAll(in: suite)
        // `resetAll` is a static wipe — live instances resync (WP-29 F1).
        settings.resyncFromDefaults()
        #expect(settings.chatTier == nil, "resetAll clears the remembered chat tier")
        #expect(!settings.hasConsent(for: .claude))
        #expect(!settings.isTurnedOn(.claude))
        #expect(settings.isTurnedOn(.onDevice), "reset restores defaults, not blanket-off")
    }
}
