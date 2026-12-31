// GoogleAuthManager.swift
//
// WP-04 (implementation-plan.md): consent, token exchange, silent refresh,
// Workspace detection. Everything in this file is pure/injectable and runs
// on both iOS and macOS (the task brief: "the PKCE math, URL building, token
// exchange, refresh single-flight, and Workspace detection must all be
// pure/injectable and fully tested on macOS"). The one iOS-only piece --
// presenting `ASWebAuthenticationSession` -- lives in
// `GoogleAuthManager+Consent.swift`, guarded `#if os(iOS)`, and calls back
// into `completeConsent(code:codeVerifier:redirectURI:)` below.
//
// Concurrency: an `actor`, matching architecture.md §3's list of
// actor-isolated off-main types. All token state (cached access token,
// expiry, granted scopes, in-flight refresh) is actor-isolated so concurrent
// callers are naturally serialized -- the single-flight refresh (WP-04 step
// 3) falls out of that serialization rather than needing a separate lock.

import CoreModel
import Foundation

public actor GoogleAuthManager {
    /// Cached access token is treated as usable if it has more than this
    /// many seconds left before expiry (WP-04 step 3's "expiry margin").
    static let expiryMargin: TimeInterval = 60

    private let config: GoogleAuthConfig
    private let httpSession: any HTTPSession
    private let tokenStore: any GoogleTokenStoring
    private let clock: any TokenClock

    private var cachedAccessToken: String?
    private var cachedExpiry: Date?
    private(set) var grantedScopes: Set<String> = []

    /// The in-flight refresh, if any. Concurrent callers to `validAccessToken()`
    /// / `forceRefresh()` that find this non-nil await the same `Task` instead
    /// of starting their own refresh (WP-04 step 3: "single-flight").
    private var refreshTask: Task<String, Error>?

    /// How the stored grant last changed under a request in flight
    /// (WP-132): removed by `revokeRefreshToken`, or replaced by a new
    /// consent.
    private enum GrantChange {
        case revoked
        case consented
    }

    /// Counts every such change. A refresh, or a consent, reads it before
    /// its requests and again after: if it moved, the tokens in hand belong
    /// to a grant that is gone or superseded, and they are dropped.
    private var grantChanges = 0
    private var lastGrantChange: GrantChange?
    /// Revokes between their first line and their return. No refresh starts
    /// meanwhile: it would read the stored token the revoke is about to
    /// delete, and a count taken after the revoke's own bump would never
    /// see it move.
    private var revokesInFlight = 0
    /// Consents between opening Google's page and the stored grant (WP-178).
    /// An earlier revocation isn't retried meanwhile: arriving at Google
    /// after the new grant, it would end that too.
    private var consentsInFlight = 0
    /// The retry of earlier revocations under way, if any: a consent waits
    /// for it, whoever started it.
    private var pendingRevocationTask: Task<RevocationOutcome, Error>?
    /// The one lookup of an older connection's account (WP-181).
    private var accountLookup: Task<Void, Never>?

    public init(
        config: GoogleAuthConfig,
        httpSession: any HTTPSession,
        tokenStore: any GoogleTokenStoring,
        clock: any TokenClock = SystemTokenClock()
    ) {
        self.config = config
        self.httpSession = httpSession
        self.tokenStore = tokenStore
        self.clock = clock
    }

    /// The set of full scope URLs (`GoogleOAuthScope.urlString`) granted by
    /// the most recent consent/refresh response's `scope` field. Empty until
    /// the first successful consent or refresh in this process (not
    /// persisted across launches; `missingHealthScopesAfterLoadingGrants`
    /// refreshes first so a fresh launch doesn't re-ask for granted scopes).
    public var currentGrantedScopes: Set<String> { grantedScopes }

    /// Exposed (read-only, nonisolated -- `config` is an immutable `let`) so
    /// the iOS-only `+Consent` extension, in a separate file, can read them
    /// without needing to hop onto the actor.
    nonisolated var redirectURIScheme: String { config.redirectURIScheme }
    nonisolated var redirectURI: String { config.redirectURI }

    // MARK: - Access token

    /// Presence probe (no refresh, no network): whether a refresh token is stored.
    /// Background sync gates on this to stay quiet without credentials — a skipped
    /// (or never-consented) device must not burn a wake minting per-type
    /// `.unauthorized` error rows. Fail-closed toward quiet: any store failure reads
    /// as absent (a transient Keychain failure skips one wake; the next wake retries
    /// — never an error row, never a throw out of a non-throwing pipeline).
    public func hasStoredRefreshToken() async -> Bool {
        (try? await tokenStore.refreshToken()) != nil
    }

    /// Returns a usable access token, refreshing first if the cached one is
    /// within `expiryMargin` seconds of expiring (or absent).
    public func validAccessToken() async throws(GoogleAuthError) -> String {
        if let token = cachedAccessToken,
           let expiry = cachedExpiry,
           expiry.timeIntervalSince(clock.now()) > Self.expiryMargin {
            return token
        }
        return try await coalescedRefresh()
    }

    /// Forces a refresh regardless of cached expiry. Used by `GoogleHealthClient`
    /// (the data client) after a 401 from the Health API itself -- the server
    /// may reject a token our local expiry math still considers valid (e.g.
    /// server-side revocation), so a 401 always earns one real refresh
    /// attempt (WP-05 step 5).
    func forceRefresh() async throws(GoogleAuthError) -> String {
        try await coalescedRefresh()
    }

    private func coalescedRefresh() async throws(GoogleAuthError) -> String {
        if let existing = refreshTask {
            return try await Self.awaitTyped(existing)
        }
        let task = Task<String, Error> { [self] in
            try await performRefresh()
        }
        refreshTask = task
        // Whichever call created the task is the one that clears it, after
        // its own await completes (success or failure) -- see the file
        // header for why this is race-free under actor isolation.
        do {
            let token = try await Self.awaitTyped(task)
            refreshTask = nil
            return token
        } catch {
            refreshTask = nil
            throw error
        }
    }

    /// `Task<String, Error>.value` is untyped-throwing (this toolchain's
    /// `Task` typed-throws initializer requires `Failure == any Error`
    /// unless constructed with a matching typed-throws operation in a way
    /// this package didn't get to compile cleanly); `performRefresh()`
    /// itself only ever throws `GoogleAuthError`, so this narrows the catch
    /// back to the typed error this actor's API promises.
    private static func awaitTyped(_ task: Task<String, Error>) async throws(GoogleAuthError) -> String {
        do {
            return try await task.value
        } catch let error as GoogleAuthError {
            throw error
        } catch {
            throw .transport(String(describing: type(of: error)))
        }
    }

    private func performRefresh() async throws(GoogleAuthError) -> String {
        // WP-132. Both before the first suspension, so no revoke can slip
        // between them and the stored token's read.
        guard revokesInFlight == 0 else { throw .missingRefreshToken }
        let grantBefore = grantChanges
        guard let refreshToken = try await loadRefreshToken() else {
            throw .missingRefreshToken
        }
        let request = buildTokenRequest(.refreshToken(refreshToken))
        let (data, response) = try await send(request)
        // The grant was revoked, or replaced by a new consent, while this
        // request was out (the actor is reentrant, and Disconnect & wipe
        // doesn't wait for a sync's refresh). Its answer is dropped:
        // caching it, and writing it to the Keychain below, put a token
        // back after the wipe had reported every key deleted. Before the
        // `invalid_grant` arm too, which would clear a grant consented
        // meanwhile.
        guard grantChanges == grantBefore else { throw .missingRefreshToken }
        guard response.statusCode == 200 else {
            if let errorBody = try? JSONDecoder().decode(TokenErrorResponse.self, from: data),
               errorBody.error == "invalid_grant" {
                await clearTokens()
                throw .reconsentRequired
            }
            throw .tokenExchangeFailed(status: response.statusCode)
        }
        let decoded = try decodeTokenResponse(data)
        applyTokenResponse(decoded)
        if let newRefreshToken = decoded.refreshToken {
            // Loud, not `try?`: a Keychain write failure (e.g. device locked
            // during a background refresh) must surface as a storage error,
            // not silently leave the superseded token on disk -- every later
            // refresh would then fail `invalid_grant` and sign the user out
            // with no log line explaining why.
            do {
                try await tokenStore.setRefreshToken(newRefreshToken)
            } catch {
                throw GoogleAuthError.tokenStorageFailure
            }
        }
        // The access token stays in memory (WP-178): nothing read the stored
        // copy. One an earlier version stored goes.
        try? await tokenStore.setAccessToken(nil)
        // The same, for a revoke that ran while the tokens were being
        // stored: what this refresh just cached and wrote is taken out.
        // After a new consent instead, nothing is cleared: that would take
        // the new grant with it.
        guard grantChanges == grantBefore else {
            if lastGrantChange == .revoked { await clearTokens() }
            throw .missingRefreshToken
        }
        return decoded.accessToken
    }

    private func loadRefreshToken() async throws(GoogleAuthError) -> String? {
        do {
            return try await tokenStore.refreshToken()
        } catch {
            throw .tokenStorageFailure
        }
    }

    private func applyTokenResponse(_ decoded: TokenResponse) {
        cachedAccessToken = decoded.accessToken
        cachedExpiry = clock.now().addingTimeInterval(decoded.expiresIn)
        if let scope = decoded.scope {
            grantedScopes = Set(scope.split(separator: " ").map(String.init))
        }
    }

    private func clearTokens() async {
        cachedAccessToken = nil
        cachedExpiry = nil
        grantedScopes = []
        try? await tokenStore.setRefreshToken(nil)
        try? await tokenStore.setAccessToken(nil)
    }

    // MARK: - Consent completion (called by the iOS-only presentation layer,
    // and directly by tests -- see the file header).

    /// Around a whole consent, Google's page included: whose the stored grant
    /// is, one last retry of an
    /// earlier revocation, then none until it ends (`consentsInFlight`).
    func consentWillBegin() async {
        // First, so that this consent can tell another account's apart. No
        // wait between it and the count: no lookup crosses the consent.
        await learnAccountID()
        while let accountLookup { await accountLookup.value }
        consentsInFlight += 1
        _ = try? await retryPendingRevocation()
    }

    func consentDidEnd() {
        consentsInFlight -= 1
    }

    /// Exchanges an authorization `code` (from the redirect URL) for tokens,
    /// verifies the account is not a Workspace account, and only then stores
    /// anything (WP-04 steps 2 & 5). Throws `.workspaceAccountUnsupported`
    /// (nothing stored) if the account's userinfo carries an `hd` claim --
    /// and a failed userinfo call likewise stores nothing, so a transient
    /// failure can't leave an unverified account fully authenticated.
    func completeConsent(code: String, codeVerifier: String, redirectURI: String) async throws(GoogleAuthError) {
        let grantBefore = grantChanges
        let request = buildTokenRequest(.authorizationCode(code: code, verifier: codeVerifier, redirectURI: redirectURI))
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else {
            throw .tokenExchangeFailed(status: response.statusCode)
        }
        let decoded = try decodeTokenResponse(data)
        guard let refreshToken = decoded.refreshToken else {
            throw .missingRefreshToken
        }

        // Verify BEFORE persisting: the userinfo call needs only the
        // in-memory access token. A failure here (transport, invalid
        // response) throws with nothing stored -- the next launch finds no
        // token and re-prompts, instead of syncing an unverified account.
        // The new grant isn't given back then: it may be the stored one's
        // account, and revoking one of its tokens ends all of them.
        let info = try await fetchUserInfo(accessToken: decoded.accessToken)
        let knownAccount: String?
        do {
            knownAccount = try await tokenStore.accountID()
        } catch {
            throw .tokenStorageFailure
        }
        if info.hd != nil {
            // Wipe first, even though this call stored nothing yet: a stale
            // grant from an earlier session (or an interrupted consent) may
            // still sit in the Keychain, and leaving it means the next
            // launch silently syncs under the old grant instead of landing
            // unauthenticated as this error implies.
            // Not a grant whose account is known: it was checked when it
            // was stored.
            if knownAccount == nil { await clearTokens() }
            await giveBack(refreshToken)
            throw .workspaceAccountUnsupported
        }
        // WP-178: a second account's data would be mixed into the first's.
        // Its new grant is only dropped, not given back: that would end the
        // connection its owner may have on a phone of their own.
        if let knownAccount, let account = info.sub, account != knownAccount {
            throw .differentAccount
        }

        // WP-132: a revoke ran while the code was being exchanged (a wipe
        // begun mid-consent). Nothing is stored for a grant the user has
        // just removed.
        guard grantChanges == grantBefore else {
            await giveBack(refreshToken)
            throw .consentCancelled
        }
        // From here this grant is the one: a refresh of the old grant still
        // in flight drops its answer (`performRefresh`).
        grantChanges += 1
        lastGrantChange = .consented
        let grantStored = grantChanges

        applyTokenResponse(decoded)
        do {
            // The user wants the connection again: finishing an earlier
            // revocation of this account would end this grant with it. Before
            // the grant is stored: a revoke that finds the new one keeps its own.
            try await tokenStore.changePendingRevocations { [account = info.sub] pending in
                pending.filter { $0.accountID != nil && account != nil && $0.accountID != account }
            }
            if let account = info.sub { try await tokenStore.setAccountID(account) }
            try await tokenStore.setRefreshToken(refreshToken)
        } catch {
            await clearTokens()
            // On a first connection there's no data yet that this account's ID
            // would keep another one away from.
            if knownAccount == nil { try? await tokenStore.setAccountID(nil) }
            await giveBack(refreshToken)
            throw GoogleAuthError.tokenStorageFailure
        }
        // A revoke during those writes: take out what was just stored.
        guard grantChanges == grantStored else {
            await clearTokens()
            try? await tokenStore.setAccountID(nil)
            await giveBack(refreshToken)
            throw .consentCancelled
        }
    }

    /// Ends a new grant that won't be used, as well as it can: nothing is
    /// stored for it.
    private func giveBack(_ refreshToken: String) async {
        _ = try? await send(buildRevocationRequest(refreshToken))
    }

    /// Revokes the stored refresh token (WP-35 disconnect-and-wipe). First
    /// it is taken out of use, whatever the network does: nothing syncs with
    /// it again, and no refresh in flight brings it back (WP-132,
    /// `grantChanges`). Until Google confirms, it waits in a slot of its own, only
    /// to be revoked: signing out has to end the grant at Google too
    /// (CASA 2.2.1), and without the token nobody could. `finishPendingRevocation`
    /// tries again. Callers go on with the wipe after an error.
    public func revokeRefreshToken() async throws(GoogleAuthError) -> RevocationOutcome {
        revokesInFlight += 1
        defer { revokesInFlight -= 1 }
        let isSetAside = try await setGrantAside()
        // One under way may have read the list before this token was in it.
        if let pendingRevocationTask { _ = try? await pendingRevocationTask.value }
        let outcome = try await retryPendingRevocation()
        return isSetAside ? .revoked : outcome
    }

    /// Takes the stored grant out of use without the network: it waits to be
    /// revoked. False when there is none.
    @discardableResult
    public func setGrantAside() async throws(GoogleAuthError) -> Bool {
        // First, before any suspension: a refresh or consent in flight
        // from here on drops its answer, no refresh starts until this
        // returns, and the cached token is gone even if the Keychain calls
        // below throw (the wipe's keychain step then deletes the keys
        // itself, and nothing here may go on serving the cached one).
        grantChanges += 1
        lastGrantChange = .revoked
        revokesInFlight += 1
        defer { revokesInFlight -= 1 }
        cachedAccessToken = nil
        cachedExpiry = nil
        grantedScopes = []
        do {
            guard let stored = try await tokenStore.refreshToken() else { return false }
            let account = try? await tokenStore.accountID()
            try await tokenStore.changePendingRevocations { pending in
                pending.filter { $0.token != stored } + [PendingRevocation(token: stored, accountID: account)]
            }
            try await tokenStore.setRefreshToken(nil)
            try await tokenStore.setAccessToken(nil)
            try await tokenStore.setAccountID(nil)
            return true
        } catch {
            throw .tokenStorageFailure
        }
    }

    /// Finishes a revocation Google hasn't confirmed; `.nothingStored`
    /// without one, and while the user is connecting. For every opening of
    /// the app.
    @discardableResult
    public func finishPendingRevocation() async throws(GoogleAuthError) -> RevocationOutcome {
        guard consentsInFlight == 0 else { return .nothingStored }
        return try await retryPendingRevocation()
    }

    private func retryPendingRevocation() async throws(GoogleAuthError) -> RevocationOutcome {
        let task = pendingRevocationTask ?? Task { [self] in
            defer { pendingRevocationTask = nil }
            return try await revokeStoredPending()
        }
        pendingRevocationTask = task
        do {
            return try await task.value
        } catch let error as GoogleAuthError {
            throw error
        } catch {
            throw .transport(String(describing: type(of: error)))
        }
    }

    private func revokeStoredPending() async throws(GoogleAuthError) -> RevocationOutcome {
        let pending: [PendingRevocation]
        do {
            pending = try await tokenStore.pendingRevocations()
        } catch {
            throw .tokenStorageFailure
        }
        guard !pending.isEmpty else { return .nothingStored }
        // Each one, whatever the others do; then the first failure.
        var failure: GoogleAuthError?
        for revocation in pending {
            do {
                try await revoke(revocation)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        return .revoked
    }

    private func revoke(_ revocation: PendingRevocation) async throws(GoogleAuthError) {
        let (data, response) = try await send(buildRevocationRequest(revocation.token))
        // A token Google no longer knows is as good as revoked.
        let isUnknown = response.statusCode == 400
            && (try? JSONDecoder().decode(TokenErrorResponse.self, from: data))?.error == "invalid_token"
        guard response.statusCode == 200 || isUnknown else { throw .revocationFailed(status: response.statusCode) }
        do {
            try await tokenStore.changePendingRevocations { $0.filter { $0.token != revocation.token } }
        } catch {
            throw .tokenStorageFailure
        }
    }

    /// Builds the RFC 7009 revocation POST. `nonisolated` like
    /// `buildTokenRequest` so the encoding golden test calls it directly.
    /// Takes the token as a parameter (never read from the store here) so
    /// the request carries exactly what the caller revoked -- and the token
    /// itself never appears in logs (see `GoogleAuthError`'s header).
    nonisolated func buildRevocationRequest(_ refreshToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: config.revocationEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formURLEncode(["token": refreshToken]).utf8)
        return request
    }

    /// Which account a connection made before WP-178 is for: asked once, for
    /// `completeConsent` to know it. For every opening of the app; a failure
    /// leaves it for the next.
    public func learnAccountID() async {
        guard consentsInFlight == 0 else { return }
        let lookup = accountLookup ?? Task { [self] in
            defer { accountLookup = nil }
            await lookUpAccountID()
        }
        accountLookup = lookup
        await lookup.value
    }

    private func lookUpAccountID() async {
        let grantBefore = grantChanges
        do {
            guard try await tokenStore.refreshToken() != nil, try await tokenStore.accountID() == nil else { return }
            let info = try await fetchUserInfo(accessToken: validAccessToken())
            guard let account = info.sub, grantChanges == grantBefore else { return }
            try await tokenStore.setAccountID(account)
            // Signed out during that write: the ID goes too.
            if grantChanges != grantBefore, lastGrantChange == .revoked { try await tokenStore.setAccountID(nil) }
        } catch {}
    }

    private func fetchUserInfo(accessToken: String) async throws(GoogleAuthError) -> UserInfoResponse {
        guard let url = URL(string: config.userInfoEndpoint) else { throw .invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw .invalidResponse }
        do {
            return try JSONDecoder().decode(UserInfoResponse.self, from: data)
        } catch {
            throw .invalidResponse
        }
    }

    // MARK: - Incremental scopes (WP-04 step 4)

    /// Health scopes from `requested` not already present in
    /// `grantedScopes`. Pure/testable; the iOS-only `ensure(scopes:)`
    /// (see +Consent) uses this to decide whether consent needs presenting.
    func missingHealthScopes(from requested: [GoogleDataType.Scope]) -> Set<GoogleDataType.Scope> {
        Set(requested.filter { !grantedScopes.contains(GoogleOAuthScope.urlString(for: $0)) })
    }

    /// `missingHealthScopes`, after making sure `grantedScopes` reflects this
    /// account. It isn't persisted, so on a fresh launch it's empty until a
    /// token response arrives -- and deciding then would re-ask for scopes
    /// the user granted in an earlier launch. Minting an access token first
    /// fixes that: a refresh response carries the granted `scope`. No stored
    /// credentials, or a failed refresh, leaves it empty -- consent is the
    /// right answer then anyway. Public (WP-115) so the app can list the
    /// missing scopes in Google's required disclosure before asking.
    public func missingHealthScopesAfterLoadingGrants(from requested: [GoogleDataType.Scope]) async -> Set<GoogleDataType.Scope> {
        if grantedScopes.isEmpty {
            _ = try? await validAccessToken()
        }
        return missingHealthScopes(from: requested)
    }

    // MARK: - Authorization URL (WP-04 step 2)

    /// Builds the `accounts.google.com` authorization-request URL. Pure/
    /// testable; only touches `config` (an immutable `let`), so it's safe as
    /// `nonisolated`.
    nonisolated func authorizationURL(scopes: [GoogleDataType.Scope], state: String, codeChallenge: String) -> URL {
        var components = URLComponents(string: config.authorizationEndpoint)!
        let scopeString = (scopes.map { GoogleOAuthScope.urlString(for: $0) } + config.additionalScopes)
            .joined(separator: " ")
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopeString),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            // A later consent for more scopes returns a token carrying the
            // earlier grants too. Without it the new token could hold only
            // the newly requested scopes, and since one refresh token is
            // stored, previously granted access would silently vanish.
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    /// Parses the OAuth redirect URL's `code`/`state` query items, requiring
    /// `state` to match what we sent (CSRF protection). Pure/testable; no UI
    /// dependency at all.
    nonisolated static func extractAuthorizationCode(from redirectURL: URL, expectedState: String) -> String? {
        guard let components = URLComponents(url: redirectURL, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value,
              state == expectedState
        else {
            return nil
        }
        return items.first(where: { $0.name == "code" })?.value
    }

    // MARK: - Token endpoint request encoding (WP-04 step 2/3)

    enum GrantRequest {
        case authorizationCode(code: String, verifier: String, redirectURI: String)
        case refreshToken(String)
    }

    /// Builds the `application/x-www-form-urlencoded` POST to the token
    /// endpoint. `nonisolated` (only touches immutable `config`) so the
    /// request-encoding golden test can call it directly without `await`.
    nonisolated func buildTokenRequest(_ grant: GrantRequest) -> URLRequest {
        var request = URLRequest(url: URL(string: config.tokenEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var params: [String: String] = ["client_id": config.clientID]
        switch grant {
        case .authorizationCode(let code, let verifier, let redirectURI):
            params["code"] = code
            params["code_verifier"] = verifier
            params["grant_type"] = "authorization_code"
            params["redirect_uri"] = redirectURI
        case .refreshToken(let refreshToken):
            params["refresh_token"] = refreshToken
            params["grant_type"] = "refresh_token"
        }
        request.httpBody = Data(Self.formURLEncode(params).utf8)
        return request
    }

    private nonisolated static func formURLEncode(_ params: [String: String]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        return params.sorted { $0.key < $1.key }
            .map { key, value in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(encodedKey)=\(encodedValue)"
            }
            .joined(separator: "&")
    }

    // MARK: - Networking helpers

    private func send(_ request: URLRequest) async throws(GoogleAuthError) -> (Data, HTTPURLResponse) {
        do {
            return try await httpSession.send(request)
        } catch {
            throw .transport(String(describing: type(of: error)))
        }
    }

    private func decodeTokenResponse(_ data: Data) throws(GoogleAuthError) -> TokenResponse {
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw .invalidResponse
        }
    }
}
