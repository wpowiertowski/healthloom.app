// GoogleAuthManagerTests.swift
//
// WP-04 required tests (implementation-plan.md): token exchange request
// encoding; refresh single-flight (10 concurrent callers ⇒ 1 refresh
// request); expiry margin honored; `invalid_grant` ⇒ `.reconsentRequired`;
// Workspace `hd` claim detection. All run against `FakeTokenStore` +
// `RecordingHTTPSession` -- no real network, no real Keychain (task brief).

import CoreModel
import Foundation
import Secrets
import Testing
@testable import GoogleHealthClient

private actor CallCounter {
    private(set) var count = 0
    @discardableResult
    func increment() -> Int {
        count += 1
        return count
    }
}

@Suite("GoogleAuthManager")
struct GoogleAuthManagerTests {
    static let testConfig = GoogleAuthConfig(
        clientID: "test-client-id.apps.googleusercontent.com",
        redirectURI: "com.healthloom.app:/oauth2redirect",
        redirectURIScheme: "com.healthloom.app"
    )

    nonisolated private static func tokenResponseJSON(
        accessToken: String,
        refreshToken: String? = nil,
        expiresIn: Double = 3600,
        scope: String? = nil
    ) -> Data {
        var dict: [String: Any] = [
            "access_token": accessToken,
            "expires_in": expiresIn,
            "token_type": "Bearer",
        ]
        if let refreshToken { dict["refresh_token"] = refreshToken }
        if let scope { dict["scope"] = scope }
        return try! JSONSerialization.data(withJSONObject: dict)
    }

    nonisolated private static func parseFormBody(_ data: Data) -> [String: String] {
        let string = String(data: data, encoding: .utf8) ?? ""
        guard !string.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for pair in string.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            result[String(parts[0]).removingPercentEncoding ?? String(parts[0])] =
                String(parts[1]).removingPercentEncoding ?? String(parts[1])
        }
        return result
    }

    // MARK: - Token exchange request encoding

    @Test("authorization-code token exchange encodes exactly the expected form fields")
    func authorizationCodeRequestEncoding() {
        let manager = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no network expected") },
            tokenStore: FakeTokenStore()
        )
        let request = manager.buildTokenRequest(
            .authorizationCode(code: "auth-code-1", verifier: "verifier-1", redirectURI: "com.healthloom.app:/oauth2redirect")
        )

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")

        let body = Self.parseFormBody(request.httpBody ?? Data())
        #expect(body == [
            "client_id": "test-client-id.apps.googleusercontent.com",
            "code": "auth-code-1",
            "code_verifier": "verifier-1",
            "grant_type": "authorization_code",
            "redirect_uri": "com.healthloom.app:/oauth2redirect",
        ])
    }

    @Test("refresh-token exchange encodes exactly the expected form fields")
    func refreshTokenRequestEncoding() {
        let manager = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no network expected") },
            tokenStore: FakeTokenStore()
        )
        let request = manager.buildTokenRequest(.refreshToken("refresh-abc"))

        let body = Self.parseFormBody(request.httpBody ?? Data())
        #expect(body == [
            "client_id": "test-client-id.apps.googleusercontent.com",
            "refresh_token": "refresh-abc",
            "grant_type": "refresh_token",
        ])
    }

    // MARK: - Refresh-token presence probe

    @Test("hasStoredRefreshToken reflects the store without networking")
    func storedRefreshTokenPresence() async {
        // Catches (onboarding-skip-Google): the background gate reads this, not a
        // throwing token fetch — absent reads false with zero network, present reads
        // true without triggering a refresh.
        let empty = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no network expected") },
            tokenStore: FakeTokenStore()
        )
        #expect(await empty.hasStoredRefreshToken() == false)
        let seeded = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no network expected") },
            tokenStore: FakeTokenStore(refreshToken: "refresh-abc")
        )
        #expect(await seeded.hasStoredRefreshToken() == true)
    }

    // MARK: - Refresh single-flight

    @Test("10 concurrent validAccessToken() calls with no cached token trigger exactly one refresh request")
    func refreshSingleFlight() async throws {
        let http = RecordingHTTPSession { _, _ in
            (Self.tokenResponseJSON(accessToken: "access-token-1"), httpResponse(statusCode: 200))
        }
        let manager = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: http,
            tokenStore: FakeTokenStore(refreshToken: "refresh-abc")
        )

        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<10 {
                group.addTask { try await manager.validAccessToken() }
            }
            var results: [String] = []
            for try await token in group { results.append(token) }
            return results
        }

        #expect(tokens.count == 10)
        #expect(Set(tokens) == ["access-token-1"])
        let requestCount = await http.requests.count
        #expect(requestCount == 1)
    }

    // MARK: - Expiry margin

    @Test("cached token is reused while >60s from expiry, refreshed once inside the margin")
    func expiryMarginHonored() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_000_000))
        let counter = CallCounter()
        let http = RecordingHTTPSession { _, _ in
            let n = await counter.increment()
            return (Self.tokenResponseJSON(accessToken: "token-\(n)", expiresIn: 3600), httpResponse(statusCode: 200))
        }
        let manager = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: http,
            tokenStore: FakeTokenStore(refreshToken: "refresh-abc"),
            clock: clock
        )

        let first = try await manager.validAccessToken()
        #expect(first == "token-1")

        // 100s elapsed of a 3600s token: 3500s remaining, well outside the
        // 60s margin -> cached token reused, no second refresh.
        clock.advance(by: 100)
        let second = try await manager.validAccessToken()
        #expect(second == "token-1")
        var count = await counter.count
        #expect(count == 1)

        // Advance so only ~30s remain -- inside the 60s margin -> must refresh.
        clock.advance(by: 3600 - 100 - 30)
        let third = try await manager.validAccessToken()
        #expect(third == "token-2")
        count = await counter.count
        #expect(count == 2)
    }

    // MARK: - invalid_grant

    @Test("invalid_grant on refresh clears tokens and throws .reconsentRequired")
    func invalidGrantThrowsReconsentRequired() async throws {
        let tokenStore = FakeTokenStore(refreshToken: "revoked-refresh", accessToken: "stale-access")
        let http = RecordingHTTPSession { _, _ in
            let body = try! JSONSerialization.data(withJSONObject: [
                "error": "invalid_grant",
                "error_description": "Token has been expired or revoked.",
            ])
            return (body, httpResponse(statusCode: 400))
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        do {
            _ = try await manager.validAccessToken()
            Issue.record("Expected .reconsentRequired to be thrown")
        } catch {
            // `validAccessToken()` is `throws(GoogleAuthError)`, so `error`
            // is already narrowed to the concrete type here.
            #expect(error == .reconsentRequired)
        }

        let remainingRefresh = try await tokenStore.refreshToken()
        let remainingAccess = try await tokenStore.accessToken()
        #expect(remainingRefresh == nil)
        #expect(remainingAccess == nil)
    }

    // MARK: - Workspace `hd` claim detection

    @Test("consent completion detects a Workspace account via the hd claim and clears tokens")
    func workspaceDetectionViaHDClaim() async throws {
        let tokenStore = FakeTokenStore()
        let http = RecordingHTTPSession { request, _ in
            if request.url!.absoluteString.contains("oauth2.googleapis.com/token") {
                return (
                    Self.tokenResponseJSON(accessToken: "access-1", refreshToken: "refresh-1", scope: "openid email"),
                    httpResponse(statusCode: 200)
                )
            } else {
                let body = try! JSONSerialization.data(withJSONObject: [
                    "sub": "12345", "email": "user@example.com", "hd": "example.com",
                ])
                return (body, httpResponse(statusCode: 200))
            }
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        do {
            try await manager.completeConsent(code: "auth-code", codeVerifier: "verifier", redirectURI: Self.testConfig.redirectURI)
            Issue.record("Expected .workspaceAccountUnsupported to be thrown")
        } catch {
            #expect(error == .workspaceAccountUnsupported)
        }

        let remainingRefresh = try await tokenStore.refreshToken()
        #expect(remainingRefresh == nil)
    }

    @Test("consent completion succeeds normally for a personal account (no hd claim)")
    func personalAccountConsentSucceeds() async throws {
        let tokenStore = FakeTokenStore()
        let http = RecordingHTTPSession { request, _ in
            if request.url!.absoluteString.contains("oauth2.googleapis.com/token") {
                return (
                    Self.tokenResponseJSON(accessToken: "access-1", refreshToken: "refresh-1", scope: "openid email"),
                    httpResponse(statusCode: 200)
                )
            } else {
                let body = try! JSONSerialization.data(withJSONObject: ["sub": "12345", "email": "user@example.com"])
                return (body, httpResponse(statusCode: 200))
            }
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        try await manager.completeConsent(code: "auth-code", codeVerifier: "verifier", redirectURI: Self.testConfig.redirectURI)

        let storedRefresh = try await tokenStore.refreshToken()
        #expect(storedRefresh == "refresh-1")
    }

    @Test("consent completion stores nothing when userinfo verification fails")
    func userinfoFailureStoresNothing() async throws {
        // Token exchange succeeds, then userinfo fails transiently: the
        // pre-fix code had already persisted the refresh token, leaving an
        // unverified account fully authenticated on next launch.
        let tokenStore = FakeTokenStore()
        let http = RecordingHTTPSession { request, _ in
            if request.url!.absoluteString.contains("oauth2.googleapis.com/token") {
                return (
                    Self.tokenResponseJSON(accessToken: "access-1", refreshToken: "refresh-1", scope: "openid email"),
                    httpResponse(statusCode: 200)
                )
            } else {
                return (Data(), httpResponse(statusCode: 500))
            }
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        await #expect {
            try await manager.completeConsent(code: "auth-code", codeVerifier: "verifier", redirectURI: Self.testConfig.redirectURI)
        } throws: { _ in true }

        #expect(try await tokenStore.refreshToken() == nil)
        #expect(try await tokenStore.accessToken() == nil)
    }

    // MARK: - WP-132: a refresh in flight when the grant is revoked

    /// Holds the token endpoint's answer until the test opens it.
    actor HeldResponse {
        private var entered = false
        private var isOpen = false
        func enter() async {
            entered = true
            while !isOpen { await Task.yield() }
        }
        /// Bounded: a regression that never reaches the held call fails
        /// the test instead of hanging the suite.
        func waitUntilEntered() async {
            let started = Date.now
            while !entered {
                await Task.yield()
                if Date.now.timeIntervalSince(started) > 10 {
                    Issue.record("the held call was never reached")
                    return
                }
            }
        }
        func open() { isOpen = true }
    }

    /// A token store that holds one write of the refresh token -- the first
    /// whose value `holds` accepts -- until `held` opens.
    actor HoldingTokenStore: GoogleTokenStoring {
        private var storedRefreshToken: String?
        private var storedAccessToken: String?
        private let holds: @Sendable (String?) -> Bool
        private var hasHeld = false
        let held = HeldResponse()

        init(refreshToken: String?, holds: @escaping @Sendable (String?) -> Bool) {
            self.storedRefreshToken = refreshToken
            self.holds = holds
        }

        func refreshToken() async throws -> String? { storedRefreshToken }
        func setRefreshToken(_ value: String?) async throws {
            if !hasHeld, holds(value) {
                hasHeld = true
                await held.enter()
            }
            storedRefreshToken = value
        }

        func accessToken() async throws -> String? { storedAccessToken }
        func setAccessToken(_ value: String?) async throws { storedAccessToken = value }

        private var pending: [PendingRevocation] = []
        private var account: String?
        func pendingRevocations() async throws -> [PendingRevocation] { pending }
        func changePendingRevocations(_ change: @Sendable ([PendingRevocation]) -> [PendingRevocation]) async throws {
            pending = change(pending)
        }
        func accountID() async throws -> String? { account }
        func setAccountID(_ value: String?) async throws { account = value }
    }

    // catches: a sync's token refresh, answered after Disconnect & wipe
    // revoked the grant, caching its token and writing it (and a rotated
    // refresh token) back to the Keychain the wipe had cleared.
    @Test("a refresh answered after a revoke stores and serves nothing")
    func refreshAnsweredAfterRevokeIsDropped() async throws {
        let held = HeldResponse()
        let tokenEndpoint = Self.testConfig.tokenEndpoint
        let http = RecordingHTTPSession { request, _ in
            guard request.url?.absoluteString == tokenEndpoint else {
                return (Data(), httpResponse(statusCode: 200)) // the revocation
            }
            await held.enter()
            return (Self.tokenResponseJSON(accessToken: "late-access", refreshToken: "late-refresh"), httpResponse(statusCode: 200))
        }
        let tokenStore = FakeTokenStore(refreshToken: "stored-refresh")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        let refresh = Task { try await manager.validAccessToken() }
        await held.waitUntilEntered()
        #expect(try await manager.revokeRefreshToken() == .revoked)
        await held.open()

        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await refresh.value }
        #expect(try await tokenStore.refreshToken() == nil)
        #expect(try await tokenStore.accessToken() == nil)
        // Nothing cached either: the next call has no grant to refresh from.
        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await manager.validAccessToken() }
    }

    // catches: a refresh that starts while a revoke is still deleting the
    // stored token -- it reads the token before the delete lands, and its
    // answer is cached and stored after the wipe.
    @Test("no refresh starts while a revoke is in flight")
    func refreshDuringARevokeIsRefused() async throws {
        let http = RecordingHTTPSession { request, _ in
            if TestClientFactory.isTokenRequest(request) {
                return (Self.tokenResponseJSON(accessToken: "late-access", refreshToken: "late-refresh"), httpResponse(statusCode: 200))
            }
            return (Data(), httpResponse(statusCode: 200)) // the revocation
        }
        // The revoke's own delete of the refresh token is held.
        let tokenStore = HoldingTokenStore(refreshToken: "stored-refresh") { $0 == nil }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        let revoke = Task { try await manager.revokeRefreshToken() }
        await tokenStore.held.waitUntilEntered()
        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await manager.validAccessToken() }
        await tokenStore.held.open()

        #expect(try await revoke.value == .revoked)
        #expect(try await tokenStore.refreshToken() == nil)
        #expect(try await tokenStore.accessToken() == nil)
        #expect(await http.requestCount(urlContains: "oauth2.googleapis.com/token") == 0)
    }

    // catches: a revoke that runs while a refresh is writing its tokens to
    // the Keychain -- the write lands after the revoke's delete and stays.
    @Test("a revoke during a refresh's Keychain writes takes them out again")
    func revokeDuringARefreshsWritesClearsThem() async throws {
        let http = RecordingHTTPSession { request, _ in
            if TestClientFactory.isTokenRequest(request) {
                return (Self.tokenResponseJSON(accessToken: "late-access", refreshToken: "late-refresh"), httpResponse(statusCode: 200))
            }
            return (Data(), httpResponse(statusCode: 200)) // the revocation
        }
        // The refresh's write of its rotated refresh token is held.
        let tokenStore = HoldingTokenStore(refreshToken: "stored-refresh") { $0 == "late-refresh" }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        let refresh = Task { try await manager.validAccessToken() }
        await tokenStore.held.waitUntilEntered()
        #expect(try await manager.revokeRefreshToken() == .revoked)
        await tokenStore.held.open()

        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await refresh.value }
        #expect(try await tokenStore.refreshToken() == nil)
        #expect(try await tokenStore.accessToken() == nil)
        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await manager.validAccessToken() }
    }

    // catches: a refresh of the old grant, answered after a new consent,
    // overwriting the new grant's tokens with the old grant's.
    @Test("a refresh answered after a new consent leaves the new grant in place")
    func refreshAnsweredAfterANewConsentIsDropped() async throws {
        let held = HeldResponse()
        let http = RecordingHTTPSession { request, _ in
            guard TestClientFactory.isTokenRequest(request) else {
                return (Data("{}".utf8), httpResponse(statusCode: 200)) // userinfo: no `hd`
            }
            let form = Self.parseFormBody(request.httpBody ?? Data())
            if form["grant_type"] == "refresh_token", form["refresh_token"] == "old-refresh" {
                await held.enter()
                return (Self.tokenResponseJSON(accessToken: "old-access", refreshToken: "old-rotated"), httpResponse(statusCode: 200))
            }
            return (Self.tokenResponseJSON(accessToken: "new-access", refreshToken: "new-refresh"), httpResponse(statusCode: 200))
        }
        let tokenStore = FakeTokenStore(refreshToken: "old-refresh")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        let refresh = Task { try await manager.validAccessToken() }
        await held.waitUntilEntered()
        try await manager.completeConsent(code: "code", codeVerifier: "verifier", redirectURI: Self.testConfig.redirectURI)
        await held.open()

        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await refresh.value }
        #expect(try await tokenStore.refreshToken() == "new-refresh")
        #expect(try await manager.validAccessToken() == "new-access")
    }

    // catches: a consent whose code exchange was out when the wipe revoked
    // the grant storing its tokens after the wipe.
    @Test("a consent answered after a revoke stores nothing")
    func consentAnsweredAfterARevokeIsDropped() async throws {
        let held = HeldResponse()
        let http = RecordingHTTPSession { request, _ in
            guard TestClientFactory.isTokenRequest(request) else {
                return (Data("{}".utf8), httpResponse(statusCode: 200)) // userinfo, the revocation
            }
            await held.enter()
            return (Self.tokenResponseJSON(accessToken: "new-access", refreshToken: "new-refresh"), httpResponse(statusCode: 200))
        }
        let tokenStore = FakeTokenStore(refreshToken: "stored-refresh")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)
        let redirectURI = Self.testConfig.redirectURI

        let consent = Task { try await manager.completeConsent(code: "code", codeVerifier: "verifier", redirectURI: redirectURI) }
        await held.waitUntilEntered()
        #expect(try await manager.revokeRefreshToken() == .revoked)
        await held.open()

        await #expect(throws: GoogleAuthError.consentCancelled) { try await consent.value }
        #expect(try await tokenStore.refreshToken() == nil)
        #expect(try await tokenStore.accessToken() == nil)
    }

    // MARK: - Incremental scopes

    @Test("missingHealthScopes reflects scopes granted by the most recent refresh")
    func missingHealthScopesAfterRefresh() async throws {
        let grantedScope = GoogleOAuthScope.urlString(for: .activityAndFitness)
        let http = RecordingHTTPSession { _, _ in
            (Self.tokenResponseJSON(accessToken: "a", scope: grantedScope), httpResponse(statusCode: 200))
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: FakeTokenStore(refreshToken: "r"))
        _ = try await manager.validAccessToken()

        let missingBefore = await manager.missingHealthScopes(from: [.activityAndFitness, .sleep])
        #expect(missingBefore == [.sleep])
        let missingNone = await manager.missingHealthScopes(from: [.activityAndFitness])
        #expect(missingNone.isEmpty)
    }

    // catches: a fresh launch re-asking for scopes granted in an earlier
    // launch (granted scopes aren't persisted), and a no-credentials device
    // failing instead of asking.
    @Test("missing scopes are decided after loading this account's grants")
    func missingScopesLoadGrantsFirst() async throws {
        let grantedScope = GoogleOAuthScope.urlString(for: .activityAndFitness)
        let refreshes = CallCounter()
        let http = RecordingHTTPSession { _, _ in
            await refreshes.increment()
            return (Self.tokenResponseJSON(accessToken: "a", scope: grantedScope), httpResponse(statusCode: 200))
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: FakeTokenStore(refreshToken: "r"))
        let missing = await manager.missingHealthScopesAfterLoadingGrants(from: [.activityAndFitness, .sleep])
        #expect(missing == [.sleep])
        #expect(await refreshes.count == 1)

        let noCredentials = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no refresh without a refresh token") },
            tokenStore: FakeTokenStore()
        )
        let allMissing = await noCredentials.missingHealthScopesAfterLoadingGrants(from: [.activityAndFitness, .sleep])
        #expect(allMissing == [.activityAndFitness, .sleep])
    }

    // MARK: - Redaction tripwire (test-plan.md §2.4)

    @Test("no GoogleAuthError description ever contains the refresh token or authorization code")
    func errorsNeverLeakSecrets() async throws {
        let secretToken = "super-secret-refresh-token-value"
        let secretCode = "super-secret-auth-code-value"

        let tokenStore = FakeTokenStore(refreshToken: secretToken)
        let http = RecordingHTTPSession { _, _ in
            let body = try! JSONSerialization.data(withJSONObject: ["error": "invalid_grant"])
            return (body, httpResponse(statusCode: 400))
        }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: tokenStore)

        do {
            _ = try await manager.validAccessToken()
        } catch {
            #expect(!error.description.contains(secretToken))
            #expect(!error.description.contains(secretCode))
        }

        // Redirect-extraction failure path: state mismatch, code present in URL.
        let redirect = URL(string: "com.healthloom.app:/oauth2redirect?code=\(secretCode)&state=wrong")!
        let extracted = GoogleAuthManager.extractAuthorizationCode(from: redirect, expectedState: "expected")
        #expect(extracted == nil)
    }

    // MARK: - Thin Keychain adapter (compile-time conformance only -- see
    // KeychainStore+GoogleTokenStoring.swift's header for why this package
    // doesn't attempt a real-Keychain I/O test).

    @Test("KeychainStore conforms to GoogleTokenStoring")
    func keychainStoreConformsToGoogleTokenStoring() {
        let store: any GoogleTokenStoring = KeychainStore()
        _ = store
    }
// MARK: - Revocation (WP-35 disconnect)

    @Test("revocation request encodes the token against the revoke endpoint")
    func revocationRequestEncoding() {
        let manager = GoogleAuthManager(
            config: Self.testConfig,
            httpSession: RecordingHTTPSession { _, _ in fatalError("no network expected") },
            tokenStore: FakeTokenStore()
        )
        let request = manager.buildRevocationRequest("refresh-xyz")
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/revoke")
        #expect(request.httpMethod == "POST")
        let body = Self.parseFormBody(request.httpBody ?? Data())
        #expect(body == ["token": "refresh-xyz"])
    }

    @Test("successful revocation clears the store and reports revoked")
    func revocationClearsStore() async throws {
        let http = RecordingHTTPSession { request, _ in
            (Data(), httpResponse(url: request.url!, statusCode: 200))
        }
        let store = FakeTokenStore(refreshToken: "refresh-abc", accessToken: "stale-access")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        #expect(try await manager.revokeRefreshToken() == .revoked)
        #expect(await http.requestCount(urlContains: "oauth2.googleapis.com/revoke") == 1)
        #expect(try await store.refreshToken() == nil)
        #expect(try await store.accessToken() == nil)
    }

    @Test("transport failure still leaves nothing locally (fail closed)")
    func revocationTransportFailure() async throws {
        struct TransportBoom: Error {}
        // Round-4-sync item 7: out of use first, whatever the network does.
        // Branch on URL (F11): the token endpoint succeeds (genuinely
        // seeding granted scopes), the revoke endpoint throws — so the
        // cleared asserts below prove the clear ran instead of passing
        // vacuously on unseedable state.
        let http = RecordingHTTPSession { request, _ in
            if request.url?.absoluteString.contains("oauth2.googleapis.com/token") == true {
                return (Self.tokenResponseJSON(accessToken: "fresh", scope: "scope-a scope-b"), httpResponse(
                    url: request.url!,
                    statusCode: 200
                ))
            }
            throw TransportBoom()
        }
        let store = FakeTokenStore(refreshToken: "refresh-abc", accessToken: "stale-access")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        _ = try await manager.forceRefresh()
        #expect(await manager.currentGrantedScopes == ["scope-a", "scope-b"])
        await #expect(throws: GoogleAuthError.self) {
            try await manager.revokeRefreshToken()
        }
        // Actor cache cleared (seeded scopes dropped)…
        #expect(await manager.currentGrantedScopes.isEmpty)
        // …AND the store cleared: the failed server call does not
        // resurrect the credential. It waits to be revoked, no more.
        #expect(try await store.refreshToken() == nil)
        #expect(try await store.accessToken() == nil)
        #expect(try await store.pendingRevocations() == [PendingRevocation(token: "refresh-abc", accountID: nil)])
        #expect(await manager.hasStoredRefreshToken() == false)
        await #expect(throws: GoogleAuthError.missingRefreshToken) { try await manager.forceRefresh() }
    }

    // catches (WP-178): a wipe run again after a failed revoke reporting
    // success with Google's grant alive, or a token kept once it's gone.
    @Test("an unconfirmed revocation is tried again until Google confirms", arguments: [false, true])
    func unconfirmedRevocationIsRetried(isUnknownToGoogle: Bool) async throws {
        let answers = AnswerQueue([500, 503, isUnknownToGoogle ? 400 : 200])
        let http = RecordingHTTPSession { request, _ in
            let status = await answers.next()
            return (Data((status == 400 ? #"{"error":"invalid_token"}"# : "{}").utf8), httpResponse(url: request.url!, statusCode: status))
        }
        let store = FakeTokenStore(refreshToken: "refresh-abc", accountID: "12345")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await #expect(throws: GoogleAuthError.revocationFailed(status: 500)) { try await manager.revokeRefreshToken() }
        #expect(try await store.accountID() == nil)
        await #expect(throws: GoogleAuthError.revocationFailed(status: 503)) { try await manager.revokeRefreshToken() }
        #expect(try await manager.finishPendingRevocation() == .revoked)
        #expect(try await store.pendingRevocations().isEmpty)
        #expect(try await manager.finishPendingRevocation() == .nothingStored)
        #expect(await http.requestCount(urlContains: "revoke") == 3)
    }

    private actor AnswerQueue {
        private var statuses: [Int]
        init(_ statuses: [Int]) { self.statuses = statuses }
        func next() -> Int { statuses.isEmpty ? 200 : statuses.removeFirst() }
    }

    // catches (WP-178): another Google account's data mixed into the first
    // one's, the first one's lost, or the second one ended on its owner's own
    // phone by revoking what this one didn't use; and an unfinished revocation ending the connection the user just made.
    @Test("a different account is refused, the same one connects again")
    func onlyTheSameAccountReconnects() async throws {
        let tokenEndpoint = Self.testConfig.tokenEndpoint
        for (known, isRefused) in [("12345", false), ("other", true)] {
            let http = RecordingHTTPSession { request, _ in
                let url = request.url?.absoluteString ?? ""
                if url == tokenEndpoint {
                    return (Self.tokenResponseJSON(accessToken: "new-access", refreshToken: "new-refresh"), httpResponse(statusCode: 200))
                }
                return (Data(#"{"sub":"12345"}"#.utf8), httpResponse(statusCode: 200))
            }
            let store = FakeTokenStore(
                refreshToken: "first", pending: [PendingRevocation(token: "old", accountID: "12345")], accountID: known
            )
            let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
            do {
                try await manager.completeConsent(code: "c", codeVerifier: "v", redirectURI: "r")
                #expect(!isRefused)
            } catch {
                #expect(isRefused && error == .differentAccount)
            }
            #expect(try await store.refreshToken() == (isRefused ? "first" : "new-refresh"))
            #expect(try await store.accountID() == known)
            #expect(try await store.pendingRevocations().map(\.token) == (isRefused ? ["old"] : []))
            #expect(await http.requestCount(urlContains: "revoke") == 0)
        }
    }

    // catches (WP-178): an earlier revocation retried while the user connects
    // again, which can end the new grant; or never tried again after.
    @Test("no earlier revocation is retried while the user is connecting")
    func revocationWaitsForAConsent() async throws {
        let answers = AnswerQueue([503, 200])
        let http = RecordingHTTPSession { request, _ in
            (Data(), httpResponse(url: request.url!, statusCode: await answers.next()))
        }
        let store = FakeTokenStore(pending: [PendingRevocation(token: "old", accountID: "12345")])
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await manager.consentWillBegin()
        #expect(await http.requestCount(urlContains: "revoke") == 1)
        #expect(try await manager.finishPendingRevocation() == .nothingStored)
        #expect(await http.requestCount(urlContains: "revoke") == 1)
        await manager.consentDidEnd()
        #expect(try await manager.finishPendingRevocation() == .revoked)
        #expect(try await store.pendingRevocations().isEmpty)
    }

    /// Google for one account: its token and userinfo, and a revoke endpoint
    /// that answers `revoke`.
    private static func google(
        account: String, revoke: @escaping @Sendable () async -> Int
    ) -> RecordingHTTPSession {
        let tokenEndpoint = testConfig.tokenEndpoint
        return RecordingHTTPSession { request, _ in
            let url = request.url?.absoluteString ?? ""
            if url == tokenEndpoint {
                return (tokenResponseJSON(accessToken: "a", refreshToken: "refresh-\(account)"), httpResponse(statusCode: 200))
            }
            if url.contains("revoke") { return (Data(), httpResponse(statusCode: await revoke())) }
            return (Data(#"{"sub":"\#(account)"}"#.utf8), httpResponse(statusCode: 200))
        }
    }

    // catches (WP-181): an unfinished sign-out forgotten when another account
    // connects or signs out after it, leaving the first one's grant alive.
    @Test("another account doesn't end an unfinished sign-out")
    func unfinishedSignOutsAreKeptApart() async throws {
        let answers = AnswerQueue([503, 503, 503, 200, 200])
        let http = Self.google(account: "B", revoke: { await answers.next() })
        let store = FakeTokenStore(refreshToken: "refresh-A", accountID: "A")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await #expect(throws: GoogleAuthError.revocationFailed(status: 503)) { try await manager.revokeRefreshToken() }

        try await manager.completeConsent(code: "c", codeVerifier: "v", redirectURI: "r")
        #expect(try await store.pendingRevocations() == [PendingRevocation(token: "refresh-A", accountID: "A")])
        #expect(try await store.accountID() == "B")

        await #expect(throws: GoogleAuthError.revocationFailed(status: 503)) { try await manager.revokeRefreshToken() }
        #expect(try await store.pendingRevocations().map(\.token) == ["refresh-A", "refresh-B"])
        #expect(try await manager.finishPendingRevocation() == .revoked)
        #expect(try await store.pendingRevocations().isEmpty)
        #expect(await http.requestCount(urlContains: "revoke") == 5)
    }

    // catches: one that keeps failing holding up the others.
    @Test("each unfinished sign-out is tried, whatever the others do")
    func oneFailureDoesNotHoldUpTheRest() async throws {
        let answers = AnswerQueue([503, 200])
        let http = Self.google(account: "B", revoke: { await answers.next() })
        let store = FakeTokenStore(pending: ["1", "2"].map { PendingRevocation(token: $0, accountID: $0) })
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await #expect(throws: GoogleAuthError.revocationFailed(status: 503)) { try await manager.finishPendingRevocation() }
        #expect(try await store.pendingRevocations().map(\.token) == ["1"])
    }

    // catches (WP-181): a connection from before WP-178 never learning whose
    // it is, so that another account is accepted over its data; asking again
    // each time; or an ID left after signing out.
    @Test("an older connection learns whose it is, once")
    func anOlderConnectionLearnsItsAccount() async throws {
        let http = Self.google(account: "A", revoke: { 200 })
        let store = FakeTokenStore(refreshToken: "refresh-A")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await manager.learnAccountID()
        #expect(try await store.accountID() == "A")
        await manager.learnAccountID()
        #expect(await http.requestCount(urlContains: "userinfo") == 1)

        _ = try await manager.revokeRefreshToken()
        await manager.learnAccountID()
        #expect(try await store.accountID() == nil)
        #expect(await http.requestCount(urlContains: "userinfo") == 1)
    }

    // catches (WP-181): a sign-in while the app asks whose the stored one is:
    // another account accepted over its data, or the wrong ID written last.
    // Also whether a sign-in asks at all when nothing did before it.
    @Test("a consent knows whose the older connection is", arguments: [false, true])
    func aConsentWaitsForTheLookup(isLookupUnderWay: Bool) async throws {
        let tokenEndpoint = Self.testConfig.tokenEndpoint
        let held = HeldResponse()
        let http = RecordingHTTPSession { request, earlier in
            if request.url?.absoluteString == tokenEndpoint {
                return (Self.tokenResponseJSON(accessToken: "a", refreshToken: "refresh-B"), httpResponse(statusCode: 200))
            }
            // The first question is about the stored grant, the next about the new one.
            if earlier.filter({ $0.url?.absoluteString.contains("userinfo") == true }).count > 1 {
                return (Data(#"{"sub":"B"}"#.utf8), httpResponse(statusCode: 200))
            }
            await held.enter()
            return (Data(#"{"sub":"A"}"#.utf8), httpResponse(statusCode: 200))
        }
        let store = FakeTokenStore(refreshToken: "refresh-A")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        let lookup = isLookupUnderWay ? Task { await manager.learnAccountID() } : nil
        if isLookupUnderWay { await held.waitUntilEntered() }
        let consent = Task {
            await manager.consentWillBegin()
            try await manager.completeConsent(code: "c", codeVerifier: "v", redirectURI: "r")
        }
        await held.waitUntilEntered()
        await held.open()
        await #expect(throws: GoogleAuthError.differentAccount) { try await consent.value }
        await lookup?.value
        #expect(try await store.accountID() == "A")
        await manager.consentDidEnd()
    }

    // catches (WP-181): an ID written for a grant signed out meanwhile.
    @Test("signing out during the lookup leaves no account")
    func signingOutDuringTheLookup() async throws {
        let tokenEndpoint = Self.testConfig.tokenEndpoint
        let held = HeldResponse()
        let http = RecordingHTTPSession { request, _ in
            let url = request.url?.absoluteString ?? ""
            if url == tokenEndpoint { return (Self.tokenResponseJSON(accessToken: "a"), httpResponse(statusCode: 200)) }
            if url.contains("userinfo") { await held.enter() }
            return (Data(#"{"sub":"A"}"#.utf8), httpResponse(statusCode: 200))
        }
        let store = FakeTokenStore(refreshToken: "refresh-A")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        let lookup = Task { await manager.learnAccountID() }
        await held.waitUntilEntered()
        #expect(try await manager.revokeRefreshToken() == .revoked)
        await held.open()
        await lookup.value
        #expect(try await store.accountID() == nil)
    }

    // catches (WP-181): a sign-out during a retry of an earlier one, which has
    // read its list already, reported as done without asking Google.
    @Test("a sign-out during a retry is told to Google too")
    func signingOutDuringARetry() async throws {
        let held = HeldResponse()
        let http = RecordingHTTPSession { request, earlier in
            if earlier.count == 1 { await held.enter() }
            return (Data(), httpResponse(url: request.url!, statusCode: 200))
        }
        let store = FakeTokenStore(
            refreshToken: "refresh-B", pending: [PendingRevocation(token: "refresh-A", accountID: "A")], accountID: "B"
        )
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        let retry = Task { try await manager.finishPendingRevocation() }
        await held.waitUntilEntered()
        let signOut = Task { try await manager.revokeRefreshToken() }
        while try await store.refreshToken() != nil { await Task.yield() }
        await held.open()
        #expect(try await signOut.value == .revoked)
        _ = try await retry.value
        #expect(try await store.pendingRevocations().isEmpty)
        let told = await http.requests.map { Self.parseFormBody($0.httpBody ?? Data())["token"] }
        #expect(told == ["refresh-A", "refresh-B"])
    }

    // catches: the reinstall's first opening waiting for the network, or
    // losing whose sign-in it was.
    @Test("a grant is set aside without the network")
    func setAsideNeedsNoNetwork() async throws {
        let http = RecordingHTTPSession { _, _ in fatalError("no network expected") }
        let store = FakeTokenStore(refreshToken: "refresh-A", accountID: "A")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        #expect(try await manager.setGrantAside())
        #expect(try await store.refreshToken() == nil)
        #expect(try await store.accountID() == nil)
        #expect(try await store.pendingRevocations() == [PendingRevocation(token: "refresh-A", accountID: "A")])
        #expect(try await !manager.setGrantAside())
    }

    // catches: the token a WP-178 build stored as bare text read as nothing.
    @Test("the Keychain's text reads back, WP-178's too")
    func pendingRevocationText() throws {
        let list = [PendingRevocation(token: "1//a", accountID: "A"), PendingRevocation(token: "1//b", accountID: nil)]
        #expect(try PendingRevocation.list(from: PendingRevocation.text(of: list)) == list)
        #expect(try PendingRevocation.text(of: []) == nil)
        #expect(PendingRevocation.list(from: nil).isEmpty)
        #expect(PendingRevocation.list(from: "1//bare") == [PendingRevocation(token: "1//bare", accountID: nil)])
    }

    // catches (WP-178): a work account picked by mistake signing the
    // connected one out, or its own unused grant left alive.
    @Test("a refused work account leaves the connected one alone")
    func aWorkAccountLeavesTheConnectedOne() async throws {
        let tokenEndpoint = Self.testConfig.tokenEndpoint
        let http = RecordingHTTPSession { request, _ in
            if request.url?.absoluteString == tokenEndpoint {
                return (Self.tokenResponseJSON(accessToken: "a", refreshToken: "work"), httpResponse(statusCode: 200))
            }
            return (Data(#"{"sub":"9","hd":"example.com"}"#.utf8), httpResponse(statusCode: 200))
        }
        let store = FakeTokenStore(refreshToken: "first", accountID: "12345")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await #expect(throws: GoogleAuthError.workspaceAccountUnsupported) {
            try await manager.completeConsent(code: "c", codeVerifier: "v", redirectURI: "r")
        }
        #expect(try await store.refreshToken() == "first")
        let revoked = await http.requests.last { $0.url?.absoluteString.contains("revoke") == true }
        #expect(Self.parseFormBody(revoked?.httpBody ?? Data()) == ["token": "work"])
    }

    @Test("nothing stored is success without a request")
    func revocationNothingStored() async throws {
        let http = RecordingHTTPSession { _, _ in fatalError("no network expected") }
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: FakeTokenStore())
        #expect(try await manager.revokeRefreshToken() == .nothingStored)
        #expect(await http.requestCount(urlContains: "revoke") == 0)
    }

    @Test("non-200 revocation still clears locally and reports the status")
    func revocationFailureStillClears() async throws {
        let http = RecordingHTTPSession { request, _ in
            (Data(), httpResponse(url: request.url!, statusCode: 400))
        }
        let store = FakeTokenStore(refreshToken: "refresh-abc")
        let manager = GoogleAuthManager(config: Self.testConfig, httpSession: http, tokenStore: store)
        await #expect(throws: GoogleAuthError.revocationFailed(status: 400)) {
            try await manager.revokeRefreshToken()
        }
        #expect(try await store.refreshToken() == nil)
    }
}
