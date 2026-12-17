// GoogleHealthClientConfig.swift
//
// WP-05 (implementation-plan.md) / base-knowledge.md §2: "Base URL:
// https://health.googleapis.com/v4/."

import Foundation

nonisolated public struct GoogleHealthClientConfig: Sendable {
    public var baseURL: String
    public var backoff: BackoffPolicy
    /// The zone civil filter times and daily dates are read in -- the user's,
    /// since the API's civil times are the wearer's local clock. The default
    /// follows the phone's zone as it changes (WP-127): `.current` is a
    /// snapshot, and the client lives as long as the app, so after a flight
    /// it kept filtering in the zone the app was launched in.
    public var civilTimeZone: TimeZone

    /// The only base URL production code may use (third-party F13): the
    /// legacy Fitbit Web API host is unrepresentable as a default, and
    /// the reconcile test below proves requests actually go here.
    public static let defaultBaseURL = "https://health.googleapis.com/v4/"

    public init(
        baseURL: String = GoogleHealthClientConfig.defaultBaseURL,
        backoff: BackoffPolicy = BackoffPolicy(),
        civilTimeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.baseURL = baseURL
        self.backoff = backoff
        self.civilTimeZone = civilTimeZone
    }
}
