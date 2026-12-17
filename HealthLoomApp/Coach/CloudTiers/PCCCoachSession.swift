// PCCCoachSession.swift
//
// WP-125: the Apple cloud tier's session -- Apple's Private Cloud Compute
// model (`PrivateCloudComputeLanguageModel`), the largest Foundation Model
// an app can use. It needs no key: the user's Apple Account carries the
// daily quota. It does need the managed `com.apple.developer.private-cloud-
// compute` entitlement, and a signed app without it crashes on its first
// prompt, so the tier is wired only while the app is entitled
// (`PCCEntitlement.isGranted`).
//
// PCC's own errors are mapped to `CoachError` here, at the source, so the
// streaming path shows the same named copy as `respond` (as the Claude tier
// does): a reached quota is a rate limit with its reset time, a network or
// service outage names Apple's cloud.

import CoachKit
import Foundation
import FoundationModels

@MainActor
final class PCCCoachSession: CoachSession {
    private let session: any CoachSession

    /// `session` answers; production builds it over PCC's model
    /// (`init(instructions:tools:)`), tests inject a scripted one.
    init(session: any CoachSession) {
        self.session = session
    }

    convenience init(instructions: String, tools: [any Tool]) {
        self.init(session: makeProviderSession(
            model: PrivateCloudComputeLanguageModel(),
            instructions: instructions,
            tools: tools
        ))
    }

    var isResponding: Bool { session.isResponding }

    func prewarm() {
        session.prewarm()
    }

    func contextFit(adding prompt: String) async -> ContextFit? {
        await session.contextFit(adding: prompt)
    }

    func servedModelID() async -> String? {
        await session.servedModelID()
    }

    func respond(to prompt: String) async throws -> String {
        do {
            return try await session.respond(to: prompt)
        } catch {
            throw Self.mapped(error)
        }
    }

    func respond<Content: Generable>(to prompt: String, generating type: Content.Type) async throws -> Content {
        do {
            return try await session.respond(to: prompt, generating: type)
        } catch {
            throw Self.mapped(error)
        }
    }

    func stream(to prompt: String) -> AsyncThrowingStream<String, Error> {
        let session = session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await delta in session.stream(to: prompt) {
                        continuation.yield(delta)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            // A cancelled consumer cancels the pump, and with it the request.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The copy for an Apple cloud outage, one place for both kinds. It
    /// renders inside "Apple cloud (PCC) isn't available right now (…)."
    /// (`CoachChatViewModel.replyErrorMessage`), so it doesn't repeat that.
    static let networkReason = "couldn't reach Apple's servers; check your connection"
    static let serviceReason = "Apple's servers aren't responding; try again later"

    /// PCC's errors as `CoachError`; anything else passes through for the
    /// orchestrator's own mapping.
    static func mapped(_ error: Error) -> Error {
        guard let pccError = error as? PrivateCloudComputeLanguageModel.Error else { return error }
        switch pccError {
        case .quotaLimitReached(let reached):
            return CoachError.rateLimited(retryAfter: reached.resetDate)
        case .networkFailure:
            return CoachError.tierUnavailable(tier: .privateCloudCompute, reason: networkReason)
        case .serviceUnavailable:
            return CoachError.tierUnavailable(tier: .privateCloudCompute, reason: serviceReason)
        @unknown default:
            return CoachError.tierUnavailable(tier: .privateCloudCompute, reason: serviceReason)
        }
    }
}

/// Whether Apple has granted HealthLoom the managed Private Cloud Compute
/// entitlement. THE switch for the Apple cloud tier in production: it makes
/// PCC a live tier (`AppEnvironment.productionLiveTiers`) and wires its
/// session. A test holds it equal to the key's presence in
/// `HealthLoom.entitlements` (generated from `project.yml`'s
/// `entitlements.properties` -- add the key there), so the flag and the
/// entitlement turn on together: a build with the flag and no entitlement
/// would crash on the first Apple cloud prompt.
enum PCCEntitlement {
    static let key = "com.apple.developer.private-cloud-compute"
    static let isGranted = false
}
