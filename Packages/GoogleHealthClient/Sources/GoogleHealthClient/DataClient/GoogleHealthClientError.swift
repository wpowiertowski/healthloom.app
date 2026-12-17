// GoogleHealthClientError.swift
//
// WP-05 (implementation-plan.md): typed errors for the data client. Like
// `GoogleAuthError`, never carries a bearer token; only status codes and
// short, fixed descriptions.

nonisolated public enum GoogleHealthClientError: Error, Sendable, Equatable {
    /// A request failed with 401 even after one forced token refresh + retry
    /// (WP-05 step 5), or there is no usable Google grant to get a token
    /// from. A token refresh that failed for another reason (offline, the
    /// token endpoint down) is that reason, not this
    /// (`GoogleHealthClient.clientError(forTokenFailure:)`).
    case unauthorized

    /// 429 persisted through `BackoffPolicy.maxAttempts` attempts.
    case rateLimited

    /// 403 (Google's `PERMISSION_DENIED`): the account hasn't granted the
    /// scope this type is read under (WP-52: onboarding asked only for the
    /// core types' scopes, and ECG came back as a bare 403). Named so the
    /// Sync Log points at the permission instead of a status code. Not
    /// retried: asking again can't grant it.
    case permissionDenied

    /// 5xx persisted through `BackoffPolicy.maxAttempts` attempts, or any
    /// other non-2xx/401/403/429/5xx status.
    case server(status: Int)

    /// The response body wasn't valid/expected JSON. Carries a short, fixed
    /// reason string -- never the raw payload (which could echo request
    /// content back) or any part of the request.
    case decodingFailed(String)

    /// The type isn't readable as data points (WP-51): Google offers it only
    /// through roll-ups (`total_calories`), or it isn't a time series at all
    /// (`food`). Named so the Sync Log says so instead of showing an error code.
    case notAvailableFromGoogle

    /// No HTTP response was produced at all (offline, DNS failure, ...).
    /// Carries only the underlying error's type name -- or
    /// `"tokenStorageFailure"` when no request could be made because the
    /// Keychain holding the Google token couldn't be read.
    case transport(String)

    /// The request was cancelled (e.g. `BGAppRefreshTask.expirationHandler`)
    /// while backing off. A dedicated case -- not `.transport` -- so
    /// callers (and the sync log) can tell "asked to stop" apart from "the
    /// network failed". This toolchain's typed-`throws` does not admit a
    /// bare `CancellationError`, so cancellation surfaces as this instead
    /// of being swallowed by `try?`.
    case cancelled
}
