// PCCTierTests.swift
//
// WP-125: the Apple cloud (Private Cloud Compute) tier -- its entitlement
// switch, its wiring, and its errors in the coach's words.

import CoachKit
import Foundation
import FoundationModels
import Testing
@testable import HealthLoom

@MainActor
@Suite struct PCCTierTests {
    // catches: the flag turned on without the entitlement in
    // HealthLoom.entitlements (every Apple cloud prompt would crash the
    // signed app), or the entitlement added while the tier stays dark.
    @Test func theSwitchFollowsTheEntitlementsFile() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HealthLoomApp/HealthLoom.entitlements")
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        let entitled = plist[PCCEntitlement.key] as? Bool == true
        #expect(PCCEntitlement.isGranted == entitled)
    }

    // catches: PCC live without its session wired (turns fail closed while
    // the AI Models row offers it), or wired while not entitled (one
    // prompt from a crash).
    @Test func theTierIsLiveAndWiredExactlyWhenEntitled() throws {
        let ephemeral = try EphemeralDefaults(prefix: "pcctier")
        let providers = AppEnvironment.liveCoachProviders(
            keys: InMemoryCloudKeyStore(), settings: TierSettingsStore(defaults: ephemeral.defaults)
        )
        #expect(AppEnvironment.productionLiveTiers.contains(.privateCloudCompute) == PCCEntitlement.isGranted)
        #expect((providers[.privateCloudCompute] != nil) == PCCEntitlement.isGranted)
        #expect(providers[.claude] != nil)
    }

    // catches (WP-38's serving-model check, going-live step 5): the Apple
    // cloud provider building some session other than `PCCCoachSession` --
    // a bare provider session that skips PCC's error mapping (a reached
    // quota shown as a generic failure), or another tier's session. It
    // can't see the model inside the wrapper (iOS 27.2's
    // `LanguageModelSession` has no model accessor): that
    // `PCCCoachSession(instructions:tools:)` builds over
    // `PrivateCloudComputeLanguageModel` is read, and the device check
    // confirms who answers.
    @Test func theAppleCloudProviderBuildsTheAppleCloudSession() throws {
        let ephemeral = try EphemeralDefaults(prefix: "pccserving")
        let providers = AppEnvironment.liveCoachProviders(
            keys: InMemoryCloudKeyStore(), settings: TierSettingsStore(defaults: ephemeral.defaults)
        )
        let provider = try #require(providers[.privateCloudCompute])
        let session = provider.build(provider.configuration(), "Be brief.", [])
        #expect(session is PCCCoachSession)
    }

    // catches: a reached daily quota shown as a generic failure, or without
    // its reset time; an outage named as something else; a non-PCC error
    // rewritten instead of left to the orchestrator.
    @Test func pccErrorsSpeakTheCoachsLanguage() {
        let reset = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let quota = PrivateCloudComputeLanguageModel.Error.quotaLimitReached(.init(resetDate: reset, debugDescription: "limit"))
        #expect(PCCCoachSession.mapped(quota) as? CoachError == .rateLimited(retryAfter: reset))
        let network = PrivateCloudComputeLanguageModel.Error.networkFailure(.init(debugDescription: "offline"))
        #expect(PCCCoachSession.mapped(network) as? CoachError
            == .tierUnavailable(tier: .privateCloudCompute, reason: PCCCoachSession.networkReason))
        let service = PrivateCloudComputeLanguageModel.Error.serviceUnavailable(.init(debugDescription: "down"))
        #expect(PCCCoachSession.mapped(service) as? CoachError
            == .tierUnavailable(tier: .privateCloudCompute, reason: PCCCoachSession.serviceReason))
        #expect(PCCCoachSession.mapped(StreamBoom()) is StreamBoom)
    }

    // catches: only `respond` mapped -- the streaming path the chat uses
    // showing PCC's raw error -- or the text before the failure dropped.
    @Test func bothAnswerPathsMapTheError() async throws {
        let quota = PrivateCloudComputeLanguageModel.Error.quotaLimitReached(.init(debugDescription: "limit"))
        let streaming = PCCCoachSession(session: TestCoachSession(chunks: ["Hi", " there"], failAfterChunks: 1, failure: quota, chunkDelay: .zero))
        var received: [String] = []
        do {
            for try await delta in streaming.stream(to: "q") {
                received.append(delta)
            }
            Issue.record("the stream should fail")
        } catch {
            #expect(error as? CoachError == .rateLimited(retryAfter: nil))
        }
        #expect(received == ["Hi"])

        let responding = PCCCoachSession(session: FailingSession(error: quota))
        await #expect(throws: CoachError.rateLimited(retryAfter: nil)) {
            try await responding.respond(to: "q")
        }
        // The guided arm the Apple cloud insight uses (review F7).
        await #expect(throws: CoachError.rateLimited(retryAfter: nil)) {
            _ = try await responding.respond(to: "q", generating: PCCProbe.self)
        }
    }

    // catches (review F3): a reached daily quota shown as "busy, wait a
    // moment" while it won't reset for hours, or its reset time lost; a
    // limit with no (or a past) reset time keeping the plain line.
    @Test func aReachedQuotaSaysWhenItResets() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let later = now.addingTimeInterval(3 * 3600)
        let message = CoachChatViewModel.replyErrorMessage(
            CoachError.rateLimited(retryAfter: later), on: .privateCloudCompute, now: now, calendar: calendar
        )
        #expect(message.contains("reached its limit until"))
        #expect(message.contains(later.formatted(date: .omitted, time: .shortened)))
        // Today: the time alone. Another day: the date too (review N2).
        #expect(!message.contains(later.formatted(date: .abbreviated, time: .omitted)))
        let tomorrow = now.addingTimeInterval(30 * 3600)
        let nextDay = CoachChatViewModel.replyErrorMessage(
            CoachError.rateLimited(retryAfter: tomorrow), on: .privateCloudCompute, now: now, calendar: calendar
        )
        #expect(nextDay.contains(tomorrow.formatted(date: .abbreviated, time: .omitted)))
        for retryAfter in [nil, now.addingTimeInterval(-60)] {
            let plain = CoachChatViewModel.replyErrorMessage(
                CoachError.rateLimited(retryAfter: retryAfter), on: .claude, now: now, calendar: calendar
            )
            #expect(plain.contains("busy right now"))
        }
    }
}

@Generable
private struct PCCProbe {
    var text: String
}

/// Fails every answer with `error`.
private final class FailingSession: CoachSession, @unchecked Sendable {
    let error: Error

    init(error: Error) {
        self.error = error
    }

    var isResponding: Bool { false }
    func prewarm() {}
    func contextFit(adding prompt: String) async -> ContextFit? { nil }
    func servedModelID() async -> String? { nil }
    func respond(to prompt: String) async throws -> String { throw error }
    func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
        throw error
    }
    func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
        let error = error
        return AsyncThrowingStream { $0.finish(throwing: error) }
    }
}
