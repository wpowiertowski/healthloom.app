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
    // catches (WP-176): a tier that answers with the main switch off.
    @Test("AI off closes every tier, whatever else is set")
    func aiOff() {
        let catalog = ModelCatalog(
            onDeviceAvailable: { true }, isAIOn: { false }, hasConsent: { _ in true }, hasKey: { _ in true },
            pccAvailable: { true }, liveTiers: Set(ModelTier.allCases)
        )
        for tier in ModelTier.allCases {
            #expect(!catalog.isEnabled(tier))
            #expect(catalog.availability(for: tier) == .unavailable(reason: TierAvailability.aiOff))
        }
    }

    // catches (WP-125 review N1): the live catalog asking Apple's servers
    // for PCC's quota while the tier isn't live -- every AI Models visit
    // and every overnight insight run of an unentitled build would.
    // WP-176: nor with AI off.
    @Test("a tier that isn't live, or AI off, reads its PCC quota without asking Apple")
    @MainActor
    func pccQuotaIsUnreadWhileNotLive() {
        var reads = 0
        let exhausted = PCCQuota.exhausted(resetDate: nil)
        #expect(ModelCatalog.pccQuota(isAIOn: true, liveTiers: [.onDevice, .claude]) { reads += 1; return exhausted } == .ok)
        #expect(ModelCatalog.pccQuota(isAIOn: false, liveTiers: [.onDevice, .privateCloudCompute]) { reads += 1; return exhausted } == .ok)
        #expect(reads == 0)
        #expect(ModelCatalog.pccQuota(isAIOn: true, liveTiers: [.onDevice, .privateCloudCompute]) { reads += 1; return exhausted } == exhausted)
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

    // catches: the window asked of Apple for a build where the tier isn't
    // live, or twice when two turns ask at once; a second turn going ahead
    // before the shared read answers (sized from the quoted figure though
    // the real window was moments away).
    @Test("the Apple cloud window is read once, only while live, and every turn waits for it",
          .timeLimit(.minutes(1)))
    func pccWindowIsReadOnce() async {
        let unread = WindowScript([65_536])
        let notLive = PCCContextSizeCache(read: { unread.next() }, wait: { _ in try? await Task.sleep(for: .seconds(3_600)) })
        await ModelCatalog.preparePCCContextSize(liveTiers: [.onDevice], cache: notLive)
        #expect(unread.reads == 0)
        #expect(ModelCatalog.pccContextSize(liveTiers: [.onDevice], cache: notLive) == nil)

        let script = WindowScript([65_536])
        let gate = ReadGate()
        let cache = PCCContextSizeCache(
            read: {
                await gate.wait()
                return script.next()
            },
            wait: { _ in try? await Task.sleep(for: .seconds(3_600)) }
        )
        let live: Set<ModelTier> = [.onDevice, .privateCloudCompute]
        let finished = WindowScript([])
        async let first: Void = {
            await ModelCatalog.preparePCCContextSize(liveTiers: live, cache: cache)
            _ = finished.next()
        }()
        async let second: Void = {
            await ModelCatalog.preparePCCContextSize(liveTiers: live, cache: cache)
            _ = finished.next()
        }()
        let overlapped = await gate.awaitWaiting(1)
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(overlapped)
        #expect(finished.reads == 0) // neither turn goes ahead while the read is out
        await gate.open()
        _ = await (first, second)
        #expect(finished.reads == 2)
        #expect(script.reads == 1) // one read for both
        #expect(ModelCatalog.pccContextSize(liveTiers: live, cache: cache) == 65_536)
        await ModelCatalog.preparePCCContextSize(liveTiers: live, cache: cache)
        #expect(script.reads == 1) // and once known, never again
    }

    // catches: Apple asked for its window on behalf of a user who hasn't
    // enabled (consented to) the Apple cloud, or for another tier's turn.
    @Test("only an enabled Apple cloud turn reads the window")
    func onlyAnEnabledAppleCloudTurnReadsTheWindow() async {
        for consented in [false, true] {
            let prepared = WindowScript([])
            let catalog = ModelCatalog(
                onDeviceAvailable: { true },
                hasConsent: { _ in consented },
                pccAvailable: { true },
                liveTiers: [.onDevice, .privateCloudCompute, .claude],
                preparePCCContextSize: { _ = prepared.next() }
            )
            await catalog.prepareBudget(for: .onDevice)
            await catalog.prepareBudget(for: .claude)
            #expect(prepared.reads == 0)
            await catalog.prepareBudget(for: .privateCloudCompute)
            #expect(prepared.reads == (consented ? 1 : 0))
        }
    }

    // catches: a failed read remembered for good (every later turn sized
    // from the quoted figure), or never asked again.
    @Test("a failed Apple cloud window read is asked again next turn", .timeLimit(.minutes(1)))
    func pccWindowRetriesAFailure() async {
        let script = WindowScript([nil, 65_536])
        let cache = PCCContextSizeCache(read: { script.next() }, wait: { _ in try? await Task.sleep(for: .seconds(3_600)) })
        await cache.prepare()
        #expect(script.reads == 1)
        #expect(cache.contextSize == nil)
        await cache.prepare()
        #expect(script.reads == 2)
        #expect(cache.contextSize == 65_536)
    }

    // catches (review round 2, F11): a window read that never answers
    // hanging the turn instead of using the quoted figure after the time
    // limit; a later turn starting a second read while it is out; or the
    // late answer lost (asked again, or never used). The read lets itself through after 5 s
    // (round 3, F17): without the time limit the turn then waits for it,
    // and the test fails instead of hanging the suite.
    @Test("a slow Apple cloud window read times out and lands for a later turn", .timeLimit(.minutes(1)))
    func pccWindowReadTimesOut() async {
        let script = WindowScript([65_536])
        let gate = ReadGate()
        let cache = PCCContextSizeCache(
            read: {
                await gate.wait()
                return script.next()
            },
            wait: { _ in } // the time limit passes at once
        )
        let release = Task {
            try? await Task.sleep(for: .seconds(5))
            await gate.open()
        }
        await cache.prepare()
        #expect(cache.contextSize == nil) // this turn uses the quoted figure
        await cache.prepare()
        #expect(await gate.awaitWaiting(1)) // the later turn starts no second read
        await gate.open()
        for _ in 0 ..< 500 where cache.contextSize == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(cache.contextSize == 65_536)
        #expect(script.reads == 1)
        release.cancel()
    }

    // catches (review round 3, F16, F20): a window read Apple never answers
    // costing every later turn the whole time limit again (seconds on every
    // Apple cloud message, quota fallbacks included); a time limit other
    // than `readTimeLimit`; and once that read fails, the next turn not
    // asking again, or asking without its own wait.
    @Test("a stuck Apple cloud window read costs one wait", .timeLimit(.minutes(1)))
    func aStuckWindowReadCostsOneWait() async {
        let script = WindowScript([nil, 65_536])
        let gate = ReadGate()
        let waits = WaitLog()
        let cache = PCCContextSizeCache(
            read: {
                await gate.wait()
                return script.next()
            },
            wait: { waits.record($0) } // the time limit passes at once
        )
        let release = Task { // as above (F17)
            try? await Task.sleep(for: .seconds(5))
            await gate.open()
        }
        await cache.prepare()
        await cache.prepare()
        await cache.prepare()
        #expect(waits.durations == [PCCContextSizeCache.readTimeLimit]) // one wait, of the limit
        #expect(await gate.awaitWaiting(1))
        release.cancel()
        await gate.open() // Apple answers: the read failed
        for _ in 0 ..< 500 where script.reads < 2 {
            await cache.prepare()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(script.reads == 2)
        #expect(waits.durations.count == 2)
    }
}

/// The time limits a cache waited for, in order.
private nonisolated final class WaitLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []

    var durations: [Duration] {
        lock.withLock { recorded }
    }

    func record(_ duration: Duration) {
        lock.withLock { recorded.append(duration) }
    }
}

/// Scripted window reads for the window tests: answers in order, nil
/// once they run out (an extra read fails the count, not the suite).
private nonisolated final class WindowScript: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Int?]
    private var count = 0

    init(_ answers: [Int?]) {
        self.answers = answers
    }

    var reads: Int {
        lock.withLock { count }
    }

    func next() -> Int? {
        lock.withLock {
            count += 1
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }
}

/// Holds window reads until opened, so concurrent asks overlap for sure.
private actor ReadGate {
    private var parked: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    var waiting: Int {
        parked.count
    }

    /// Whether `count` reads are parked within five seconds (review round
    /// 2, F13: an unbounded spin hung the suite under a mutant instead of
    /// failing it).
    func awaitWaiting(_ count: Int) async -> Bool {
        for _ in 0 ..< 500 where parked.count < count {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return parked.count == count
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { parked.append($0) }
    }

    func open() {
        isOpen = true
        parked.forEach { $0.resume() }
        parked = []
    }
}
