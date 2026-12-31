// GoogleHealthClient.swift (DataClient)
//
// WP-05 (implementation-plan.md): paged, resilient, normalized reads from
// `health.googleapis.com/v4/`. Named to match architecture.md §2's module
// map ("Key types: ... `GoogleHealthClient`, `GoogleDataPoint`") -- yes, the
// same name as the package/module itself; Swift permits this (see
// progress.md's WP-05 note if this ever needs revisiting).
//
// WP-51: requests and responses follow the published v4 reference -- see
// `GoogleDataTypeSchema.swift`, which holds every per-type fact (read
// method, filter field, response fields, units). Reads are
// `GET users/me/dataTypes/{kebab-type}/dataPoints:reconcile` (or plain
// `dataPoints` for the few non-reconcilable types) with an AIP-160 `filter`
// time window and an empty body.
//
// Concurrency: WP-05 step 6 ("All calls @concurrent/nonisolated"). This
// package's default isolation is `MainActor` (Package.swift), so without an
// explicit override, an `async` method on this struct would hop to the main
// actor before running -- wrong for network I/O. `@concurrent` forces
// execution on the concurrent thread pool regardless of the caller's
// isolation, matching architecture.md §3 ("networking ... is `@concurrent`").

import CoreModel
import Foundation

nonisolated public struct GoogleHealthClient: Sendable {
    private let config: GoogleHealthClientConfig
    private let httpSession: any HTTPSession
    private let auth: GoogleAuthManager
    private let sleeper: any BackoffSleeper
    private let jitter: any JitterSource

    public init(
        config: GoogleHealthClientConfig = .init(),
        httpSession: any HTTPSession,
        auth: GoogleAuthManager,
        sleeper: any BackoffSleeper = SystemSleeper(),
        jitter: any JitterSource = SystemJitterSource()
    ) {
        self.config = config
        self.httpSession = httpSession
        self.auth = auth
        self.sleeper = sleeper
        self.jitter = jitter
    }

    /// `reconcile` — the merged, de-duplicated read path (architecture.md D1).
    /// The **only** read this app uses for device data. A type that isn't
    /// reconcilable is listed instead (`GoogleDataTypeSchema.endpoint`); a
    /// type that isn't readable as data points at all throws
    /// `.notAvailableFromGoogle`.
    @concurrent
    public func reconcile(type: GoogleDataType, since: Date, until: Date, pageToken: String? = nil) async throws(GoogleHealthClientError) -> Page {
        guard let schema = GoogleDataTypeSchema.schema(for: type) else { throw .notAvailableFromGoogle }
        let page = try await fetchPage(schema: schema, since: since, until: until, pageToken: pageToken)
        return schema.holdingToWindow(page, until: until)
    }

    // MARK: - Fetch + resilience (WP-05 step 5)

    private func fetchPage(
        schema: GoogleDataTypeSchema,
        since: Date,
        until: Date,
        pageToken: String?
    ) async throws(GoogleHealthClientError) -> Page {
        var attempt = 1
        var retriedAfter401 = false
        var retriedTransport = false
        // `type.endpointName` is a user-declared computed property in
        // CoreModel, which -- like this package -- opts into
        // `.defaultIsolation(MainActor.self)` (architecture.md §3), so
        // reading it requires an actor hop; resolved once here rather than
        // on every retry through the loop below.
        let endpointName = await schema.type.endpointName

        while true {
            // Cooperative probe: a cancel landing anywhere except the
            // backoff sleep below (the dominant window is the in-flight
            // request, not the sleep) must surface as `.cancelled`, not
            // ride the next await into a `.transport` error row.
            guard !Task.isCancelled else { throw .cancelled }

            let token: String
            do {
                token = try await auth.validAccessToken()
            } catch {
                throw Self.clientError(forTokenFailure: error, callerCancelled: Task.isCancelled)
            }

            let request = buildRequest(endpointName: endpointName, schema: schema, since: since, until: until, pageToken: pageToken, bearerToken: token)

            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await httpSession.send(request)
            } catch is CancellationError {
                throw .cancelled
            } catch let urlError as URLError where urlError.code == .cancelled {
                // URLSession reports cancellation as a value, not a throw
                // of `CancellationError` -- without this arm every
                // expiration-handler cancel during a live request becomes a
                // red dashboard row.
                throw .cancelled
            } catch let urlError as URLError where Self.isTransient(urlError) && !retriedTransport {
                // WP-71: a dropped connection gets one retry after a short
                // wait -- a Wi-Fi to cellular hand-off used
                // to fail the whole type until the next sync.
                retriedTransport = true
                try await backoffSleep(seconds: config.backoff.delay(forAttempt: 1, retryAfter: nil, jitterFraction: jitter.nextFraction()))
                continue
            } catch {
                throw .transport(String(describing: Swift.type(of: error)))
            }

            switch response.statusCode {
            case 200..<300:
                return try decodePage(data, schema: schema)

            case 403:
                throw .permissionDenied

            case 401:
                guard !retriedAfter401 else { throw .unauthorized }
                retriedAfter401 = true
                do {
                    _ = try await auth.forceRefresh()
                } catch {
                    throw Self.clientError(forTokenFailure: error, callerCancelled: Task.isCancelled)
                }
                continue

            case 429, 500...599:
                guard attempt < config.backoff.maxAttempts else {
                    throw response.statusCode == 429 ? .rateLimited : .server(status: response.statusCode)
                }
                let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                try await backoffSleep(seconds: config.backoff.delay(forAttempt: attempt, retryAfter: retryAfter, jitterFraction: jitter.nextFraction()))
                attempt += 1
                continue

            default:
                throw .server(status: response.statusCode)
            }
        }
    }

    /// Why no access token could be had, as the read's own error (WP-128).
    /// Only a grant that is gone is `.unauthorized`. Every failure used to
    /// be: a sync that began offline with an expired token (any sync after
    /// an hour's pause) showed each type as unauthorized, as if the Google
    /// connection were broken. Exhaustive, so a new auth error is placed
    /// here on purpose.
    ///
    /// `callerCancelled` comes first: the refresh runs in a task of its own
    /// that the caller's cancellation doesn't reach, so a sync iOS is
    /// winding down sees the refresh fail on its own terms. That is a stop
    /// (`.cancelled`), not a red row for whatever the refresh died of.
    static func clientError(forTokenFailure error: GoogleAuthError, callerCancelled: Bool) -> GoogleHealthClientError {
        guard !callerCancelled else { return .cancelled }
        return switch error {
        // The refresh request got no response, or the Keychain couldn't be
        // read (a Keychain fault: its items are readable once the phone
        // has been unlocked after a restart). Nothing is wrong with the
        // grant.
        case .transport(let typeName): .transport(typeName)
        case .tokenStorageFailure: .transport("tokenStorageFailure")
        // Google's token endpoint is throttling, or failing.
        case .tokenExchangeFailed(status: 429): .rateLimited
        case .tokenExchangeFailed(let status) where (500...599).contains(status): .server(status: status)
        case .invalidResponse: .decodingFailed("token response not understood")
        // The grant is gone or was refused. The consent-flow errors can't
        // come from a refresh; they read as no grant.
        case .reconsentRequired, .missingRefreshToken, .tokenExchangeFailed, .workspaceAccountUnsupported,
             .differentAccount, .revocationFailed, .invalidRedirect, .consentCancelled, .consentUnavailable:
            .unauthorized
        }
    }

    /// Sleeps before a retry. Never `try?` a backoff sleep: swallowing
    /// cancellation burns the remaining attempts back-to-back with no
    /// delay, against a server that just rate-limited us, in the exact
    /// window the system is winding us down.
    private func backoffSleep(seconds: Double) async throws(GoogleHealthClientError) {
        do {
            try await sleeper.sleep(seconds: seconds)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .transport(String(describing: Swift.type(of: error)))
        }
    }

    /// Whether a request that got no response is worth one more try: the
    /// connection dropped, or the network wasn't there for a moment -- all
    /// of which fail fast. Not a timeout (WP-74): it already waited the
    /// whole request timeout, and waiting it again burned the background
    /// time a sync left running has. Anything else (a TLS failure, a bad
    /// URL) fails the same way again.
    nonisolated static func isTransient(_ error: URLError) -> Bool {
        switch error.code {
        case .networkConnectionLost, .notConnectedToInternet,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            true
        default:
            false
        }
    }

    // MARK: - Request building

    func buildRequest(
        endpointName: String,
        schema: GoogleDataTypeSchema,
        since: Date,
        until: Date,
        pageToken: String?,
        bearerToken: String
    ) -> URLRequest {
        var components = URLComponents(
            string: config.baseURL + "users/me/dataTypes/\(endpointName)/dataPoints\(schema.endpoint.rawValue)"
        )!
        var items = [
            URLQueryItem(name: "filter", value: schema.filter(since: since, until: until, timeZone: config.civilTimeZone)),
            URLQueryItem(name: "pageSize", value: String(schema.pageSize)),
        ]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - Decoding

    /// `decodePage` for a type, looking up its schema (tests decode fixtures
    /// by type).
    func decodePage(_ data: Data, type: GoogleDataType) throws(GoogleHealthClientError) -> Page {
        guard let schema = GoogleDataTypeSchema.schema(for: type) else { throw .notAvailableFromGoogle }
        return try decodePage(data, schema: schema)
    }

    /// Failures name the type and the missing field -- never a value -- so a
    /// schema mismatch shows up in the Sync Log as a readable reason.
    func decodePage(_ data: Data, schema: GoogleDataTypeSchema) throws(GoogleHealthClientError) -> Page {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw .decodingFailed("invalid JSON")
        }
        guard let dict = object as? [String: Any] else {
            throw .decodingFailed("expected a top-level JSON object")
        }
        let nextPageToken = (dict["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let rawPoints = (dict["dataPoints"] as? [[String: Any]]) ?? []
        var points: [GoogleDataPoint] = []
        points.reserveCapacity(rawPoints.count)
        for rawPoint in rawPoints {
            points.append(try decodeDataPoint(rawPoint, schema: schema))
        }
        if Self.noPointCarriesAValue(points, schema: schema) {
            throw .decodingFailed("\(schema.type.rawValue): none of \(schema.values.map(\.outKey).joined(separator: ", ")) found")
        }
        return Page(points: points, nextPageToken: nextPageToken)
    }

    /// Whether a page's fields are ones we don't recognise: it has points,
    /// its type reads values, and not one point resolved any. That is a
    /// renamed field (the pre-WP-51 bug class), named in the Sync Log with
    /// the cursor held, rather than a run that skips every point.
    ///
    /// Asked of the page, not of each point (WP-126): one point without its
    /// values among others that have them is that point's own gap. It
    /// decodes with no values and the mapper skips it, counted in the log.
    /// Thrown per point, it failed the page and so the run; the cursor held,
    /// every later window held the same point, and the type never synced
    /// again. A type whose values are extras is never judged
    /// (`GoogleDataTypeSchema.valuesAreOptional`).
    ///
    /// The limit: a point without values that is alone on its page still
    /// fails it, since nothing tells it from a renamed field. For a type of
    /// a few points a window (weight, a nutrition entry) that holds the
    /// type until a point with values shares the window.
    static func noPointCarriesAValue(_ points: [GoogleDataPoint], schema: GoogleDataTypeSchema) -> Bool {
        guard !schema.values.isEmpty, !schema.valuesAreOptional, !points.isEmpty else { return false }
        return points.allSatisfy(\.values.isEmpty)
    }

    private func decodeDataPoint(_ raw: [String: Any], schema: GoogleDataTypeSchema) throws(GoogleHealthClientError) -> GoogleDataPoint {
        let label = schema.type.rawValue
        guard let body = raw[schema.unionKey] as? [String: Any] else {
            throw .decodingFailed("\(label): missing \(schema.unionKey)")
        }
        let (start, end) = try times(of: body, schema: schema)

        var values: [String: Double] = [:]
        for rule in schema.values {
            if let number = GoogleValueReader.read(rule.source, in: body) {
                values[rule.outKey] = number * rule.scale
            }
        }
        // No value resolved is not a failure here: `decodePage` judges the
        // page as a whole (`noPointCarriesAValue`).

        let sessionPayload = schema.keepsPayload
            ? try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            : nil

        return GoogleDataPoint(
            id: Self.pointID(raw: raw, body: body, schema: schema, start: start, end: end),
            dataType: schema.type,
            start: start,
            end: end,
            source: Self.source(from: raw),
            values: values,
            sessionPayload: sessionPayload,
            utcOffset: Self.utcOffset(of: body, schema: schema)
        )
    }

    /// `sampleTime.utcOffset` in seconds (a protobuf Duration, e.g.
    /// "-25200s"), or `nil` when the type has no sample time, the field is
    /// absent, or it isn't a plausible offset (beyond ±14 h).
    static func utcOffset(of body: [String: Any], schema: GoogleDataTypeSchema) -> TimeInterval? {
        guard schema.time == .sampleTime,
              let sample = body["sampleTime"] as? [String: Any],
              let text = sample["utcOffset"] as? String,
              text.hasSuffix("s"),
              let seconds = Double(text.dropLast()),
              seconds.isFinite, abs(seconds) <= 14 * 3600
        else { return nil }
        return seconds
    }

    private func times(of body: [String: Any], schema: GoogleDataTypeSchema) throws(GoogleHealthClientError) -> (Date, Date) {
        let label = schema.type.rawValue
        switch schema.time {
        case .observationInterval, .session, .sleepSession, .ecgSession:
            guard let interval = body["interval"] as? [String: Any],
                  let start = (interval["startTime"] as? String).flatMap(ISO8601Formatting.date(from:)),
                  let end = (interval["endTime"] as? String).flatMap(ISO8601Formatting.date(from:))
            else { throw .decodingFailed("\(label): missing interval.startTime/endTime") }
            return (start, end)
        case .sampleTime:
            guard let sample = body["sampleTime"] as? [String: Any],
                  let time = (sample["physicalTime"] as? String).flatMap(ISO8601Formatting.date(from:))
            else { throw .decodingFailed("\(label): missing sampleTime.physicalTime") }
            return (time, time)
        case .date:
            guard let (year, month, day) = Self.civilDate(of: body) else {
                throw .decodingFailed("\(label): missing date")
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = config.civilTimeZone
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  let end = calendar.date(byAdding: .day, value: 1, to: start)
            else { throw .decodingFailed("\(label): invalid date") }
            // A daily summary spans its civil day.
            return (start, end)
        }
    }

    /// A daily summary's `date` {year, month, day}: read once, for its
    /// interval (`times`) and its ID (`pointID`), so the two can't come to
    /// read it differently.
    static func civilDate(of body: [String: Any]) -> (year: Int, month: Int, day: Int)? {
        guard let date = body["date"] as? [String: Any],
              let year = date["year"] as? Int, let month = date["month"] as? Int, let day = date["day"] as? Int
        else { return nil }
        return (year, month, day)
    }

    /// Stable across syncs, which is what the pipeline's "already written"
    /// check keys on: the API's own name when it gives one (only some types
    /// do), else type + interval (+ the discriminator, e.g. the heart-rate
    /// zone). Reconciled points never overlap within a type, so that's unique.
    ///
    /// A daily summary is keyed on its civil date, as the API states it
    /// (WP-127). Its interval is that day in the phone's zone, so the
    /// interval's milliseconds changed with the zone: after a flight the
    /// days in the lookback came back under new IDs and were written to
    /// Apple Health a second time.
    static func pointID(raw: [String: Any], body: [String: Any], schema: GoogleDataTypeSchema, start: Date, end: Date) -> String {
        for key in ["dataPointName", "name"] {
            if let name = raw[key] as? String, !name.isEmpty { return name }
        }
        if schema.time == .date, let (year, month, day) = civilDate(of: body) {
            return String(format: "%@/%04d-%02d-%02d", schema.type.rawValue, year, month, day)
        }
        var id = "\(schema.type.rawValue)/\(Int64(start.timeIntervalSince1970 * 1000))-\(Int64(end.timeIntervalSince1970 * 1000))"
        if let key = schema.idDiscriminator, let part = body[key].map({ "\($0)" }) {
            id += "/\(part)"
        }
        return id
    }

    /// The interval of the point behind an ID that `pointID` derived from
    /// it, or nil for any other ID (an API name, a daily summary's date).
    /// The watch-conflict cleanup asks, to know whether a window will
    /// return the point again (WP-131). Reads exactly the shape `pointID`
    /// writes: `type/startMs-endMs`, with or without a discriminator after
    /// it.
    public static func interval(ofDerivedID id: String) -> (start: Date, end: Date)? {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, GoogleDataType(rawValue: String(parts[0])) != nil else { return nil }
        // Split at the dash after the first character: a start before 1970
        // is negative, and its sign is not the separator.
        let interval = parts[1]
        guard let dash = interval.dropFirst().firstIndex(of: "-"),
              let startMs = Int64(interval[..<dash]),
              let endMs = Int64(interval[interval.index(after: dash)...])
        else { return nil }
        return (Date(timeIntervalSince1970: Double(startMs) / 1000), Date(timeIntervalSince1970: Double(endMs) / 1000))
    }

    /// Listed points carry `dataSource`; reconciled points don't (the merge
    /// has no single source), so they're labelled as Google Health.
    static func source(from raw: [String: Any]) -> DataSource {
        guard let dict = raw["dataSource"] as? [String: Any] else {
            return DataSource(platform: "Google Health", deviceDisplayName: nil, recordingMethod: nil)
        }
        let device = dict["device"] as? [String: Any]
        return DataSource(
            platform: dict["platform"] as? String,
            deviceDisplayName: device?["displayName"] as? String,
            recordingMethod: dict["recordingMethod"] as? String
        )
    }
}

/// Reads numbers out of a union object: JSON numbers or int64-as-string
/// (the API sends `count`, `beatsPerMinute` ... as strings). Booleans are
/// never numbers here.
nonisolated enum GoogleValueReader {
    static func read(_ source: GoogleValueRule.Source, in body: [String: Any]) -> Double? {
        switch source {
        case .path(let path):
            var node: Any? = body
            for key in path { node = (node as? [String: Any])?[key] }
            return number(node)
        case .nutrient(let name):
            let nutrients = body["nutrients"] as? [[String: Any]] ?? []
            guard let match = nutrients.first(where: { ($0["nutrient"] as? String) == name }) else { return nil }
            return number((match["quantity"] as? [String: Any])?["grams"])
        case .sum(let array, let field):
            let items = body[array] as? [[String: Any]] ?? []
            let parts = items.compactMap { number($0[field]) }
            return parts.isEmpty ? nil : parts.reduce(0, +)
        }
    }

    static func number(_ value: Any?) -> Double? {
        if let string = value as? String { return Double(string) }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.doubleValue
        }
        return nil
    }
}
