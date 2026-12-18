// ModelCatalogTests.swift
//
// WP-27 "Tests" line: catalog gating truth table (key x consent x
// availability). All ungated -- no model, no 27-SDK-only symbols -- except
// the `makeModel` row-liveness test, which is behind the same toolchain
// gate as the API itself.

import Foundation
import Testing

@testable import CoachKit

@Suite("ModelCatalog gating")
@MainActor
struct ModelCatalogTests {
    // catches (WP-125 review N1): the live catalog asking Apple's servers
    // for PCC's quota while the tier isn't live -- every AI Models visit
    // and every overnight insight run of an unentitled build would.
    @Test("a tier that isn't live reads its PCC quota without asking Apple")
    @MainActor
    func pccQuotaIsUnreadWhileNotLive() {
        var reads = 0
        let exhausted = PCCQuota.exhausted(resetDate: nil)
        #expect(ModelCatalog.pccQuota(liveTiers: [.onDevice, .claude]) { reads += 1; return exhausted } == .ok)
        #expect(reads == 0)
        #expect(ModelCatalog.pccQuota(liveTiers: [.onDevice, .privateCloudCompute]) { reads += 1; return exhausted } == exhausted)
        #expect(reads == 1)
    }

    /// Ladder contract (R-table fold): only the rows with behavioral
    /// weight -- key-gated tiers map into the `provider.*` Keychain
    /// namespace, keyless tiers map nowhere, every off-device hop needs
    /// consent. Getter echoes (`displayName`, per-tier booleans) are not
    /// re-asserted here; they transcribe the switch bodies with no behavior.
    @Test("ladder key/consent contract")
    func ladderContract() {
        #expect(ModelTier.claude.secretKey?.rawValue.hasPrefix("provider.") == true)
        #expect(ModelTier.gemini.secretKey?.rawValue.hasPrefix("provider.") == true)
        #expect(ModelTier.onDevice.secretKey == nil)
        #expect(ModelTier.privateCloudCompute.secretKey == nil)
        #expect(!ModelTier.privateCloudCompute.requiresAPIKey)
        #expect(ModelTier.allCases.filter(\.requiresConsent).count == 3)
    }

    @Test("on-device enablement follows model availability only")
    func onDeviceFollowsAvailability() {
        #expect(ModelCatalog(onDeviceAvailable: { true }).isEnabled(.onDevice))
        #expect(!ModelCatalog(onDeviceAvailable: { false }).isEnabled(.onDevice))
    }

    /// Truth table for a key-gated tier: consent x key. (Availability only
    /// gates on-device -- cloud rows report setup blockers through
    /// `availability(for:)` instead.)
    @Test("key-gated tier needs consent and key", arguments: [
        (false, false, false),
        (false, true, false),
        (true, false, false),
        // (true, true) absent: consented+keyed cloud rows staying off is
        // `nonLiveRowsDisabled`'s proposition, asserted once below.
    ])
    func keyGatedTruthTable(consent: Bool, key: Bool, expected: Bool) {
        let catalog = ModelCatalog(onDeviceAvailable: { true }, hasConsent: { _ in consent }, hasKey: { _ in key })
        #expect(catalog.isEnabled(.claude) == expected)
        #expect(catalog.isEnabled(.gemini) == expected)
    }

    @Test("non-live rows stay disabled even when fully set up")
    func nonLiveRowsDisabled() {
        let catalog = ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in true },
            hasKey: { _ in true }
        )
        for tier in [ModelTier.privateCloudCompute, .claude, .gemini] {
            #expect(!catalog.isEnabled(tier))
        }
    }

    @Test("availability names the blocker")
    func availabilityReasons() {
        #expect(ModelCatalog(onDeviceAvailable: { true }).availability(for: .onDevice) == .available)
        #expect(ModelCatalog(onDeviceAvailable: { false }).availability(for: .onDevice)
            == .unavailable(reason: TierAvailability.modelUnavailable))
        // Fully set up but not live: the row state dominates consent/key.
        // (Consent-before-key blocker order becomes reachable when WP-28
        // flips the rows live; the `availability(for:)` source pins the
        // order, and this test will extend to cover it then.)
        let ready = ModelCatalog(onDeviceAvailable: { true }, hasConsent: { _ in true }, hasKey: { _ in true })
        #expect(ready.availability(for: .claude) == .unavailable(reason: TierAvailability.notLive))
    }

    @Test("live-row blockers surface consent before key")
    func blockerOrder() {
        let noConsent = ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in false },
            hasKey: { _ in true },
            liveTiers: [.onDevice, .claude]
        )
        #expect(noConsent.availability(for: .claude) == .unavailable(reason: TierAvailability.needsConsent))
        let noKey = ModelCatalog(
            onDeviceAvailable: { true },
            hasConsent: { _ in true },
            hasKey: { _ in false },
            liveTiers: [.onDevice, .claude]
        )
        #expect(noKey.availability(for: .claude) == .unavailable(reason: TierAvailability.needsKey))
    }

    @Test("each tier owns its window")
    func tierBudgets() {
        let catalog = ModelCatalog(onDeviceAvailable: { true })
        #expect(catalog.tokenBudget(for: .onDevice) == ContextAssembler.onDeviceTokenBudget)
        #expect(catalog.tokenBudget(for: .privateCloudCompute) == ModelCatalog.pccBudget(contextSize: nil))
        #expect(catalog.tokenBudget(for: .claude) == ContextAssembler.largeCloudTokenBudget)
        #expect(catalog.tokenBudget(for: .gemini) == ContextAssembler.largeCloudTokenBudget)
    }

    // catches (WP-102 review F4): the Apple cloud given its whole 32K window
    // -- the bytes/4 estimate undercounts health JSON ~1.5x, so a large
    // profile overflowed from ~20K estimated tokens -- or its real window
    // ignored once read.
    @Test("the Apple cloud budget is half its window after the reply's reserve")
    func pccBudgetFromContextSize() {
        let quoted = (ContextAssembler.privateCloudComputeContextSize - ContextFit.responseReserve) / 2
        #expect(ModelCatalog.pccBudget(contextSize: nil) == quoted)
        #expect(ModelCatalog.pccBudget(contextSize: 65_536) == (65_536 - ContextFit.responseReserve) / 2)
        #expect(ModelCatalog.pccBudget(contextSize: 10) == ContextAssembler.onDeviceTokenBudget / 4)
        let catalog = ModelCatalog(onDeviceAvailable: { true }, pccContextSize: { 65_536 })
        #expect(catalog.tokenBudget(for: .privateCloudCompute) == (65_536 - ContextFit.responseReserve) / 2)
    }

    // catches: the window asked of Apple on every budget read (or twice at
    // once), a known window forgotten, a failed read never retried, or a
    // build where the tier isn't live asking at all.
    @Test("the Apple cloud window is read once, retried after a failure, and only while live")
    func pccWindowIsReadOnce() async {
        nonisolated final class Script: @unchecked Sendable {
            let lock = NSLock()
            var answers: [Int?]
            var reads = 0
            init(_ answers: [Int?]) { self.answers = answers }
            func next() -> Int? {
                lock.withLock {
                    reads += 1
                    return answers.removeFirst()
                }
            }
        }
        let script = Script([nil, 65_536])
        let cache = PCCContextSizeCache(read: { script.next() })
        let live: Set<ModelTier> = [.onDevice, .privateCloudCompute]

        #expect(ModelCatalog.pccContextSize(liveTiers: [.onDevice], cache: cache) == nil)
        await cache.settle()
        #expect(script.reads == 0)

        #expect(ModelCatalog.pccContextSize(liveTiers: live, cache: cache) == nil)
        #expect(ModelCatalog.pccContextSize(liveTiers: live, cache: cache) == nil)
        await cache.settle()
        #expect(script.reads == 1) // one read in flight, not two; it failed

        #expect(ModelCatalog.pccContextSize(liveTiers: live, cache: cache) == nil)
        await cache.settle()
        #expect(script.reads == 2) // the failure is asked again
        #expect(ModelCatalog.pccContextSize(liveTiers: live, cache: cache) == 65_536)
        #expect(script.reads == 2) // and once known, never again
    }

}
