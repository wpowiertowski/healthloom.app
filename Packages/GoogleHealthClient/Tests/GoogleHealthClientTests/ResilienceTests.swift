// ResilienceTests.swift
//
// WP-05 required tests: "401→refresh→retry exactly once"; "429 backoff
// schedule (virtual clock)"; malformed JSON is covered in
// GoogleDataPointDecodingTests. test-plan.md §2.4 additionally asks for
// Retry-After to be honored, which is covered here too.

import Foundation
import Testing
@testable import GoogleHealthClient

@Suite("GoogleHealthClient resilience")
struct ResilienceTests {
    @Test("a 401 triggers exactly one forced refresh and one retry, then succeeds")
    func unauthorizedTriggersSingleRefreshAndRetry() async throws {
        let http = RecordingHTTPSession { request, allRequests in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            let dataRequestsSoFar = allRequests.filter { !TestClientFactory.isTokenRequest($0) }.count
            if dataRequestsSoFar == 1 {
                return (Data(), httpResponse(statusCode: 401))
            }
            return (await Fixture.data("steps"), httpResponse(statusCode: 200))
        }
        let client = TestClientFactory.client(http: http)

        let page = try await client.reconcile(type: .steps, since: Date(), until: Date())
        #expect(page.points.count == 2)

        let tokenRequestCount = await http.requestCount(urlContains: "oauth2.googleapis.com/token")
        #expect(tokenRequestCount == 2) // initial validAccessToken refresh + forced refresh after 401

        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 2) // original request + exactly one retry
    }

    @Test("a persistent 401 throws .unauthorized after exactly one retry (no infinite loop)")
    func persistentUnauthorizedThrowsAfterOneRetry() async throws {
        let http = RecordingHTTPSession { request, _ in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            return (Data(), httpResponse(statusCode: 401))
        }
        let client = TestClientFactory.client(http: http)

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .unauthorized to be thrown")
        } catch {
            #expect(error == .unauthorized)
        }

        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 2) // original + exactly one retry, then give up
    }

    @Test("429 backs off exponentially (base 1s, doubling) until maxAttempts, then throws .rateLimited")
    func backoffScheduleOn429() async throws {
        let sleeper = RecordingSleeper()
        let http = RecordingHTTPSession { request, _ in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            return (await Fixture.data("error-429"), httpResponse(statusCode: 429))
        }
        let client = TestClientFactory.client(http: http, sleeper: sleeper, jitter: ZeroJitterSource())

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .rateLimited to be thrown")
        } catch {
            #expect(error == .rateLimited)
        }

        // Default BackoffPolicy: baseDelay 1s, maxAttempts 5 -> 5 data
        // requests total, 4 sleeps between them, doubling and uncapped here
        // (well under the 60s cap).
        let durations = await sleeper.recordedDurations
        #expect(durations == [1.0, 2.0, 4.0, 8.0])

        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 5)
    }

    @Test("a Retry-After header overrides the exponential schedule for that attempt")
    func honorsRetryAfterHeader() async throws {
        let sleeper = RecordingSleeper()
        let http = RecordingHTTPSession { request, allRequests in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            let dataCallIndex = allRequests.filter { !TestClientFactory.isTokenRequest($0) }.count
            if dataCallIndex == 1 {
                return (await Fixture.data("error-429"), httpResponse(statusCode: 429, headers: ["Retry-After": "30"]))
            }
            return (await Fixture.data("steps"), httpResponse(statusCode: 200))
        }
        let client = TestClientFactory.client(http: http, sleeper: sleeper, jitter: ZeroJitterSource())

        let page = try await client.reconcile(type: .steps, since: Date(), until: Date())
        #expect(page.points.count == 2)

        let durations = await sleeper.recordedDurations
        #expect(durations == [30.0])
    }

    @Test("a giant Retry-After is clamped to the cap, never a day-long park")
    func retryAfterClampedToCap() async throws {
        // Round-7 item 8: Retry-After: 86400 must sleep 60s (capDelay),
        // not park foreground Sync Now for a day.
        let sleeper = RecordingSleeper()
        let http = RecordingHTTPSession { request, allRequests in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            let dataCallIndex = allRequests.filter { !TestClientFactory.isTokenRequest($0) }.count
            if dataCallIndex == 1 {
                return (await Fixture.data("error-429"), httpResponse(statusCode: 429, headers: ["Retry-After": "86400"]))
            }
            return (await Fixture.data("steps"), httpResponse(statusCode: 200))
        }
        let client = TestClientFactory.client(http: http, sleeper: sleeper, jitter: ZeroJitterSource())
        _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
        #expect(await sleeper.recordedDurations == [60.0])
    }

    @Test("retry-after clamp is exact at the boundary")
    func retryAfterClampBoundary() {
        // Pure-function pin: within-cap wins verbatim, over-cap
        // clamps, negatives floor at zero.
        let policy = BackoffPolicy()
        #expect(policy.delay(forAttempt: 1, retryAfter: 30, jitterFraction: 0) == 30.0)
        #expect(policy.delay(forAttempt: 1, retryAfter: 60, jitterFraction: 0) == 60.0)
        #expect(policy.delay(forAttempt: 1, retryAfter: 86400, jitterFraction: 0) == 60.0)
        #expect(policy.delay(forAttempt: 1, retryAfter: -5, jitterFraction: 0) == 0.0)
        #expect(policy.delay(forAttempt: 1, retryAfter: nil, jitterFraction: 0) == 1.0)
    }

    @Test("5xx also backs off and eventually throws .server with the last status code")
    func backoffScheduleOn5xx() async throws {
        let sleeper = RecordingSleeper()
        let http = RecordingHTTPSession { request, _ in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            return (Data(), httpResponse(statusCode: 503))
        }
        let client = TestClientFactory.client(http: http, sleeper: sleeper, jitter: ZeroJitterSource())

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .server to be thrown")
        } catch {
            #expect(error == .server(status: 503))
        }
    }

    // MARK: - WP-128: why no token could be had

    // catches: a sync that starts offline with an expired token showing every
    // type as unauthorized, as if the Google connection were broken.
    @Test("a token refresh with no network is a transport failure, and no data request is sent")
    func offlineTokenRefreshIsTransport() async throws {
        let http = RecordingHTTPSession { _, _ in throw URLError(.notConnectedToInternet) }
        let client = TestClientFactory.client(http: http)

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .transport to be thrown")
        } catch {
            #expect(Self.isTransport(error))
        }
        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 0)
    }

    // catches: a revoked grant no longer reading as unauthorized.
    @Test("a refresh Google refuses with invalid_grant is unauthorized")
    func revokedGrantIsUnauthorized() async throws {
        let http = RecordingHTTPSession { _, _ in
            (Data(#"{"error":"invalid_grant"}"#.utf8), httpResponse(statusCode: 400))
        }
        let client = TestClientFactory.client(http: http)

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .unauthorized to be thrown")
        } catch {
            #expect(error == .unauthorized)
        }
    }

    // catches: a row of the table moved to the wrong side -- an outage
    // reading as a lost grant, or a lost grant as an outage.
    @Test("each token failure maps to its own cause", arguments: [
        (GoogleAuthError.transport("URLError"), GoogleHealthClientError.transport("URLError")),
        (.tokenStorageFailure, .transport("tokenStorageFailure")),
        (.tokenExchangeFailed(status: 500), .server(status: 500)),
        (.tokenExchangeFailed(status: 503), .server(status: 503)),
        (.tokenExchangeFailed(status: 599), .server(status: 599)),
        (.tokenExchangeFailed(status: 429), .rateLimited),
        (.tokenExchangeFailed(status: 400), .unauthorized),
        (.tokenExchangeFailed(status: 403), .unauthorized),
        (.invalidResponse, .decodingFailed("token response not understood")),
        (.reconsentRequired, .unauthorized),
        (.missingRefreshToken, .unauthorized),
    ])
    func tokenFailureMapping(failure: GoogleAuthError, expected: GoogleHealthClientError) {
        #expect(GoogleHealthClient.clientError(forTokenFailure: failure, callerCancelled: false) == expected)
    }

    // catches: the forced refresh after a 401 still calling every failure
    // unauthorized (the second of the two call sites).
    @Test("a forced refresh with no network is a transport failure")
    func offlineForcedRefreshIsTransport() async throws {
        let http = RecordingHTTPSession { request, allRequests in
            if TestClientFactory.isTokenRequest(request) {
                if allRequests.filter(TestClientFactory.isTokenRequest).count > 1 {
                    throw URLError(.notConnectedToInternet)
                }
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            return (Data(), httpResponse(statusCode: 401))
        }
        let client = TestClientFactory.client(http: http)

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .transport to be thrown")
        } catch {
            #expect(Self.isTransport(error))
        }
    }

    /// Holds a request until the test opens it.
    actor HeldRequest {
        private var entered = false
        private var isOpen = false
        func enter() async {
            entered = true
            while !isOpen { await Task.yield() }
        }
        func waitUntilEntered() async {
            while !entered { await Task.yield() }
        }
        func open() { isOpen = true }
    }

    // catches: a sync iOS cancelled while its token refresh was out (a
    // background wake on a dead network) painting a red row for the
    // refresh's own failure instead of stopping.
    @Test("a caller cancelled during the token refresh stops as cancelled")
    func cancelledDuringTokenRefreshIsCancelled() async throws {
        let held = HeldRequest()
        let http = RecordingHTTPSession { _, _ in
            await held.enter()
            throw URLError(.notConnectedToInternet)
        }
        let client = TestClientFactory.client(http: http)

        let read = Task { () -> GoogleHealthClientError? in
            do {
                _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
                return nil
            } catch let error as GoogleHealthClientError {
                return error
            } catch {
                return nil
            }
        }
        await held.waitUntilEntered()
        read.cancel()
        await held.open()
        #expect(await read.value == .cancelled)
    }

    // MARK: - WP-71: one retry for a dropped connection

    /// Whether `error` is a transport failure. (Its payload is the thrown
    /// type's name, which a `URLError` crossing an existential reports as
    /// `NSError` -- not what these tests are about.)
    nonisolated static func isTransport(_ error: GoogleHealthClientError) -> Bool {
        if case .transport = error { true } else { false }
    }

    /// Scripts the data endpoint to fail with `code` for the first
    /// `failures` requests, then answer with the steps fixture.
    nonisolated static func dropping(_ code: URLError.Code, failures: Int) -> RecordingHTTPSession {
        RecordingHTTPSession { request, allRequests in
            if TestClientFactory.isTokenRequest(request) {
                return (TestClientFactory.tokenJSON(), httpResponse(statusCode: 200))
            }
            if allRequests.filter({ !TestClientFactory.isTokenRequest($0) }).count <= failures {
                throw URLError(code)
            }
            return (await Fixture.data("steps"), httpResponse(statusCode: 200))
        }
    }

    // catches: a Wi-Fi to cellular hand-off (connection lost) failing the
    // whole type until the next sync, and a retry with no wait.
    @Test("a dropped connection is retried once after a short wait, then succeeds")
    func droppedConnectionIsRetriedOnce() async throws {
        let sleeper = RecordingSleeper()
        let http = Self.dropping(.networkConnectionLost, failures: 1)
        let client = TestClientFactory.client(http: http, sleeper: sleeper, jitter: ZeroJitterSource())

        let page = try await client.reconcile(type: .steps, since: Date(), until: Date())
        #expect(page.points.count == 2)
        #expect(await sleeper.recordedDurations == [1.0])
        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 2)
    }

    // catches: retrying a dead network forever (or up to the 429 budget)
    // instead of failing the type with a transport error.
    @Test("a connection that keeps dropping throws .transport after exactly one retry")
    func persistentDropThrowsAfterOneRetry() async throws {
        // The network comes back on the fourth request: an unbounded
        // retry would reach it and succeed, failing this test, not hang it.
        let http = Self.dropping(.cannotConnectToHost, failures: 3)
        let client = TestClientFactory.client(http: http, sleeper: RecordingSleeper(), jitter: ZeroJitterSource())

        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .transport to be thrown")
        } catch {
            #expect(Self.isTransport(error), "\(error)")
        }
        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 2)
    }

    // catches: retrying failures that repeat identically (a TLS failure
    // costs a wasted wait and request) or that already waited the full
    // timeout (WP-74), and the classifier dropping a transient code.
    @Test("only a network blip counts as transient")
    func transientClassification() async throws {
        let transient: [URLError.Code] = [.networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
        for code in transient {
            #expect(GoogleHealthClient.isTransient(URLError(code)), "\(code)")
        }
        #expect(!GoogleHealthClient.isTransient(URLError(.secureConnectionFailed)))
        #expect(!GoogleHealthClient.isTransient(URLError(.badURL)))
        // WP-74: a timeout already waited the full request timeout.
        #expect(!GoogleHealthClient.isTransient(URLError(.timedOut)))

        let http = Self.dropping(.secureConnectionFailed, failures: 1)
        let client = TestClientFactory.client(http: http, sleeper: RecordingSleeper(), jitter: ZeroJitterSource())
        do {
            _ = try await client.reconcile(type: .steps, since: Date(), until: Date())
            Issue.record("Expected .transport to be thrown")
        } catch {
            #expect(Self.isTransport(error), "\(error)")
        }
        let dataRequestCount = await http.requests.filter { !TestClientFactory.isTokenRequest($0) }.count
        #expect(dataRequestCount == 1)
    }
}
