// FakeTokenStore.swift
//
// In-memory `GoogleTokenStoring` fake (task brief: "test against a fake"
// rather than the real Keychain, which can't run in this unsigned test
// process -- see KeychainStore+GoogleTokenStoring.swift's header).

import GoogleHealthClient

actor FakeTokenStore: GoogleTokenStoring {
    private var storedRefreshToken: String?
    private var storedAccessToken: String?
    private var pending: [PendingRevocation]
    private var account: String?

    init(refreshToken: String? = nil, accessToken: String? = nil, pending: [PendingRevocation] = [], accountID: String? = nil) {
        self.pending = pending
        account = accountID
        self.storedRefreshToken = refreshToken
        self.storedAccessToken = accessToken
    }

    func refreshToken() async throws -> String? { storedRefreshToken }
    func setRefreshToken(_ value: String?) async throws { storedRefreshToken = value }

    func accessToken() async throws -> String? { storedAccessToken }
    func setAccessToken(_ value: String?) async throws { storedAccessToken = value }

    func pendingRevocations() async throws -> [PendingRevocation] { pending }
    func changePendingRevocations(_ change: @Sendable ([PendingRevocation]) -> [PendingRevocation]) async throws {
        pending = change(pending)
    }

    func accountID() async throws -> String? { account }
    func setAccountID(_ value: String?) async throws { account = value }
}
