# Progress log

Append one entry per completed work package (agent handoff protocol,
implementation-plan.md). Newest entries at the bottom.

## WP-01 · Project skeleton + packages + CI

Built the full workspace skeleton: five local Swift packages under `Packages/`
(`CoreModel`, `Secrets`, `GoogleHealthClient`, `SyncKit`, `CoachKit`), each
`swift-tools-version: 6.2` with `platforms: [.iOS("26.0"), .macOS("26.0")]` and
the exact `swiftSettings` block from the plan (`.defaultIsolation(MainActor.self)`,
`NonisolatedNonsendingByDefault`, `InferIsolatedConformances`) on both the
library and test target, wired per architecture.md §2
(GoogleHealthClient → CoreModel+Secrets; SyncKit → CoreModel+Secrets+GoogleHealthClient;
CoachKit → CoreModel+Secrets), each with one placeholder source file and one
passing Swift Testing test; the app target `HealthLoom` (bundle id
`com.healthloom.app`, iOS 26.0 deployment target) generated via `xcodegen`
(present at `/opt/homebrew/bin/xcodegen`, v2.45.4; `tuist` not installed) from
a hand-written `project.yml` implementing WP-01 step 4: HealthKit entitlement,
honest/specific `NSHealthShareUsageDescription` / `NSHealthUpdateUsageDescription`
strings, `UIBackgroundModes: [processing]`, `BGTaskSchedulerPermittedIdentifiers:
[com.healthloom.sync.refresh]`, and a `CFBundleURLTypes` OAuth redirect scheme;
plus `.github/workflows/ci.yml` (macOS runner, per-package `swift test
-Xswiftc -warnings-as-errors` matrix job with SPM caching, then an app job
that runs `xcodegen generate` + `xcodebuild build test` on a real iOS
simulator, `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES`); and moved the two design
mockups into `Design/` via `git mv`, fixing the now-relative links in
architecture.md's companion-docs list. **Verification performed in this
session** (not just written): `swift test` passes with zero warnings in all
five packages, and `xcodebuild build test -scheme HealthLoom` passes on a real
iOS 26.4.1 simulator (toolchain found: Xcode 26.4.1 / Build 17E202, Swift
driver 6.3.1 (swiftlang-6.3.1.1.2), macOS 26.5.1 host). **Deliberate
deferrals:** no real model/keychain/networking code — every package ships
only a marker enum plus a placeholder test, per WP-01 scope; the app target is
otherwise an empty SwiftUI "hello world" (`ContentView`) since onboarding/
dashboard is WP-10. **Deviations / surprises, tracked here per the handoff
protocol's "blocked?" clause:** (1) the default `swift package init` on this
toolchain emits `swift-tools-version: 6.3`; used `6.2` as specified anyway —
it built and tested cleanly, so no downgrade was needed. (2) `.macOS("26.0")`
was added to every `Package.swift` (beyond the plan's iOS-only framing)
specifically so `swift test` runs natively on this Mac, per WP-01's own
platform-requirement note; this doesn't affect the app target, which only
consumes the iOS library products. (3) The generated `.xcodeproj` is
deliberately **not** committed (`.gitignore` excludes it) — `project.yml` is
the source of truth and CI regenerates it via `xcodegen generate`; this is
standard xcodegen practice and avoids pbxproj merge conflicts, but it's a
choice beyond what WP-01's text states outright. (4) The OAuth redirect URL
scheme (`com.healthloom.app` / `CFBundleURLName: com.healthloom.app.oauth`) is a
**placeholder** — no real Google iOS OAuth client exists yet (that's P-1.3, a
human prerequisite). WP-04 must reconcile this with whatever redirect URI the
real Google Cloud OAuth client actually issues (commonly the reversed client
ID as the scheme) before `ASWebAuthenticationSession` can work end-to-end. (5)
Locally, `xcodebuild` initially reported all destinations (device *and*
simulator) as unavailable ("iOS 26.4 is not installed") even though
`xcrun simctl list runtimes` showed iOS 26.2 installed and `-showsdks` showed
the iOS 26.4 SDK on disk — Xcode's platform-component registration was
incomplete until `xcodebuild -downloadPlatform iOS` pulled the matching
26.4.1 simulator runtime (8.46 GB); this is a local-machine environment gap,
not a project misconfiguration, but a fresh CI runner or a fresh Xcode install
could hit the same wall and should have the iOS platform pre-provisioned (GH's
hosted macOS images normally ship simulator runtimes preinstalled). (6)
`ci.yml` pins `runs-on: macos-26` and `xcode-version: "26.4"` — GitHub's
actual hosted-runner image/label for Xcode 26 was not verified against a live
GitHub Actions environment in this session (no network access to
github.com from here); whoever first runs this CI should confirm/adjust the
runner label and Xcode version pin. **Human follow-up still required per the
plan:** opening `HealthLoom.xcodeproj` in Xcode at least once to eyeball
signing/team settings before running on a physical device — not needed for
simulator builds, which already pass headlessly.

## WP-03 · Secrets — Keychain wrapper

Built `Packages/Secrets` per the plan: `public actor KeychainStore` with
`get(_:) -> String?`, `set(_:for:)`, `delete(_:)`, and
`deleteAll(matching prefix:)`; `public enum SecretKey: String` with the five
required cases (`googleRefreshToken` → `"google.refreshToken"`,
`googleAccessToken` → `"google.accessToken"`, `claudeAPIKey` →
`"provider.claude.apiKey"`, `openAIAPIKey` → `"provider.openai.apiKey"`,
`geminiAPIKey` → `"provider.gemini.apiKey"`); and `public enum SecretsError`
(`.keychain(status: OSStatus)`, `.undecodableValue`) whose `description`
renders only the OS's generic status message via `SecCopyErrorMessageString`
— never a key name or stored value, matching architecture.md D11 and the
plan's "never log values" instruction (nothing in this package logs
anything). `SecretKey`'s raw values are namespaced by a leading dot-segment
(`google.*` / `provider.*`) specifically so `deleteAll(matching: "provider.")`
removes exactly the three provider keys and `deleteAll(matching: "google.")`
removes exactly the two Google keys — verified by a dedicated round-trip
test in both directions. Every write goes through
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` with
`kSecAttrSynchronizable` explicitly `false` (`KeychainSecurityBackend.write`).
**Testing-note seam, as anticipated by the WP-03 brief:** all `SecItem*`
calls sit behind an internal `protocol KeychainBackend` (get/set/delete/
enumerate by account string); the required Swift Testing suite
(`KeychainStoreTests.swift` — set/get/delete/overwrite round-trip per key and
across all five keys, missing-key → nil, delete-when-absent is a no-op,
prefix delete both directions, prefix-with-no-match is a no-op, plus a small
namespacing-invariant suite) runs against `InMemoryKeychainBackend`, a
lock-protected in-memory fake in the test target. A second suite,
`KeychainSecurityBackendTests.swift`, is the one integration-style test that
attempts the **real** Keychain end-to-end (same round-trip, via
`KeychainSecurityBackend` pointed at a throwaway
`"com.healthloom.secrets.integration-test"` service so it can never touch a
real secret); it gates itself with a `.enabled(if:)` trait backed by a
probe (`isRealKeychainUsable()`) that attempts a real add+delete first. **On
this Mac, the probe fails and the test skips itself** with an explanatory
message rather than failing the suite — confirmed by hand with a standalone
`SecItemAdd` call outside the test harness, which returned **`OSStatus
-34018` / "A required entitlement isn't present"** (`errSecMissingEntitlement`),
exactly the failure mode the WP-03 brief warned about for unsigned `swift
test` runners on macOS. Also added `kSecUseDataProtectionKeychain: true` to
every query per the brief's suggestion, for iOS/macOS behavioral consistency
— it didn't change the entitlement outcome on this Mac (the process itself
lacks the keychain-access entitlement, which `kSecUseDataProtectionKeychain`
doesn't grant), but it's the correct flag for the app to ship with regardless
and is a no-op on iOS. **Verification performed in this session:** `swift
test -Xswiftc -warnings-as-errors` passes in `Packages/Secrets` — 14 tests
across 3 suites, 0 failures, 1 test gracefully skipped (the real-Keychain
integration test, for the reason above), 0 warnings. **Deliberate
deviations from the plan's literal text (behavior preserved, per the
handoff protocol's "blocked?" clause):** (1) `KeychainStore`'s methods are
declared `throws(SecretsError)` (typed throws) rather than the silent
`-> String?` / `Void` signatures shown in the plan — Keychain calls can
genuinely fail for reasons other than "key absent" (e.g. a locked device,
or the very entitlement gap seen here), and swallowing those into a bare
`nil`/success would hide real errors from callers like `GoogleAuthManager`
(WP-04) that need to distinguish "no refresh token yet" from "Keychain
call failed." `get` still returns plain `nil` for the not-found case, only
non-"not found" statuses throw. (2) Kept `Sources/Secrets/Secrets.swift`
(the WP-01 `SecretsPlaceholder` marker enum) in place rather than deleting
it: `CoachKit`, `SyncKit`, and `GoogleHealthClient`'s WP-01 placeholder
sources reference `SecretsPlaceholder.moduleName` directly, and WP-03's
scope is `Packages/Secrets` only — removing it would have broken those
out-of-scope packages' compilation. All new WP-03 API lives in separate
files alongside it. (3) `KeychainBackend`, `KeychainSecurityBackend`, and
`KeychainSecurityBackend.service` are internal, not public — the plan
doesn't specify a backend seam at all (it just lists `KeychainStore`'s
methods), but the testing note explicitly asked for one; kept it minimal
and unexported since it's a test seam, not app-facing API. **Note on the
wider workspace observed during this session:** `Packages/CoreModel` (WP-02)
did not build in this session's checkout — `swift test` there fails with
"cannot find 'PromptVersion'/'ChatTurn'/'ContextSnapshot' in scope," and
that breakage cascades into `GoogleHealthClient`, `SyncKit`, and `CoachKit`
(none of which I touched). This looks like WP-02 mid-flight elsewhere
(concurrent agent) rather than anything WP-03 caused; `Packages/Secrets`
was verified fully in isolation (`cd Packages/Secrets && swift test`), which
is what WP-03 requires and does not depend on CoreModel.

## WP-02 · CoreModel — SwiftData models + value types

Built the full CoreModel package: `GoogleDataType`, a 39-case enum covering every row
of base-knowledge §3 (verified by a test asserting `allCases.count == 39`), raw-valued
by its snake_case `filterName` with `endpointName` derived by swapping `_`→`-`
(`body_fat`/`body-fat` round-trips exactly, plus a generic round-trip test over all
cases); `scope` (`.activityAndFitness/.healthMetrics/.sleep/.nutrition/.ecg/.irn`); and
`writability: .healthKit(String)/.localOnly/.skip` derived from base-knowledge §5 (22
`.healthKit` rows, 4 `.localOnly`, 13 `.skip` — no HealthKit import anywhere, per
architecture.md D2). The seven SwiftData `@Model` classes are exactly as specified
(`SyncState` with `backfillCursor`, `LocalSample` with `linkedWatchWorkoutUUID: UUID?`,
`KnowledgeProfile`, `DerivedInsight`, `PromptVersion`, `ChatTurn`, `ContextSnapshot`),
plus the `ProfileField` and `HealthContext` Codable structs (`ProfileField.excludedFromAI`
defaults to `isClinical`'s value unless explicitly overridden — D8 — with an explicit
opt-in test). `CoreModel.makeContainer(inMemory:)` builds the schema from a single
`CoreModel.modelTypes` array (so the container and the "round-trips every model" test
can't drift); the production path opens the store under
`Application Support/HealthLoom/CoreModel.store` and applies `NSFileProtectionComplete`
via `FileProtectionType.complete`, guarded `#if os(iOS)` since Data Protection classes
are meaningless on the macOS host this package's tests actually run on (noted in a doc
comment, per the WP-02 spec's own anticipation of this). All required tests pass in
`Packages/CoreModel`: unique-constraint enforcement for `SyncState.dataType` and
`LocalSample.externalID` (insert-same-key-twice ⇒ one row, last-write-wins — SwiftData's
`.unique` behaves as an upsert, not a thrown error); the casing round-trip; a
table-driven test asserting every one of the 39 types' `writability` against a
hand-transcribed base-knowledge §5 table; clinical-default-exclusion (plus explicit-
override in both directions); and a container round-trip inserting one instance of all
seven models and re-fetching each. 15 tests / 6 suites (39 sub-cases inside the
writability test), 0 failures, 0 warnings — verified via
`swift test -Xswiftc -warnings-as-errors` from a clean `.build` in this session, not
just written. **Deviations/judgment calls (handoff protocol's "blocked?" clause):**
(1) base-knowledge §5's mapping table doesn't name-match §3 1:1 for several rows —
"Daily Resting Heart Rate" is the *only* resting-HR row in §3 so it gets the ✅
mapping as written, but "Heart Rate Variability," "Oxygen Saturation," and "VO2
Max"/"Run VO2 Max" each have a same-scope "Daily X" sibling in §3 that §5 never
mentions; I mapped the sample-level (S) type §5 names literally and routed its
unmapped daily-rollup sibling to `.skip` as a redundant aggregate duplicate (documented
inline per case in `GoogleDataType.swift`). §5's bare "Respiratory Rate" has no exact
match in §3 at all (only "Daily Respiratory Rate" and "Respiratory Rate Sleep
Summary" exist) — resolved to the sample-level "Respiratory Rate Sleep Summary" on
the same reasoning. (2) §5's "Active Energy Burned / Total Calories →
activeEnergyBurned / basalEnergyBurned" row is a positional pairing; I encoded it
literally (`totalCalories` → `HKQuantityTypeIdentifierBasalEnergyBurned`) even though
WP-11 explicitly warns not to *invent* a basal-only split from Google's single total —
this table only declares an available target string, not a decision to actually write
it; that call is TypeMapper's (WP-11) to make. (3) Despite ECG's ❌ "Works?" marker in
§5 ("cannot reconstruct in Apple Health"), I routed it to `.localOnly` rather than
`.skip`, matching D2's explicit list and WP-14's step 1 ("ECG, Active Zone Minutes,
Active Minutes, IRN persist to LocalSample") — ❌ in §5 means "no HK write target,"
not "discard the data." All four of those types are `.localOnly`; `.skip` is reserved
for types with no established destination anywhere in the plan (misc/rollup types like
Activity Level, Altitude, Food Measurement Unit, Sedentary Period, Swim Lengths Data,
Time in Heart Rate Zone, Calories In Heart Rate Zone, and the unmapped Daily-rollup
duplicates from (1)). (4) `Exercise` and `Food`/`Nutrition Log` don't correspond to a
single `HKQuantityTypeIdentifier`/`HKCategoryTypeIdentifier` string, so their
`.healthKit` payload is a documented sentinel (`"HKWorkoutType"`,
`"HKCorrelationTypeIdentifierFood"`) rather than a real HealthKit rawValue — flagged in
doc comments for WP-12/WP-13 to consume correctly. (5) Kept the WP-01
`CoreModelPlaceholder` marker enum in `CoreModel.swift` alongside the real WP-02 types:
`SyncKit`, `CoachKit`, and `GoogleHealthClient`'s WP-01 placeholder sources reference
`CoreModelPlaceholder.moduleName` at compile time, and WP-02's scope is
`Packages/CoreModel` only — deleting it would have broken those out-of-scope packages'
builds (confirmed: re-verified all three build and test cleanly from a clean `.build`
against the finished CoreModel). (6) `SwiftData` stored `[ProfileField]` (a plain
Codable struct array, on `KnowledgeProfile.sections`) and `[String]`
(`DerivedInsight.sourceFields`) directly with no special handling needed — worth
flagging only because it was a real "will this even compile" risk going in, and it
didn't require a `Data`-encoded workaround. **Deliberately deferred:** everything
downstream that *uses* this vocabulary (TypeMapper's actual unit conversions, the real
HK↔Google plumbing, KnowledgeStore derivation) — WP-02 is vocabulary + persistence
only, no I/O, per its own objective line.

## WP-06 · HealthKit authorization

Built `Packages/SyncKit/Sources/SyncKit/HealthKit/` as four files split along the
platform boundary the WP-06 brief asks for. Two are HealthKit-import-free and always
compile: `HealthKitAuthTypes.swift` (`HealthKitAuthorizationStatus` —
`.authorized`/`.denied`/`.notDetermined`, mirroring `HKAuthorizationStatus` without
naming it; `HealthKitAuthError` — `.healthDataUnavailable`, `.noHealthKitMapping`,
`.unresolvedIdentifier`, `.underlying`) and `HealthKitIdentifier.swift` (the required
"pure, unit-testable function": `HealthKitIdentifierClassifier.classify(_:)` takes a
HealthKit identifier string from CoreModel's `GoogleDataType.writability` table —
consumed as the single source of truth, never re-duplicated — and classifies it into
`HealthKitIdentifierKind.quantity/.category/.workout/.correlationFood` by prefix
match (`HKQuantityTypeIdentifier`/`HKCategoryTypeIdentifier`) plus the two documented
sentinels (`"HKWorkoutType"`, `"HKCorrelationTypeIdentifierFood"`) CoreModel's
`GoogleDataType.swift` doc comments and this file's WP-02 deviation note (4) call
out for `.exercise`/`.food`/`.nutritionLog`; unrecognized strings return `nil`, never
a guess). The other two are `#if canImport(HealthKit)`-guarded per the brief's
platform constraint: `HealthKitObjectTypeResolver.sampleType(for:)` turns a
classified identifier into the concrete `HKSampleType` (`HKQuantityType`/
`HKCategoryType`/`HKWorkoutType`/`HKCorrelationType` all being `HKSampleType`
subclasses, so one return type covers every kind), throwing
`UnresolvedHealthKitIdentifier` — never dropping silently — for anything the
classifier or HealthKit itself doesn't recognize; and `HealthKitAuth`, the actual
deliverable class: `init()` owns one `HKHealthStore` (documented as
one-per-app-shared, DI'd like `KeychainStore`/`GoogleAuthManager`), `isAvailable`
(`HKHealthStore.isHealthDataAvailable()`), `requestWrite(for: [GoogleDataType])` and
`requestRead(_:)` (both `async throws(HealthKitAuthError)`, both validate every
type's HealthKit mapping *before* checking `isAvailable` or touching the store —
so a bad type is rejected identically on every platform rather than being masked by
the availability gate — then throw `.healthDataUnavailable` with no system prompt if
unavailable, then call `HKHealthStore.requestAuthorization(toShare:read:)`), and
`writeStatus(for:) -> HealthKitAuthorizationStatus` (returns `.notDetermined` without
touching the store when unavailable or unmapped; otherwise maps
`.sharingAuthorized`/`.sharingDenied`/`.notDetermined` straight through). `requestRead`'s
and the type's own doc comments spell out, per the brief's explicit instruction, that
HealthKit never reveals read denial — only write/share status is queryable — and that
every caller must treat an empty read result as "no data or denied," never a hard
error. `HealthKitAuth.p0WriteTypes = [.steps, .heartRate, .weight, .sleep]` is the P0
write set (WP-06 step 2), derived from — not re-declaring — CoreModel's writability
strings (`HKQuantityTypeIdentifierStepCount`/`HeartRate`/`BodyMass`,
`HKCategoryTypeIdentifierSleepAnalysis`). **Tests** (`Tests/SyncKitTests/HealthKit/`,
21 total): `HealthKitIdentifierClassifierTests` (always compiles, no HealthKit
import) is the WP-06-required completeness test — every one of the 22 `.healthKit`
rows across all 39 `GoogleDataType` cases classifies to a non-nil kind, all four
structural kinds are exercised by at least one real case, the P0 set and the two
sentinels classify exactly as expected, unknown/malformed strings classify to `nil`,
and `.localOnly`/`.skip` cases are confirmed excluded from the `.healthKit` walk;
`HealthKitObjectTypeResolverTests` and `HealthKitAuthTests` (both
`#if canImport(HealthKit)`-guarded) add real-HealthKit-type coverage — every
`.healthKit` string resolves to the right concrete subclass, round-trips its
`.identifier`, the P0 set resolves to the exact real `HKObjectType` constants, both
sentinels resolve correctly, unknown identifiers throw and carry the offending
string, and `HealthKitAuth`'s validation ordering/gating (`.noHealthKitMapping` for
`.localOnly`/`.skip` types, `.healthDataUnavailable` when ungated, `.notDetermined`
fallbacks) all behave as documented.

**Verification performed in this session, and why it took an unusual path:**
`Packages/GoogleHealthClient` is mid-edit by a concurrent agent (WP-04/WP-05) and
currently fails to build for an unrelated reason: two source files share the literal
basename `GoogleHealthClient.swift` — the original WP-01 placeholder
(`Sources/GoogleHealthClient/GoogleHealthClient.swift`) and a new WP-05 file
(`Sources/GoogleHealthClient/DataClient/GoogleHealthClient.swift`) — which both plain
`swift test` ("multiple producers... GoogleHealthClient.swift.o") and
`xcodebuild build -scheme HealthLoom -destination 'generic/platform=iOS Simulator'`
("Filename \"GoogleHealthClient.swift\" used twice") reject outright, since SyncKit's
`Package.swift` depends on `GoogleHealthClient` per architecture.md §2 and I was not
permitted to touch that package. Confirmed via `stat`/`git status` that this is a
live, active edit (files touched to the second at the time I was checking), not a
stale artifact, and re-ran `swift test -Xswiftc -warnings-as-errors` in
`Packages/SyncKit` four times over the session (with a clean `.build` in between) —
same error every time; the failure is entirely inside `GoogleHealthClient` (verified
by reading its two colliding files) and reproduces identically outside SwiftPM via
`xcodebuild`. Rather than block on someone else's in-flight work, I verified WP-06's
own code two ways that don't route through `GoogleHealthClient` at all: (1) a scratch
SwiftPM package outside the repo
(`/private/tmp/.../scratchpad/wp06-verify`, deleted before finishing — never part of
the repo) with a copy of this session's four `Sources/SyncKit/HealthKit/*.swift` and
three `Tests/SyncKitTests/HealthKit/*.swift` files, depending only on the real
`Packages/CoreModel` (no `GoogleHealthClient` in its graph) — `swift test -Xswiftc
-warnings-as-errors` there: **21 tests, 3 suites, 0 failures, 0 warnings**; (2) direct
`xcrun swiftc -typecheck` of the same four `Sources/SyncKit/HealthKit/*.swift` files
against a real `CoreModel.swiftmodule` built for `arm64-apple-ios26.0-simulator`
(iPhoneSimulator26.4 SDK), with the exact flags `Package.swift` specifies
(`-swift-version 6 -strict-concurrency=complete -default-isolation MainActor
-enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature
InferIsolatedConformances`): zero errors, zero warnings — confirming the real
`HKHealthStore.requestAuthorization`/`authorizationStatus`/`HKObjectType.*`
usage in `HealthKitAuth`/`HealthKitObjectTypeResolver` compiles for iOS with
HealthKit actually imported. Both checks together substitute for the blocked
in-repo `swift test`/`xcodebuild` runs per the handoff protocol's guidance to verify
"another way" when a concurrent package's in-flight state blocks the normal path.
**Once `GoogleHealthClient`'s duplicate-filename conflict is resolved (its own
scope, not touched here), `swift test -Xswiftc -warnings-as-errors` in
`Packages/SyncKit` and `xcodebuild build -scheme HealthLoom -destination
'generic/platform=iOS Simulator'` should be re-run as the authoritative in-repo
confirmation — nothing in this session's evidence suggests they'll fail, but they
were not able to actually complete end-to-end.** Also confirmed as an aside:
`HKHealthStore()`, `HKObjectType.quantityType(forIdentifier:)`/`categoryType`/
`workoutType()`/`correlationType(forIdentifier:)`, and
`HKHealthStore.authorizationStatus(for:)` are all safe to call on this macOS host
without a HealthKit entitlement or Info.plist usage strings (verified with disposable
scratch scripts, not part of the package) — only `requestAuthorization` itself would
need a real prompt, which no test in this suite calls (the `isAvailable`-gated tests
confirm `HKHealthStore.isHealthDataAvailable()` is `false` on this Mac and short-circuit
before ever reaching that call, guarding each such assertion with `guard !auth.isAvailable
else { return }` so the test steps aside harmlessly if ever run somewhere HealthKit
data really is available). **Deviations/judgment calls:** (1) `requestWrite`/
`requestRead` validate type→HealthKit-type resolution *before* the `isAvailable`
gate (the WP-06 brief doesn't specify an order) specifically so `.noHealthKitMapping`/
`.unresolvedIdentifier` are reachable and testable on any platform, including this
macOS host where `isAvailable` is unconditionally `false` and would otherwise mask
every other error path. (2) `HealthKitAuth`/`HealthKitObjectTypeResolver` are guarded
with `#if canImport(HealthKit)` as instructed, even though on this repo's current
macOS SDK (Xcode 26.4.1) `HealthKit.framework` is actually importable for native
macOS (`API_AVAILABLE(..., macos(13.0))` on `HKHealthStore` itself) and
`isHealthDataAvailable()` just returns `false` at runtime rather than failing to
compile — so the guard is currently a no-op on this machine, kept anyway as the
forward-looking, portable boundary the brief asks for. (3) Did not add a
`protocol HealthStoreProtocol`-style seam for `HealthKitAuth` — WP-06's own "Tests:"
line scopes required testing to the mapping table only and defers real-authorization
testing to UI tests (test plan §5); that seam is WP-08's stated job
(`HealthStoreProtocol` for save/delete/query), not WP-06's. (4) Left the WP-01
`SyncKitPlaceholder` marker in `SyncKit.swift` untouched (unlike CoreModel/Secrets'
placeholders, nothing outside `SyncKit` itself references it, so it could have been
removed, but leaving it matched prior WPs' conservative precedent and kept this
session's diff scoped to new files only). **Deliberately deferred:** the app
onboarding stub implementation-plan.md's WP-06 line mentions in its "Touches" list —
this session's explicit scope was `Packages/SyncKit` only, no app-target sources;
WP-10 owns the actual onboarding screen. `TypeMapper` (WP-07), `HealthKitWriter`
(WP-08), and `WatchCoverageIndex`/`ConflictResolver` (WP-12b) are unstarted, as
expected — this WP only had to make write/read authorization requestable and the
identifier mapping table resolvable and complete.

## WP-04 · GoogleAuthManager — OAuth 2.0 + PKCE

## WP-05 · GoogleHealthClient — typed v4 REST client

Built both WPs together in `Packages/GoogleHealthClient` (WP-05 depends on WP-04;
implemented in the stated order, one package, one session). **WP-04:** `PKCE` (enum,
`generateCodeVerifier`/`generateState` via `SecRandomCopyBytes`, `codeChallenge` via
CryptoKit SHA256 + base64url, verified against RFC 7636 Appendix B.1's own worked
example verifier→challenge pair); `GoogleOAuthScope.urlString(for:access:)` mapping
CoreModel's `GoogleDataType.Scope` families to the literal
`https://www.googleapis.com/auth/googlehealth.{scope}.{readonly|writeonly}` URL
(base-knowledge §2) — HealthLoom only ever requests `.readonly`; `GoogleAuthConfig`
(client ID, redirect URI/scheme, the three Google endpoints, `additionalScopes`
defaulting to `["openid","email"]` so the post-consent userinfo/`hd` call has
something to authenticate with); `actor GoogleAuthManager` — `validAccessToken()`
(cached-token + 60s expiry margin), single-flight refresh (`coalescedRefresh()`:
concurrent callers all await the one in-flight `Task`, cleared only by whichever call
created it, race-free because the check-and-set has no `await` between them under
actor serialization), `forceRefresh()` (unconditional refresh for WP-05's 401 path),
`completeConsent(code:codeVerifier:redirectURI:)` (token exchange → store refresh
token → userinfo call → `hd` claim present ⇒ `.workspaceAccountUnsupported`, tokens
cleared), `missingHealthScopes(from:)` (pure incremental-scope diff), and the
iOS-only `beginConsent`/`ensure` (in `GoogleAuthManager+Consent.swift`, `#if
os(iOS)`, presents `ASWebAuthenticationSession` with
`prefersEphemeralWebBrowserSession = true`, then calls back into the cross-platform
`completeConsent`). Token persistence goes through a new small
`protocol GoogleTokenStoring` (get/set refresh + access token) that
`Secrets.KeychainStore` satisfies via a same-file protocol-conformance extension
(`KeychainStore+GoogleTokenStoring.swift`) rather than a wrapper type — no
`@retroactive` needed since this package owns the protocol and imports `Secrets`.
**WP-05:** `GoogleHealthClient` (data client struct, `DataClient/GoogleHealthDataClient.swift`
— same name as the module per architecture.md's key-types list; had to rename the
*file* to avoid an SPM "multiple producers" clash with WP-01's placeholder
`GoogleHealthClient.swift`, which still holds the untouched `GoogleHealthClientPlaceholder`
marker `SyncKit` references) — `reconcile`/`dailyRollup`, both `@concurrent`, hitting
`users/me/dataTypes/{endpointName}/dataPoints:{method}` with a POST body of
`startTime`/`endTime`/`pageToken`; `GoogleDataPoint`/`DataSource`/`Page` (flat decode
target); `UnitNormalizer` (table-driven, currently one row: `distance.distance`
mm→m); resilience loop (401 → `auth.forceRefresh()` → exactly one retry, else
`.unauthorized`; 429/5xx → `BackoffPolicy` exponential+jitter, base 1s/cap 60s/max 5
attempts, `Retry-After` header honored verbatim when present) with **all** timing
behind injected `BackoffSleeper`/`JitterSource` protocols (no direct `Task.sleep` in
the retry loop) and all wall-clock reads behind `TokenClock` — both fully virtual in
tests. All networking (`HTTPSession` protocol) is injected; no real network in any
test. Fixtures under `Tests/GoogleHealthClientTests/Fixtures/GoogleHealth/`:
`steps.json`, `heart-rate.json`, `sleep.json`, `weight.json`,
`paged-steps-p1.json`/`-p2.json`, `error-429.json` per WP-05 step 7, **plus one
addition beyond the literal list**, `distance.json`, added specifically to exercise
the required mm→m normalization test (none of the seven listed fixtures contain a
distance field) — every fixture carries a `"_comment"` key recording that its
envelope shape (top-level `point` array + `nextPageToken`, `dataSource`
platform/device.displayName/recordingMethod, `value` object keyed
`<dataType.filterName>.<field>`) is hand-derived from base-knowledge §2, since that
doc describes the nesting convention but not an exact response envelope — this is
flagged as an assumption to reconcile against real API access (still gated on P-1.3,
the Google Cloud OAuth client). **Concurrency note surfaced by this WP:** both
packages set `.defaultIsolation(MainActor.self)` (WP-01), which turns out to apply
not just to this package's own declarations but transitively to CoreModel's
user-declared computed properties too (`GoogleDataType.endpointName`/`.filterName`
are MainActor-isolated in *their* module for the same reason) — resolved by reading
`type.endpointName` once via `await` per request (outside the retry loop) in the
data client, and by using `GoogleDataType.rawValue` (compiler-synthesized, not
subject to the default-isolation inference the same way) instead of `.filterName`
in `UnitNormalizer`/prefix-stripping, documented inline at both call sites so a
future reader doesn't "fix" it back to `.filterName` and reintroduce the isolation
error. **Verification performed in this session:** `swift test -Xswiftc
-warnings-as-errors` passes in `Packages/GoogleHealthClient` from a clean `.build` —
35 tests / 7 suites, 0 failures, 0 warnings — covering every required test from both
WPs' "Tests:" lines (PKCE known-vector + shape; token exchange request encoding for
both grant types; refresh single-flight, 10 concurrent callers ⇒ 1 refresh request,
asserted via the recording HTTP stub; expiry margin at the exact 60s boundary via a
manual/settable clock; `invalid_grant` ⇒ `.reconsentRequired` with tokens cleared;
Workspace `hd`-claim detection *and* a personal-account non-detection counterpart;
fixture decode goldens for steps/heart-rate/sleep/weight incl. the sleep session's
nested stage segments preserved verbatim in `sessionPayload`; mm→m normalization,
both via the `distance.json` fixture and directly against the `UnitNormalizer` table;
2-page pagination stitching with an asserted-identical request window across both
pages; 401→forceRefresh→retry exactly once, plus a persistent-401 case proving it
gives up after exactly one retry instead of looping; 429 backoff schedule
`[1.0, 2.0, 4.0, 8.0]` against the recording sleeper with zero jitter, plus a
separate 5xx-backoff case and a `Retry-After`-honored case; malformed JSON and
missing-required-field decode failures ⇒ `.decodingFailed`) plus a redaction
tripwire (a fake refresh token and a fake authorization code are asserted absent
from every `GoogleAuthError.description` on the relevant failure paths, and from the
result of a deliberately-mismatched redirect-state extraction). Also re-verified
after this session's changes: `Packages/CoreModel` (15 tests), `Packages/Secrets` (14
tests), `Packages/SyncKit` (22 tests — WP-06 landed concurrently in this checkout),
and `Packages/CoachKit` (1 placeholder test) all still build and pass cleanly in
isolation — none of them were touched. **The one thing `swift test` structurally
cannot verify:** the iOS-only `#if os(iOS)` block in
`GoogleAuthManager+Consent.swift` (the actual `ASWebAuthenticationSession` /
`beginConsent`/`ensure` presentation code) never compiles under a macOS `swift test`
run at all, by design — so as an extra check beyond the task's minimum bar, this
session also ran `xcodebuild build -scheme GoogleHealthClient -destination
"generic/platform=iOS Simulator"` directly against the SPM package (Xcode can treat
a `Package.swift` as a project via `-list`/`-scheme`), which built the whole package
including the iOS-only file for arm64 **and** x86_64 simulator slices with zero
errors and zero warnings — real device/simulator behavior (presenting the actual
consent sheet, receiving a real redirect) is still unverified, since that requires
the real Google Cloud iOS OAuth client from P-1.3, which remains outstanding.
**Deviations / judgment calls (handoff protocol's "blocked?" clause):** (1) the
Health API's exact `reconcile`/`dailyRollup` request shape is under-specified in
base-knowledge.md (it documents the resource pattern and method names but not a
request verb/body) — implemented as `POST` with a JSON `{startTime, endTime,
pageToken?}` body against `.../dataPoints:{method}`, following Google's general
custom-method REST convention (colon-suffixed method name); this is a best-guess
interface to reconcile once real API access/docs exist, not a confirmed contract.
(2) `ensure(scopes:)` and `beginConsent` are iOS-only per the task brief's own
framing ("ASWebAuthenticationSession is iOS-only UI"); `missingHealthScopes(from:)`
itself is plain actor-isolated (not `nonisolated`) since it reads `grantedScopes`,
and is tested directly via `@testable import` rather than through the UI-facing
`ensure` wrapper. (3) `grantedScopes` lives only in actor memory, populated from the
token/refresh response's `scope` field — not persisted across app launches; a fresh
launch re-derives it from a fresh refresh's `scope` response before `ensure` can
correctly gate anything, which is fine for P0 (no settings screen calls it yet) but
worth a callback for whoever builds WP-17's incremental-consent settings screen. (4)
`BackoffPolicy`'s jitter is `capped_delay * (1 + jitterFraction * jitterMaxFraction)`
(default `jitterMaxFraction = 0.25`, so up to +25% on top of the exponential value)
rather than the more common "full jitter" (random *within* `[0, capped_delay]`) —
chosen so the *test* schedule with a zero-jitter fake is the clean, exactly-doubling
sequence the WP-05 test line implies ("429 backoff schedule... against a virtual
clock"), while production still gets real jitter; this is a reasonable reading of
"exponential backoff with jitter," not a literal spec, since base-knowledge.md
doesn't prescribe a jitter formula. (5) Did not persist `cachedAccessToken` reads
from Keychain on `GoogleAuthManager` init (i.e., a fresh `GoogleAuthManager` always
performs one refresh before its first `validAccessToken()` returns, even if a still-
valid access token was stored from a previous run) — `SecretKey.googleAccessToken`
is written on every successful refresh/consent for future use (e.g. diagnostics) but
never read back on startup; this trades one extra refresh call per app launch for
simplicity, and is a reasonable place for a future WP to optimize if refresh-quota
pressure ever shows up. **Outstanding per the handoff protocol:** the real-Google
smoke test in both WPs' "Done when" (consent against real Google on device; a real
account's week of steps) requires the human-provisioned OAuth client (P-1.3) —
skipped, as instructed, and still gated on that prerequisite; also still open is
P-1.3 itself and reconciling `project.yml`'s placeholder OAuth redirect scheme
(`com.healthloom.app`, per WP-01's note) against whatever real reversed-client-ID
scheme Google issues once that client exists.

## WP-07 · TypeMapper v1 (steps, heart rate, sleep, weight)

Built `Packages/SyncKit/Sources/SyncKit/TypeMapper/` as four new files, following the
pure/impure split WP-06 established (`HealthKitIdentifierClassifier` vs.
`HealthKitObjectTypeResolver`) rather than the single `HKQuantitySample`/`HKCategorySample`-
returning function the plan's illustrative sketch shows: **`MappedTypes.swift`**
(HealthKit-free, no CoreModel/GoogleHealthClient import either) — `MappedUnit`
(`.count`/`.countPerMinute`/`.kilogram`), `MappedSleepStage` (an `Int` enum whose raw
values are hardcoded to match HealthKit's real `HKCategoryValueSleepAnalysis` constants —
`asleepUnspecified=1, awake=2, asleepCore=3, asleepDeep=4, asleepREM=5` — cross-checked
against the real enum in a HealthKit-guarded test so a future SDK change can't drift them
apart silently), `MappedMetadata`, `MappedQuantitySample`, `MappedCategorySample`, and the
pure result type `MappedDecision` (`.quantity/.category/.localOnly/.skip`); **`TypeMapper.swift`**
— `enum TypeMapper { static func decide(_ p: GoogleDataPoint) -> MappedDecision }`, the
actual "correctness lives here" mapping/dropping logic, still HealthKit-free; **`SleepSessionDecoding.swift`**
— decodes `GoogleDataPoint.sessionPayload`'s `"sleep.segment"` array (matching the existing
`sleep.json` fixture's shape) via a `nonisolated` `JSONDecoder` + two `ISO8601DateFormatter`s
(mirroring, but not reusing — it's not `public` — GoogleHealthClient's own
`ISO8601Formatting.swift`); and **`MappedObject.swift`** — the plan's literal required shape,
`public enum MappedObject { case quantity(HKQuantitySample); case category([HKCategorySample]);
case localOnly; case skip }` with the two HealthKit cases behind `#if canImport(HealthKit)`,
plus `extension TypeMapper { static func map(_ p: GoogleDataPoint) -> MappedObject }` that
calls `decide(_:)` and wraps its result into real HK objects. **On this repo's macOS test
host, HealthKit is importable** (WP-06 already established this) and constructing sample
*objects* needs no entitlement/store/simulator, so both layers — and all required golden
tests — run for real under plain `swift test`, matching WP-07's "Done when" bar exactly.
**Routing (step 5):** dispatches off CoreModel's `GoogleDataType.writability` — `.localOnly`
→ `.localOnly`, `.skip` → `.skip`, `.healthKit` → a second switch on the four implemented P0
types (steps/heartRate/weight/sleep); any *other* `.healthKit` row (distance, bodyFat,
exercise, food, ...) also currently falls to `.skip` since this WP doesn't implement it yet —
**flagged here as the scope note WP-11's implementer needs**: broaden `decideHealthKitMapped`'s
switch, don't touch the routing shape. **Metadata (step 4):** every emitted sample carries
`HKMetadataKeyExternalUUID = p.id`, `"healthloom.externalID": p.id` (note `healthloom.*`, not
`bridge.*` — matches the app's rename per architecture.md's naming section), and
`"healthloom.sourceDevice": p.source.deviceDisplayName` (carried through as `nil`, never
coerced to `""`, when Google didn't report a device name — tested explicitly). **Sleep
(step 3):** stage map `awake→.awake, light→.asleepCore, deep→.asleepDeep, rem→.asleepREM`,
anything else (including a literal `"unknown"`) `→.asleepUnspecified`; segments are sorted by
start and walked with a monotonically non-decreasing cursor so every emitted segment's start
is clamped forward to at least the previous emitted segment's end (guarantees no overlap) and
both start/end are clamped into the session's own `[start, end]` bounds; a segment that's
zero-length on arrival or fully consumed by clamping is dropped, and a session left with zero
usable segments after this process maps to `.skip` (never an empty `.category([])`).
**Out-of-range decision, pinned (step "Tests:" line):** negative steps and heart rate outside
`1...300` bpm are **dropped** (routed to `.skip`) — 300 is a deliberately generous upper bound
so the filter only catches sensor-glitch values like the plan's own "400" example, not real
exercise data (190 bpm and the boundary value 300 itself are both tested as accepted, 300.01
as dropped); zero steps (as opposed to negative) is a normal reading and is accepted. The
plan's "count" half of "drop + count" is **deliberately not implemented here** — `TypeMapper`
is a pure function with no side channel, and `CoreModel.SyncState.itemCount` already exists
for whichever pipeline stage (WP-09's `SyncEngine`) actually tallies outcomes; documented
inline at the `heartRateValidRange` declaration so this isn't mistaken for an oversight.
**Weight unit (step 2):** base-knowledge.md's "odd base units" note names only distance's
millimeters, never weight; the existing WP-05 `weight.json` fixture explicitly documents its
`70.5` value as already-kilograms with no `UnitNormalizer` conversion applied, punting final
confirmation to this WP — pinned here as **kilograms, no scaling** (70.5 reads as a plausible
adult body weight in kg; it would be an implausible ~70 g or ~70500 g under the other
candidate units), with a doc-comment flagging it as still-unconfirmed pending real API access
(P-1.3). **Fixtures:** per the handoff protocol's reuse instruction, could not literally share
GoogleHealthClient's `Fixtures/GoogleHealth/*.json` files (different package's test target,
and `decodeDataPoint` is package-internal) — instead `Tests/SyncKitTests/TypeMapper/TypeMapperFixtures.swift`
reconstructs the exact same four scenarios (`steps-0001`, `hr-0001`, `weight-0001`,
`sleep-0001` — same IDs/timestamps/device names/values) as literal `GoogleDataPoint` values,
with every default parameter traced back to its source JSON fixture in a doc comment.
**Tests** (`Tests/SyncKitTests/TypeMapper/`, 34 new, all passing): `TypeMapperGoldenTests`
(9) — one golden test per P0 type (exact HK identifier string/unit/value/dates/metadata) plus
routing tests (`.localOnly` for ECG/AZM/activeMinutes/IRN, `.skip` for a redundant-rollup type
and for an unimplemented-but-`.healthKit` type, missing-field and missing-device-name
handling); `TypeMapperSleepStageTests` (6) — unknown stage + zero-length segment in one
session (three segments emitted, not four), a dedicated overlapping-segments scenario (a
short segment fully nested inside a preceding one is suppressed, not doubled), bounds-clamping
on both edges, an all-dropped session, and missing/malformed `sessionPayload`;
`TypeMapperOutOfRangeTests` (9) — negative steps, HR 0/400/negative, HR at 190 and exactly at
the 300 boundary (accepted) vs. 300.01 (dropped), non-positive weight;
`TypeMapperPropertyTests` (3, one parameterized over 3 windows) — mapper never emits
`end < start` across all four P0 decision paths including a deliberately reversed window, plus
an exhaustive-switch placeholder documenting the WP-11 "fraction outputs stay 0...1" pattern
for whenever `MappedUnit` gains a fraction case; `TypeMapperHealthKitMappingTests` (7,
`#if canImport(HealthKit)`) — confirms `map(_:)` wraps each golden decision into a real
`HKQuantitySample`/`HKCategorySample` with the right `HKQuantityType`/`HKUnit`/`HKQuantity`/
dates/metadata, the `MappedSleepStage`-vs-real-enum cross-check, and that `.localOnly`/`.skip`/
out-of-range decisions pass through `map(_:)` unchanged.
**MainActor-isolation gotcha (anticipated per the task brief, and hit as expected):**
`GoogleDataType.writability` is a *computed* property in CoreModel, which — like SyncKit —
opts into `.defaultIsolation(MainActor.self)` (architecture.md §3), so it is itself
MainActor-isolated, unlike `GoogleDataPoint`/`DataSource`'s plain *stored* properties (both
structs are explicitly `nonisolated`, per WP-05). Resolved the same way WP-06's
`HealthKitAuth.resolveSampleType` already did: left `TypeMapper.decide`/`.map` at their
implicit MainActor isolation (no `nonisolated` annotation) rather than fighting it, so reading
`point.dataType.writability` inside them needs no `await` — same-actor synchronous access.
Hit a second, related instance while writing `SleepSessionDecoding.swift`: the closure passed
to `JSONDecoder.dateDecodingStrategy = .custom` is a synchronous, non-actor-isolated closure
type, so a MainActor-isolated `date(from:)` helper couldn't be called from inside it at all
(not even with `await`, since the closure isn't `async`) — this one *required* an explicit
`nonisolated` (on the whole `SleepSessionDecoding` enum, plus `nonisolated` on the
`SleepSessionWire`/`Segment` structs so their compiler-synthesized `Decodable` conformance —
`InferIsolatedConformances` — is itself nonisolated and callable from the nonisolated decode
path), rather than the "leave it MainActor-isolated" resolution used everywhere else in this
package. **Deviations from the plan's illustrative sketch:** (1) `GoogleDataPoint`'s real
shape (`id, dataType: GoogleDataType, start, end, source: DataSource, values: [String: Double],
sessionPayload: Data?`) matches the plan's prose description closely, but `source.deviceDisplayName`
is `String?`, not a non-optional `String` — handled by carrying `nil` through
`MappedMetadata.sourceDevice` rather than coercing it. (2) The plan's `MappedObject` sketch is
a single flat enum wrapping real `HK*` types directly; built `MappedDecision` (HealthKit-free)
underneath it instead, per this WP's own explicit instruction to provide a HealthKit-free
representation for unit-testability — `MappedObject`/`TypeMapper.map(_:)` still exist exactly
as specified, `TypeMapper.decide(_:) -> MappedDecision` is additive, not a replacement. (3) Did
not touch `Packages/SyncKit/Sources/SyncKit/HealthKit/` at all (read-only, per scope) and did
not touch any other package. **Verification performed in this session:** `swift test -Xswiftc
-warnings-as-errors` in `Packages/SyncKit` — **56 tests / 8 suites, 0 failures, 0 warnings**
(22/3 pre-existing WP-06 tests + 34/5 new); then re-ran the same command in each of
`Packages/CoreModel` (15/6), `Packages/Secrets` (14/3), `Packages/GoogleHealthClient` (35/7),
and `Packages/CoachKit` (1/0) without editing any of them — all five still pass together, 0
failures, 0 warnings across the board. **Deliberately deferred:** distance/bodyFat/HRV/SpO2/
etc. (`.healthKit` rows beyond the P0 four — WP-11), Exercise→`HKWorkout` (WP-12),
food/hydration correlations (WP-13), and any actual counting of dropped/out-of-range points
(WP-09's `SyncEngine`, which owns `SyncState.itemCount`) — all as scoped.

## WP-08 · HealthKitWriter

Built `Packages/SyncKit/Sources/SyncKit/HealthKitWriter/` as three new files, all guarded
`#if canImport(HealthKit)` except the pure error/report types, mirroring WP-06's
`HealthKitAuth.swift` posture rather than WP-07's pure/impure split — WP-08's whole job is
the real save/delete/query mechanics, so there's no HealthKit-free "decision layer" to
carve out the way `MappedDecision` was for TypeMapper. **`HealthKitWriterTypes.swift`**
(no HealthKit import, always compiles) — `HealthKitWriterError` (`.workoutsNotYetImplemented`,
`.underlying(String)`, matching `HealthKitAuthError`'s redaction posture) and
`AppDataWipeReport` (`[String: Int]` keyed by `HKObjectType.identifier`, plus a `.total`),
deliberately HealthKit-free so both are unit-testable without importing HealthKit at all.
**`HealthStoreProtocol.swift`** — `protocol HealthStoreProtocol` (save, existingExternalIDs,
deleteObjects(ofType:externalIDs:), deleteAllAppData(ofType:)) plus `HealthKitStore`, the
real `HKHealthStore`-wrapping conformer. **`HealthKitWriter.swift`** — the public
orchestration class apps/`SyncEngine` (WP-09) hold: `existingExternalIDs(type:start:end:)`,
`save(_:)`, `delete(externalIDs:type:)` + a generic `delete(externalIDs:types:)` multi-type
overload, `deleteAllAppData(types:)`, and `saveWorkout(_:)` (the required WP-12 stub — always
throws `.workoutsNotYetImplemented` rather than silently no-op-ing). Every write/delete
method is typed-throws `HealthKitWriterError`, matching `HealthKitAuth`'s house style.
**Critical design correction made before writing any production code (see
`HealthStoreProtocol.swift`'s header for the full writeup):** an early design that had the
protocol pass raw `NSPredicate`/`HKQuery` objects through (closer to the plan's illustrative
"`HKQuery.predicateForObjects(...)`" phrasing) was rejected once actually working through
how `MockHealthStore` would conform to it — HealthKit's predicate factory methods return
opaque, HealthKit-private `NSPredicate` subclasses that only a real `HKHealthStore`'s query
engine can evaluate (`.evaluate(with:)` against an in-memory array is unsupported), and
`HKSource` has no public initializer, so a mock could never fabricate a "foreign app" source
to prove delete-by-source doesn't touch it. So `HealthStoreProtocol` is one level higher:
each method names the HealthKit-semantic operation needed (existence-by-window,
delete-by-external-ID, delete-by-this-app's-own-writes) rather than how to query for it;
`HealthKitStore` is the only place real `HKQuery` predicates get built, and
`MockHealthStore` (test target) implements identical semantics against a plain in-memory
array with an explicit `isAppWritten` bookkeeping flag standing in for `HKSource`
attribution. This is the single biggest deviation from the plan's literal sketch, and is
exactly the kind of "signatures are starting points, not contracts" call the handoff
protocol anticipates — the *behavior* WP-08 asks for (batched existence checks, scoped
deletes, HK entitlement-free unit testing) is preserved, arguably better served, than a
literal `NSPredicate`-passing seam would have been. **Existence-query strategy (WP-08 step
2, D4):** `existingExternalIDs(ofType:start:end:)` combines HealthKit's date-range
predicate (`HKQuery.predicateForSamples(withStart:end:options:)`), a metadata-key-*existence*
predicate (`HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID)` — no
`allowedValues:`, since this method's signature is a time window, not a candidate-ID list)
and a same-app-source predicate (`HKQuery.predicateForObjects(from: .default())`) into one
`NSCompoundPredicate`, run through exactly **one** `HKSampleQuery` (limit
`HKObjectQueryNoLimit`, bridged to async/await via `withCheckedThrowingContinuation` since
the newer `HKSampleQueryDescriptor<Sample>` requires a concrete `Sample: HKSample` generic
fixed at compile time and doesn't fit this method's runtime-erased `HKSampleType` parameter)
— literally one HK query per (type, window), per D4's invariant. The brief's suggested
`allowedValues:` predicate form *is* used, just in `deleteObjects(ofType:externalIDs:)`
instead: there, unlike the window-based existence check, a concrete candidate external-ID
set already exists, so `HKQuery.predicateForObjects(withMetadataKey:allowedValues:)` lets
HealthKit do the membership filtering server-side in the same single call — and needs no
date window at all, which is exactly what D13.4's retroactive cleanup needs (a conflicting
sample can be anywhere in the lookback window, not a contiguous range). Both predicate
forms named in the WP-08 brief ended up used, each in the call site its actual signature
fits, rather than picking one and falling back on the other. **Genericity for WP-12b/WP-35
(explicit brief requirement):** neither `delete(externalIDs:types:)` nor
`deleteAllAppData(types:)` hardcodes today's four P0 types (steps/heart rate/weight/sleep)
anywhere — both take the type list as a caller-supplied parameter, so WP-12b's retroactive
conflict cleanup (which may need to sweep a mix of quantity samples and an `HKWorkout`
sharing one external-ID set) and WP-35's disconnect-and-wipe flow (which by then will cover
far more than four types, per WP-11/12/13) can reuse the exact same primitives without any
change here. `AppDataWipeReport` reports an explicit entry (including an explicit `0`) per
requested type, satisfying WP-35's "per-type progress" wording. **Verified real-API
compilation two ways, both required since this session had no HealthKit entitlement or
booted/authorized simulator (same constraint WP-06 hit):** (1) `xcrun swiftc -typecheck`
scratch checks of the full protocol/adapter/writer/mock design against the real
`HealthKit.framework` for both `arm64-apple-macos26.0` and `arm64-apple-ios26.0-simulator`
targets, with this repo's exact `Package.swift` flags (`-swift-version 6
-strict-concurrency=complete -default-isolation MainActor -enable-upcoming-feature
NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances`) —
zero errors, zero warnings on both targets, confirming every real HealthKit API used
(`HKHealthStore.save`/`.delete`/`.deleteObjects(of:predicate:)` — all as genuine
completion-handler-derived `async throws` methods, not guesses — `HKSampleQuery`,
`HKQuery.predicateForObjects(withMetadataKey:)`/`(withMetadataKey:allowedValues:)`/`(from:)`,
`HKQuery.predicateForSamples(withStart:end:options:)`, typed throws on a protocol
requirement) exists and behaves as documented before writing a single production file; (2)
in-repo `xcodebuild build -scheme SyncKit -destination 'generic/platform=iOS Simulator'` —
**BUILD SUCCEEDED**, compiling this WP's three new Sources files for real
`arm64-apple-ios26.0-simulator` **and** `x86_64-apple-ios26.0-simulator` slices — followed
by `xcodebuild build-for-testing -scheme SyncKit -destination 'generic/platform=iOS
Simulator'` from a fully clean DerivedData — **TEST BUILD SUCCEEDED**, additionally
compiling `MockHealthStore.swift`, `HealthKitWriterTests.swift`, and
`HealthKitStoreIntegrationTests.swift` (all real `HKQuantitySample`/`HKObjectType`
construction) for iOS. **Tests** (`Tests/SyncKitTests/HealthKitWriter/`, 17 new): with
`MockHealthStore` (no HealthKit entitlement, no real `HKHealthStore` — `HealthKitWriterTests.swift`,
16 tests) — batch composition (one `save` call for a 3-sample batch, empty batch never
calls the store), existence-check window/metadata/type filtering (in-window found,
out-of-window excluded, no-metadata excluded, cross-type leakage excluded), the literal
dedupe-diff pattern from WP-09's own sketch (seed one existing ID, confirm it's the only
one `existingExternalIDs` reports, filter it out of an incoming batch, confirm exactly the
two new ones get saved and the store ends up with 3 total), delete-by-externalID (removes
only the target, doesn't cross-contaminate a same-ID sample of a different type, empty-ID
delete never calls the store, the generic multi-type overload sums correctly across types),
deleteAllAppData (removes only `isAppWritten` entries and leaves a "foreign" seeded sample
alone, reports an explicit `0` for a type with nothing to delete, sweeps multiple types
independently), the workouts stub throwing without ever touching `save`, and error
propagation from the underlying store passing through unchanged. Plus one gated real-store
integration suite (`HealthKitStoreIntegrationTests.swift`, 1 test) exercising the exact
test-plan.md §3 sequence — save → `existingExternalIDs` finds it → the diff correctly
skips a re-save → delete-by-externalID removes only the target — against the real
`HealthKitStore`/`HKHealthStore`, gated by a synchronous, side-effect-free
`.enabled(if: hasRealHealthKitStepWriteAuthorization())` trait (checks
`HKHealthStore.isHealthDataAvailable()` and `authorizationStatus(for:) == .sharingAuthorized`
for step count — never attempts a write itself) that skips with a clear explanatory message
rather than failing, the exact same pattern WP-03's `KeychainSecurityBackendTests.swift`
established for its real-Keychain round-trip. **Confirmed it actually skips (not silently
passes) in this session:** `swift test` reports `➜ Test "real store: save ->
existingExternalIDs finds it -> ..." skipped: "Real HealthKit write authorization for
HKQuantityTypeIdentifierStepCount is not currently granted to this test process..."` —
expected, since `HKHealthStore.isHealthDataAvailable()` is `false` on this repo's macOS test
host (WP-06/07 both already found this) and HealthKit authorization can only ever be
granted through interactive UI, never headlessly. **This is flagged as required follow-up,
not a blocker:** re-run `HealthKitStoreIntegrationTests` on a real device or simulator where
HealthLoom has already been launched once and the user granted write access to steps via the
real onboarding flow (WP-10) — nothing in this session's mock-store coverage or the two
compilation checks above suggests it will behave differently, but it has not actually
executed against a real store end-to-end. **Verification performed in this session:**
`swift test -Xswiftc -warnings-as-errors` in `Packages/SyncKit` from a clean `.build` —
**73 tests / 10 suites, 0 failures, 0 warnings** (72 pass + 1 expected skip; 56 pre-existing
WP-06/07 tests + 17 new); then re-ran the same command in each of `Packages/CoreModel`
(15/6), `Packages/Secrets` (14/3), `Packages/GoogleHealthClient` (35/7), and
`Packages/CoachKit` (1/0) without editing any of them — all five still pass together, 0
failures, 0 warnings across the board. **Deviations from the plan's literal text (handoff
protocol's "blocked?" clause):** (1) the protocol-shape correction described above (the
single biggest deviation, fully justified above and in-code); (2) `deleteAllAppData` and
the multi-type `delete` overload take an explicit `types:` parameter rather than the plan's
bare `deleteAllAppData()` — deliberate, per the WP-08 brief's own explicit instruction not
to over-fit to today's four P0 types; (3) added typed throws (`HealthKitWriterError`) to
every `HealthStoreProtocol`/`HealthKitWriter` method, matching `HealthKitAuth`'s house style,
where the plan's sketch shows plain (unlabeled) throwing signatures. **Deliberately
deferred, as scoped:** `HKWorkoutBuilder`/Exercise→`HKWorkout` integration (WP-12, behind
the explicit stub); the real diff/upsert orchestration against `SyncState`/`LocalSample`
(WP-09's `SyncEngine`, which will hold a `HealthKitWriter` and call
`existingExternalIDs`/`save` per page); D13's actual watch-priority conflict resolution
(WP-12b) — this WP only had to make sure `delete`'s primitives are generic enough for
WP-12b to reuse, not implement the resolver itself.

## WP-09 · SyncEngine v1

Built `Packages/SyncKit/Sources/SyncKit/SyncEngine/` as three new files, following the
pure/impure split every prior SyncKit WP established (`HealthKitIdentifierClassifier`/
`HealthKitObjectTypeResolver`; `MappedDecision`/`MappedObject`;
`HealthKitWriterTypes.swift`/`HealthKitWriter.swift`): **`SyncEngineTypes.swift`**
(no HealthKit import, always compiles) — `SyncConfiguration` (initialWindow 7d,
defaultLookback 72h, sleepLookback 7d, `lookback(for:)`), `SyncClock`/`SystemSyncClock`
(mirrors `GoogleHealthClient`'s own `TokenClock` seam exactly, same doc-comment lineage),
`GoogleReconcileClient` (a narrow protocol over just `reconcile(type:since:until:pageToken:)`
— WP-09's "the Google client, or a narrow protocol over it, so tests can stub it"),
`ConflictFiltering`/`IdentityConflictFilter` (the WP-12b hook, see below), and
`SyncStatus`/`SyncOutcome` (the per-type result report `syncAll` collects). **All
protocol requirements are declared `nonisolated`**, matching every existing protocol in
this codebase (`HTTPSession`, `TokenClock`, `BackoffSleeper`, `JitterSource`), so that a
conforming type's own actor affinity (or lack of one) never blocks satisfying the
requirement. **`GoogleHealthClient+SyncEngine.swift`** — `extension GoogleHealthClient:
GoogleReconcileClient {}` with zero additional code (the real client's
`reconcile(type:since:until:pageToken:)` signature already matches exactly; its default
`pageToken: String? = nil` doesn't block conformance) — not a retroactive conformance,
since SyncKit (this module) owns the protocol even though it doesn't own
`GoogleHealthClient`, the identical pattern WP-04/05 already used for
`KeychainStore+GoogleTokenStoring.swift`. **`SyncEngine.swift`** (`#if canImport(HealthKit)`,
matching `HealthKitWriter.swift`'s own guard, since it needs `HKObject`/`HKSampleType` and
`HealthKitWriter` itself) — `public actor SyncEngine`, constructed with an injected
`GoogleReconcileClient`, `HealthKitWriter`, `ModelContainer`, `SyncClock` (default
`SystemSyncClock`), `SyncConfiguration` (default), and `ConflictFiltering` (default
`IdentityConflictFilter`); `sync(type:)` (in-flight-deduplicated, single-execution
coalescing), `syncAll(types:)` (sequential, continues past a failing type), and the private
`performSync`/`processPage`/`fetchOrCreateSyncState`/`upsertLocalSample` pipeline.

**Exactly what `SyncState.itemCount` counts (WP-09's explicit "decide and document" ask,
and the wiring of WP-07's deferred out-of-range counting):** one Google *data point*
processed in a run, counted exactly once regardless of how many HK samples it expanded
into (a multi-stage sleep session's whole array of category segments is one item, not N).
Each processed point contributes to the run's count in exactly one of three ways: (1)
**newly written** to HealthKit — its external ID wasn't already present per the batched
existence diff (architecture.md D4); an already-present point contributes 0, so an
idempotent re-run never inflates this component; (2) **`.localOnly` upserted** into
`LocalSample` — every upsert counts, insert or update, since `LocalSample` (unlike the HK
path) has no "already present, skip" branch in this WP; (3) **`.skip`** — an
unmapped/unimplemented/out-of-range point `TypeMapper` dropped, wiring up WP-07's
explicitly deferred "counting is the SyncEngine's job" note. `SyncState.itemCount` itself
is a **running cumulative total across the type's entire history**, incremented by a run's
count only when that run's *entire* window succeeds; `SyncOutcome.itemCount` (the
in-memory per-run report) still reports whatever partial count was reached before a
mid-window failure (informational — useful for a future sync-log/diagnostics UI, WP-18),
but that partial count is never added to the persisted `SyncState.itemCount`.

**Cursor semantics implemented exactly per architecture.md D3 and this WP's brief:**
`window.start = (SyncState.lastSyncedAt ?? now − initialWindow) − lookback(type)`,
`window.end = now`; `SyncState.lastSyncedAt` only advances to `window.end` when every page
of the run's fetch succeeds. A page's writes/upserts are **not rolled back** on a later
page's failure — they're idempotent (D4), so leaving them in place and simply not
advancing the cursor means the next run safely re-pulls the *entire* window (confirmed by
the "failure mid-pagination" test asserting the retried run's first-page request has an
identical `since`/`until` to the failed run's). **One deliberate efficiency improvement
over the plan's illustrative per-page phrasing** ("`existing = writer.existingExternalIDs(
type, pageWindow)`" inside the per-page loop): this implementation calls
`existingExternalIDs` **once per (type, whole-run window)**, before the page loop starts,
then threads the resulting `Set<String>` through `processPage` by `inout`, growing it with
each page's newly-written IDs. This still satisfies D4's "batched, never per-sample"
invariant (arguably more strictly — one query per run instead of one per page) and
additionally guards against a point appearing in two pages of the same window being
double-written within a single run; flagged here per the handoff protocol's "signatures
are starting points" clause since it's a structural, not just cosmetic, deviation from the
sketch.

**In-flight de-duplication** (architecture.md §3's `Set<GoogleDataType>` note,
implemented as `[GoogleDataType: Task<SyncOutcome, Never>]` instead of a bare `Set` so
concurrent callers *coalesce onto the same result* rather than merely being turned away):
`sync(type:)` checks `inFlight[type]` and, if present, awaits that existing `Task`'s
`.value` instead of starting a new pipeline run; the check-and-insert has no `await`
between them, so under actor serialization it's race-free by construction (same pattern
`GoogleAuthManager.coalescedRefresh()` already established in `GoogleHealthClient`).
`syncAll(types:)` awaits `sync(type:)` once per type in a plain sequential `for` loop
(architecture.md's "predictable quota usage") and can't be interrupted by one type's
failure, since `sync(type:)` itself never throws — every failure becomes an `.error`
`SyncOutcome`, not a thrown error.

**`LocalSample` upsert is fetch-then-mutate, not a blind re-insert:** even though WP-02's
own tests confirmed SwiftData's `.unique` attribute behaves as last-write-wins on a raw
re-insert, `upsertLocalSample` explicitly fetches any existing row by `externalID` first
and mutates its fields in place when found. This is deliberate, not incidental: a blind
re-insert would reconstruct the whole `LocalSample` object fresh each time, silently
resetting `linkedWatchWorkoutUUID` to `nil` on every routine re-sync — a field WP-12b's
`ConflictResolver` will set later (architecture.md D13.2) and that this WP must never
clobber. `LocalSample.payloadJSON`'s shape (`SyncEngineLocalPayload`, private to
`SyncEngine.swift`) is a WP-09-invented minimal `Codable` capturing `GoogleDataPoint`'s
fields verbatim — not a spec handed down by the plan (WP-14 owns the real per-type
payload schema for the in-app "Not in Apple Health" badge rows and may replace this
shape entirely; flagged in that file's own doc comment).

**The `ConflictFiltering` hook (WP-09's explicit ask: "a pass-through/identity stage...
so WP-12b can install real watch-priority conflict resolution without changing
SyncEngine's structure"):** implemented as a protocol (`resolve(_:MappedObject, for:
GoogleDataPoint) async -> MappedObject`) rather than a closure, operating on `MappedObject`
— the already-HK-wrapped decision — because that's exactly the representation immediately
upstream of the existence-diff/write step it sits in front of, and exactly what D13.2's
real resolver needs to downgrade (`.quantity`/`.category` → `.localOnly`, when a Google
Exercise session overlaps a watch workout). Declared `async` even though this WP's own
`IdentityConflictFilter` never suspends, specifically because WP-12b's real resolver will
need to consult `WatchCoverageIndex` (HealthKit reads, inherently async) — avoids a
signature-breaking change later. A second test conformer
(`SuppressingConflictFilter`, test-file-local) proves the seam is genuinely wired between
mapping and the write step, not just accepted-and-ignored.

**MainActor-isolation gotcha (anticipated by WP-07's own TypeMapper.swift header, and hit
exactly as predicted):** `actor SyncEngine` is its own, distinct actor — **not** MainActor
— per architecture.md §3's explicit list (`actor SyncEngine`, `actor GoogleAuthManager`,
`actor KeychainStore`), unlike almost everything else in this package (`TypeMapper`,
`HealthKitObjectTypeResolver`, `HealthKitWriter`, …), which are all implicitly
MainActor-isolated because none of them declares its own isolation and the package
default is `.defaultIsolation(MainActor.self)`. Crossing from `SyncEngine` into that
MainActor-isolated code — `type.writability`, `HealthKitObjectTypeResolver.sampleType(
for:)`, `TypeMapper.map(_:)` — needed an explicit `await` at each call site, exactly the
"standard cross-actor call syntax for a synchronous isolated function" WP-07's own header
called out by name as the expected resolution for "a future actor-isolated caller (e.g.
WP-09's actor SyncEngine)." **One additional instance not previously seen in this
package,** surfaced only once real code was compiled rather than reasoned about: a private
`Codable` struct (`SyncEngineLocalPayload`, used only inside `upsertLocalSample`) failed
to compile with "main actor-isolated initializer ... in a synchronous actor-isolated
context" and "main actor-isolated conformance of 'SyncEngineLocalPayload' to 'Encodable'
cannot be used in actor-isolated context" — resolved by marking the whole struct
`nonisolated`, the same fix WP-05 applied to `GoogleDataPoint`/`DataSource` and WP-07
applied to `SleepSessionDecoding`'s wire types. Verified empirically, not just reasoned
through: `swift build` was run after every isolation-sensitive design choice in this WP,
and this was the *only* compile error the whole implementation actually produced.

**Test-support environment note, not previously hit by WP-04/05/08's own lock-protected
mocks:** `NSLock.lock()`/`.unlock()` are unavailable from `async` contexts on this
toolchain (a push toward async-safe scoped locking) — `MockGoogleReconcileClient.reconcile`
(this WP's `GoogleReconcileClient` test double, `Tests/SyncKitTests/SyncEngine/
MockGoogleReconcileClient.swift`, styled after `MockHealthStore`'s `@unchecked Sendable`
class-with-manual-locking pattern but needing *real* thread-safety since the concurrency
tests genuinely call it from overlapping tasks) had to use `NSLock.withLock { }` instead
of bare `lock()`/`unlock()` around its mutable-state block, called synchronously before
the `await gate.enter()` rendezvous point. Flagged here for whichever future WP's test
double next reaches for `NSLock` inside an `async` function.

**Concurrency test determinism (`concurrentSyncCallsForTheSameTypeCoalesceIntoOneExecution`):**
rather than racing raw `Task`s against timing and hoping, this test uses a small
actor-based rendezvous primitive (`AsyncGate`, same test file's directory) that lets the
first `sync(type:)` call's underlying `reconcile` invocation suspend indefinitely until
released; the test awaits `gate.waitUntilEntered()` — which can only return after
`sync(type:)`'s synchronous "check-and-insert into `inFlight`" prefix has already run,
guaranteeing the in-flight entry is populated — before spawning two more concurrent
`sync(type:)` callers and only then opening the gate. A couple of `Task.yield()` calls
plus a 20ms real sleep are added purely as extra scheduling insurance on top of that
deterministic guarantee (belt-and-suspenders, not the primary correctness argument); none
of this touches `SyncEngine`'s own production code path, which never calls `Task.sleep`
or `Date()` directly (only `clock.now()`, per this WP's constraint).

**Deliberately out of scope, as scoped:** `client.dailyRollup` is never called anywhere in
`SyncEngine` — architecture.md D1 frames it as used "additionally" for daily-summary
types, and the plan's own WP-09 sketch only shows `client.reconcile`; whichever future WP
needs daily-rollup-sourced aggregates will need to decide whether that's a second call
inside this same pipeline or a separate path. `WatchCoverageIndex`/the real
`ConflictResolver` (WP-12b), `BackfillCoordinator` (WP-15), and background scheduling
(WP-16) are all unstarted, as expected — this WP only had to make the `ConflictFiltering`
seam exist and default to identity.

**Tests** (`Tests/SyncKitTests/SyncEngine/`, 14 new, all passing, plus 2 new test-support
files with no `@Test`s of their own — `MockGoogleReconcileClient.swift`/`AsyncGate.swift`'s
`actor AsyncGate` lives in the same file, and `TestSyncClock.swift`): lookback window
computed correctly against the virtual clock, both 72h non-sleep and 7d sleep, and
re-anchored on `lastSyncedAt` (not the initial-window bootstrap) on a second sync;
idempotency (a second identical run writes 0 new HK objects, with fixture timestamps
deliberately close to "now" so they still fall inside the *second* run's narrower,
already-anchored window — a first attempt using `TypeMapperFixtures`' distant default
dates caught a real test-design bug: those timestamps fell outside the shrunk second-run
window, which would make a *correct* implementation look broken); `.localOnly` upsert
(no duplicate `LocalSample` rows across two runs of the same point); itemCount composition
(2 new writes + 1 out-of-range skip in one mixed page ⇒ 3, cross-checked against the
persisted `SyncState.itemCount`); cursor advances only on full-window success across
three consecutive runs (success → failure → success), with `lastSyncedAt`/`lastStatus`/
`lastError` asserted after each; all pages of a paginated response consumed (2 pages, both
recorded with an identical request window); failure mid-pagination leaves the cursor
untouched and is safely retried (page 1's write persists across the failed run; the retry
re-requests the identical window and only page 2's point is newly written); a
late-arriving sample (old timestamp, new external ID) inside the lookback window gets
written on the next run; concurrent `sync(type:)` calls for the same type coalesce into
exactly one execution (`mock.calls.count == 1` across 3 concurrent callers, all three
returned outcomes `==`); `syncAll` runs sequentially (one call per type, in `types`'
order), continues past one failing type, and reports accurate per-type results; the
identity conflict filter passes mappings through unchanged; a custom conflict filter can
suppress a write before the existence-diff/write step, rerouting it to `LocalSample`
instead — proving WP-12b's seam is real. **Verification performed in this session:**
`swift test -Xswiftc -warnings-as-errors` in `Packages/SyncKit` from a clean `.build` —
**87 tests / 11 suites, 0 failures, 0 warnings** (73/10 pre-existing WP-06/07/08 tests +
14/1 new); re-ran the full suite 5 consecutive times (including the concurrency test) to
check for flakiness — stable every time. Then re-ran `swift test -Xswiftc
-warnings-as-errors` in each of `Packages/CoreModel` (15/6), `Packages/Secrets` (14/3),
`Packages/GoogleHealthClient` (35/7), and `Packages/CoachKit` (1/0) without editing any of
them — all five packages still pass together, 0 failures, 0 warnings across the board.
**No public API gaps found in WP-05/WP-07/WP-08's deliverables** — `GoogleHealthClient
.reconcile`, `TypeMapper.map(_:)`/`.decide(_:)`, and `HealthKitWriter.existingExternalIDs`/
`.save`/`.delete` all had exactly the shape this WP needed; the one seam this WP had to
add on top (`GoogleReconcileClient`) is additive (an extension conformance), not a change
to any existing file outside `SyncEngine/`. **Deliberately deferred, as scoped:** WP-12b's
real `ConflictResolver`/`WatchCoverageIndex`, WP-15's `BackfillCoordinator`, WP-16's
background scheduling, and WP-18's sync log/diagnostics (this WP's `SyncOutcome.errorMessage`
is exactly the redacted-string shape that future log will consume, per architecture.md D11 —
no raw error objects or health values are ever stored in `SyncState.lastError`, only
`String(describing:)` of the typed error).

## WP-10 · Minimal dashboard + onboarding (P0 UI)

Built the full app-target UI slice under `HealthLoomApp/`, replacing WP-01's placeholder
`ContentView`. **`DI/`** (4 new files) — `LaunchConfiguration` (reads
`ProcessInfo.processInfo.arguments` for `-UITestStubGoogle`/`-UITestSeedData`, both of
which force an in-memory `ModelContainer`); `AppEnvironment` (`@Observable @MainActor`,
holds `ModelContainer`, `HealthKitAuth`, `GoogleAuthManager`, `SyncEngine`, and a
`consentCoordinator`, injected into the SwiftUI environment via `.environment(_:)` in
`HealthLoomApp.swift`, read back via `@Environment(AppEnvironment.self)`); a small
app-owned `GoogleConsentCoordinating` protocol (`LiveGoogleConsentCoordinator` wraps the
real `GoogleAuthManager.beginConsent`; `StubGoogleConsentCoordinator` used only under
`-UITestStubGoogle`) so onboarding code never depends on the concrete actor directly; and
`StubGoogleReconcileClient` (conforms to SyncKit's `GoogleReconcileClient`, returns empty
pages) so the stubbed first-sync step never touches the network either. **`Onboarding/`**
(7 files) — `OnboardingFlowView` (plain enum-driven state machine: welcome →
healthKitPermission → googleConsent → firstSync, with `healthKitUnavailable` and
`workspaceUnsupported` as explicit side states per architecture.md §6) plus one view per
step. **`Dashboard/`** (2 files) — `DashboardView` (`@Query(sort: \SyncState.dataType)`,
a "Sync now" toolbar button calling `syncEngine.syncAll(types:)`, and a data-freshness
header quoting architecture.md §1's "~15 min" framing) and `SyncTypeRow` (one row per P0
type: status icon, item count, last-synced via `RelativeDateTimeFormatter` ("Synced 9m
ago"), error text when `lastStatus == "error"`). `project.yml` gained a `HealthLoomUITests`
(`bundle.ui-testing`) target and scheme entry (none existed before this WP).

**Real API shapes discovered vs. the plan's illustrative sketches (all read from source
in `Packages/*/Sources` before writing any app code, per the handoff protocol):**
`GoogleAuthManager.beginConsent(scopes:presentationContextProvider:)` is `@MainActor`,
iOS-only, and requires a real `ASWebAuthenticationPresentationContextProviding` — not a
bare closure; `HealthKitAuth.requestWrite(for:)` throws typed `HealthKitAuthError` and
never reports *per-type* denial (HK resolves the completion handler regardless of which
toggles the user leaves on, per that type's own doc comment) — per-type denial is only
ever visible later via `writeStatus(for:)`, which is what the dashboard's status icons
read, not the onboarding screen itself; `SyncEngine.syncAll(types:)` returns
`[SyncOutcome]` and **never throws** (every per-type failure becomes an `.error`
outcome), so no onboarding/dashboard code needed a catch around it; `CoreModel
.makeContainer(inMemory:)` matched the plan exactly. `HealthKitWriter()`'s convenience
init and `GoogleHealthClient`'s real conformance to `GoogleReconcileClient` (an existing
zero-code extension from WP-09) meant the non-stubbed dependency wiring needed no adapter
code at all beyond construction.

**Two genuine SwiftUI/Swift-6 pitfalls found only by actually running `xcodebuild test`
against the simulator, not by reading/reasoning about the code (both are documented
inline at their fix sites for the next WP to avoid re-discovering them):**

1. **A container's `.accessibilityIdentifier` overrides its children's own, more specific
   identifiers**, rather than coexisting with them. `SyncTypeRow`'s outer `VStack` had
   `.accessibilityIdentifier("dashboard.row.<type>")` while its `Image`/`Text` children
   each had their own `.itemCount`/`.lastSynced`/`.error` identifiers; a real accessibility
   snapshot (captured via `xcresulttool export attachments` after a failing test run)
   showed *every* child reporting the container's identifier, not its own. Confirmed a
   second time identically in `WelcomeView` (the "Get Started" button's own
   `onboarding.welcome.continue` identifier was being reported as plain `onboarding.welcome`,
   the VStack's identifier). Fixed by removing every container-level identifier that wraps
   children needing their own (`SyncTypeRow`, `WelcomeView`, `HealthKitPermissionView`,
   `GoogleConsentView`, `WorkspaceUnsupportedView`, `FirstSyncView`) — only leaf elements
   carry identifiers now; `SyncTypeRow`'s "row exists" check uses the display-name `Text`'s
   `.name` identifier instead of a row-level one.
2. **`Text("\(someInt)")` (inline string-interpolation literal) resolves to
   `Text(LocalizedStringKey)`, whose interpolation silently applies locale-aware
   thousands-grouping to interpolated numbers** — `SyncTypeRow`'s item-count label rendered
   `"4,213"` instead of `"4213"` for a seeded fixture of exactly that value, confirmed via
   the real accessibility snapshot. Fixed by building a plain `String` first
   (`String(state?.itemCount ?? 0)`) and passing that to `Text(_:)`, which picks the
   non-localized `Text(String)` overload; applied the same fix to `FirstSyncView`'s
   per-type summary line.

**HealthKit's real "Health Access" system sheet, driven for real in the onboarding UI
test (not stubbed — only Google is stubbed by `-UITestStubGoogle`, per the WP-10 brief's
own framing):** discovered its actual structure only by inspecting a failing test's
accessibility snapshot — one scrollable list of per-category switches (all off initially,
`UIA.Health.Write.<Type>.SwitchCell`), a "Turn On All" cell
(`UIA.Health.AuthSheet.AllCategoryButton`), and "Allow"/"Don't Allow" buttons
(`UIA.Health.Allow.Button`/`.DoNotAllow.Button`) — critically, **"Allow" starts disabled
and stays disabled until at least one switch is on**, so a test that taps "Allow" before
"Turn On All" is a silent, permanent no-op (this is exactly what happened on the first
attempt: the sheet never dismissed, `requestWrite(for:)` never resolved, and every
downstream assertion timed out). Fixed by tapping "Turn On All" first, then "Allow" —
`OnboardingUITests.handleHealthKitPermissionSheetIfPresented`. Also notable: this sheet is
hosted in a *different process ID* in the accessibility snapshot than the app itself, yet
is directly queryable via plain `app.*` element queries (not a cross-process alert an
`addUIInterruptionMonitor` is needed for) — the interruption-monitor approach this file
started with was dead code that never fired and was removed. SwiftUI's `List` is also
lazily rendered (backed by a `UICollectionView`); the freshness header pushes the last two
P0 rows below the fold on first layout, so both UI tests scroll (`app.swipeUp()`) before
asserting on `weight`/`sleep` rows.

**Tests, both required by WP-10's "Tests" line, both passing via a real
`xcodebuild test`, not typecheck-only:** `OnboardingUITests
.testOnboardingHappyPathWithStubbedGoogle` — launches with `-UITestStubGoogle`, drives
the real HealthKit permission sheet, taps the stubbed "Sign in with Google" (resolves in
~200ms with no network call), waits through the stubbed first sync (empty pages, `.ok`
status), and asserts all 4 P0 rows render on the dashboard. `DashboardUITests
.testDashboardRendersPerTypeStatesFromSeededContainer` — launches with `-UITestSeedData`
(seeds `steps`/`heart_rate` as `.ok` with distinct item counts, `weight` as never-synced
`.idle`, `sleep` as `.error` with a specific message) directly into `DashboardView` (no
onboarding, no HealthKit/Google calls at all) and asserts every per-type state renders,
including that the error text is present rather than swallowed (architecture.md's "errors
render rather than vanish").

**Verification performed in this session, on a real simulator, not settled for
typecheck-only (WP-10's explicit ask):** toolchain — Xcode 26.4.1, iOS 26.4.1 simulator
runtime, "iPhone 17 Pro" simulator (`50EC4D33-A8EE-4A91-9617-8B2B757B971D`).
`xcodegen generate` → `xcodebuild build -scheme HealthLoom -destination 'id=...'` —
**BUILD SUCCEEDED**, zero warnings, zero errors. `xcodebuild build-for-testing` —
**TEST BUILD SUCCEEDED**, including the new `HealthLoomUITests` target (which needed its
own `SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated` override in `project.yml` — the
project-wide `MainActor` default, correct for the app/onboarding/dashboard code, conflicts
with `XCTestCase`'s own `nonisolated` lifecycle methods; individual test methods that
touch `XCUIApplication` are annotated `@MainActor` explicitly instead). `xcodebuild test
-scheme HealthLoom -destination 'id=...'` (the full scheme, both `HealthLoomTests` and
`HealthLoomUITests`) — **TEST SUCCEEDED**: `HealthLoomTests` 1/1 (WP-01's placeholder,
untouched), `HealthLoomUITests` 2/2 (`DashboardUITests`, `OnboardingUITests`), 0 failures,
0 warnings, run three times total during debugging (the last one clean end-to-end).
Re-ran `swift test -Xswiftc -warnings-as-errors` in all five packages after finishing —
still 152/38 combined (CoreModel 15/6, Secrets 14/3, GoogleHealthClient 35/7, SyncKit
87/11, CoachKit 1/0), 0 failures, 0 warnings, confirming this WP touched nothing under
`Packages/`.

**Deviations from the plan's literal text (handoff protocol's "blocked?" clause):** (1)
the two accessibility-identifier/`Text` pitfalls above weren't anticipated by the plan at
all (it just says "verified via view/accessibility identifiers") — the fixes are
structural (no container-level identifiers double as both a row/screen marker *and* a
parent of more specific ones) rather than a one-line patch, so future WPs adding new
screens should follow the same "identifiers only on leaves" rule. (2) The onboarding UI
test drives the real HealthKit permission sheet rather than stubbing it — WP-10's own
"Tests" line only names `-UITestStubGoogle`, and test-plan.md §5 explicitly says "handle
system alert" for this exact smoke test, so this is the plan's intent, not a deviation,
but it does make this one test the slowest and most environment-sensitive in the suite
(a fresh simulator with no prior HealthKit authorization for HealthLoom is required for
the "Turn On All" flow to appear at all; a simulator where authorization was already
granted skips the sheet entirely and the test's waits simply time out quickly and
proceed — both paths were exercised in this session via `xcrun simctl uninstall`
between runs). (3) `GoogleAuthConfig.clientID` is a placeholder string
(`"GOOGLE_IOS_CLIENT_ID_PENDING_P-1.3"`) — still gated on the same human prerequisite
WP-04/05 flagged; the real (non-stubbed) `LiveGoogleConsentCoordinator`/`GoogleAuthManager
.beginConsent` path is fully wired and compiles/builds for iOS, but pressing "Sign in with
Google" in a real (non-`-UITestStubGoogle`) run will fail against Google's real servers
until that client exists — exactly the same outstanding gap WP-04/05 already documented,
now reachable from the UI rather than just the package API. (4) Did not implement a
dedicated UI test for the Workspace-unsupported or HealthKit-unavailable screens (not
required by WP-10's "Tests" line, which names only the happy path + dashboard states) —
both screens exist and are wired into `OnboardingFlowView`'s state machine
(`WorkspaceUnsupportedView`, `HealthKitUnavailableView`), reachable from
`GoogleConsentCoordinator`'s `.workspaceUnsupported` result and `HealthKitAuth.isAvailable
== false` respectively, but neither path was exercised by an automated test in this
session (the Workspace path needs a real Workspace-account consent response to trigger
naturally; the HK-unavailable path needs an iPad destination, out of scope per
`project.yml`'s `TARGETED_DEVICE_FAMILY: "1"` for P0). **P0 exit criterion (WP-10's "Done
when," architecture.md's phase goal) — structurally complete, real-account portion still
gated on P-1.3 as always:** the full pipeline (HealthKit permission → Google consent →
`syncEngine.syncAll` → dashboard reading `SyncState`) is wired end-to-end and provably
runs without crashing or losing errors (both UI tests exercise it against real HealthKit
and a stubbed-but-structurally-identical Google path); a real Fitbit/Pixel account's data
flowing through `GoogleHealthClient`'s real network path remains untestable without the
still-outstanding Google Cloud OAuth client (P-1.3) and Google Health API verification —
exactly the gap every prior WP touching `GoogleHealthClient`/`GoogleAuthManager` already
flagged, not a new one introduced here.

## WP-11 · TypeMapper full table

Extended `Packages/SyncKit/Sources/SyncKit/TypeMapper/` with the thirteen remaining rows
of base-knowledge.md §5, additive to WP-07's existing `MappedDecision`/`MappedObject`
pattern (no restructuring): distance (`.distanceWalkingRunning`, meters — already
normalized mm→m upstream by GoogleHealthClient's WP-05 `UnitNormalizer`, reused rather
than duplicated), floors (`.flightsClimbed`, count), active energy burned
(`.activeEnergyBurned`, kilocalorie), resting heart rate (`.restingHeartRate`,
count/min, reusing WP-07's `heartRateValidRange`), heart rate variability (routed to
`.localOnly`, **not** `heartRateVariabilitySDNN` — see below), oxygen saturation
(`.oxygenSaturation`, fraction), respiratory rate (`.respiratoryRate`, count/min), VO2
Max + Run VO2 Max (both → `.vo2Max`, a composed mL/(kg·min) unit), body fat
(`.bodyFatPercentage`, fraction), height (`.height`, meters), blood glucose
(`.bloodGlucose`, two unit variants — see below), core body temperature
(`.bodyTemperature`, degreeCelsius), and hydration (`.dietaryWater`, liters). Routing
continues to dispatch off `GoogleDataType.writability` exactly as WP-07 established
(`decideHealthKitMapped`'s switch only gained cases; the outer `decide(_:)` routing
shape is untouched). Every new emitted sample goes through the same shared
`metadata(for:)` helper WP-07 wrote, so `HKMetadataKeyExternalUUID`/
`"healthloom.externalID"`/`"healthloom.sourceDevice"` stamping is automatic and was never
re-implemented per type.

**New `MappedUnit` cases** (`MappedTypes.swift`) — `.meter`, `.kilocalorie`, `.fraction`,
`.degreeCelsius`, `.liter`, `.milligramsPerDeciliter`, `.millimolesPerLiter`,
`.vo2MaxUnit` — each verified against the **real** `HKUnit`/`HKQuantityTypeIdentifier`
factory APIs before being written into `MappedObject.swift`'s `makeHKUnit()`, not
guessed: read `HKUnit.h` directly from the iOS 26.4 simulator SDK
(`/Applications/Xcode.app/.../iPhoneSimulator26.4.sdk/.../HealthKit.framework/Headers/HKUnit.h`)
to confirm every factory selector (`gramUnitWithMetricPrefix:`, `moleUnitWithMetricPrefix:
molarMass:`, `percentUnit` — "0.0-1.0" per its own doc comment, confirming `.percent()`
is exactly the `0...1` fraction unit HealthKit itself calls "percent" — `literUnit`,
`degreeCelsiusUnit`, the `HKUnitMolarMassBloodGlucose` `#define` constant
`180.15588000005408`), then ran a scratch `xcrun swiftc -typecheck` against the real
`HealthKit.framework` (arm64-apple-ios26.0-simulator target) exercising every planned
`HKUnit`/`HKQuantityTypeIdentifier` expression verbatim (`HKUnit.literUnit(with:
.milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))` for
VO2 Max; `HKUnit.gramUnit(with: .milli).unitDivided(by: HKUnit.literUnit(with: .deci))`
for mg/dL; `HKUnit.moleUnit(with: .milli, molarMass: HKUnitMolarMassBloodGlucose)
.unitDivided(by: .liter())` for mmol/L; `.percent()`, `.degreeCelsius()`, `.liter()`,
`.meter()`, `.kilocalorie()`) — zero errors before any of it was written into
production code. VO2 Max's unit is built via `HKUnit`'s multiply/divide combinators
(same pattern as WP-07's `.countPerMinute`) rather than `HKUnit(from: "mL/(kg*min)")`
string parsing, to avoid depending on an unverified unit-string grammar.

**HRV — pinned per this WP's explicit instruction, not silently guessed:**
base-knowledge.md §3/§5 names Google's type only as "Heart Rate Variability" and pairs
it with `heartRateVariabilitySDNN` in the mapping table, but documents neither an
algorithm, a field name, nor a unit anywhere — there is no way to *confirm* SDNN from
this doc. CoreModel's writability table (`GoogleDataType.heartRateVariability
.writability`) still declares `"HKQuantityTypeIdentifierHeartRateVariabilitySDNN"` as an
*available* target (per WP-02's own note that the table records availability, not a
write decision — the identical pattern already used for `totalCalories`/
`basalEnergyBurned`), but `TypeMapper.decideHeartRateVariability` unconditionally
returns `.localOnly`, ignoring that available target. The reasoning (flagged explicitly
in-code as **out-of-band knowledge, not sourced from base-knowledge.md**): Fitbit's own
HRV metric is widely documented elsewhere in the wearable industry as an overnight
**RMSSD**-based figure — a different statistic over a different window than SDNN, not a
rescaled version of the same number. Writing an RMSSD value into
`heartRateVariabilitySDNN` would silently mislabel data in Apple Health under a claim
this mapper cannot verify, which is worse than not writing it. Tested explicitly
(`heartRateVariabilityRoutesToLocalOnlyNotSDNN`, `TypeMapperGoldenTests.swift`, and its
HK-layer counterpart in `TypeMapperHealthKitMappingTests.swift`) — the test asserts
*both* that `decide(_:)` returns `.localOnly` *and* that CoreModel's writability table
still declares the SDNN target, so this reads as a deliberate override, not a routing
bug. The raw `rmssd`-named field (fixture-only; `decideHeartRateVariability` never reads
it) is preserved verbatim via `GoogleDataPoint` for WP-09/WP-14 to persist to
`LocalSample.payloadJSON`, just never written to HealthKit under an unconfirmed label.

**Energy split — no basal invented, per this WP's explicit instruction:** only
`.activeEnergyBurned` → `HKQuantityTypeIdentifierActiveEnergyBurned` is implemented.
`.totalCalories` (a distinct Google type CoreModel's writability table pairs with
`HKQuantityTypeIdentifierBasalEnergyBurned`, per §5's positional "Active Energy Burned /
Total Calories → activeEnergyBurned / basalEnergyBurned" reading) is deliberately **not**
handled — it falls through `decideHealthKitMapped`'s `default` case to `.skip`, with an
in-line doc comment explaining why: no fixture/payload evidence anywhere in this session
separates an active-only reading from a basal-only one, and writing Google's
undifferentiated total into `basalEnergyBurned` would fabricate a real basal-only
reading Google never actually reported. Tested explicitly (`totalCaloriesRoutesToSkip`).
If a future WP finds a real payload that *does* separate active from basal, this is the
one function (`decideHealthKitMapped`'s `default` case) to revisit.

**Blood glucose — two fixture variants, no assumed conversion:** base-knowledge.md
documents neither Google's field name(s) for this type nor which of the two
clinically-standard units (US mg/dL vs. most-of-the-rest-of-the-world mmol/L) it
reports, so per this WP's explicit instruction, both variants were built rather than
guessing one: `TypeMapper.decideBloodGlucose` checks for a `mg_per_dl` field first, then
`mmol_per_l`, and emits the corresponding `MappedUnit` — the field's *presence* signals
the unit, not a separate unit-indicator string (an assumption, flagged as such in-code
and in both fixtures' `_comment`s, since neither payload shape is confirmed).
Critically, **no conversion is ever performed between the two units** — each is passed
straight through in its own `HKUnit`; if a real payload turns out to use a single field
name gated by a separate unit indicator instead, `decideBloodGlucose` is the one place to
update. Both variants have golden tests (`bloodGlucoseMgDLGolden`/
`bloodGlucoseMmolLGolden`) and real-`HKQuantity` HK-mapping tests confirming the exact
composed units above.

**SpO2 / body fat — percentage→fraction conversion, tested explicitly, never clamped:**
base-knowledge.md doesn't pin down whether Google's wire payload for either field is
already a `0...1` fraction or a `0...100` percentage; assumed `0...100` (every
consumer-facing SpO2/body-fat reading either platform surfaces to a user is shown as a
percentage) and converted via `/ 100.0` in `decideOxygenSaturation`/`decideBodyFat` —
**never** passed through unconverted, since HealthKit requires `0...1`
(base-knowledge.md §5 "fraction 0-1 in HK!"/"fraction in HK"). Both `decide` functions
guard their raw input to a shared `percentageValidRange = 0.0...100.0` *before*
converting, so an out-of-range input (negative, or >100 — clearly not a percentage) is
**dropped, not clamped** — structurally guaranteeing the emitted fraction lands in
`0...1` rather than merely hoping it does. Tests: golden tests assert the exact `97 →
0.97`/`22 → 0.22` conversion for both types; a dedicated property test
(`fractionOutputsAlwaysStayInUnitInterval`, parameterized over `[0, 22, 55.5, 97, 100]`)
asserts every `.fraction`-unit sample's value is in `0...1`; a companion property test
(`outOfRangePercentageIsDroppedNotClamped`, parameterized over `[-5, -0.01, 100.01,
250]`) asserts out-of-range inputs are dropped, not force-clamped into range.

**Other unit/payload assumptions, each flagged in-code and in the corresponding JSON
fixture's `_comment` (base-knowledge.md documents none of Google's exact wire field
names beyond the `<data_type>.<field>` nesting convention itself, per §2):** floors'
`count`, active energy burned's `kcal`, resting HR's `bpm` (a full-day interval, per
base-knowledge.md §3's "D" = Daily record type), respiratory rate's `breathsPerMinute`,
VO2 Max/Run VO2 Max's `value`, height's `meters`, core body temperature's `celsius`, and
hydration's `liters` are all invented field names, chosen for consistency with the
existing four P0 fixtures' naming style (short, HealthKit-unit-matching) — none are
confirmed against a real payload, same posture WP-07 already established for weight's
`mass` field and flagged as "unconfirmed pending real API access" (P-1.3). Height,
respiratory rate, and core body temperature each got a generous, documented
sensor/unit-mismatch guard range (`heightValidRange`, `respiratoryRateValidRange`,
`coreBodyTemperatureValidRange`), same "comfortably wider than any plausible reading"
philosophy as WP-07's `heartRateValidRange`. Respiratory rate's base-knowledge.md §5 row
("Respiratory Rate") has no exact §3 name match either — resolved identically to WP-02's
own note, to the sample-level `respiratoryRateSleepSummary` case (the "Daily Respiratory
Rate" sibling remains `.skip`, unimplemented, per CoreModel's existing table). Hydration
Log is a Session (Se) record type per base-knowledge.md §3, but WP-11 only asks for a
plain `dietaryWater` quantity mapping (not a session/correlation structure the way
Exercise/Food are) — treated like the other Sample-shaped scalar fixtures rather than
built with `SleepSessionDecoding`-style nested payload parsing; flagged in-code in case
a future WP finds hydration logs actually arrive as multi-entry sessions.

**Fixtures added** under
`Packages/GoogleHealthClient/Tests/GoogleHealthClientTests/Fixtures/GoogleHealth/`
(fixtures only, per this WP's scope — no GoogleHealthClient *source* or test `.swift`
files touched, so these are documentation/spec artifacts SyncKit's own
`TypeMapperFixtures.swift` mirrors as literal `GoogleDataPoint` values, exactly as WP-07
did for the four pre-existing ones): `floors.json`, `active-energy-burned.json`,
`daily-resting-heart-rate.json`, `heart-rate-variability.json`,
`oxygen-saturation.json`, `respiratory-rate.json`, `vo2-max.json`, `run-vo2-max.json`,
`height.json`, `body-fat.json`, `blood-glucose-mgdl.json`, `blood-glucose-mmol.json`,
`core-body-temperature.json`, `hydration-log.json` — fourteen files, each with a
`_comment` recording its envelope/field-name assumptions, matching the existing
fixtures' documentation convention exactly. `distance.json` (WP-05) was reused as-is, no
new distance fixture needed. **No `GoogleDataPoint` field gap was found** — every new
type's payload fits the existing flat `values: [String: Double]` shape (or, for blood
glucose, two mutually-exclusive keys within it); nothing required a new field on
`GoogleDataPoint` itself, so there is no gap to report against GoogleHealthClient's
scope.

**Fixed one now-stale WP-07 test:** `TypeMapperGoldenTests
.unimplementedHealthKitTypeRoutesToSkipForNow` used `.distance` as its "not yet
implemented" exemplar; since this WP implements distance, that exact test would have
started asserting the *wrong* thing (a valid distance point would now map to
`.quantity`, not `.skip`) rather than failing loudly — caught by actually building the
test target (not just reading), fixed by switching the exemplar to `.exercise`
(WP-12's job, still genuinely unimplemented) and updating its doc comment.

**Tests** (`Packages/SyncKit/Tests/SyncKitTests/TypeMapper/`, all in existing WP-07
files, none new — following this WP's explicit instruction not to write a parallel
suite): `TypeMapperGoldenTests.swift` gained one golden test per new row (distance,
floors, active energy burned, resting HR, HRV-routes-to-localOnly, SpO2 with explicit
percent→fraction assertion, respiratory rate, VO2 Max, Run VO2 Max, height, body fat with
explicit percent→fraction assertion, blood glucose mg/dL, blood glucose mmol/L, core
body temperature, hydration) plus `totalCaloriesRoutesToSkip`, and had its stale
`.distance` exemplar fixed as above. `TypeMapperFixtures.swift` gained one builder
function per new type (fourteen total, `vo2MaxPoint` parameterized over `dataType` to
cover both VO2 Max Google types with one function). `TypeMapperPropertyTests.swift`:
`neverEmitsSampleWithEndBeforeStart` and `reversedWindowIsAlwaysDropped` now exercise
all seventeen implemented `.healthKit` rows (not a second parallel test), and the
placeholder `fractionTypedUnitPropertyIsNotYetApplicable` test — WP-07's own
deliberately-exhaustive-switch tripwire, written specifically so adding a fraction case
without a property test alongside it would fail to compile — was replaced by the two
real tests described above (`fractionOutputsAlwaysStayInUnitInterval`,
`outOfRangePercentageIsDroppedNotClamped`); confirmed this tripwire actually fired
before the fix (`swift build --build-tests` failed with "switch must be exhaustive,
add missing case: '.meter'..." etc. until the placeholder was replaced), i.e. WP-07's
guard rail worked exactly as designed. `TypeMapperOutOfRangeTests.swift` gained
per-type negative/implausible-value coverage for every new type with a numeric guard
(distance, floors, active energy, resting HR, respiratory rate, VO2 Max, height, blood
glucose both units, core body temperature, hydration) plus a missing-both-fields blood
glucose case. `TypeMapperHealthKitMappingTests.swift` gained one real-`HKQuantitySample`
test per new HK-mapped type (confirming exact `HKQuantityType`/`HKQuantity`
unit+value/dates) plus the HRV-maps-to-`.localOnly`-through-`map(_:)` counterpart to the
golden-layer test.

**Verification performed in this session:** `swift test -Xswiftc -warnings-as-errors`
from a clean `.build` in `Packages/SyncKit` — **133 tests / 11 suites, 0 failures, 0
warnings** (87/11 pre-existing WP-06/07/08/09 tests + 46 new; no new suite files, all
additions extend the six existing WP-07 TypeMapper test files, per this WP's scope);
same command in `Packages/GoogleHealthClient` — **35 tests / 7 suites, 0 failures, 0
warnings**, unchanged from WP-05 (only JSON fixtures were added, no source or test
`.swift` changes, so the count is identical — confirms the fixture additions didn't
perturb anything). Then re-ran `swift test -Xswiftc -warnings-as-errors` in each of
`Packages/CoreModel` (15/6), `Packages/Secrets` (14/3), and `Packages/CoachKit` (1/0)
without editing any of them — all five packages still pass together, 0 failures, 0
warnings across the board, 198 tests total combined. **Deviations from the plan's
literal text (handoff protocol's "blocked?" clause):** (1) HRV and `.totalCalories` both
deliberately don't use the HealthKit target CoreModel's writability table declares for
them — fully justified above, and exactly the kind of call WP-02's own note anticipated
TypeMapper making; (2) several field names (floors/energy/respiratory-rate/VO2Max/
height/core-body-temp/hydration) are invented, not confirmed, same posture as WP-07's
weight-unit note — flagged per-field above and in each fixture's `_comment` rather than
silently assumed; (3) fixed a pre-existing WP-07 test that this WP's own distance
implementation would have silently made incorrect (see above) — a necessary,
narrowly-scoped edit to an existing SyncKit test file, not a new deviation from this
WP's own instructions. **Deliberately deferred, as scoped:** Exercise → `HKWorkout`
(WP-12), Food/Nutrition Log → `HKCorrelation(.food)` (WP-13), and any real confirmation
of the field-name/unit assumptions above against a live payload — all still gated on
P-1.3 (the outstanding Google Cloud OAuth client), exactly the recurring gap every prior
WP touching `GoogleHealthClient`/`GoogleAuthManager` has already flagged.

## WP-12 · Exercise → HKWorkout

Built the Exercise → `HKWorkout` pipeline entirely within `Packages/SyncKit`, following
the exact pure/impure split every prior SyncKit WP established. **New files:**
**`TypeMapper/ExerciseSessionDecoding.swift`** — a `nonisolated` wire struct
(`ExerciseSessionWire`) decoded from `GoogleDataPoint.sessionPayload` via a plain
`JSONDecoder`, mirroring WP-07's `SleepSessionDecoding.swift` precisely (Exercise is a
Session (Se) record type per base-knowledge.md §3, exactly like Sleep). **`HealthKitWriter/
WorkoutBuilding.swift`** — `protocol WorkoutBuilding` (`beginCollection`/`addSamples`/
`addMetadata`/`endCollection`/`finishWorkout`, all `async throws`) and
`protocol WorkoutBuilderFactory`, abstracting the real, concrete `HKWorkoutBuilder` class
(not itself protocol-based) so `HealthKitWriter.saveWorkout(_:)` is testable without a
HealthKit entitlement — the exact same seam-over-a-concrete-API rationale
`HealthStoreProtocol.swift` (WP-08) already established for `HKHealthStore`.
`HKWorkoutBuilderAdapter`/`HealthKitWorkoutBuilderFactory` are the real production
conformers. Extended **`TypeMapper/MappedTypes.swift`** with `MappedWorkoutActivityType`
(a HealthKit-free enum of 12 named buckets + `.other`) and `MappedWorkout` (activity type,
start/end, optional distance-in-meters/energy-in-kilocalories, `MappedMetadata`), and gave
`MappedDecision` a new `.workout(MappedWorkout)` case. Extended **`TypeMapper/
TypeMapper.swift`** with `decideExercise(_:)` and the required explicit
`googleExerciseActivityTypes: [String: MappedWorkoutActivityType]` table (13 entries, see
below), wired into `decideHealthKitMapped`'s switch under an explicit `case .exercise`
(previously falling through to `default` → `.skip`, exactly the stub WP-11's own entry
flagged as this WP's job). Extended **`TypeMapper/MappedObject.swift`** with
`MappedObject.workout(MappedWorkout)` (deliberately **not** `#if canImport(HealthKit)`-
guarded, since `MappedWorkout` itself is HealthKit-free — unlike `.quantity`/`.category`,
`TypeMapper.map(_:)`'s `.workout` arm is a pure pass-through of the same value, not a
real-`HKWorkout` construction — see below for why), `MappedWorkoutActivityType
.makeHKWorkoutActivityType()` (switches to the real, *named* `HKWorkoutActivityType` case
— deliberately not a raw-`Int` mirror the way `MappedSleepStage` mirrors
`HKCategoryValueSleepAnalysis`, since `HKWorkoutActivityType` has ~80 cases across many OS
versions and hand-mirroring raw values would be far more error-prone), and changed
`MappedMetadata.makeHKMetadataDictionary()` from `fileprivate` to internal (module-default)
access so `HealthKitWriter.swift`, a different file in the same module, can reuse it for
the workout's own metadata and its attached distance/energy samples.

**Why `HKWorkout` isn't constructed the way `HKQuantitySample`/`HKCategorySample` are:**
unlike those two (plain, synchronous initializers), a real `HKWorkout` can only be built
through `HKWorkoutBuilder`'s async, store-backed `beginCollection → add(samples) →
endCollection → finishWorkout` flow (its own direct initializers are deprecated, per
implementation-plan.md's own note) — there is no synchronous "just construct the object"
path the way WP-07's `MappedObject.swift` established for quantity/category samples. So
`TypeMapper.map(_:)`'s `.workout` case is a pure pass-through of the same `MappedWorkout`
value `decide(_:)` produced; the *real* HealthKit-object-construction layer for workouts
is **`HealthKitWriter.saveWorkout(_:)`** itself (HealthKitWriter.swift) — this is what the
task's "keep the decision layer separate from the HK-object-construction layer" instruction
meant concretely for Exercise, and it's why `saveWorkout`'s signature changed from the
WP-08 stub's `([HKObject]) throws` to `(MappedWorkout) async throws -> HKWorkout?`.

**`HealthKitWriter.saveWorkout(_:)` — the real implementation, replacing the WP-08 stub:**
requests a `WorkoutBuilding` from the injected `workoutBuilderFactory` (activity type via
`makeHKWorkoutActivityType()`, `device: nil` — Google's source device is carried as
`healthloom.sourceDevice` metadata, not a real `HKDevice`, matching this codebase's existing
posture of never fabricating one), then `beginCollection(at: workout.start)` →
(if present) builds `HKQuantitySample`s for `HKQuantityTypeIdentifierDistanceWalkingRunning`
(meters) and `HKQuantityTypeIdentifierActiveEnergyBurned` (kilocalories), each stamped with
the workout's own metadata, and `addSamples(_:)`s them together → `addMetadata(_:)` (the
workout's own D4 metadata: `HKMetadataKeyExternalUUID`/`healthloom.externalID`/
`healthloom.sourceDevice`, via the now-internal `makeHKMetadataDictionary()`) →
`endCollection(at: workout.end)` → `finishWorkout()`, returned as-is
(`@discardableResult ... -> HKWorkout?`). **Return-value contract, taken directly from
`HKWorkoutBuilder.finishWorkout()`'s own doc comment** ("If both workout and error are nil
then finishing the workout succeeded but the workout sample is not available because the
device is locked"): a `nil`, non-throwing result is a **documented success**, not an error
— `saveWorkout` never converts it into a thrown failure, and `WorkoutSavingTests.swift`
has a dedicated test (`nilFinishResultWithoutAnErrorIsStillSuccess`) proving this.
`HealthKitWriterError.workoutsNotYetImplemented` was removed (its own WP-08 doc comment
said "never remove this without replacing it with a real implementation" — done); every
`saveWorkout` failure now surfaces as `.underlying(String(describing:))`, matching every
other method in this file. `HealthKitWriter`'s primary initializer gained a
`workoutBuilderFactory: WorkoutBuilderFactory = HealthKitWorkoutBuilderFactory(healthStore:
HKHealthStore())` parameter (default value, so every pre-existing call site — all 17
WP-08 tests plus WP-09's `SyncEngine` construction sites — keeps compiling unchanged); the
`healthStore:`-convenience initializer now builds the workout-builder factory from the same
shared store.

**The Google exercise-type table — 13 entries, invented and flagged for reconciliation**
(this WP's honesty-flag requirement, same posture as WP-11's HRV/blood-glucose notes):
base-knowledge.md §5's mapping-table row for Exercise says only "~13 Google types are
coarse" — it names **zero** actual wire-string values anywhere in the document. The table
below is a reasonable, documented invention based on common Fitbit/Google Fit exercise
categories, **not** a confirmed enumeration of the real Google Health API's actual enum
values, and **must be reconciled against real payloads once P-1.3 (the Google Cloud OAuth
client) unblocks real API access** — flagged here, in `TypeMapper.swift`'s
`googleExerciseActivityTypes` doc comment, and in `MappedWorkoutActivityType`'s own doc
comment (MappedTypes.swift):

| Wire string (invented) | `MappedWorkoutActivityType` | Real `HKWorkoutActivityType` |
|---|---|---|
| `"run"` | `.running` | `.running` |
| `"walk"` | `.walking` | `.walking` |
| `"bike"` | `.cycling` | `.cycling` |
| `"swim"` | `.swimming` | `.swimming` |
| `"hike"` | `.hiking` | `.hiking` |
| `"weights"` | `.traditionalStrengthTraining` | `.traditionalStrengthTraining` |
| `"yoga"` | `.yoga` | `.yoga` |
| `"elliptical"` | `.elliptical` | `.elliptical` |
| `"rowing"` | `.rowing` | `.rowing` |
| `"hiit"` | `.highIntensityIntervalTraining` | `.highIntensityIntervalTraining` |
| `"stair_climbing"` | `.stairClimbing` | `.stairClimbing` |
| `"core_training"` | `.coreTraining` | `.coreTraining` |
| `"workout"` (Google's own generic/unspecified bucket) | `.other` | `.other` |
| *(anything else — genuinely unrecognized)* | `.other` (default) | `.other` |

Any wire string not in the table — not just `"workout"`, which is itself an explicit entry
that also targets `.other` — defaults to `.other` via a plain `?? .other` dictionary
lookup, per this WP's explicit "default bucket .other for anything unrecognized"
instruction; both paths (`"workout"` and a truly-unknown string) are golden-tested
independently so the default-fallback behavior is proven, not just implied by the explicit
entry. The real `HKWorkoutActivityType` case names (12 named buckets + `.other`, all
verified to exist against the real SDK — see "Verification" below) were read directly from
`HealthKit.framework/Headers/HKWorkout.h` on this machine's iOS 26.4 simulator SDK, not
guessed; `HKWorkoutActivityType` itself has on the order of 80 cases across OS versions
(American Football through UnderwaterDiving, plus several `API_DEPRECATED` ones like plain
`.dance`), so this table intentionally picks a conservative dozen unambiguous,
long-stable cases rather than trying to cover every nuance a real payload might eventually
need — broadening it later (e.g. splitting `"bike"` into indoor/outdoor cycling, adding a
dedicated dance/pilates/martial-arts bucket) is a one-line dictionary addition, not a
structural change.

**Exercise session wire-shape assumptions (all flagged, none confirmed against a real
payload — same posture as every WP-11 field-name note):** decoded fields are
`"exercise.activity_type"` (String), `"exercise.distance"` (assumed **meters**, not
millimeters — base-knowledge.md's only confirmed odd-base-unit example is the standalone
`Distance` Google type's own field, normalized by `UnitNormalizer` keyed specifically to
`"distance.distance"`; that table doesn't cover Exercise's nested session payload at all,
and `sessionPayload` is preserved **before** any unit normalization runs, so any
conversion here is this decoder's own responsibility — chose meters, matching WP-11's
"height already in meters" precedent, not the millimeter convention; flagged as needing
reconciliation, and if wrong, only `ExerciseSessionDecoding.swift` needs updating), and
`"exercise.energy"` (assumed kilocalories, matching WP-11's active-energy-burned "kcal"
convention). **Duration is deliberately not a separate decoded field** — the session's own
outer `GoogleDataPoint.start`/`.end` already bound the whole workout (exactly like Sleep),
and those are precisely the two dates `HKWorkoutBuilder` needs for
`beginCollection`/`endCollection`; this is a design decision, not an unconfirmed
assumption, and is documented as such in `ExerciseSessionDecoding.swift`'s header.
A negative distance/energy reading is dropped (nil'd) rather than kept, but — unlike an
out-of-range heart rate, which drops the *entire* point — an implausible auxiliary
attachment doesn't invalidate the whole workout session, so only that one optional field is
nil'd, not the whole decision; tested explicitly
(`negativeDistanceAndEnergyAreDroppedNotKept`). A missing/malformed `sessionPayload`, or one
missing the `activity_type` field entirely, routes to `.skip` (never crashes), matching
Sleep's precedent exactly. **Deviation from the WP-07/11 fixture convention, explicitly
scope-driven:** unlike every WP-07/11 fixture, there is **no** companion JSON fixture under
`Packages/GoogleHealthClient/Tests/GoogleHealthClientTests/Fixtures/GoogleHealth/`
documenting these wire-shape assumptions via a `"_comment"` key — WP-12's stated scope is
`Packages/SyncKit` only ("do NOT touch ... GoogleHealthClient"), so the assumptions are
documented instead in `ExerciseSessionDecoding.swift`'s header and
`TypeMapperFixtures.swift`'s `exercisePoint(...)` doc comment. Flagged here per the
handoff protocol so whoever eventually adds a real GoogleHealthClient exercise fixture
knows to reconcile it against these two files rather than re-deriving the shape from
scratch.

**Necessary cross-file compile fixes outside TypeMapper/HealthKitWriter (flagged per the
handoff protocol's "if you believe another module must change, stop and report" clause —
reported here, and fixed, since leaving them broken would fail this WP's own required
`swift test` gate for the whole package):** adding `MappedObject.workout`/
`MappedDecision.workout` makes two pre-existing **exhaustive** switches elsewhere in
`SyncKit` (added by WP-09, not touched by this WP's nominal TypeMapper/HealthKitWriter
scope) fail to compile unless given a new arm. (1) `SyncEngine.swift`'s
`processPage(_:knownExternalIDs:context:)` switches exhaustively over `MappedObject` to
route `.quantity`/`.category` into the write batch and `.localOnly`/`.skip` elsewhere —
added `case .workout: skipCount += 1`, documented inline as a deliberate no-op-for-now:
wiring workouts through `SyncEngine`'s actual incremental pipeline (a
`HKObjectType.workoutType()` existence-diff before calling the new `writer.saveWorkout(_:)`,
since workouts don't flow through `writer.save(batch)` at all) is genuinely out of this
WP's scope — arguably WP-12b's job, since D13's watch-priority conflict resolution should
run before a Google Exercise session is even considered for writing as an `HKWorkout` (a
watch-covered session should never reach `saveWorkout` in the first place). **This is
flagged here as required follow-up, not silently left undone.** (2)
`SyncEngineTests.swift`'s `SuppressingConflictFilter.resolve(_:for:)` (a test-only
`ConflictFiltering` conformer) has the same kind of exhaustive switch — added
`case .workout: return mapped` (pass-through, matching `.localOnly`/`.skip`'s existing
arm), since that test predates workouts and isn't about them. Both fixes are one arm each,
behavior-neutral for every pre-existing test (all of which pre-date `.workout` and never
produce it), and were required purely to keep the shared `MappedObject`/`MappedDecision`
enums' exhaustiveness satisfied — not a scope creep into WP-09's actual sync logic.

**Verification that the real `HKWorkoutBuilder` API surface matches this design, performed
*before* writing production code** (same "confirm against the real SDK, don't guess"
discipline WP-06/07/08/11 all established): read
`HealthKit.framework/Headers/HKWorkoutBuilder.h` and `HKWorkout.h` directly from the iOS
26.4 simulator SDK on this machine, confirming `beginCollectionWithStartDate:completion:` /
`addSamples:completion:` / `addMetadata:completion:` / `endCollectionWithEndDate:completion:`
/ `finishWorkoutWithCompletion:` all bridge to Swift `async throws` via
`NS_SWIFT_ASYNC_NAME`/`NS_SWIFT_ASYNC_THROWS_ON_FALSE`, and confirming `finishWorkout()`'s
own doc comment's "nil without error is still success" contract; then ran a scratch
`xcrun swiftc -typecheck` (in a disposable directory under this session's scratchpad,
never part of the repo) against the real `HealthKit.framework` for
`arm64-apple-ios26.0-simulator`, using this repo's exact `Package.swift` flags
(`-swift-version 6 -strict-concurrency=complete -default-isolation MainActor
-enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature
InferIsolatedConformances -warnings-as-errors`) — **zero errors, zero warnings** — for (1)
the full `beginCollection → addSamples → addMetadata → endCollection → finishWorkout` call
sequence against a real `HKWorkoutBuilder`, (2) all 13 real `HKWorkoutActivityType` case
names this table needs (`.running`/`.walking`/`.cycling`/`.swimming`/`.hiking`/
`.traditionalStrengthTraining`/`.yoga`/`.elliptical`/`.rowing`/
`.highIntensityIntervalTraining`/`.stairClimbing`/`.coreTraining`/`.other`), and (3) — the
one genuinely tricky question this WP had to resolve empirically rather than by
reasoning — whether a test could construct a real `HKWorkout` fixture at all, given every
`HKWorkout` initializer is `API_DEPRECATED("Use HKWorkoutBuilder", ...)` and this repo
builds with `-warnings-as-errors`. Confirmed, via a disposable scratch **SwiftPM package**
(not just a bare `swiftc` script, since the actual failure mode only shows up through
Swift Testing's macro-generated call site) with a real `import Testing` suite: marking
**both** the deprecated-initializer-calling helper function **and** the `@Test func` that
calls it with `@available(*, deprecated, message: ...)` silences the deprecation
diagnostic entirely, even under `swift test -Xswiftc -warnings-as-errors` — confirmed
empirically (clean build, test passes) before this pattern was used for real in
`MockWorkoutBuilder.swift`'s `makeFakeHKWorkoutForTesting`. This is the *only* way to
fabricate a real, non-nil `HKWorkout` test fixture without a live, authorized
`HKHealthStore` (that's the entire reason `HKWorkoutBuilder` exists), and it's used
**exclusively** in test code — production code (`HealthKitWriter.saveWorkout(_:)`) never
calls a deprecated `HKWorkout` initializer.

**In-repo real-API compilation, per this WP's own required verification path (WP-08's
precedent — `xcodebuild build -scheme SyncKit -destination 'generic/platform=iOS
Simulator'`, confirmed the scheme still exists via `xcodebuild -list`):**
`xcodebuild build -scheme SyncKit -destination 'generic/platform=iOS Simulator'` —
**BUILD SUCCEEDED**, compiling every new/changed production file
(`ExerciseSessionDecoding.swift`, `WorkoutBuilding.swift`, the extended `MappedTypes.swift`/
`TypeMapper.swift`/`MappedObject.swift`/`HealthKitWriter.swift`/`HealthKitWriterTypes.swift`/
`SyncEngine.swift`) for real `arm64-apple-ios26.0-simulator` **and**
`x86_64-apple-ios26.0-simulator` slices, zero errors, zero warnings. Then
`xcodebuild build-for-testing -scheme SyncKit -destination 'generic/platform=iOS
Simulator'` from the same session — **TEST BUILD SUCCEEDED**, additionally compiling every
new test file (`TypeMapperExerciseTests.swift`, `MockWorkoutBuilder.swift` — including its
`@available(*, deprecated)`-guarded real `HKWorkout` fixture helper — `WorkoutSavingTests
.swift`) for iOS, confirmed warning-free by grepping the full build log for
`warning:.*\.swift`/`deprecated` (zero matches; the only unrelated `warning:` line in the
raw log is Xcode's own "Metadata extraction skipped: No AppIntents.framework dependency
found" notice from the `appintentsmetadataprocessor` tool, not a Swift compiler diagnostic
and not something `-warnings-as-errors` governs). **What this does *not* verify, same
limitation WP-06/07/08 already hit and flagged again here:** the full, real
`HKWorkoutBuilder` flow — `beginCollection`/`addSamples`/`addMetadata`/`endCollection`/
`finishWorkout` actually executing against a genuinely authorized `HKHealthStore` on a
booted, HealthKit-authorized simulator or device — was **not** run end-to-end in this
session (no HealthKit entitlement / authorized simulator available here, the identical
constraint every prior HealthKit-touching WP recorded). The mock/protocol-seam tests below
substitute for it, per this WP's own explicit instruction to do exactly that when a real
authorized store isn't available.

**Tests** (28 new, across three files — two new suites plus extensions to three existing
ones): **`TypeMapperExerciseTests.swift`** (new suite, HealthKit-free, exercises
`TypeMapper.decide(_:)` only) — one parameterized golden test over all 13
`googleExerciseActivityTypes` table rows (`recognizedActivityTypeGolden`, 13 cases in one
`@Test(arguments:)`), a dedicated unknown-wire-string test proving the `.other` default
fallback independently of the explicit `"workout"` → `.other` entry
(`unrecognizedActivityTypeDefaultsToOther`), a full golden check of activity type +
start/end + distance + energy + metadata together, missing-distance-and-energy-stay-nil,
negative-distance-and-energy-are-dropped-not-kept, missing-`sessionPayload`-routes-to-skip,
payload-missing-the-activity-type-field-routes-to-skip, reversed-window-routes-to-skip, and
missing-device-display-name-stays-nil (13 tests total, one of which fans out to 13 cases —
26 assertions' worth of coverage from that one file). **`TypeMapperHealthKitMappingTests
.swift`** (extended, `#if canImport(HealthKit)`) — `everyMappedWorkoutActivityTypeMapsToItsRealHKWorkoutActivityTypeCase`
(exhaustive over `MappedWorkoutActivityType.allCases`, so a future case added to the enum
without a matching table entry here is a test failure, not a silent gap — the same
tripwire-by-construction style WP-07/11's `TypeMapperPropertyTests` fraction-unit guard
already established) and `exerciseSessionMapsToAWorkoutDecisionThroughMap` (confirms
`TypeMapper.map(_:)`'s pass-through). **`WorkoutSavingTests.swift`** (new suite,
`#if canImport(HealthKit)`, against `MockWorkoutBuilder`/`MockWorkoutBuilderFactory`) — the
required "workout-builder integration test" and "workout dedupe by externalID" per this
WP's "Tests:" line: `savesFollowTheExactBuilderSequence` (asserts the exact
`beginCollection → addSamples(2) → addMetadata(...) → endCollection → finishWorkout` call
order and payload), `requestsTheCorrectRealHKWorkoutActivityType`,
`attachesDistanceAndEnergyQuantitySamplesWhenPresent` (inspects the real constructed
`HKQuantitySample`s' types/quantities), `neitherDistanceNorEnergySampleIsAddedWhenBothAreNil`,
`stampsExternalUUIDAndSourceDeviceMetadataBeforeFinishing`,
`nilFinishResultWithoutAnErrorIsStillSuccess` (the `finishWorkout()` "device locked" success
case), `aThrownBuilderErrorPropagatesAsUnderlying`, and — the dedupe-by-externalID pair —
`aSavedWorkoutIsDiscoverableThroughTheSameExistingExternalIDsMethod` (seeds the mock
builder's `finishWorkout()` result, built via the test-only deprecated-initializer helper,
directly into the same `MockHealthStore` the writer holds — mirroring
`HKWorkoutBuilder.finishWorkout()`'s real documented behavior of saving straight to the
store, bypassing `HealthStoreProtocol.save(_:)` — then confirms
`writer.existingExternalIDs(type: HKObjectType.workoutType(), ...)`, the **exact same**
method every other type already uses, finds it) and
`callerMustCheckExistingExternalIDsBeforeSavingAgain` (documents/proves that `saveWorkout`
itself performs no dedupe — exactly like `save(_:)`, the existence-diff is the caller's job)
plus `noExistingWorkoutsBeforeAnySave` (confirms `HKObjectType.workoutType()` is accepted by
`existingExternalIDs` at all, not a special-cased no-op). Also extended, minimally:
**`TypeMapperFixtures.swift`** (`exercisePoint(...)` builder, doc comment explaining the
missing-companion-JSON-fixture deviation above), **`TypeMapperPropertyTests.swift`** (added
`.workout` to the exhaustive "never end < start" switch and the reversed-window assertion
list — now 18 rows, not 17), and removed the now-stale WP-08 stub test
(`saveWorkoutThrowsAnExplicitNotYetImplementedError`, `HealthKitWriterTests.swift`) since
the behavior it asserted (`.workoutsNotYetImplemented` always thrown) no longer exists —
the same "fix a test a WP's own change would otherwise silently make wrong" precedent
WP-11 already established for a stale WP-07 test.

**Verification performed in this session:** `swift test -Xswiftc -warnings-as-errors` from
a clean `.build` in `Packages/SyncKit` — **153 tests / 13 suites, 0 failures, 0 warnings**
(133/11 pre-existing WP-06/07/08/09/11 tests + 20 new: 2 new suites —
`TypeMapperExerciseTests`, `WorkoutSavingTests` — plus extensions to
`TypeMapperHealthKitMappingTests` and `TypeMapperPropertyTests`, net of one removed stale
test). Then re-ran `swift test -Xswiftc -warnings-as-errors` in each of `Packages/CoreModel`
(15/6), `Packages/Secrets` (14/3), `Packages/GoogleHealthClient` (35/7), and
`Packages/CoachKit` (1/0) without editing any of them — all five packages still pass
together, 0 failures, 0 warnings across the board, **218 tests total combined**.

**Deviations from the plan's literal text (handoff protocol's "blocked?" clause), all
already detailed above, indexed here for scanning:** (1) the Google exercise-type wire
strings are entirely invented (base-knowledge.md names none) — flagged as needing
reconciliation against real API access (P-1.3), same posture as every WP-11 flag; (2)
`saveWorkout`'s signature changed from the WP-08 stub's `([HKObject]) throws` to
`(MappedWorkout) async throws -> HKWorkout?` — a "signatures are starting points, not
contracts" call, necessary because a `MappedWorkout` (not a pre-built `[HKObject]`) is what
the HealthKit-free decision layer actually produces, and because `HKWorkoutBuilder`'s own
async, multi-step nature has no single-call `[HKObject]`-shaped equivalent to `save(_:)`;
(3) `HealthKitWriterError.workoutsNotYetImplemented` was removed (per its own doc comment's
explicit invitation once a real implementation lands), requiring the one stale WP-08 test
that asserted it be deleted; (4) `MappedObject.workout`/`MappedDecision.workout` forced two
one-line, behavior-neutral compile fixes in `SyncEngine.swift`/`SyncEngineTests.swift` —
files outside this WP's nominal TypeMapper/HealthKitWriter scope, but required to keep the
whole `SyncKit` package building once a shared enum gained a new case; both are narrowly
scoped and explicitly flagged, not silent scope creep; (5) no companion JSON fixture exists
under `GoogleHealthClient`'s test target for Exercise, unlike every WP-07/11 type — purely a
consequence of this WP's explicit `Packages/SyncKit`-only scope, documented inline instead.
**Deliberately deferred, as scoped:** wiring `MappedObject.workout` through `SyncEngine`'s
actual incremental sync pipeline (existence-diff against `HKObjectType.workoutType()`,
calling the new `writer.saveWorkout(_:)`, honoring D13's watch-priority conflict
resolution before ever considering a write) is explicitly **not** done here — flagged above
as required follow-up, most naturally WP-12b's job since D13's `ConflictResolver` needs to
run first for exactly this data type (a Google Exercise session overlapping a watch
workout must never reach `saveWorkout` at all, per architecture.md D13.2); Food/Nutrition
Log → `HKCorrelation(.food)` (WP-13) remains unimplemented, as expected; and the real,
live-simulator/device end-to-end `HKWorkoutBuilder` flow (vs. this session's mock-driven
and real-API-compilation verification) is still outstanding, same recurring gap every
HealthKit-touching WP before this one has already flagged.

## WP-14 · Non-writable types → LocalSample + badges

**Verified, not rebuilt: the ECG/Active Zone Minutes/Active Minutes/Irregular Rhythm
Notification pipeline already worked end-to-end before this WP touched anything.**
CoreModel's `GoogleDataType.writability` (`GoogleDataType.swift`) already routes all four to
`.localOnly` (WP-02); `TypeMapper.decide(_:)` (`TypeMapper.swift`) dispatches purely off that
table (`switch point.dataType.writability { case .localOnly: return .localOnly, ... }`), so
all four were already covered, not hand-listed; `SyncEngine.processPage`/`upsertLocalSample`
(WP-09) already upserts `.localOnly` points into `LocalSample` keyed by `externalID`
(fetch-then-mutate, never a blind re-insert, so `linkedWatchWorkoutUUID` survives a re-sync).
An existing test (`TypeMapperGoldenTests.localOnlyTypesRouteToLocalOnly`) already iterated
exactly these four types; an existing `SyncEngineTests.localOnlyPointsUpsertIntoLocalSample
AndDoNotDuplicateOnResync` already proved the no-dupe-on-resync property, but only for ECG.
**No genuine gap was found in the routing/upsert pipeline** — this WP's actual work was (1) a
small SyncKit-side derivation helper the plan asked for, (2) extending one existing test's
coverage from ECG-only to all four types (belt-and-suspenders, since `upsertLocalSample` has
no per-type branching), and (3) the app-target UI layer, which didn't exist yet at all.

**No CoreModel change needed, confirmed by reading the actual model before assuming
otherwise:** `LocalSample.swift` has no `isClinical` field and doesn't need one —
`LocalSample.dataType` (a `GoogleDataType.rawValue` string) already carries enough
information to derive clinical-ness at read time. Built `Packages/SyncKit/Sources/SyncKit/
Routing/ClinicalClassification.swift` (new `Routing/` subfolder, deliberately outside
`TypeMapper/` — WP-13 was concurrently editing every file in that folder for nutrition
correlations, and this WP's brief calls it off-limits): `public nonisolated func
isClinicalType(_ type: GoogleDataType) -> Bool` (true for `.electrocardiogram`/
`.irregularRhythmNotification`, false for everything else, including the other two
`.localOnly` types) plus a `isClinicalType(rawDataType: String) -> Bool` convenience overload
for callers holding a `LocalSample.dataType` string rather than the enum (returns `false`,
not a crash, for an unrecognized string — same "never crash, just skip" posture
`TypeMapper` uses for unmapped types). Marked `nonisolated` on purpose: it only
pattern-matches the `GoogleDataType` value handed to it (no isolated CoreModel computed
property is touched), so it's callable synchronously from anywhere — `SyncEngine`'s own
actor, plain `swift test`, or a future WP-19/20 `ContextAssembler`/`ProfileField.isClinical`
call site — with no forced `await`, unlike `GoogleDataType.writability` itself (a
MainActor-isolated computed property per TypeMapper.swift's own header note). This is the
one piece of this WP that's genuinely table-driven/derived rather than a fixed list, per the
task's explicit "prefer deriving over adding a redundant stored field" instruction.
**`ProfileField.isClinical`/`.excludedFromAI` (`ProfileField.swift`, WP-02) already exists one
layer up** and already defaults `excludedFromAI` to `isClinical` (architecture.md D8) — that
plumbing was built by WP-02 in anticipation of this WP, confirmed by reading it, not assumed;
wiring an actual `LocalSample` → `ProfileField` conversion through it is WP-19/20's job
(`KnowledgeProfile`/`ContextAssembler` don't exist yet), not this WP's.

**App-target UI (`HealthLoomApp/Dashboard/`), the actual new surface this WP adds:**
`LocalOnlyTypeRow.swift` (new view) renders one row per P1 local-only type from an array of
`LocalSample`s (not a `SyncState`, which these four types never get) — name, item count,
last-sample-relative-time (`RelativeDateTimeFormatter`, mirroring `SyncTypeRow`'s
`lastSyncedText`, "No data yet" when the array is empty), an always-present "Not in Apple
Health" badge, and — only for ECG/IRN, via `isClinicalType(_:)` — an additional "Clinical ·
excluded from AI" indicator. `AppEnvironment.p1LocalOnlyTypes` (new static constant,
`HealthLoomApp/DI/AppEnvironment.swift`, styled after the existing `p0Types`) is the fixed
four-type list `DashboardView` iterates — deliberately a plain literal, not "every
`GoogleDataType` where `.writability == .localOnly`" derived at this call site: this WP's
brief names exactly these four as P1's scope, not "whatever CoreModel's table happens to
mark local-only in the future" (a fifth type appearing there later should be a deliberate
app-target decision, not something that silently starts appearing on the dashboard).
`DashboardView.swift` gained a second `@Query(sort: \LocalSample.dataType)` and a second List
section ("Not in Apple Health"), grouping the query results client-side by `dataType ==
type.rawValue` per P1 type and rendering each via `LocalOnlyTypeRow`; the existing
`SyncState`-backed P0 section/`SyncTypeRow` is untouched. `AppEnvironment
.seedDashboardFixtures` (used only under `-UITestSeedData`) now also inserts one `LocalSample`
per P1 type — ECG/IRN with distinct timestamps, Active Zone Minutes/Active Minutes likewise —
so the dashboard UI test can assert the badges against real seeded `LocalSample` rows, not a
mock.

**Deliberately not wired into `DashboardView.syncNow()`'s `syncAll(types:)` call, flagged
inline in `DashboardView.swift`'s header comment:** `GoogleConsentView`'s OAuth consent
request (`AppEnvironment.p0Types.map(\.scope)`) only covers P0's scopes; ECG and IRN sit
behind their own separate `.ecg`/`.irn` Google scopes (`GoogleDataType.scope`), so calling
`syncAll` with the P1 types today would 403 against a real (non-stubbed) Google account that
never consented to those scopes. Widening onboarding's consent request is out of this WP's
stated file scope (`GoogleConsentView.swift` isn't listed in WP-14's "Touches"). Until a
future WP does that (or wires WP-15's backfill to include these types), the dashboard's
"Not in Apple Health" section is real and correctly wired to `LocalSample`, but only actually
populates in production once *something* syncs these four types — flagged here as the honest
current state, not silently glossed over.

**One real SwiftUI/accessibility pitfall found only by running `xcodebuild test` against the
simulator (not by reasoning about the code), a new instance of the same family WP-10's own
progress.md note already flagged for plain containers:** applying one
`.accessibilityIdentifier` to a SwiftUI `Label(_:systemImage:)` reports that **same**
identifier on *both* of the Label's underlying elements (the image and the text) as separate
accessibility nodes, not one combined element — a query for that identifier then fails with
"Multiple matching elements found," confirmed via a real failing test run's captured
accessibility snapshot. `Label` had never been used with an identifier anywhere in this
codebase before this WP. Fixed in `LocalOnlyTypeRow.swift` by not using `Label` at all for the
badge/clinical rows — an explicit `HStack { Image(...).accessibilityHidden(true);
Text(...).accessibilityIdentifier(...) }` instead, so exactly one element (the `Text`) carries
the identifier and its `.label` is the plain display string. Flagged here for whichever future
WP next reaches for `Label` with an accessibility identifier. A second, smaller issue: the
original WP-10 dashboard UI test asserted `dashboard.freshnessHeader` (the top section) *after*
scrolling down to reach the `sleep` row — harmless when the List had only 4 P0 rows below it,
but this WP's second "Not in Apple Health" section adds 4 more rows below that, and the extra
scrolling needed to reach them evicted the freshness header's cell from the virtualized List's
materialized window, breaking the *existing*, unmodified assertion. Fixed by moving that one
assertion to immediately after launch, before any scrolling (`DashboardUITests.swift`) — the
assertion itself is unchanged, just no longer coupled to how much content happens to render
below it.

**Tests** (7 new in `Packages/SyncKit/Tests/SyncKitTests/Routing/ClinicalClassificationTests
.swift`, 1 new in the existing `SyncEngineTests.swift`, 1 new UI test in the existing
`DashboardUITests.swift`): `isClinicalType`/`isClinicalType(rawDataType:)` — true for ECG/IRN;
false for the other two `.localOnly` types (with a sanity check that they really are
`.localOnly`, since clinical-ness is orthogonal to writability, not implied by it); false for
a representative sample of `.healthKit`/`.skip` types; an exhaustive tripwire over
`GoogleDataType.allCases` proving no case besides those two is ever miscategorized; the
`rawDataType:` overload matches the enum overload for every known type and returns `false`
(not a crash) for an unrecognized string. `SyncEngineTests
.allFourLocalOnlyTypesUpsertIntoLocalSampleAndDoNotDuplicateOnResync` generalizes the existing
ECG-only upsert-no-dupe test to all four types (fresh container/engine per type, sync twice,
assert exactly one `LocalSample` row with the right `externalID`/`dataType` both times) —
belt-and-suspenders confirmation that `upsertLocalSample`'s lack of per-type branching really
does mean nothing type-specific trips up the fetch-by-`externalID` path.
`DashboardUITests.testDashboardRendersNotInAppleHealthBadgesForLocalOnlyTypes` (new,
`-UITestSeedData`, real `xcodebuild test`, not typecheck-only) asserts all four P1 rows
render with the "Not in Apple Health" badge, that ECG/IRN additionally show the clinical
indicator, and that Active Zone Minutes/Active Minutes do not.

**Verification performed in this session:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/SyncKit` — **161 tests / 14 suites, 0 failures, 0 warnings** at the point this WP's
own changes were complete (153 pre-existing + 8 new: 7 in the new `ClinicalClassificationTests`
suite + 1 extending `SyncEngineTests`). Then re-ran `swift test -Xswiftc -warnings-as-errors`
in `Packages/CoreModel` (15/6), `Packages/Secrets` (14/3), and `Packages/GoogleHealthClient`
(35/7) without editing any of them — all passing, 0 failures, 0 warnings. `xcodegen generate`
→ `xcodebuild build -scheme HealthLoom -destination 'id=50EC4D33-A8EE-4A91-9617-8B2B757B971D'`
(the same "iPhone 17 Pro" simulator WP-10 used) — **BUILD SUCCEEDED**, zero warnings,
zero errors. `xcodebuild build-for-testing` — **TEST BUILD SUCCEEDED**. `xcodebuild test`
(both the targeted `DashboardUITests` and the full `HealthLoom` scheme, `HealthLoomTests` +
`HealthLoomUITests`) — **TEST SUCCEEDED** every run, including three repeats while fixing the
`Label`-identifier and freshness-header pitfalls above; the final run: `HealthLoomTests` 1/1,
`HealthLoomUITests` 3/3 (`OnboardingUITests` unaffected, both `DashboardUITests` passing).
**A transient, unrelated failure surfaced mid-session and is recorded here rather than
"fixed," per the handoff protocol's coordination note:** partway through, `swift test` in
`Packages/SyncKit` twice failed on non-exhaustive switches over `MappedUnit`
(`MappedObject.swift`) and then over a new `MappedDecision.correlation(_)` case
(`TypeMapperPropertyTests.swift`) — both entirely inside WP-13's concurrent nutrition-
correlation work in `TypeMapper/`, mid-edit at the moment the build ran (confirmed by file
mtimes moving in real time under `TypeMapper/` during this session). Per this WP's explicit
instruction not to touch WP-13's files, no fix was attempted; a short wait and re-run showed
WP-13 finish propagating the new case, after which the package built and tested clean again.
**Final combined state, re-verified once more immediately before writing this note (now
reflecting WP-13's further progress too, not just this WP's own changes):** `Packages/SyncKit`
**170 tests / 15 suites**, 0 failures, 0 warnings (WP-13 had added a ninth suite and nine more
tests of its own by this point); `CoreModel` 15/6, `Secrets` 14/3, `GoogleHealthClient` 35/7,
`CoachKit` 1/0 unchanged; the app-target build and `DashboardUITests`/`HealthLoomTests` were
re-run against this final state too — still **BUILD SUCCEEDED** / **TEST SUCCEEDED**.

**No CoreModel gap, no genuine routing/upsert bug found, nothing deferred as a blocking
gap.** **Deliberately deferred, as scoped:** actually wiring these four types into a real (or
even stubbed) sync run from the dashboard/onboarding UI (needs broader OAuth consent scopes,
`GoogleConsentView.swift`, out of this WP's file list); `ContextAssembler`/`KnowledgeProfile`
honoring `ProfileField.excludedFromAI` for these types in a real AI turn (WP-19/20, doesn't
exist yet); `WatchCoverageIndex`/real `ConflictResolver` (WP-12b), `BackfillCoordinator`
(WP-15), and background scheduling (WP-16) remain untouched and unstarted, as expected.

## WP-13 · Nutrition correlations

Built the Nutrition Log → `HKCorrelation(.food)` pipeline entirely within
`Packages/SyncKit/Sources/SyncKit/TypeMapper/`, following the exact
`MappedDecision`/`MappedObject` pure/impure split every prior TypeMapper WP established, plus
two coordination-flagged single-arm edits outside that directory (see below). **CoreModel/
WP-06 had already pre-wired this feature** — confirmed by reading rather than assumed:
`GoogleDataType.writability` (`GoogleDataType.swift`) already declares both `.food` and
`.nutritionLog` as `.healthKit("HKCorrelationTypeIdentifierFood")`; `HealthKitIdentifierClassifier`
(`HealthKitIdentifier.swift`) already classifies that sentinel to `.correlationFood`; and
`HealthKitObjectTypeResolver` (`HealthKitObjectTypeResolver.swift`) already resolves it to a
real `HKObjectType.correlationType(forIdentifier: .food)`. None of those three files needed
touching (and weren't touched) — this WP only had to *use* the sentinel string, not invent it.

**Real-SDK verification performed before writing any production code** (same "confirm against
the real SDK, don't guess" discipline WP-06/07/11/12 established): read `HKCorrelation.h`,
`HKTypeIdentifiers.h`, and `HKUnit.h` directly from the iOS 26.4 simulator SDK on this machine,
confirming (1) `HKCorrelation`'s factory initializer
(`+correlationWithType:startDate:endDate:objects:metadata:`) is **not** deprecated and needs no
builder/store round-trip, unlike `HKWorkout` — this is the single biggest structural difference
from WP-12's Exercise pipeline, and the reason this WP's `.correlation` case could follow the
`.quantity`/`.category` "construct it right here" precedent instead of `.workout`'s
pass-through-to-a-dedicated-writer-method one; (2) the four exact HealthKit identifiers WP-13's
brief asked to confirm, not guess: `HKQuantityTypeIdentifierDietaryEnergyConsumed` (kcal,
Cumulative), `HKQuantityTypeIdentifierDietaryProtein`/`DietaryCarbohydrates`/`DietaryFatTotal`
(all g, Cumulative), plus `HKCorrelationTypeIdentifierFood` itself and the plain `HKUnit.gram()`
factory (as opposed to `.kilogram`'s `gramUnitWithMetricPrefix:.kilo}`); (3) ran a scratch
`xcrun swiftc -typecheck` (disposable directory under this session's scratchpad, never part of
the repo) against the real `HealthKit.framework` for `arm64-apple-ios26.0-simulator`, using this
repo's exact `Package.swift` flags, exercising the literal `HKCorrelation(type:start:end:
objects:metadata:)` call shape (both the metadata-only and device+metadata overloads), the four
dietary `HKQuantityTypeIdentifier` cases, `HKObjectType.correlationType(forIdentifier: .food)`,
and the exact `let hkConstituents: [HKSample] = ....compactMap { ... }; Set(hkConstituents)`
covariance pattern this WP's `makeHKCorrelation()` uses — zero errors, zero warnings, before any
of it was written into `MappedObject.swift`.

**New/extended files, `Packages/SyncKit/Sources/SyncKit/TypeMapper/` (all within this WP's
core scope):** **`MappedTypes.swift`** — new `MappedUnit.gram` case; new
`MappedNutritionCorrelation` struct (`healthKitIdentifier`, `start`, `end`,
`constituents: [MappedQuantitySample]`, `metadata`); new `MappedDecision.correlation(_:)` case
(doc-commented with the "why this isn't `.workout`-shaped" reasoning above); updated the
`.skip` case's doc comment to remove the now-stale forward-reference to this WP. **`TypeMapper
.swift`** — added `case .nutritionLog: return decideNutritionLog(point)` to
`decideHealthKitMapped`'s switch (the switch's outer *shape* — one line, additive — is
unchanged, exactly matching WP-07's own "broadening the switch is the extension point" note);
implemented `decideNutritionLog(_:)`; rewrote the `default` case's doc comment to explain both
remaining deliberately-unhandled rows (`.totalCalories`, unchanged from WP-11, and `.food`, new
here). **`MappedObject.swift`** — new `MappedObject.correlation(HKCorrelation)` case (`#if
canImport(HealthKit)`-guarded, like `.quantity`/`.category`); new `.correlation` arm in
`TypeMapper.map(_:)`'s switch; new `.gram` arm in `makeHKUnit()`; new
`MappedNutritionCorrelation.makeHKCorrelation() -> HKCorrelation?` extension, which reuses
`MappedQuantitySample.makeHKQuantitySample()` verbatim per constituent (no second
`HKQuantitySample`-construction code path) and mirrors `makeHKQuantitySample`/
`makeHKCategorySample`'s existing direct `HKObjectType.xxxType(forIdentifier:)`-lookup style
(not routed through `HealthKitObjectTypeResolver`, matching this file's own established
precedent for those two, even though the resolver could technically also do it).

**Grouping-mechanism assumption (this WP's central judgment call, flagged per the task's
explicit instruction, not silently guessed):** base-knowledge.md §3 records **Nutrition Log as
a Sample (S) record type** — the same record kind as Weight/Height/Blood Glucose, *not* a
Session (Se) like Exercise/Sleep. Taking that classification at face value (rather than
assuming a session-style multi-point structure the doc doesn't actually describe for this
type), this mapper assumes **one `GoogleDataPoint` = one whole meal/log entry**, with up to four
macro fields flat in that single point's `values` dict — no `sessionPayload`, no cross-point
grouping step. Under this assumption, WP-13's spec line "meal grouping key = Google log entry
ID" is satisfied *for free*: `GoogleDataPoint.id` already *is* the meal's own external ID,
identical to every other Sample-type row this package already maps (weight, height, blood
glucose, ...) — there is no separate grouping mechanism to build. This is exactly the
brief's own suggested "reasonable assumption" (option (e) in the task's own list), chosen
over the alternative (multiple `GoogleDataPoint`s per meal, grouped by a shared but
differently-keyed meal ID found in metadata/sessionPayload) because base-knowledge.md gives
no evidence for that alternative and the Sample/Session distinction it *does* document points
away from it. **Flagged here as needing reconciliation against the real API** (still gated on
P-1.3, the outstanding Google Cloud OAuth client) — if a real payload instead spreads one
meal's macros across multiple points sharing a differently-shaped meal identifier, only
`TypeMapper.decideNutritionLog` needs a new upstream grouping step; `MappedNutritionCorrelation`
itself (a correlation's worth of constituents) would still apply unchanged. Wire field names
(`energy_kcal`/`protein_g`/`carbs_g`/`fat_g`, read after GoogleHealthClient strips Google's
assumed `nutrition_log.` prefix) are likewise invented and flagged, same posture as every
WP-11/12 field-name note — documented in `decideNutritionLog`'s doc comment and in both new
fixtures' `_comment` keys.

**Partial macro sets — the deliverable's other explicit requirement:** every constituent is
independently optional; `decideNutritionLog` drops a **single** out-of-range (negative) macro
field without invalidating the rest of the meal (same "drop just the bad field" philosophy
WP-12's `decideExercise` established for distance/energy, not WP-07's "drop the whole point"
guard for steps/heart-rate) — zero is an ordinary, accepted reading for any macro (e.g. 0g
protein for a black coffee log). Only when *zero* constituents survive (none reported, or every
reported one was negative and dropped) does the whole point route to `.skip` — never an empty
`HKCorrelation` (same "never emit a degenerate empty result" rule WP-07's `decideSleep`
established for an all-segments-dropped session). Tested explicitly at both the pure-decision
layer (`fullMacroMealGolden`, `partialMacroMealGolden`, `singleMacroMealStillProducesACorrelation`,
`mealWithNoMacrosAtAllRoutesToSkip`, `negativeMacroIsDroppedButOthersSurvive`,
`allNegativeMacrosRoutesToSkip`, `zeroValuedMacroIsAccepted`) and the real-`HKCorrelation` layer
(`fullMacroMealMapsToRealHKCorrelation` — 4 constituents; `partialMacroMealMapsToRealHKCorrelationWithTwoConstituents`
— exactly 2; `mealWithNoMacrosStaysSkippedThroughMap`).

**Metadata placement — stamped on *both* the correlation and every constituent sample,** per
the task's explicit "figure out and document your choice" instruction. Reasoning: (1)
`SyncEngine`'s existence-diff for this type queries only
`HKObjectType.correlationType(forIdentifier: .food)` (D4's per-(type,window) dedupe check only
strictly needs the correlation's own external-ID metadata); but (2) the constituent quantity
samples (`dietaryProtein` etc.) are independently queryable/readable HealthKit objects in their
own right — a future `KnowledgeStore` nutrition summary (WP-19) may read them directly, not
through correlation membership — and architecture.md D4 says "every HealthKit sample," not
"every correlation." This costs nothing extra to implement: `makeHKCorrelation()` builds each
constituent via the already-existing, already-tested `MappedQuantitySample.makeHKQuantitySample()`,
which stamps whatever `MappedMetadata` it's given automatically — no new stamping code was
written. Verified explicitly (`fullMacroMealMapsToRealHKCorrelation` checks
`HKMetadataKeyExternalUUID` on both the correlation itself and each real constituent
`HKQuantitySample`).

**Coordination points — the two minimal, flagged edits outside `TypeMapper/`,** exactly the
kind the task brief anticipated and asked to keep as small as possible: (1)
**`Packages/SyncKit/Sources/SyncKit/SyncEngine/SyncEngine.swift`**, `processPage`'s exhaustive
switch over `MappedObject` — added one arm, `case .correlation(let correlation): guard
!knownExternalIDs.contains(point.id) else { continue }; batch.append(correlation);
newExternalIDs.append(point.id)`, structurally **identical** to the pre-existing `.quantity`
arm immediately above it (not a no-op-with-a-TODO the way WP-12's `.workout` arm had to be —
`HKCorrelation` is a plain `HKObject`/`HKSample`, so it slots into the existing `[HKObject]`
batch/`writer.save(batch)` path with zero new orchestration needed). (2) `Packages/SyncKit/
Tests/SyncKitTests/SyncEngine/SyncEngineTests.swift`'s `SuppressingConflictFilter.resolve(_:for:)`
— added `.correlation` to the existing `case .workout, .localOnly, .skip:` pass-through arm
(now `case .workout, .correlation, .localOnly, .skip:`), required purely to keep that
test-only exhaustive switch compiling once `MappedObject` gained a new case, exactly WP-12's
own precedent for the identical situation with `.workout`. Both edits are one arm each,
behavior-neutral for every pre-existing test, and clearly commented in place as this WP's
addition. **Confirmed live, not just planned:** WP-14 (concurrently editing this same
`SyncEngine`/`SyncEngineTests` area for LocalSample routing) hit exactly the transient
compile break these two arms would cause mid-edit, waited rather than touching this WP's
files, and re-ran once this WP's edit had propagated — see WP-14's own entry above ("a short
wait and re-run showed WP-13 finish propagating the new case") for their side of this
coordination. **`HealthKitWriter/`/`HealthKit/` were never touched** — `HKCorrelation`'s
synchronous constructibility meant no new writer method (no `saveWorkout`-style addition) was
needed at all; `.correlation` reuses `HealthKitWriter.save(_:)`/`existingExternalIDs(type:
start:end:)` completely unmodified.

**Correlation dedupe — reuses the existing path, no parallel mechanism, verified directly
against `HealthKitWriter`+`MockHealthStore` rather than through a `SyncEngine`-level test** (a
deliberate choice to keep this WP's footprint in `SyncEngineTests.swift` to the single
unavoidable arm above): new file `Tests/SyncKitTests/TypeMapper/NutritionCorrelationSavingTests.swift`
(`#if canImport(HealthKit)`, reuses `MockHealthStore` from `Tests/SyncKitTests/HealthKitWriter/`
as-is — that file was read and reused, never modified) proves `HKObjectType
.correlationType(forIdentifier: .food)` flows through the *exact same*
`existingExternalIDs(type:start:end:)`/`save(_:)` methods every `.quantity`/`.category`/`.workout`
write already uses: `noExistingMealsBeforeAnySave`, `aSavedCorrelationIsDiscoverableThroughTheSameExistingExternalIDsMethod`,
`aSavedPartialMacroCorrelationIsAlsoDiscoverable`, `callerMustCheckExistingExternalIDsBeforeSavingAgain`
(mirrors `WorkoutSavingTests`' own dedupe-section test names/shape almost exactly), and
`constituentSamplesAreIndividuallyPresentInTheStoreAfterSave` (documents the mock's boundary —
`MockHealthStore.save(_:)` only records what its top-level `[HKObject]` batch was actually
handed, so the correlation is discoverable as one `HKObject` but its constituents aren't
separately enumerated by this mock the way a real `HKHealthStore` would fan them out
internally — flagged in-code so this isn't mistaken for a production gap). **One authoring bug
caught by the first real test run, not a production bug:** the first draft of
`callerMustCheckExistingExternalIDsBeforeSavingAgain` queried `existingExternalIDs` with the
fixture's *exact* zero-length instant bounds (`start == end`, matching this fixture's
point-in-time meal timestamp, the same shape as weight/height/bloodGlucose elsewhere in this
package) — `MockHealthStore`'s strict `<`/`>` date-window overlap check can never match an
exact zero-length window against an exact zero-length sample, so the test failed on first run.
Fixed by padding the query window (±60s), matching the exact convention every existing
instant-sample dedupe test in `HealthKitWriterTests.swift` already uses (`Self.farPast`/
`Self.farFuture`) — caught and fixed before this note was written, not left broken.

**Fixtures added** under `Packages/GoogleHealthClient/Tests/GoogleHealthClientTests/Fixtures/GoogleHealth/`
(fixtures only, per this WP's explicit scope grant — unlike WP-12's Exercise, which *couldn't*
get a companion JSON fixture due to its stricter SyncKit-only scope, this WP's brief explicitly
grants fixture-only access to GoogleHealthClient's test directory, so the WP-07/11 convention
of a companion `_comment`-documented JSON fixture was followed, not WP-12's exception):
`nutrition-log.json` (`nutrition-0001`, full macro set: 650 kcal/35g protein/70g carbs/22g fat)
and `nutrition-log-partial.json` (`nutrition-0002`, energy + protein only — WP-13's required
"meal missing macros" scenario, macros *absent* from `value`, not present-as-zero/null,
matching blood-glucose-mgdl.json/-mmol.json's existing mutual-exclusion convention). Neither
fixture is referenced by any existing GoogleHealthClientTests `.swift` file (confirmed by
grepping that test target for `Fixtures/GoogleHealth` references before adding them) — same as
every WP-11 fixture addition, they sit inert until a future WP wires a `GoogleDataPointDecodingTests`
case to them; `Packages/GoogleHealthClient`'s own test count is confirmed unchanged (35/7) by
this addition. Mirrored in SyncKit's `TypeMapperFixtures.nutritionLogPoint(...)` (one
parameterized builder covering both the full and partial scenarios, plus a new
`MappedDecision.isCorrelation` convenience alongside the existing `.isQuantity`/`.isCategory`).

**Also fixed one now-stale WP-11/12 test, same "a WP's own change can retroactively make an
older test's premise wrong" precedent WP-11 and WP-12 each already established for one test of
their predecessor's:** `TypeMapperGoldenTests.unimplementedHealthKitTypeRoutesToSkipForNow`
(exemplar `.exercise`, chosen by WP-11 as "still genuinely unimplemented" back when Exercise
itself was still unimplemented) had gone stale the moment WP-12 implemented Exercise — it still
*passed* (an exercise point with no `sessionPayload` still routes to `.skip`, just for a
different reason: missing payload, not "not implemented"), so it wasn't caught by any `swift
test` run, only by re-reading what the test's own name and doc comment claimed. Once this WP
implements Nutrition Log too, there is no longer *any* `.healthKit`-writability
`GoogleDataType` left that's genuinely "not implemented yet" — every `default`-routed case
(`.totalCalories`, `.food`) is now a documented, deliberate non-write decision, not a
placeholder. Renamed to `foodRoutesToSkipDeliberately` (exemplar `.food`) with a doc comment
explaining exactly this, parallel to the existing `totalCaloriesRoutesToSkip` test.

**Tests, final count for `Packages/SyncKit`:** `swift test -Xswiftc -warnings-as-errors` from a
clean `.build` — **178 tests / 16 suites, 0 failures, 0 warnings**. New: `TypeMapperNutritionCorrelationTests`
(9 tests, new suite, HealthKit-free decision layer) and `NutritionCorrelationSavingTests` (5
tests, new suite, `#if canImport(HealthKit)`, dedupe); extended `TypeMapperHealthKitMappingTests`
(+3: full/partial/no-macros real-`HKCorrelation` checks), `TypeMapperPropertyTests` (nutrition
added to both the "never end < start" exhaustive list — now 19 rows — and
`reversedWindowIsAlwaysDropped`), `TypeMapperFixtures` (+1 builder, +1 `MappedDecision`
convenience), `TypeMapperGoldenTests` (1 renamed, not net-new). Note for whoever reads this
next: this package's test/suite count also includes WP-14's concurrent LocalSample-routing
additions (`ClinicalClassificationTests` and others) already present in the tree before this
WP's own edits began — the 178/16 figure is the honest combined total, not this WP's isolated
delta; this WP's own net addition is 25 new/changed tests across two new suites plus five
extended files. **Re-ran the same command in each of the other four packages immediately
before writing this note:** `Packages/CoreModel` **15/6**, `Packages/Secrets` **14/3**,
`Packages/GoogleHealthClient` **35/7**, `Packages/CoachKit` **1/0** — all unchanged from their
prior baselines, all five packages passing together, 0 failures, 0 warnings, **243 tests total
combined**.

**Deviations from the plan's literal text (handoff protocol's "blocked?" clause), all detailed
above, indexed here for scanning:** (1) the one-`GoogleDataPoint`-per-meal grouping assumption
(base-knowledge.md's own Sample-vs-Session record-type distinction is the basis, not a guess
made from nothing, but still unconfirmed against a real payload — gated on P-1.3 like every
prior WP's field-name flags); (2) wire field names (`energy_kcal`/`protein_g`/`carbs_g`/
`fat_g`) are invented, same posture as every WP-11/12 field-name note; (3) `.food` (as opposed
to `.nutritionLog`) is deliberately left unhandled — base-knowledge.md §3 never marks plain
"Food" ✅-writable, only "Nutrition Log" is, despite CoreModel's writability table grouping both
under one sentinel; (4) two one-line, behavior-neutral compile-fix arms in `SyncEngine.swift`/
`SyncEngineTests.swift` — both required, both minimal, both flagged as this WP's coordination
points per the task brief's own explicit allowance for exactly this situation, and confirmed
not to have collided destructively with WP-14's concurrent work in the same area. **Not a
deviation, worth stating explicitly:** `HealthKitWriter/`/`HealthKit/` needed zero changes —
unlike WP-12's Exercise, this feature's real-HealthKit-object construction fit entirely inside
`TypeMapper/`'s existing "construct it right here" pattern. **Deliberately deferred, as
scoped:** wiring `MappedObject.correlation` through any watch-priority conflict resolution
(not applicable — D13 is workout/stream-specific, nutrition correlations have no watch-overlap
concept) is correctly not a concern here; real, live-simulator/device end-to-end
`HKHealthStore.save` of an actual `HKCorrelation` (vs. this session's `MockHealthStore`-driven
verification) remains outstanding, same recurring gap every HealthKit-touching WP before this
one has already flagged, still gated on P-1.3.

## WP-17 · Sync settings + incremental scopes

Built a new `HealthLoomApp/Settings/` folder (three files) plus one new app-target unit test
file — no package under `Packages/` was touched, per this WP's scope.

**`ensure(scopes:)` already existed — no `GoogleAuthManager` change was needed.** Per this
WP's explicit instruction to check before assuming a gap, read
`Packages/GoogleHealthClient/Sources/GoogleHealthClient/Auth/GoogleAuthManager+Consent.swift`
first and found WP-04 had already built exactly what this WP needs:

```swift
@MainActor
@discardableResult
public func ensure(
    scopes: [GoogleDataType.Scope],
    presentationContextProvider: any ASWebAuthenticationPresentationContextProviding
) async throws(GoogleAuthError) -> Bool
```

— it computes `missingHealthScopes(from:)` (the granted-vs-requested diff) internally and only
calls `beginConsent` for the missing subset, returning `true`/no UI at all if nothing was
missing. This is word-for-word the plan's "incremental-scope diffing" ask, so `GoogleAuthManager.swift`
and `GoogleAuthManager+Consent.swift` are **untouched** — the "additively extend" allowance in
this WP's brief turned out not to be needed at all. The one thing `ensure` needs beyond scopes
is an `ASWebAuthenticationPresentationContextProviding`; rather than reopening
`DI/GoogleConsentCoordinator.swift` (explicitly read-only per this WP's brief, and WP-10's
onboarding seam), a small independent copy of its `presentationAnchor(for:)` conformance lives
in the new `IncrementalConsentPresenter.swift` — same ~15 lines, same `MainActor.assumeIsolated`
resolution for the non-isolated protocol requirement, deliberately duplicated rather than shared
so this WP's diff stayed additive-only.

**`SyncPreferences.swift`** (new): a `@MainActor @Observable final class` wrapping a
dependency-injected `UserDefaults` (default `.standard`; tests inject
`UserDefaults(suiteName:)`). `SyncPreferences.syncableTypes` is `GoogleDataType.allCases.filter
{ $0.writability != .skip }` — every type CoreModel's writability table gives a real
destination (22 `.healthKit` + 4 `.localOnly` = 26 types), matching this WP's "every syncable
type, not `.skip` ones" instruction over hand-listing P0's four. Persists the *disabled* set
(absence = enabled, so every existing/fresh install defaults to "everything on," matching prior
behavior before this screen existed). Two pure static functions are the WP's required-tests
target and are also the reusable, documented API for any call site:

```swift
static func filterEnabled(_ types: [GoogleDataType], disabled: Set<GoogleDataType>) -> [GoogleDataType]
static func requiredScopes(for enabledTypes: Set<GoogleDataType>) -> Set<GoogleDataType.Scope>
```

plus instance conveniences (`isEnabled(_:)`, `setEnabled(_:for:)`, `filteredForSync(_:)`,
`requiredScopes(toEnable:)`) that wrap them against the instance's live `disabledTypes`.

**Where the disabled-type filter lives (deliverable 3) — the actual design problem this WP had
to solve given the "don't touch `SyncEngine.swift`/`HealthLoomApp.swift`" fence:** the filter
can't live inside the sync engine (SyncKit, off-limits) or the background-task registration
site (`HealthLoomApp.swift`, off-limits — and, as of this session, WP-16's in-flight territory,
see the build-verification note below). It lives as a pure function on `SyncPreferences`
instead, and **every caller of `SyncEngine.syncAll(types:)` is expected to run its candidate
type list through it first.** This session wires the one call site currently in the app:
`DashboardView.swift`'s `syncNow()` now does

```swift
let typesToSync = SyncPreferences().filteredForSync(AppEnvironment.p0Types)
```

— a fresh `SyncPreferences()` constructed at call time (not held in `@State`) specifically so
it always reflects whatever `SettingsView` (a separate instance, pushed via `NavigationLink`)
most recently wrote to the same `UserDefaults` key, avoiding a staleness trap two independent
`@Observable` instances over the same store would otherwise create. **Coordination point,
flagged per the handoff protocol:** WP-16's background-refresh handler will need to apply the
same filter to its own due-types list before calling `syncAll(types:)` — it should construct
its own `SyncPreferences()` (same `UserDefaults.standard` key, no shared instance needed) and
call `.filteredForSync(_:)` exactly as `DashboardView` does. This is documented in
`SyncPreferences.swift`'s own header comment so both call sites (and whoever reads that file
next) see the same instruction, not just this note. Disabling a type does **not** touch
already-written HealthKit/`LocalSample` data — only future `syncAll` calls that consult this
filter are affected — matching D2/WP-35's separation of "stop syncing" from "delete."

**`SettingsView.swift`** (new): one `List` section per `GoogleDataType.Scope`
(`GoogleDataType.Scope.allCases` order: activityAndFitness/healthMetrics/sleep/nutrition/ecg/irn),
each containing a `Toggle` per type in that scope from `SyncPreferences.syncableTypes`. Turning
a toggle on calls `appEnvironment.googleAuthManager.ensure(scopes:
preferences.requiredScopes(toEnable: type), presentationContextProvider: consentPresenter)`;
failures render inline per-row (`settings.error.<type>`) rather than silently swallowing —
mirrors `GoogleConsentView`'s existing error-surfacing pattern. `AppEnvironment` itself was
**not** modified (explicitly read-only per this WP's brief) — `SettingsView` reads
`appEnvironment.googleAuthManager` from the environment exactly as `GoogleConsentView` already
does, and owns its own `SyncPreferences`/`IncrementalConsentPresenter` instances rather than
routing through `AppEnvironment`.

**`DashboardView.swift`** (minimal additive edit, the one file this WP was explicitly allowed
to touch beyond its own new folder): two changes, both flagged inline in the file with `WP-17`
comments — (1) the `syncNow()` filter shown above; (2) one new `ToolbarItem(placement:
.topBarLeading)` holding a `NavigationLink(destination: SettingsView())` (gear icon,
`dashboard.settings` accessibility identifier), placed at `.topBarLeading` specifically so it
doesn't collide with the existing `.primaryAction` "Sync Now" button. **Coordination point for
WP-15:** if WP-15 also wants a Dashboard nav link (to a backfill screen), `.topBarLeading` now
holds this WP's Settings link — a second link should pick a different toolbar placement (or a
list-section entry) rather than replacing this one. Checked `git status`/file mtimes for a
`Backfill` app-target screen before finishing this session; none existed yet, so no live
collision was possible in-session, but this is recorded here in case WP-15 lands after.

**`project.yml` deviation, not anticipated going in, discovered only by actually running
`xcodebuild test`:** `HealthLoomTests` had no `dependencies:` entry at all (WP-01's placeholder
test never imported anything). Its `BUNDLE_LOADER = "$(TEST_HOST)"` build setting is inferred by
xcodegen regardless, which is enough for Xcode to *host* the bundle inside the app, but **not**
enough for the linker to resolve symbols — the new `SyncPreferencesTests.swift`'s `@testable
import HealthLoom` type-checked fine but failed at link time with dozens of "Undefined symbol"
errors for every `HealthLoom`/`CoreModel` symbol referenced, plus an explicit compiler warning
naming the missing dependency. Fixed by adding

```yaml
HealthLoomTests:
  ...
  dependencies:
    - target: HealthLoom
```

(xcodegen's standard recipe for a hosted unit-test target) — `HealthLoom`'s own transitive
package links (CoreModel, Secrets, GoogleHealthClient, SyncKit, CoachKit) came along for free,
no per-package entry needed. This is a one-line, additive, infrastructure-only change (not a
source file, and not one of the explicitly fenced-off packages/files); flagged here per the
handoff protocol's "blocked? ... prefer the current SDK/setup, keep the behavior specified,
note the deviation" clause, since strictly speaking this WP's brief said "you should not need
to edit project.yml" (true for *source* globbing, but this gap was a pre-existing test-target
wiring hole that only this WP's first real app-target unit test happened to expose).

**Tests** (`HealthLoomTests/SyncPreferencesTests.swift`, 17 new — this WP's own file is the
*first* real test in `HealthLoomTests` beyond WP-01's placeholder): `SyncPreferencesPureFunctionTests`
(9, no `UserDefaults` involved at all) — `filterEnabled` excludes a disabled type, no-op when
nothing's disabled, empties out when everything's disabled, ignores a disabled type absent from
the candidate list (the WP's literal "disabled type skipped by `syncAll`" ask, tested as the
pure filtering function per its explicit "test the filtering function, not full integration"
instruction); `requiredScopes` unions across enabled types, dedupes two same-scope types down to
one, empty-set-in/empty-set-out (the WP's literal "scope-computation from toggle set" ask);
`syncableTypes` excludes every `.skip` type and includes every non-`.skip` type (sanity-checked
against `GoogleDataType.allCases` directly, not a hand-copied list). `SyncPreferencesInstanceTests`
(8, each building its own throwaway `UserDefaults(suiteName:)` and tearing it down before
returning — never touches `UserDefaults.standard`) — fresh instance has everything enabled;
disabling persists and is reflected by `isEnabled`; state persists across two instances sharing
one `UserDefaults`; re-enabling clears the disabled set; `filteredForSync` consults live state;
`requiredScopes(toEnable:)` returns the type's own scope; two instances over *different*
`UserDefaults` suites never see each other's writes (proves the DI seam actually isolates, not
just that the API compiles).

**Verification performed in this session:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/GoogleHealthClient` — **35 tests / 7 suites, 0 failures, 0 warnings**, unedited, as
expected. Re-ran the same command in all five packages together: `CoreModel` 15/6, `Secrets`
14/3, `GoogleHealthClient` 35/7, `SyncKit` 205/24 (grown from 197/20 earlier in the session —
WP-15/WP-16 landing their own tests concurrently, none of it touched here), `CoachKit` 1/0 — all
passing, 0 failures, 0 warnings. `xcodegen generate` + `xcodebuild build -scheme HealthLoom
-destination 'id=50EC4D33-A8EE-4A91-9617-8B2B757B971D'` ("iPhone 17 Pro" simulator, matching
prior WPs' device) — **BUILD SUCCEEDED**, zero errors, zero warnings. `xcodebuild test` (full
`HealthLoom` scheme) — **TEST SUCCEEDED**: `HealthLoomTests` **17 tests / 2 suites, 0 failures**
(the pre-existing placeholder + this WP's 17 new ones); `HealthLoomUITests` **3/3** unaffected
(`DashboardUITests` ×2, `OnboardingUITests` ×1).

**Transient, unrelated failures hit mid-session and recorded rather than fixed, per the handoff
protocol's explicit instruction for exactly this situation:** (1) `Packages/SyncKit` failed
`swift test` twice earlier in the session with compile errors squarely inside
`Sources/SyncKit/Backfill/` (a MainActor-isolation error in
`UserDefaultsBackfillHorizonRecordStore`, then a "no calls to throwing functions" error in a
backfill test) — confirmed via file mtimes moving in real time that this was WP-15 actively
mid-edit in its own fenced-off folder; a background retry loop (`until swift test ...; do sleep
20; done`) confirmed SyncKit reached a clean, passing state (197/20 at that point) before this
session's own app-level build/test ran, and it has since grown further (205/24) as WP-15/WP-16
kept landing work — never touched. (2) A later `xcodebuild build` failed with ten+ MainActor-
isolation errors **entirely inside `HealthLoomApp.swift`** (`BGTaskScheduler` registration,
`logger`/`identifier`/`configuration` static properties referenced from a nonisolated closure
context) — this file is explicitly fenced off as WP-16's territory and was never touched here;
confirmed by reading the errors (all inside WP-16's background-sync registration code, none in
anything this WP added) and by this session's own earlier, fully clean `xcodebuild build`+`test`
run (captured above) predating that edit. A follow-up background retry
(`until xcodebuild build ...; do sleep 20; done`) was started before writing this note to obtain
a final, contemporaneous clean build; if it hasn't completed by the time this note is read, the
earlier BUILD SUCCEEDED/TEST SUCCEEDED run already stands as this WP's own verification — the
failure is entirely WP-16's in-flight code, not this WP's.

**Deliberately deferred, as scoped:** wiring WP-16's background handler to consult
`SyncPreferences` itself (documented as a coordination point, not implemented here — WP-16
owns `HealthLoomApp.swift`/`SyncKit/BackgroundSync/`); any UI test for the Settings screen or the
incremental-consent flow (this WP's "Tests" line only asks for the two pure functions above,
tested as such — not full integration, matching the brief's explicit instruction); an "is this
scope currently granted" indicator per row (would need an async per-row read of
`GoogleAuthManager.currentGrantedScopes`, not required by the brief, skipped to keep the screen
simple); WP-35's actual data-wipe-on-disable flow (explicitly out of scope, called out in both
the plan and this session's UI copy: "Data already written ... is not deleted -- that's a
separate step in a future release").

**Post-note addendum (observed after the above was written, same session):** WP-15 landed its
own `DashboardView.swift` nav link — a new `Section { NavigationLink("Historical Backfill",
destination: BackfillView()) }` appended after the existing list sections — concurrently with
this WP's toolbar edit. Exactly the non-collision this note's "Coordination point for WP-15"
paragraph anticipated: two independent, additive edits to the same file (a new toolbar item
here, a new list section there) landed without conflict or overwrite. No action was needed on
this WP's part; recorded here only to close the loop on that coordination flag.

## WP-15 · Historical backfill

Built `Packages/SyncKit/Sources/SyncKit/Backfill/` (three new files:
`BackfillTypes.swift`, `BackfillCoordinator.swift`,
`SyncEngine+BackfillBusyProbe.swift`) plus `HealthLoomApp/Backfill/` (two new
files: `BackfillView.swift`, `BackfillTypeRow.swift`), per architecture.md D5
and this WP's four steps.

**Architectural decision, made only after reading WP-09's actual code (per
this WP's own explicit instruction): `BackfillCoordinator` does *not*
delegate a chunk's work to `SyncEngine.sync(type:)`.** `SyncEngine.sync(type:)`
(`SyncEngine.swift`) takes **no window parameter at all** — its window is
always internally derived as `(SyncState.lastSyncedAt ?? now - initialWindow)
- lookback(type) ... now`, and on success it advances `SyncState.lastSyncedAt`,
the *incremental* high-water mark. There is no "synthetic window" parameter
to hand it, and even if there were, routing backfill through it would either
corrupt `lastSyncedAt` with a backward-walking value (breaking D3 for every
future incremental sync) or require restructuring `SyncEngine` to accept a
window and choose which cursor field to persist — a restructure of a file
this WP was told to touch minimally, if at all. So `BackfillCoordinator` is
its own, leaner actor that **reuses** every other WP-09/07/08 primitive
directly: the exact same `GoogleReconcileClient` protocol (no adapter
needed — `GoogleHealthClient`'s existing conformance, from
`GoogleHealthClient+SyncEngine.swift`, is reused verbatim), `TypeMapper.map(_:)`,
`ConflictFiltering`/`IdentityConflictFilter` (the WP-12b seam), and
`HealthKitWriter`'s batched `existingExternalIDs`/`save` (architecture.md D4).
Its own `pullMapWrite`/`processPage` (`BackfillCoordinator.swift`) is a
deliberate, small, parallel implementation of `SyncEngine.performSync`/
`.processPage`'s pull → map → conflict-filter → existence-diff → write/upsert
shape, keyed on the backward-walking `SyncState.backfillCursor` instead of
the forward `lastSyncedAt` — the two cursors' semantics are different enough
that unifying them would have cost more (a `SyncEngine` restructure) than it
saved. Full reasoning is in `BackfillCoordinator.swift`'s own header comment.

**One additive change to `SyncEngine.swift` (a coordination point, flagged
per the brief since WP-16 also reads `SyncEngine`'s in-flight state):** added
`public func isBusy(for type: GoogleDataType) -> Bool { inFlight[type] != nil }`
— a one-method, read-only accessor over the *existing* `inFlight` dictionary
(WP-09's own de-duplication bookkeeping), no new state, no restructuring.
This satisfies WP-15 step 2's "SyncEngine exposes an `isBusy` signal" via a
narrow protocol, `BackfillBusyProbe` (`Backfill/BackfillTypes.swift`), that
`SyncEngine` conforms to with a zero-code extension
(`SyncEngine+BackfillBusyProbe.swift`, deliberately placed in this WP's own
`Backfill/` folder rather than adding a file to `SyncEngine/`, to keep this
WP's footprint inside that concurrently-relevant file to the one method).
Checked mid-session: WP-16 never touched `SyncEngine.swift` itself (its own
footprint was `HealthLoomApp.swift` + a new `SyncKit/BackgroundSync/
BackgroundSyncPlanner.swift`), so no collision materialized in practice.

**`backfillCursor`'s literal contract, honored, plus one small side-store
for the one thing it can't represent (the CoreModel-scope gap, documented
instead of editing CoreModel per the handoff protocol):** `SyncState
.backfillCursor`'s own doc comment says `nil` means "backfill hasn't started
or has completed" — `BackfillCoordinator` honors this literally (sets the
cursor to a concrete `Date` after every checkpointed chunk, back to `nil`
exactly when the horizon is reached). But telling "never started" apart from
"completed to horizon X" — needed for WP-15 step 3's "extending an
already-completed backfill re-opens the walk, resuming from where it left
off, not from scratch" — genuinely needs a second fact `SyncState` doesn't
carry. Rather than adding a field to CoreModel (out of this WP's scope),
`BackfillHorizonRecordStore` (`Backfill/BackfillTypes.swift`) is a tiny,
separate, `UserDefaults`-backed key-value store (production:
`UserDefaultsBackfillHorizonRecordStore`, namespaced
`com.healthloom.backfill.completedHorizon.<type>`) recording only "the
deepest horizon this type has fully completed." `BackfillCoordinator
.runNextChunk(for:)` consults both: `backfillCursor` for the resumable
chunk-walk position, the side-store to disambiguate a `nil` cursor and to
compute the correct resume point on an "extend" (the *old* horizon's own
boundary date, not `min(lastSyncedAt, now)` again). **Gap flagged
explicitly, per the handoff protocol's "if you truly need a new field,
document it instead of editing CoreModel" clause:** ideally `SyncState`
would carry a `completedBackfillHorizon: String?` field alongside
`backfillCursor` itself; this side-store is the pragmatic substitute.

**`BackfillHorizon`:** `enum` with `.days30/.days90/.year1/.all` (`.all`
resolves to a fixed practical floor, the Unix epoch, guaranteeing the walk
terminates in a finite number of chunks rather than claiming data really
exists that far back); `.defaultHorizon = .days90` per architecture.md D5.
Narrowing to a shallower horizon after a deeper one already completed is a
documented no-op (this coordinator never deletes already-imported history —
deletion is WP-35's job).

**Round-robin (WP-15 step 1):** `runRound()` calls `runNextChunk(for:)`
exactly once per configured type, in order — one chunk per type per round,
by construction, so no type can outrun another within a round.
`BackfillCoordinator.start()` spawns a `Task(priority: .utility)` background
loop (WP-15 step 2: "runs at `.utility` priority") that calls `runRound()`
repeatedly with a `GoogleHealthClient.BackoffSleeper`-injected delay between
rounds (reused directly from `GoogleHealthClient`'s own seam — no parallel
sleeper protocol invented) until every type reports done or the coordinator
is paused; `pause()`/`resume()` and `setHorizon(_:)` are the UI's three
control-surface calls.

**UI (`HealthLoomApp/Backfill/`):** `BackfillView` — a horizon `Picker`, a
pause/resume `Button`, and a `List` of `BackfillTypeRow`s (one per type,
"Mar 2026 … done" style progress text per WP-15's own illustrative phrasing,
"Reached Mar 2026" mid-walk, "Not started yet" before the first chunk, plus
an error row mirroring `SyncTypeRow`'s existing error-rendering convention).
Deliberately **polls** `BackfillCoordinator.statuses()` on a 1.5 s `.task`
loop rather than driving off `@Query` — `BackfillTypeStatus` folds in the
actor's own `horizon`/`isPausedNow` state and the `UserDefaults`-backed
completed-horizon record, neither of which is SwiftData-observable, so a
`@Query`-only approach could show a fresh cursor next to a stale "is this
actually done for the *current* horizon" answer. `BackfillTypeRow` follows
`SyncTypeRow`/`LocalOnlyTypeRow`'s established "identifiers only on leaves"
rule (own progress.md notes on container identifiers clobbering children's).

**Two coordination-point edits outside `Backfill/`/`Backfill/`, both flagged
in-code and here:** (1) `AppEnvironment.swift` gained one new stored property,
`backfillCoordinator: BackfillCoordinator`, constructed with the same
`reconcileClient`/a fresh `HealthKitWriter()`/the same `modelContainer`
`syncEngine` already uses (so both pipelines dedupe against the same
underlying HealthKit store, D4), and `syncEngine` itself passed as the
`busyProbe:` (its zero-code `BackfillBusyProbe` conformance). This file
wasn't named as any other WP's territory in this WP's brief, but *is* a
DI root other WPs might reasonably also touch — kept to one property + one
init block, and verified (re-reading the file immediately before editing)
that no other agent had a conflicting in-flight edit there at the time.
(2) `DashboardView.swift` gained the one-line nav hook the handoff brief
explicitly asked for: `Section { NavigationLink("Historical Backfill",
destination: BackfillView()) }`, placed after the existing sections rather
than inside the `.toolbar` block WP-17 was concurrently editing there —
confirmed via the addendum WP-17 itself appended above that both edits
landed without conflict.

**Tests** (`Packages/SyncKit/Tests/SyncKitTests/Backfill/`, 27 new — the
suite count jump from 178/16 to 205/24 combines these with WP-16's own
concurrently-landed `BackgroundSyncPlanner` tests, none of which this WP
touched): `BackfillChunkingTests` — exact chunk boundaries (a `.year1`
horizon against the default 30 d chunk size produces 13 chunks, 12 full +
one partial clipped exactly to the horizon date, no gap/overlap between any
two consecutive windows) and kill-resume (run three chunks, discard the
`BackfillCoordinator` instance entirely without calling `stop()`/`pause()`,
reconstruct a brand-new one from the same `ModelContainer` + same horizon
store, verify the fourth chunk resumes from exactly the persisted checkpoint,
not `min(lastSyncedAt, now)` again). `BackfillHorizonExtensionTests` —
completing a 30 d horizon then extending to 90 d resumes from the old 30 d
boundary rather than re-walking `[now-30d, now]` a second time, and reaches
`.alreadyDone` with the completed-horizon record correctly updated to 90 d;
narrowing to a shallower horizon after a deeper one is already complete is a
verified no-op (no new reconcile calls, cursor stays `nil`).
`BackfillRoundRobinTests` — a "huge" type (13 chunks needed) and a "small"
one (1 chunk, via a seeded `lastSyncedAt` already near the horizon) share
one coordinator; round 1 is asserted to advance *both* by exactly one chunk
(proving round-robin isn't starving either direction), and the small type is
asserted to report `.alreadyDone` on every subsequent round while the big
type keeps making steady one-chunk-per-round progress until it too finishes
(14 rounds total for 13 chunks — the extra round is the one that discovers
completion). `BackfillIdempotencyTests` — a `BackfillBusyProbe` reporting a
type busy suspends it with zero reconcile calls and zero cursor movement
(clearing busy makes the identical chunk available again); and, reusing a
*shared* `MockHealthStore`/`HealthKitWriter` between a real `SyncEngine.sync
(type:)` run and a subsequent overlapping `BackfillCoordinator` chunk with
the same external ID, the store ends up with exactly one sample and exactly
one `save` call — proving the dedupe path (architecture.md D4's batched
existence diff) is genuinely shared, not reimplemented, between the two
pipelines.

**Verification performed in this session:** `swift test -Xswiftc
-warnings-as-errors` in `Packages/SyncKit` — **205 tests / 24 suites, 0
failures, 0 warnings** (run twice consecutively for flakiness, stable both
times). Re-ran the same command in each of `Packages/CoreModel` (15/6),
`Packages/Secrets` (14/3), `Packages/GoogleHealthClient` (35/7), and
`Packages/CoachKit` (1/0) without editing any of them — all five packages
pass together, 0 failures, 0 warnings. `xcodegen generate` +
`xcodebuild build -scheme HealthLoom -destination
'id=50EC4D33-A8EE-4A91-9617-8B2B757B971D'` ("iPhone 17 Pro" simulator,
iOS 26.4.1, matching prior WPs' device) — **BUILD SUCCEEDED**, zero errors,
zero warnings, including the new `Backfill/` app-target files.
`xcodebuild build-for-testing` — **TEST BUILD SUCCEEDED**. `xcodebuild test`
(full `HealthLoom` scheme) — **TEST SUCCEEDED**: `HealthLoomTests` 17/2 (WP-17's,
unaffected), `HealthLoomUITests` 3/3 (`DashboardUITests` ×2, `OnboardingUITests`
×1), 0 failures. **One transient, unrelated failure hit and diagnosed rather
than "fixed," per the handoff protocol:** an initial `xcodebuild test` run
reported `TEST FAILED` with `OnboardingUITests` crashing/timing out during
its very first step (waiting for `onboarding.welcome.continue`, before this
WP's own `BackfillView` is ever reachable) with repeated `XCTAS Error:
Error getting main window Unknown kAXError value -25218` — a known
Simulator/accessibility-automation-session instability, not a code issue
(confirmed: re-running the identical test in isolation reproduced the exact
same crash-and-restart pattern at the exact same step). `xcrun simctl
shutdown` + `boot` on the same simulator cleared it completely — a
subsequent full `xcodebuild test` run passed cleanly end-to-end with no code
changes in between, confirming the failure was simulator-session state, not
this WP's (or any other WP's) code.

**Deliberately deferred, as scoped:** wiring the background `.utility`-priority
walk to actually *start* automatically at app launch (this session has
`BackfillView.task` call `start()` on appear instead, so the walk begins
when the user opens the new screen, not at cold launch) — deliberately kept
this way to avoid a second background-task-registration concern competing
with WP-16's own `BGAppRefreshTask` wiring in `HealthLoomApp.swift`, a file
this WP does not touch; a future WP could call `backfillCoordinator.start()`
once from `HealthLoomApp.init()` or a `BGProcessingTask` (the plan's own
WP-16 step 3 optionally mentions this) if always-on backfill without a user
visiting the screen first is desired. `MappedObject.workout`/`.correlation`
routing inside `BackfillCoordinator.processPage` deliberately mirrors
`SyncEngine.processPage`'s own current behavior (workouts counted as skipped
pending WP-12b's conflict-resolution-before-write wiring; correlations flow
through the same batch path) rather than diverging or fixing that
pre-existing gap, which is out of this WP's scope. No `HealthKit`-authorization
UI change was needed (backfill reuses whatever read/write authorization the
existing onboarding flow already requested).

## WP-16 · Background sync

Built `Packages/SyncKit/Sources/SyncKit/BackgroundSync/BackgroundSyncPlanner.swift`
(new folder, this WP's alone) plus edits scoped to exactly `HealthLoomApp/HealthLoomApp.swift`
in the app target, per the handoff brief's collision-avoidance instructions. **SyncKit
side** — three pure, `nonisolated`, HealthKit-and-BackgroundTasks-free pieces, following
the pure/impure split every prior SyncKit WP established: `SyncStateSnapshot` (a plain
`{ lastSyncedAt: Date? }`, not the real SwiftData `SyncState`, so the planner needs no
`ModelContext`); `dueTypes(allTypes:syncStates:now:minInterval:) -> [Type]` (generic over
any `Hashable`, not hard-coded to `GoogleDataType`, per the brief's "(or similar)"
latitude) — a type is due if never synced or `now - lastSyncedAt >= minInterval`, and the
result is ordered **most-overdue-first** (never-synced sorts as `.infinity` staleness;
ties preserve `allTypes`' original order via Swift's stable sort) so a budget-truncated
run always serves the neediest types first; `BackgroundSyncBudget` (`hasRemainingBudget
(elapsed:) -> Bool` over a `limit`, default 20s) and `BackgroundSyncConfiguration`
(bundles `minInterval` default 15 min — matching architecture.md §1's "~15 min" Google
sync cadence —, `budget`, and `reschedulingInterval` default 30 min, mirroring
`SyncConfiguration`'s own centralize-the-constants precedent); and
`shouldRescheduleBackgroundSync(after: [SyncOutcome]) -> Bool`, which always returns
`true` — a function, not just a comment, specifically so the "always reschedule, even on
failure" invariant (stated twice in the plan) is regression-tested (empty/all-ok/all-error/
mixed outcome arrays) without any `BGTaskScheduler` dependency. **21 new tests**
(`Tests/SyncKitTests/BackgroundSync/BackgroundSyncPlannerTests.swift`): never-synced,
recently-synced, stale, exact-boundary (inclusive) and one-second-inside-boundary
(exclusive) cases; a mixed-state ordering test; tie-order-preservation; empty-input and
no-due-types edge cases; budget under/at/beyond-limit; and the reschedule invariant across
all four outcome shapes.

**App-target side (`HealthLoomApp.swift` only, per the brief's file-scope restriction —
did not touch `AppEnvironment.swift`, `Settings/` (WP-17), or `Backfill/` (WP-15)):**
`HealthLoomApp.init()` constructs `AppEnvironment` (unchanged), then — still on
`MainActor`, synchronously, before `init()` returns, matching Apple's "register before
`applicationDidFinishLaunching` returns" contract translated to a SwiftUI-lifecycle app
with no `UIApplicationDelegateAdaptor` — captures `environment.modelContainer`,
`environment.syncEngine`, and `GoogleDataType.allCases.filter { $0.writability != .skip }`
into a new `private struct BackgroundSyncLaunchContext: Sendable`, then calls
`HealthLoomBackgroundSync.registerLaunchHandler(context:)` and `.scheduleNextRun()` (the
"at launch" half of "schedule next... at launch AND in the handler"). A new private enum
`HealthLoomBackgroundSync` (all members `nonisolated`) owns: `registerLaunchHandler`
(`BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.healthloom.sync.refresh",
using: nil) { ... }`); `scheduleNextRun` (submits a `BGAppRefreshTaskRequest`, catching and
logging — never crashing on — `.unavailable`/`.notPermitted`/`.tooManyPendingTaskRequests`);
`handleLaunch(_:context:)` (the actual launch handler: reschedules **unconditionally as
its very first statement**, before any sync work starts, then runs `run(context:)` in a
detached `Task`, wires `task.expirationHandler` to cancel it, and calls
`task.setTaskCompleted(success:)` from a second detached `Task` once the first resolves);
and `run(context:)` (builds a `[GoogleDataType: SyncStateSnapshot]` from a fresh
`ModelContext` — mirroring `SyncEngine.performSync`'s own per-call-context pattern — asks
`dueTypes(...)` which types are due, then calls `SyncEngine.sync(type:)` **one type at a
time**, most-overdue-first, checking `BackgroundSyncBudget.hasRemainingBudget(elapsed:)`
between types and stopping gracefully once the ~20s budget is spent).

**"The list of P0+P1 GoogleDataType cases to sync" (the brief's phrase) is derived, not
hand-duplicated:** `GoogleDataType.allCases.filter { $0.writability != .skip }` — every
type with an actual destination by now (WP-11's full TypeMapper table, WP-12's exercise,
WP-13's nutrition, WP-14's `LocalSample` routing) — rather than reusing
`AppEnvironment.p0Types`/`.p1LocalOnlyTypes` (which live in the file this WP doesn't touch,
and are narrower — the dashboard's own WP-14 comment already documents that its manual
"Sync Now" deliberately excludes the four local-only types pending broader OAuth-scope
consent). This is strictly the broader, more correct P1 set and never drifts from
CoreModel's table as future types are added. **Known consequence, not a bug:** until a
future WP widens onboarding's Google-scope request, background syncs for the
not-yet-consented types (ECG/AZM/activeMinutes/IRN, and any P1 type outside the original
four scopes) will show up as `.error` `SyncOutcome`s (401/403) every run — harmless and
already the documented status quo (WP-14's dashboard comment says the same for the manual
button), not something this WP introduced or needed to fix.

**Concurrency-isolation decision (the WP's explicit "think this through" ask) — read
`SyncEngine.swift`'s actual declaration first, did not assume:** `actor SyncEngine` is its
own, distinct, **non**-`MainActor` actor (architecture.md §3's explicit list), and
`sync(type:)`/`syncAll(types:)` **never throw** (confirmed from `SyncEngine.swift`'s own
doc comments, not just WP-09/10's progress notes). Consequently the BG handler needs **no
hop onto `MainActor`** to call it — entering a different, non-MainActor actor is symmetric
regardless of the caller's own isolation, so hopping to `MainActor` first would only add a
pointless round-trip. Every function in `HealthLoomBackgroundSync` is therefore declared
`nonisolated`; the *only* `MainActor`-isolated step in this whole feature is the one-time
DI capture in `HealthLoomApp.init()`. A related, non-obvious wrinkle surfaced only by
compiling (not by reasoning): this app target's `SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor`
setting makes *every* declaration MainActor-isolated by default unless marked
`nonisolated` — including plain `static let` string/struct constants and even
`BackgroundSyncPlanner.swift`'s own `SyncStateSnapshot`/`BackgroundSyncBudget`/
`BackgroundSyncConfiguration` struct *declarations* in SyncKit (which has the identical
package default) — the compiler rejected calling `SyncStateSnapshot`'s memberwise-adjacent
`init` from the `nonisolated` BG-handler path until the struct declarations themselves
were marked `nonisolated`, not just the free functions operating on them; fixed by adding
`nonisolated` to all three struct declarations (matching `SyncEngineTypes.swift`'s
existing `nonisolated public struct SyncConfiguration` precedent, which this file had
initially, incorrectly, only half-followed). Second wrinkle: `BGTask`/`BGAppRefreshTask`
predates Swift concurrency and carries no `Sendable` annotation (verified against this
toolchain's real `BGTaskScheduler.h`/`.apinotes`, not assumed) even though
`BGTaskScheduler`'s own documented contract hands the launch handler exclusive,
non-overlapping ownership of one task instance per invocation — capturing it into the
completion `Task.detached` closure required a small `private struct BackgroundTaskBox:
@unchecked Sendable { let task: BGAppRefreshTask }` wrapper (documented inline as
reflecting that single-owner contract, not a real data race) plus `@preconcurrency import
BackgroundTasks` (the compiler's own suggested fix once the box existed, for a residual
diagnostic on `BGTaskRequest`'s properties).

**Reschedule-on-every-path:** `scheduleNextRun()` is called from `init()` ("at launch")
and, unconditionally, as `handleLaunch`'s very first statement — **not** duplicated into a
success branch and a failure branch. This is deliberately stronger than "reschedule in
both branches": it also covers the process being killed between the expiration handler
firing and the completion `Task` ever resuming, since there is no branch left
un-instrumented when there's no branching in the guarantee at all.
`shouldRescheduleBackgroundSync(after:)` is additionally called and `assert`-checked (plus
logged) at completion as a documented, testable confirmation of the same invariant — it
never gates the actual reschedule call, since that guarantee must not depend on the
completion closure ever running.

**Budget/expiration — two complementary layers:** (1) proactive — `run(context:)` calls
`SyncEngine.sync(type:)` one type at a time (not the bulk `syncAll(types:)`) so it can
check `BackgroundSyncBudget` between types and stop gracefully with time to spare (the
normal path); (2) reactive backstop — `task.expirationHandler` cancels the detached `Task`
running that loop for the case where even the proactive check wasn't fast enough (one
type's fetch alone overruns); Swift's cooperative cancellation propagates into
`GoogleHealthClient`'s `URLSession` calls and `Task.sleep`-based backoff waits (both
cancellation-aware), so an in-flight fetch fails promptly rather than running to
completion. Neither layer preempts a single type's in-flight network call mid-request on
its own — doing that would mean editing `SyncEngine.swift`, out of this WP's file scope —
but since `sync(type:)` never throws and architecture.md D3's cursor semantics mean an
untouched or interrupted type simply keeps its previous `lastSyncedAt` and safely re-pulls
the same window next time, this is exactly the "cursors make partial runs safe" behavior
the plan describes, not a gap.

**WP-15 coupling — deliberately not implemented, per this WP's explicit instructions:**
WP-15's own progress entry (above) flags that `BackfillCoordinator.start()` could be
called from `HealthLoomApp.init()` or a `BGProcessingTask` "if always-on backfill... is
desired," naming this exact file. Per this WP's brief ("do NOT implement that coupling
yourself"), it is **not wired in** — `HealthLoomBackgroundSync` only ever calls
`SyncEngine.sync(type:)`/incremental sync, never `BackfillCoordinator`. **Extension point
for a future WP:** `HealthLoomApp.init()` already has a natural, obvious slot right after
`HealthLoomBackgroundSync.registerLaunchHandler`/`.scheduleNextRun()` to also register a
second `BGProcessingTask` (per WP-16 step 3's "optionally a BGProcessingTask for backfill
chunks") that calls into a `BackfillCoordinator` instance from `AppEnvironment` the same
way this WP captures `syncEngine`/`modelContainer` — no structural change to this file
would be needed, just a second `BackgroundSyncLaunchContext`-shaped capture and a second
`register`/`submit` pair with a new identifier (which would first need adding to
`project.yml`'s `BGTaskSchedulerPermittedIdentifiers`, currently only listing
`com.healthloom.sync.refresh`) and `UIBackgroundModes` including `processing` in addition
to (see below) `fetch`.

**Possible `project.yml` gap, flagged rather than silently edited or silently ignored (the
brief was explicit: "do NOT edit project.yml" / "should not be needed"):**
`UIBackgroundModes` currently lists only `processing` (WP-01, anticipating
`BGProcessingTask`/backfill). `BGAppRefreshTask` conventionally also needs the `fetch`
background mode declared (Xcode's Signing & Capabilities panel's separate "Background
fetch" checkbox, distinct from "Background processing") for the system to actually wake
the app for it — `BGTaskSchedulerPermittedIdentifiers` alone is enough for
`register(...)`/`submit(...)` to compile, link, and not throw (confirmed: both succeeded
and logged normally on-device^Wsimulator in this session's testing, submit failing only
with the expected, benign `.unavailable` the Simulator always returns), but real
background wake-ups on a physical device may not fire without `fetch` also present. Not
verified against a physical device in this session (no such device available), and
deliberately not fixed here since `project.yml` is out of this WP's stated scope — flagged
for a human or a future WP with `project.yml` authority to add `fetch` alongside
`processing` in `UIBackgroundModes`.

**Manual verification, not automatable in this environment (per the plan's own text,
explicitly not faked):** the real `BGTaskScheduler` register → submit → background-launch
flow is verified via lldb's `e -l objc -- (void)[[BGTaskScheduler sharedScheduler]
_simulateLaunchForTaskWithIdentifier:@"com.healthloom.sync.refresh"]` against a running
debug session — this requires an interactive debugger attached to a live app process and
was **not run in this session** (this agent has no interactive lldb/Xcode-debugger
access). What *was* verified, for real, in this session: (1) `swift test -Xswiftc
-warnings-as-errors` in `Packages/SyncKit` — the new 21-test `BackgroundSyncPlannerTests`
suite passes standalone and as part of the full package (**205 tests / 24 suites**, 0
failures, 0 warnings, including WP-15's concurrently-landed `Backfill` tests); (2) a real
`xcodebuild build`/`test -scheme HealthLoom` on an iOS 26.4.1 simulator, which exercises
`HealthLoomApp.init()` → `registerLaunchHandler`/`scheduleNextRun` for real on every test
launch — device logs (`xcrun simctl spawn ... log show`) confirm
`BackgroundTasks:Framework submitTaskRequest: <BGAppRefreshTaskRequest:
com.healthloom.sync.refresh, earliestBeginDate: ...>` fires on every app launch, followed by
this WP's own redacted log line (`[com.healthloom.app:BackgroundSync] Failed to schedule
next background sync: Error Domain=BGTaskSchedulerErrorDomain Code=1`, i.e.
`.unavailable` — exactly Apple's documented Simulator behavior, "doesn't support
background processing," not a bug) — confirming the registration/schedule code path runs,
compiles, and fails only in the one documented, expected, gracefully-handled way a
simulator can. The actual background-launch handler body (`handleLaunch`/`run`) was
**not** exercised end-to-end by a real background wake in this session (that's exactly the
lldb-simulate-launch gap above) — its logic is covered indirectly by the pure planner
tests plus code review, not by an integration test, and is flagged here as the honest
boundary of what could be verified without interactive tooling.

**Environment note, not a code defect (flagged per the handoff protocol since it cost
real debugging time and could recur for the next agent sharing this Mac):** the first two
`xcodebuild test` attempts against the simulator device UUID named in prior WPs'
progress notes (`50EC4D33-...`, "iPhone 17 Pro") failed with app-process churn (rapid
launch → clean `exit(0)` → relaunch, eventually exceeding `xcodebuild`'s own test-runner
patience) that looked at first like a crash caused by this WP's new code. Investigation
(device logs via `xcrun simctl spawn ... log show`, `ps` for concurrent processes) showed:
(a) the app process's own exit was voluntary, `exit(0)`, never a signal/crash, with this
WP's `BackgroundSync` log lines appearing normally beforehand; (b) a **different**
Claude Code agent process (distinct `/tmp/claude-<id>-cwd` marker, i.e. WP-15 and/or
WP-17's concurrent session) was independently running its own `xcodebuild test -scheme
HealthLoom -destination id=50EC4D33-...` against the **exact same booted simulator** at the
same time — two/three concurrent `xcodebuild test` invocations hammering one simulator
device explains the churn far better than a code bug would. Re-running against a
different, previously-idle simulator (`08CDB949-...`, also "iPhone 17 Pro" — matching
WP-10's originally-calibrated device model) produced a clean, single-process run with
**TEST SUCCEEDED** both before and after the budget-loop refactor described above. No
code changed because of this — noted here purely so a future agent seeing similar
flakiness on this shared Mac checks for a concurrent `xcodebuild`/simulator user before
assuming their own diff is at fault.

**Deviations from the plan's literal text (handoff protocol's "blocked?" clause):** (1)
`dueTypes(...)` is generic over `Type: Hashable`, not hard-coded to `[GoogleDataType]` as
the plan's illustrative signature shows — the plan explicitly allows "(or similar)," and
genericizing keeps `BackgroundSyncPlanner.swift` free of a `CoreModel` import despite
SyncKit already depending on it elsewhere; `HealthLoomApp.swift` calls it at
`Type == GoogleDataType` via ordinary inference. (2) The budget is enforced by iterating
`SyncEngine.sync(type:)` per type rather than calling `syncAll(types:)` once — a
structural choice (see "Budget/expiration" above) so `BackgroundSyncBudget` is genuinely
consulted in the production path, not just unit-tested in isolation; `syncAll(types:)`
itself was left completely untouched (still used by the dashboard's manual "Sync Now").
(3) WP-16 step 3's "optionally a `BGProcessingTask` for backfill chunks" was left
unimplemented, per this session's explicit instructions (see "WP-15 coupling" above) —
documented as a follow-up extension point rather than attempted. **Verification summary:**
`swift test -Xswiftc -warnings-as-errors` — CoreModel 15/6, Secrets 14/3,
GoogleHealthClient 35/7, SyncKit 205/24 (21 new), CoachKit 1/0, all five still pass
together with 0 failures/0 warnings; `xcodegen generate` + `xcodebuild build -scheme
HealthLoom` — **BUILD SUCCEEDED**, 0 warnings/errors; `xcodebuild test -scheme HealthLoom`
on a real iOS 26.4.1 simulator (`08CDB949-2DA3-4F1E-9F03-48FE5514320B`, "iPhone 17 Pro") —
**TEST SUCCEEDED**, `HealthLoomTests` (1 placeholder + WP-17's 17 `SyncPreferences` tests,
untouched by this WP) and `HealthLoomUITests` (3/3, including both pre-existing WP-10
tests) all passing, re-run after the budget-loop refactor to confirm no regression.

## Orchestrator note — post WP-15/16/17 reconciliation

After WP-15, WP-16, and WP-17 landed concurrently, ran independent verification: all five
packages green together (CoreModel 15/6, Secrets 14/3, GoogleHealthClient 35/7, SyncKit
205/24, CoachKit 1/0 — 270 tests), and a solo `xcodebuild test -scheme HealthLoom` on a
single clean simulator (no concurrent agents) — **TEST SUCCEEDED**: `HealthLoomUITests` 3/3,
`HealthLoomTests` 17/17 (the scheme-level XCTest summary line under-reports this suite
since it's Swift Testing, not XCTest — verified with `-only-testing:HealthLoomTests` and
full verbose output to confirm all 17 cases execute and pass).

Reconciled a three-way discrepancy: WP-17 saw an app-exit during UI tests and attributed
it to WP-16's `BGTaskScheduler` registration; WP-15 saw different flakiness and attributed
it to an accessibility-server error; WP-16 diagnosed (correctly, confirmed independently
here) that three agents were each running `xcodebuild test` against the same booted
simulator instance simultaneously, causing process contention that presented differently
to each observer. Solo re-run reproduced neither symptom. Separately confirmed the actual
`BGTaskSchedulerErrorDomain Code=1` log line WP-16's handler emits during tests is a known,
non-fatal Simulator limitation (BGTaskScheduler routinely refuses submission on the
Simulator) — the handler already catches and logs it rather than crashing; no fix needed
there.

Fixed one small, uncontested gap WP-16 flagged: `project.yml`'s `UIBackgroundModes` only
listed `processing` (needed for `BGProcessingTask`) but WP-16 registers a `BGAppRefreshTask`,
which Apple's guidance pairs with `fetch`. Added `fetch` alongside `processing`. Verified
`xcodegen generate` + `xcodebuild build` still succeeds with zero warnings.

WP-18 (sync log + diagnostics) is next, now that WP-17's Settings screen exists for it to
extend.

## WP-18 · Sync log + diagnostics

Built a new `Packages/SyncKit/Sources/SyncKit/Diagnostics/` folder (7 files), a new
`Packages/SyncKit/Tests/SyncKitTests/Diagnostics/` folder (4 files), a new
`HealthLoomApp/Diagnostics/` folder (2 files), one additive nav-link edit to
`HealthLoomApp/Settings/SettingsView.swift`, one minimal additive hook in
`Packages/SyncKit/Sources/SyncKit/SyncEngine/SyncEngine.swift`, and one minimal additive
DI-wiring edit to `HealthLoomApp/DI/AppEnvironment.swift` (justified below). Every other
SyncKit subfolder named read-only in this WP's brief (`TypeMapper/`, `HealthKitWriter/`,
`HealthKit/`, `Routing/`, `Backfill/`, `BackgroundSync/`), plus `HealthLoomApp.swift` and
the app-target `Backfill/` folder, were not touched.

**Ring buffer: file-backed JSON, not a second SwiftData model.** `SyncLogEntry`
(`Diagnostics/SyncLogEntry.swift`) is a pure `{id, timestamp, dataType, status, itemCount,
errorMessage}` struct; `SyncLogStore` (`Diagnostics/SyncLogStore.swift`) is an `actor`
holding a capped `[SyncLogEntry]`, mirrored to disk via an injected `SyncLogPersisting`
seam (`Diagnostics/SyncLogPersistence.swift`) whose production conformer,
`FileSyncLogPersistence`, writes one JSON array to
`Application Support/HealthLoom/SyncLog.json` (a sibling of `CoreModel.store`, `NSFileProtectionComplete`
applied identically to `CoreModel.swift`'s own on-disk store, `#if os(iOS)`-guarded for
the same reason that file documents). Chose file-backed over "a new lightweight SwiftData
model" (the WP's other offered option) because: (1) `CoreModel.modelTypes`'s schema array
is what the app's one `ModelContainer` is built from, and `CoreModel` is read-only for
this WP — a new model would either need to join that closed schema or stand up an entirely
separate second `ModelContainer`/store purely to hold one flat, non-relational record type
nothing else ever queries; (2) ring-buffer eviction (append, then evict-oldest-past-cap) is
a two-line array operation with a plain JSON array, versus SwiftData's fetch/sort/delete
dance for the same operation, for a data shape with no relational structure at all.
**Cap and eviction policy:** `SyncLogStore.defaultCapacity = 500`, strict FIFO (oldest
entries evicted first via `removeFirst(overflow)` once appending would exceed the cap,
never size/LRU/random). Sized against this app's own worst-case emission rate — one entry
per `GoogleDataType` per completed `SyncEngine.sync(type:)` run, ~26 syncable types
(CoreModel's non-`.skip` count, matching `AppEnvironment.backfillTypes`'s own derivation),
triggered at most every ~15 min (`BackgroundSyncConfiguration.minInterval`) plus manual
"Sync Now" taps — comfortably covering several days of activity before the oldest entries
roll off. `NullSyncLogPersistence` is the in-memory-only test/preview double; `AppEnvironment`
picks it over `FileSyncLogPersistence` whenever `launchConfiguration.useInMemoryContainer`
is set (the same flag that already forces an in-memory `ModelContainer` for UI tests), so
UI test runs never write a real `SyncLog.json` either.

**Redaction strategy, decided and justified per the brief's explicit ask: denylist-of-
token-shaped-patterns, not allowlist-of-safe-fields.** `SyncLogRedactor`
(`Diagnostics/SyncLogRedactor.swift`) is the one filter, applied to the one free-text
field a `SyncLogEntry` carries, `errorMessage`. Every *other* field
(`dataType`/`status`/`itemCount`/`timestamp`) is a structured, non-free-text type an
allowlist doesn't even apply to — there is nothing to allowlist within a `GoogleDataType`
case or an `Int` count, so no filter runs on them at all; the allowlist *is* the strategy
for those fields, implicitly, by construction. `errorMessage`, though, is
`String(describing: error)` over whatever surfaced from the *entire* pull → map → write
pipeline (`GoogleHealthClientError`, `HealthKitWriterError`, a SwiftData error, a plain
`URLError`, or any future error type) — there is no fixed, enumerable "safe shape" to
allowlist for arbitrary text, so the only workable strategy is pattern-matching *known
token shapes* (Google OAuth access tokens `ya29.*`, refresh tokens `1//*`, Google API keys
`AIza*`, Anthropic keys `sk-ant-*`, OpenAI-style keys `sk-*`, generic `Bearer <token>`
headers) plus a conservative catch-all (any 24+-character run of token-alphabet characters
`[A-Za-z0-9._-]`) for unknown/future token shapes, replacing every match with a fixed
`[REDACTED]` marker. Chose over-redaction of an occasional benign long identifier over
under-redaction of a real secret — the correct direction for this trade-off. This is
defense-in-depth, not the primary safeguard: `GoogleAuthManager`'s own `GoogleAuthError`
already never interpolates a raw token into its `description` (WP-05's own "redaction
tripwire" test) — this filter exists for the unaudited remainder of the error surface, and
for genuine defense-in-depth even where it has already been audited.

**The one hook added to `SyncEngine.swift` (minimal, additive, exactly the shape the
brief itself suggested):** a new `private let runRecorder: (any SyncRunRecording)?`
property and matching `init` parameter, defaulting to `nil` — every pre-existing
`SyncEngine(...)` call site (every WP-09..17 test, and `AppEnvironment` before this WP)
keeps compiling and behaving identically. `SyncRunRecording`
(`Diagnostics/SyncRunRecording.swift`) is a one-method protocol
(`func record(_ outcome: SyncOutcome) async`); `performSync` gained exactly two
`await runRecorder?.record(outcome)` lines, one immediately before each of its two
existing `return` statements (the `.ok` success path and the `.error` catch path) — no
other control flow in that file changed. The production conformer,
`SyncEngineLogRecorder`, builds a `SyncLogEntry` from the outcome (timestamp via an
injected `SyncClock`, never a direct `Date()` call, so it stays testable against a virtual
clock exactly like the rest of this file), redacts `errorMessage` through
`SyncLogRedactor.redact(_:)` before it ever reaches `SyncLogEntry`'s initializer, appends
it to a `SyncLogStore`, and mirrors it into `os.Logger` (`DiagnosticsLog.sync`).

**`AppEnvironment.swift` wiring — a second minimal, additive, explicitly-flagged edit,
following WP-15's own established precedent for this exact file.** WP-18's own brief
poses the question directly ("does SyncOutcome already carry what's needed and can you
subscribe/record without editing SyncEngine.swift itself?") and its answer path leads
to "an optional injected `SyncRunRecording` callback... on SyncEngine" — but that hook
still needs a production wire-up, and every other production consumer of `SyncEngine`
(`DashboardView`'s `syncNow()`, `HealthLoomApp`'s background handler) is either out of this
WP's stated file scope or fenced off entirely. `AppEnvironment.swift` is the app's one DI
root and is *not* in this WP's forbidden-files list (unlike `HealthLoomApp.swift` and the
app-target `Backfill/` folder, which are named explicitly) — and WP-15 already established
that a single new stored property plus one new constructor argument on the existing
`SyncEngine(...)` call, clearly flagged in a doc comment, is an acceptable minimal
DI-wiring edit to this specific file (see its own progress.md entry: "This file wasn't
named as any other WP's territory in this WP's brief, but *is* a DI root other WPs might
reasonably also touch"). Added exactly one property (`let syncLogStore: SyncLogStore`,
constructed with `NullSyncLogPersistence` under UI-test launch configs, `FileSyncLogPersistence`
otherwise) and one new argument to the pre-existing `SyncEngine(...)` call
(`runRecorder: SyncEngineLogRecorder(store: syncLogStore)`) — nothing else in that file
changed. No other agent is running concurrently in this session (confirmed by the task
framing), so there was no collision risk to reconcile, unlike WP-15's own session.

**`BackfillCoordinator`/`Backfill/` — deliberately NOT wired in, per the hard scope fence,
not an oversight.** The brief's deliverable 2 asks to "record backfill chunk completions
from WP-15's `BackfillCoordinator` if a similarly clean hook exists there (same rule:
minimal additive change only if unavoidable)" — but this WP's own constraints list
`Backfill/` among the explicitly read-only SyncKit subfolders, with no carve-out (unlike
the framing for `SyncEngine.swift`, which the brief explicitly anticipated a minimal hook
in). `BackfillCoordinator` has no existing recording seam reachable from outside that
file (`runNextChunk`/`runRound` are called only from its own private `runLoop()`; nothing
external observes a `BackfillChunkOutcome` stream), so recording backfill-chunk completions
would require editing `Backfill/BackfillCoordinator.swift` itself — squarely inside the
fenced-off folder. Per the handoff protocol's "if you believe another module must change,
stop and report instead of editing it" rule, this is reported rather than done: backfill
chunk completions are **not** recorded into the sync log in this WP. `BackfillTypeStatus`
(`BackfillCoordinator.statuses()`) remains the sole progress signal for backfill (surfaced
in `BackfillView`, unchanged), and `DiagnosticsLog.backfill` is declared (see below) ready
for whichever future WP owns `Backfill/` to wire in.

**`os.Logger` categories (`Diagnostics/DiagnosticsLog.swift`).** Checked for WP-16's
existing usage before adding anything, per the brief's explicit instruction: `HealthLoomApp.swift`'s
`HealthLoomBackgroundSync` enum already declares `Logger(subsystem: "com.healthloom.app",
category: "BackgroundSync")`, `private` to that file and unreachable from this package
(different module entirely). `DiagnosticsLog.background` reuses the identical subsystem
string and category name (the closest thing to "reuse, don't duplicate" achievable across
a package/app-target boundary) rather than inventing a second near-identical spelling;
this WP adds no new call site for it (WP-16's own lines already cover background-sync
logging). `DiagnosticsLog.sync` is the one category with a real call site in this WP
(`SyncEngineLogRecorder.emit(_:)` — `.log` for `.ok`, `.error` for `.error`, every
interpolated field `.public` since `dataType`/`status`/`itemCount` are structurally safe
and `errorMessage` has already been through `SyncLogRedactor`). `DiagnosticsLog.backfill`
and `.auth` are declared for the same one-category-per-subsystem forward consistency but
have no call site in this session — `Backfill/` is read-only (see above) and
`GoogleHealthClient` (which would own auth-flow logging) is likewise read-only for this WP.

**Settings → "Sync Log" viewer (`HealthLoomApp/Diagnostics/`).** `SyncLogView.swift` reads
`appEnvironment.syncLogStore` (matching `BackfillView`'s own "read the DI root's actor
directly" convention) and polls `recentEntries()` on a `.task` loop (3 s interval — this
data changes far less often than backfill progress, so a slower poll than `BackfillView`'s
1.5 s is appropriate) plus `.refreshable` pull-to-refresh; not `@Query`-driven since
`SyncLogStore` is a plain actor, not SwiftData-backed (documented in that file's header,
mirroring `BackfillView`'s own identical reasoning for its own actor-backed state).
`SyncLogRow.swift` renders one row (status icon, type, relative timestamp, item count,
redacted error text if present) following `SyncTypeRow`/`BackfillTypeRow`'s established
"dumb row, smart container" split and "identifiers only on leaves" accessibility-ID rule.
Export uses SwiftUI's `ShareLink` over `SyncLogTextExporter.export(_:)`
(`Diagnostics/SyncLogTextExporter.swift`, SyncKit — pure, package-tested, newest-first,
one header line + one line per entry: ISO-8601 timestamp, type, status, item count,
error text only when present). `SettingsView.swift` gained exactly one new `Section` with
one `NavigationLink("Sync Log", destination: SyncLogView())` between the existing
disclaimer section and the per-scope toggle sections — nothing above or below it in that
file changed.

**Tests.** New: `Packages/SyncKit/Tests/SyncKitTests/Diagnostics/` (23 tests) —
`SyncLogRedactorTests` (9: each named token shape individually — Google access/refresh
token, Google API key, Anthropic key, OpenAI-style key, bearer header — the catch-all
opaque-run fallback for an unnamed shape, ordinary error prose left untouched, and
multiple tokens in one message all redacted); `SyncLogStoreTests` (5) — the WP's required
ring-buffer-capping test (`pushingMoreEntriesThanTheCapEvictsOldestFirstAndRetainsExactCount`:
8 pushes through a cap of 5 leaves exactly 5, oldest 3 evicted, newest 5 retained in
order, exact count asserted both via `recentEntries().count` and `store.count()`), plus
under-cap behavior, a `limit:`-windowed read, `clear()`, and a persistence-round-trip test
proving a freshly reloaded store re-applies the same cap defensively; `SyncRunRecordingTests`
(6) — the WP's required log-entry-redaction test at two levels (recorder→store directly,
and end-to-end through a real `SyncEngine.sync(type:)` failure with a token-shaped
`GoogleHealthClientError.decodingFailed(...)` message), a plain-message-passthrough
control, a successful-outcome-has-no-error-message case, and two `SyncEngine`-wiring
tests proving the new `runRecorder:` hook fires exactly once per completed run (success
and failure) plus a regression test that omitting `runRecorder:` entirely behaves exactly
as before; `SyncLogTextExporterTests` (3) — newest-first ordering, header shape, and a
redaction-survives-export check (not one of the two explicitly required "Tests:" lines,
added since this is new, real, pure logic backing the export deliverable). **Verification
performed in this session:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/SyncKit` — **228 tests / 28 suites, 0 failures, 0 warnings** (grown from 205/24;
23 new). Re-ran the same command in each of `Packages/CoreModel` (15/6), `Packages/Secrets`
(14/3), `Packages/GoogleHealthClient` (35/7), and `Packages/CoachKit` (1/0) without editing
any of them — all five packages pass together, 293 tests total, 0 failures, 0 warnings.

**App build/test.** Simulator contention precedent from prior WPs' notes: shut down all
booted simulators and rebooted a single previously-idle one
(`08CDB949-2DA3-4F1E-9F03-48FE5514320B`, "iPhone 17 Pro," the same device WP-16's
post-reconciliation note used) before building, since no other agent should be sharing it
this session. `xcodegen generate` + `xcodebuild build -scheme HealthLoom -destination
'id=08CDB949-2DA3-4F1E-9F03-48FE5514320B'` — **BUILD SUCCEEDED**, zero errors, zero
warnings, including the new `Diagnostics/` app-target files. `xcodebuild test` (full
`HealthLoom` scheme) — **TEST SUCCEEDED**: `HealthLoomUITests` 3/3 (`DashboardUITests` ×2,
`OnboardingUITests` ×1, all pre-existing and unaffected), `HealthLoomTests` — re-run with
`-only-testing:HealthLoomTests` and verbose output (per WP-16/17's own note that the
scheme-level XCTest summary under-reports a Swift Testing suite) confirms **17 tests / 2
suites, 0 failures** (WP-17's `SyncPreferences` suite, untouched by this WP — this WP
added no new `HealthLoomTests` file, since its two required "Tests:" lines are both
package-level pure-logic tests already covered in `Packages/SyncKit`).

**Deviations / judgment calls (handoff protocol's "blocked?" clause):** (1) chose
file-backed JSON over a second SwiftData model for the ring buffer (justified above);
(2) `AppEnvironment.swift` received a second minimal DI-wiring edit beyond this WP's
literal "your scope" bullet list (which named only the two new folders + the one
`SettingsView.swift` nav edit) — justified above as the necessary, precedented production
wiring point for the `SyncEngine.swift` hook the same bullet list's surrounding prose
explicitly anticipates; (3) `BackfillCoordinator` chunk completions are **not** recorded,
reported rather than implemented, since doing so would require editing the explicitly
fenced-off `Backfill/` folder with no available external hook — flagged as a gap for
whichever future WP owns that folder; (4) added `SyncLogTextExporterTests` beyond the two
literally-required "Tests:" lines, since the export deliverable is real, pure, and
otherwise unverified. **Deliberately deferred:** a "clear log" UI action (the `SyncLogStore.clear()`
primitive exists, kept for symmetry/testability, but no button calls it — not asked for);
distinguishing "manual Sync Now" vs. "background sync" vs. "backfill" as a `source` field
on `SyncLogEntry` (the `SyncEngine.sync(type:)` hook point structurally can't tell what
triggered a run, and adding a trigger-source parameter to `SyncEngine.sync(type:)` itself
would be a larger, non-additive change than this WP's scope allows — every recorded entry
is simply "a completed incremental sync run for this type," which matches the plan's own
"timestamps, types, counts, error strings" wording without needing a trigger label).

**Phase P1 rollup.** *[Correction, appended by the WP-12b session below: this rollup
originally claimed "WP-12/12b's exercise/conflict-resolution pipeline" was complete. That
was wrong -- WP-12b had never been implemented at the time this was written (no
`WatchCoverageIndex`, no `ConflictResolver`, no Activities view existed in the tree, and
`SyncEngine.processPage`'s `.workout` arm still silently skipped every mapped workout,
exactly as WP-12's own entry above flagged as "required follow-up"). P1 was therefore
complete for single-device users only; workouts did not import at all. WP-12b's own entry
below is where that gap actually closes.]* With WP-18 complete, all of WP-11 through
WP-18's stated "Done when" criteria (except WP-12b's -- see the correction above) are met
and independently re-verified together in this session: WP-11's full
TypeMapper table and WP-12's exercise mapping, WP-13's nutrition
correlations, and WP-14's LocalSample/badge routing all still pass their own golden/property
suites inside this session's 228-test SyncKit run; WP-15's chunked backfill and WP-16's
background sync both still pass their own suites and their own app-target build/test
evidence stands unchanged (this WP touched neither's source, only re-verified they still
build/pass alongside the new Diagnostics code); WP-17's settings/incremental-scope screen
now also hosts this WP's Sync Log entry point, verified via the same `xcodebuild test` run.
One caveat carried forward from every prior P1 WP's own notes, not introduced here: the
real Google Cloud OAuth client (P-1.3) remains outstanding, so no WP in this phase has
been exercised against a real Google account end-to-end — every "Done when" that depends
on that (WP-11's real-payload confirmations, WP-15/16/17's real-consent flows) is verified
against fixtures/stubs only, a pre-existing, explicitly-tracked gap, not a new one. With
that caveat, Phase P1 ("full sync") is functionally complete and ready for Phase P2.

## WP-R1 · iOS 27 / Xcode 27 beta / Swift 6.4 retarget (post-WWDC26 platform review)

Reviewed the WWDC 2026 releases (iOS 27, Xcode 27 beta, Swift 6.4) and retargeted the
project and all planning docs at them, with the AI-capability review driving the largest
changes. **What changed and why:** (1) architecture.md D9 rewritten — iOS 27's Foundation
Models framework now ships a public `LanguageModel` protocol that any provider can back
(`SystemLanguageModel`, the new `PrivateCloudComputeLanguageModel`, Anthropic's official
`ClaudeForFoundationModels` package, Gemini via Firebase), which deletes the planned
custom `CoachProvider` protocol, REST clients, and `SSEParser` from the design before any
of them were built (CoachKit is still the WP-01 placeholder — nothing to migrate);
(2) new D14 (model ladder: on-device → free Apple PCC server model [32K context,
reasoning, per-user daily quota, Small Business Program + entitlement] → BYO-key
Claude/Gemini) and D15 (mid-chat tier switching on Dynamic Profiles); (3) P3 of the
implementation plan rebuilt around catalog/consent/orchestration glue instead of model
clients — WP-28's OpenAI sub-item deferred pending an official `LanguageModel`
conformance; new WP-31 adopts Apple's Evaluations framework for the test-plan §9 eval
sets, new WP-32 is the Dynamic Profiles tier switcher, new optional WP-39 covers iOS 27
App Intents (entity/intent schemas, View Annotations, App Intents Testing framework);
(4) P-1 gains a second launch long pole: the PCC entitlement application; (5) smaller
weaves: iOS 27 HealthKit heart-rate-zone read into WP-19/D6, SwiftData `HistoryObserver`
as WP-19's refresh trigger, SwiftUI reorderable-content for WP-33, Swift 6.4's
`withTaskCancellationShield`/async-`defer` in the concurrency model and WP-15/16, new §6
edge rows (PCC quota, watchOS 27 rebuilt HR engine baseline shift, Health-app nutrition
camera double-logging). **Toolchain reality check (deliberate deviation):** deployment
targets bumped to iOS 27.0 (project.yml + all five package manifests), but manifests
deliberately stay at `swift-tools-version: 6.2` and packages keep `.macOS("26.0")`
because GitHub's macos-26 runner image ships no Xcode 27 beta yet
(actions/runner-images#14196) — this keeps all five `swift test` CI jobs green (they
build for the macOS host), while the app-scheme job now detects Xcode 27 on the runner
and skips with a `::warning` until the image ships it. Un-guarding CI and bumping
manifests to 6.4 is tracked in WP-38's new toolchain-finalization checklist item.
**Deliberately deferred:** any code adoption of iOS-27-only APIs (nothing in the shipped
P0/P1 pipeline needs them; CoachKit will consume Foundation Models iOS 27 surface
directly in P2/P3); multimodal image input for the coach (architecture §7.5, v1 stays
text-only). **Surprise worth recording:** Apple's own AI health coach (Project Mulberry)
slipped past WWDC 26 — the market positioning for a user-controlled, multi-tier coach on
consolidated dual-device data is stronger than when the architecture was first written.

## WP-12b · Watch-priority conflict resolution + Activities view

Implemented architecture.md D13 end-to-end -- the P1 work package the previous rollup
incorrectly reported as done (see the correction stamped into WP-18's "Phase P1 rollup"
above). **SyncKit, new `Sources/SyncKit/Conflict/` folder (4 files):**
`WatchCoverage.swift` -- pure, HealthKit-free `WatchCoverageWindow` (unpadded watch-workout
spans + `workoutUUID`), `WatchConflictPolicy` (the D13 tuning constants: ±5 min padding,
≥50 % of shorter duration, 10 min start+end tolerance -- architecture.md §7.3's
beta-tunable table), `StreamSlice`/`StreamResolution` (keep/suppress/split), and
`WatchCoverageIndex`, which owns both pure classification rules: `matchingWorkout(
forSessionStart:end:)` (D13.2, against unpadded bounds, earliest match wins for
back-to-back workouts) and `resolveStream(start:end:cumulative:)` (D13.3, against padded
spans merged where padding makes neighbors touch, so back-to-back workouts behave as one
covered span; cumulative types split at edges, instantaneous drop whole, zero-duration
instants boundary-inclusive). `WatchPriorityPreference.swift` -- the D13.5 preference seam
(`AlwaysOn` + `UserDefaults` conformers; key shared with the app's Settings toggle;
absent-key-means-ON so the default is ON without a registration step).
`WatchCoverageProvider.swift` -- `WorkoutSourceClassifier` protocol seam (D13.1's
injectable source detection; production `ProductTypeWorkoutSourceClassifier` matches
`sourceRevision.productType` "Watch*" or `HKDevice.model` containing "Watch" -- per-device,
any recording app) + `HealthKitWatchCoverageProvider` (one `HKSampleQuery` over
`workoutType()` per call, skipping this app's own external-ID-stamped imports).
`WatchConflictResolver.swift` -- the real `ConflictFiltering` conformer, its own actor,
owning the per-run coverage cache, D13.4 retroactive cleanup, deferred-session links, and
the suppressed count. **Seam changes (all additive/non-breaking):** `ConflictFiltering`
gained three requirements with no-op default implementations (`beginRun(type:windowStart:
windowEnd:)`, `drainDeferredSessionLinks()`, `drainSuppressedCount()`) so
`IdentityConflictFilter` and every pre-existing test conformer compile unchanged;
`SyncOutcome` gained `suppressedCount: Int` (defaulted 0); `SyncLogEntry` gained
`suppressedCount: Int?` (optional so pre-existing `SyncLog.json` files still decode);
`HealthStoreProtocol`/`HealthKitStore`/`HealthKitWriter` gained `appWrittenSampleRecords
(ofType:start:end:)` returning the new HealthKit-free `AppWrittenSampleRecord` (external
ID + interval -- cleanup needs the interval, which `existingExternalIDs` deliberately
doesn't return); `MockHealthStore` implements it against its in-memory list.
`MappedObject` gained `case quantities([HKQuantitySample])` -- the carrier for one point
split into pro-rated part samples; **only the resolver ever produces it** (`TypeMapper
.map` never does), and all samples share the point's external-ID metadata, the exact
one-point-many-samples precedent `.category`'s sleep segments set, so D4's existence diff
and delete-by-external-ID treat the parts as one unit. Exhaustive-switch arms added in
`SyncEngine.processPage`, `BackfillCoordinator.processPage`, and `SyncEngineTests
.SuppressingConflictFilter` (same one-arm shape as WP-12/13's own additions).
**Pipeline wiring (`SyncEngine.swift` + `BackfillCoordinator.swift`, deliberately
identical in both):** (1) `try await conflictFilter.beginRun(...)` at the top of each
run/chunk, *before* the existence query, so cleanup deletions are reflected in the
existence snapshot and the same run's re-pull re-resolves the affected points; (2) the
`.workout` arm is now real -- `guard !knownExternalIDs.contains(point.id)` then
`writer.saveWorkout(workout)` then insert into the known set (same dedupe set as every
other arm; only the write path differs, unavoidably, since `HKWorkoutBuilder
.finishWorkout()` saves directly to the store) -- **closing the "every Google Exercise
session is mapped then silently dropped" hole** WP-12 flagged; (3) `.quantities` batches
like `.category`; (4) after the pages, deferred-session links are drained and applied to
`LocalSample.linkedWatchWorkoutUUID` (fetch-by-externalID sees same-context pending
inserts; done on the failure path too, harmlessly, since the window re-pulls next run);
(5) `SyncEngine`'s outcomes carry `suppressedCount` on both paths (drains double as
state reset). **Resolver semantics worth recording:** the session rule uses *unpadded*
workout bounds, the stream rule *padded* ones (a session sitting entirely inside the
padding defers nothing -- pinned by test); suppressed counting is one per point --
fully-suppressed stream sample, split (partially deferred) sample, and deferred session
each count once; `beginRun` early-returns for every type except the four covered stream
types (heartRate/steps/distance/activeEnergyBurned) + `.exercise`, so watch-priority
costs one workout query per *relevant* type per run, not per type of a 26-type
`syncAll`. **Error posture, deliberately asymmetric (judgment call):** coverage/cleanup
*reads* that fail degrade to identity-for-this-run instead of failing the sync --
critical because onboarding's very first sync runs before HK read authorization exists,
and D13.4's next-run retroactive cleanup makes this self-correcting -- while cleanup
*deletes* that fail propagate and fail the run (a known-but-unremovable conflict must
not stand silently; cursor untouched, safely retried). **Isolation changes:** the
`Mapped*` stored-property structs (`MappedMetadata`/`MappedQuantitySample`/
`MappedCategorySample`/`MappedWorkout`/`MappedNutritionCorrelation`) and the
quantity-wrapping extension methods (`makeHKMetadataDictionary`/`makeHKUnit`/
`makeHKQuantitySample`) are now explicitly `nonisolated` -- the exact `GoogleDataPoint`/
`DataSource` precedent from WP-05, required because the resolver (its own actor, not
MainActor) reads `MappedWorkout.start/.end` and rebuilds pro-rated
`MappedQuantitySample`s synchronously. **App target:** `AppEnvironment` installs one
`WatchConflictResolver` per pipeline (shared coverage provider; separate instances
because drain state is per-run and the two pipelines can overlap -- documented in the
resolver's header) with each pipeline's own writer; Settings gained the "Prefer Apple
Watch during workouts" toggle (new `WatchPriorityPreferences` observable over the shared
SyncKit key; footer copy documents D13.5's forward-only OFF); onboarding's HealthKit
screen now also requests *read* for `[.exercise, .heartRate]` with updated copy
(WP-12b step 1); and the new `HealthLoomApp/Activities/` folder (4 files) implements the
consolidated Activities view -- `ActivitiesModels.swift` (HealthKit-free
`WorkoutSummary`/`FitbitActivitySupplement`/`ActivityEntry` + `ActivityConsolidator`,
one entry per activity, watch primary with the linked Fitbit session's
distance/energy/source inline, Fitbit-only workouts as full entries, sessions linked to
an unreadable workout surfaced standalone rather than vanishing),
`ActivitiesProvider.swift` (the one HK-touching piece; returns `[]` on any read failure
so the screen degrades to Fitbit-only), `ActivitiesView.swift`/`ActivityRow.swift`
(day-grouped list; `@Query` for LocalSample + `.task`/`.refreshable` for workouts),
reachable via a new Dashboard nav-link section; `seedDashboardFixtures` seeds one
deferred exercise session for the UI test. Sync log surfaces render the new count
("N deferred to Apple Watch" -- `SyncLogRow` + `SyncLogTextExporter`, test-plan.md
§2.3's bookkeeping line). **Tests written (test-plan.md §2.3 coverage):**
`Tests/SyncKitTests/Conflict/WatchCoverageIndexTests.swift` (19 tests -- the full
overlap-classifier truth table incl. 49 %/51 %/exact-50 % boundaries, both-ends vs
one-end tolerance, back-to-back windows, long-session-containing-short-workout,
padding-is-stream-only, reversed windows; suppress/keep/split/instantaneous-drop stream
cases at padded edges incl. merged back-to-back spans and zero-duration instants; and
the composition property test over 200 seeded pseudo-random window/sample sets -- kept
slices never intersect padded coverage, never overlap each other, never escape the
sample interval); `WatchConflictResolverTests.swift` (11 tests, resolver installed in a
real `SyncEngine` with `MockGoogleReconcileClient`/`MockHealthStore`/
`MockWorkoutBuilderFactory`/`TestSyncClock` and injected windows -- session deferral
with the LocalSample link; Fitbit-only workout import + second-run dedupe; HR
suppression; steps pass-through outside coverage; split pro-rating asserted to the
exact slice bounds and 550-of-600 value through the whole pipeline; instantaneous
straddle dropped; weight-inside-coverage untouched; retroactive cleanup of samples
(delete call + re-pull suppression + third-run idempotency) and of an imported workout
(reversed-order dual-wear variant, sweep covers workout+distance+energy types, session
re-defers with link); toggle-OFF identity incl. zero coverage reads; coverage-read-
failure degradation; suppressed count landing in the `SyncLogEntry` and the text
export); app-target `ActivityConsolidatorTests.swift` (6) + `WatchPriorityPreferencesTests
.swift` (3, throwaway suites, cross-checked against the SyncKit reader); and
`HealthLoomUITests/ActivitiesUITests.swift` (the required consolidated-entry UI test,
via the seeded session and the documented unlinked-session fallback, since the
simulator's HK store can't hold a watch workout). **VERIFICATION -- IMPORTANT, READ
BEFORE TRUSTING THIS ENTRY:** this session ran in a Linux remote container with **no
Swift toolchain and no Xcode** -- unlike every prior WP entry, *nothing here has been
compiled or test-executed*. Every API this code calls was read from the actual sources
in this repo (signatures, isolation annotations, init parameter orders, test-double
shapes), the strict-concurrency patterns follow the repo's own post-Xcode-27-beta
conformance-isolation fixes (PR #5), and the deprecated-HKWorkout-fixture call sites
carry the same `@available(*, deprecated, ...)` annotations WorkoutSavingTests
established for `-warnings-as-errors` -- but the authoritative gate is `make test` on a
Mac with the Xcode 27 beta (the repo's own pre-commit gate), which **must be run before
this branch merges** and can be expected to surface mechanical fixups (isolation
annotations are the likeliest category). **Deliberately deferred:** GPS-route badge on
Activities rows (needs `HKWorkoutRoute` reads -- not requested in onboarding's read
set); surfacing per-chunk suppressed counts for backfill (drained and discarded --
`BackfillTypeStatus` tracks cursor progress only); marking supplement fields beyond
distance/energy/source (AZM lives in its own `LocalSample` rows via WP-14, not joined
to activities yet); `DashboardView.syncNow` still syncs only the P0 four types (so
`.exercise` flows through background sync and backfill, not the manual button --
pre-existing WP-10/17 scoping, not changed here); and the real dual-wear device
verification (test-plan.md §7's manual scripts), which remains gated on P-1.3's
Google OAuth client like every other real-account check in this log.

## WP-33 · Today view — Yacht club design

Ported the locked Yacht club design (`Design/HealthLoomTodayView-YachtClub.swift` +
`Design/healthloom-final-yachtclub.html`, architecture.md D12) into the app target as a
new `HealthLoomApp/Today/` folder (8 files), started per the plan's own "can start
visual work right after WP-10" clause -- WP-23 (ReadinessEngine) has not landed, so the
readiness/coach bindings ship as the explicit pending states this WP's step 4 mandates
anyway, never invented numbers. **Theme (`Theme.swift`):** the four Figma palette values
and their derived roles ported token-for-token, with both D12-mandated deviations
implemented: (a) Dynamic Type -- `Theme.font(_:_:relativeTo:)` wraps
`Font.custom("Helvetica Neue", size:relativeTo:)` so every mockup size scales anchored
to a semantically-matched text style; (b) a derived dark palette (canvas -> warm
near-black #201D1A, ink -> light teal #A8CBD8 ~9.5:1, rust accent kept as a hue but
lightened to #C98A63 ~5.7:1 since the original #733E24 sits near 2:1 on near-black),
every token a UIColor dynamic-provider pair; hand-computed contrast figures are
documented in the file header and flagged for WP-37's real audit.
**TickScale (`TickScale.swift`):** mockup geometry verbatim (28 ticks, rust-below /
gray-above / ink cursor), plus caller-supplied VoiceOver label/value ("Readiness, 82 of
100" -- test-plan.md §6), input clamping, and a `nil`-value pending form (all-gray, no
cursor) for the pre-readiness hero. **Data bindings (step 1):** sync-status header <-
`@Query SyncState` (newest `lastSyncedAt`; device label from the newest
`LocalSample.source`) through the pure `TodaySyncStatus` model with all three states --
fresh (rust dot, "Fitbit Air · synced 9m ago"), stale >24 h (gray dot, "last synced 2d
ago"), never-synced; metric rows <- HealthKit today-values via `TodayMetricsProvider`
(cumulative sums since midnight for steps/distance/active energy -- source-merged, so
D13.3's watch+Fitbit composition is honest -- latest-sample for HR/SpO2/weight,
last-night asleep-stage sum for sleep; any per-kind read failure degrades to that row's
"No data yet" state); readiness hero <- `ReadinessEngine` via `ReadinessInputsProvider`
(HRV/RHR 30-day baselines with a 7-day recency bound, last-night sleep + efficiency
with a noon window cap, 800-kcal-capped prior-day strain) + `ReadinessScoreHistory`
(UserDefaults last-30 ring feeding the delta caption); zero signals renders `.pending`
(never the engine's all-nil 50) and a missing delta renders "based on N of 4 signals"
(never an uncomputed "+0 average" -- round-1 H1); coach panel <- placeholder copy
(same rust-tint panel, no chevron) until WP-34 produces a `DailyInsight`.
**Edit mode (step 2, as planned):** order + visibility live in `TodayMetricPreferences`
(UserDefaults; one stored array of visible kinds in display order so order/visibility
can't drift apart; absent key = the mockup's default four; unknown raw values dropped
on load), edited in place -- the panel's `ForEach` is iOS 27 reorderable-content
(`.reorderable()` + `reorderContainer`, gated on the Edit toggle; the difference
struct has no accessible initializer, so the container maps onto a pure
sources+position `applying` the tests pin), explicit minus/plus buttons for remove/add
(deterministic for the UI test, single obvious VoiceOver affordance). The original
`List`-sheet editor was deleted once the SDK proved buildable; the legacy
`IndexSet` move path went with it (round-1 L6). The full metric list is the 7 kinds
with a meaningful HealthKit "today" reading (heart, steps, sleep, blood oxygen,
weight, distance, active energy); LocalSample-only types stay on the Data tab. **App shell:** new `HomeView` hosts the mockup's tab-bar component; `RootView`
routes onboarded users to it (Today first), and the pre-existing `-UITestSeedData`
route lands on the Data tab so every `DashboardUITests` assertion still finds
`dashboard.syncNow` immediately -- zero churn there; `OnboardingUITests` gained exactly
one tap (the Data tab) after onboarding completes. Onboarding's HealthKit read request
(WP-12b's `requestRead`) widened to the Today metric kinds, same single sheet, same
invisible-denial posture. **Deviations, all documented in code:** (1) the mockup's tab set
(today/coach/you/settings) ships as Today/Data/Activities/Settings until P2/P3 build
Coach and You -- dead tabs would be worse, and the swap is a two-line change in
`HomeView`; (2) the mockup's "Good morning, Sam" renders without a name (none is
collected anywhere); (3) steps goal is a constant 10,000 (`TodayMetricFormatter
.defaultStepGoal`) pending a real goal setting. **Tests:**
`HealthLoomTests/TodayMetricsTests.swift` (16 tests across three suites) -- the WP's
required reorder-persistence unit test (move persists across instances), hide/show
persistence, no-duplicate add, unknown-raw-value decode, absent-vs-empty key
distinction; formatter goldens (grouped counts under an injected en_US locale,
"7h 12m" durations, SpO2 fraction->percent, steps goal percent + capped progress bar,
empty-row accessibility text); sync-status states incl. the exact 24 h boundary and the
terse relative ages, plus greeting hours. `HealthLoomUITests/TodayUITests.swift` -- the
WP's required edit-mode UI test: seeded launch -> Today tab -> asserts header/hero/
coach/default rows -> add Weight, remove Sleep in place -> panel reflects both ->
hit-region audit (test plan §6, scoped: the full audit fails contrast on the derived
tertiary, whose re-check is WP-37's per the plan bullet added in round 1; the audit
caught and fixed the tab bar, Edit/remove targets, and a custom-element sync row) ->
relaunch (without the new `-UITestResetTodayMetrics` flag, which the first launch uses
to stay idempotent across runs) -> persisted order verified. **Snapshots (landed,
no longer deferred):** `TodaySnapshotTests` pins 6 panel subjects (scored/pending/
first-score heroes, 4-row panel, coach insight + placeholder) x light/dark x XS/XL =
24 PNGs via the local `SnapshotAssert` helper (byte-compared `ImageRenderer`
output -- the remote swift-snapshot-testing package was removed: its own
iOS-15-era deprecation warnings broke strict warnings-as-errors, and the owner
directive allows no carve-outs; the full `TodayView` stays out -- its greeting
date line would fail the day after recording). **Still deferred:** coach real binding (WP-34's
`DailyInsight` source); contrast re-check (WP-37's audit, now with an explicit plan
bullet and the tertiary failure as standing repro); a real step-goal setting;
metric-row add/remove *of LocalSample-only types* (they have no "today" reading to
render). **VERIFICATION:** the original entry's Linux-container caveat was closed by
the 2026-08-27 note below; everything added since (readiness binding, reorderable
swap, snapshots, audit) was authored and verified on the real beta toolchain with
the full matrix green (round-1 checklist numbers in the review).

## Verification note — WP-12b / WP-33 confirmed on real Xcode 27 beta toolchain (2026-08-27)

Both entries above (WP-12b, WP-33) were authored in a Linux remote container with no
Swift toolchain and explicitly flagged themselves as unverified, pending `make test` on
a Mac with the Xcode 27 beta. That gate has now been run, on a Mac with
`/Applications/Xcode-beta.app` at Xcode 27.0 (build 27A5218g): all five package suites
pass under `-warnings-as-errors` (CoreModel 15, Secrets 14 [1 environment-gated
real-Keychain test self-skips under the sandboxed `swift test` process, as already
documented in WP-03's entry], GoogleHealthClient 35, SyncKit 260, CoachKit 1), and
`xcodebuild build test` on an iOS 27.0 simulator passes with zero failures (5 UI tests,
1 self-skipped — `OnboardingUITests`' HealthKit-sheet test, per the toolchain note above).
No mechanical fixups were needed; the isolation annotations and API usage both entries
carried over from prior sessions' precedents compiled as written. This closes the
verification gap flagged in both entries' headers — nothing else about their content
changes.

`README.md` was also updated in this pass: it had drifted since WP-12b/WP-33 merged
(still listed watch-priority conflict resolution as unbuilt, WP-12b as a remaining
phase item, and stale test counts) — corrected to match the current tree and this
session's real counts.

## WP-19 · KnowledgeStore

Implemented architecture.md D7's `KnowledgeStore` -- the first real content in `CoachKit`
(the WP-01 placeholder file/test are deleted; nothing outside CoachKit referenced them).
**New `Packages/CoachKit/Sources/CoachKit/Knowledge/` folder (5 files):**
`HealthReadTypes.swift` -- HealthKit-free `Sendable` value types (`DailyQuantityValue`,
`QuantityReading`, `SleepStageKind`/`SleepStageSegment`, `WorkoutRecord`), every one marked
`nonisolated` per WP-12b's exact precedent (SyncKit's `MappedMetadata` et al.) since
CoachKit's package-wide `.defaultIsolation(MainActor.self)` would otherwise make their
initializers MainActor-isolated and uncallable from the nonisolated HealthKit-query
completion closures that construct them -- caught by `-warnings-as-errors`, not guessed.
`HealthReadStore.swift` -- the `HealthReadStore` protocol (steps/resting-HR/HRV/sleep/
workouts reads over a date window) + `HealthKitReadStore`, the real `#if canImport(HealthKit)`
adapter (`HKStatisticsCollectionQuery` for daily steps/resting-HR/HRV, `HKSampleQuery` for
sleep-analysis segments and workouts, `HKWorkout.allStatistics` for energy/distance --
deliberately not the deprecated `totalEnergyBurned`/`totalDistance` properties). `KnowledgeDerivation.swift`
-- every pure derivation function (steps daily avg, resting-HR/HRV baseline+trend with a
documented ±5% "steady" band, sleep duration + stage-split with a night-bucketing rule
tested across a DST-adjacent midnight boundary, workouts, and one generic `.localOnly`-type
handler covering all four of AZM/Active Minutes/ECG/IRN). `LocalSamplePayloadDecoding.swift`
-- `ExerciseSupplement` (mirrors `ActivitiesModels.FitbitActivitySupplement`'s exact,
already-proven `JSONSerialization` decode contract for `LocalSample.payloadJSON`'s
`sessionPayload` field verbatim, rather than inventing a second one) and `sumPayloadValues`
(sums every numeric value in the payload's top-level `values` dict -- a deliberate
judgment call, documented inline: no fixture exists for `active_zone_minutes` to pin its
exact key name, and AZM is a single-field interval type per base-knowledge.md §3/§5, so
summing is equivalent to reading that one field regardless of its name). `KnowledgeStore.swift`
-- the orchestrator: `refresh(now:)` fetches all five HealthKit windows concurrently
(`async let`), fetches every `LocalSample`, derives one `ProfileField` per signal that has
data (never a placeholder "no data" field), and persists to the single `KnowledgeProfile`
row. `KnowledgeRefreshTrigger.swift` -- `KnowledgeRefreshThrottle.shouldFire` (the pure,
always-compiled "at most hourly" rule) plus `KnowledgeRefreshTrigger` (the real
`HistoryObserver`-wired class, `#if compiler(>=6.4)`-gated -- see toolchain note below).

**Design decisions beyond the plan's literal text, all judgment calls:**
(1) **Read-authorization stays inside CoachKit, no app-target change.** The plan's step 1
says "Request HK read authorization here... via WP-06's `requestRead`"; WP-14's own
`ClinicalClassification.swift` header separately instructs this WP to call
`isClinicalType` rather than re-deriving it. Both together settle a real ambiguity this
WP would otherwise have had to stop and ask about: architecture.md §2's module-map
ordering (`CoreModel, Secrets, GoogleHealthClient, SyncKit, CoachKit` -- "each depends
only on packages above it") permits CoachKit to depend on SyncKit, so `CoachKit`'s
manifest now does (added to both the `CoachKit` and `CoachKitTests` targets), and
`KnowledgeStore.requestReadAuthorization()` calls SyncKit's real `HealthKitAuth
.requestRead(_:)` directly -- no onboarding/app-target UI change, since this WP's own
"Touches" line names only `CoachKit`. The method exists and is called by nothing yet;
flagged as a real gap for whichever future WP first gives the coach an app-target
surface (WP-25's Chat UI is the next candidate) to wire up, with its own copy. This
degrades safely in the meantime because HealthKit read-denial is invisible regardless
(HealthKitAuth.swift's documented rule) -- un-requested and denied authorization both
just mean fewer signals, never a crash or a broken intermediate state.
(2) **Heart-rate zone configuration -- omitted, real deviation.** Step 1 also names "the
user's heart-rate zone configuration (new iOS 27 HealthKit zones API)." Searched the
actual iOS 27.0 SDK headers (`HealthKit.framework/Headers`, Xcode 27.0 build 27A5218g)
for "zone": the only hit is `HKLiveWorkoutZoneUpdate`, a live in-workout zone-*crossing*
event, not a readable configuration object. No such API exists to call. Omitted entirely
rather than guessed, per the plan's own "Blocked?" clause; flagged here for whoever
revisits architecture.md D6's zones mention once/if Apple ships the real API.
(3) **Correction pinning implemented via the existing `ProfileField.source` field, no
CoreModel change.** WP-19 step 2 requires "pinned user corrections... beat re-derivation,"
but the actual correction-writing UI is WP-30's (P3, not yet built). Rather than add a new
stored flag to `ProfileField` (CoreModel, out of this WP's declared scope) or invent a
UI, this WP defines `KnowledgeStore.correctionSourceLabel = "User correction"`: any field
in the persisted profile carrying that exact `source` string survives `refresh()`
untouched, including for keys this cycle didn't derive anything for (e.g. a future goal
field with no HealthKit counterpart). The mechanism is real and tested end-to-end now;
WP-30 only needs to write fields with that `source` value, nothing more.
(4) **D13.6's "never describing both copies of one activity"** is implemented as: every
`HKWorkout` counts once; a linked `.exercise`-type `LocalSample` (WP-12b's deferred-session
supplement) contributes nothing extra when its `linkedWatchWorkoutUUID` matches a counted
workout, but *does* count as an additional activity when unlinked or linked to a workout
outside the current window (mirrors D13.2's "surfaces standalone rather than vanishing" at
the Activities view, in prose form here) -- pinned by three dedicated tests including the
outside-window case, which is easy to get wrong (naively re-checking link presence alone
would silently drop a real activity whenever its watch workout ages out of the read
window before the Fitbit supplement does).
(5) **Sleep gets duration + stage-split only, no efficiency field.** Architecture D6 (a
different WP's concern, ReadinessEngine/WP-23) mentions "sleep duration/efficiency," but
WP-19's own step 1 text says only "sleep duration/stage split" -- efficiency needs
`inBed`/`awake` category segments this WP deliberately doesn't fetch (matching
`TodayMetricsProvider`'s WP-33 precedent of asleep-stages-only), so no efficiency number
is invented here; WP-23 owns that if/when it needs `inBed` reads.
(6) **Toolchain split, verified against both real SDKs, not assumed:** `HistoryObserver`
does not exist at all in Xcode 26.4.1's SwiftData module (grepped its macOS
`.swiftinterface` -- zero matches; it is new in the iOS/macOS 27 SDK). CI's `packages`
job deliberately pins CoachKit's `swift test` to Xcode 26.4.1 (this file's own "Toolchain
note"), so referencing `HistoryObserver` unconditionally would have broken that job.
`KnowledgeRefreshTrigger` (the `HistoryObserver`-wired class) is gated `#if compiler(>=6.4)`
-- Xcode 26.4.1 ships Swift 6.3.1, Xcode 27 beta ships Swift 6.4, so this exactly (if a
little coincidentally) tracks SDK availability today; the pure throttle rule
(`KnowledgeRefreshThrottle.shouldFire`) lives outside the guard so it compiles and is
tested identically on both toolchains. Also hit and fixed along the way: even under
Xcode 27 beta, `HistoryObserver` initially failed with "only available in macOS 27 or
newer" because this package's *deployment target* stays at macOS 26.0 on purpose (same
toolchain note) even though the SDK itself is 27.0 -- fixed with an explicit
`@available(macOS 27, iOS 27, *)` on the class, exactly as the compiler's own fix-it
suggested.
**Tests (39, up from CoachKit's 1-test placeholder):** `KnowledgeDerivationTests.swift`
(avg/trend math incl. steady/higher/lower bands, empty input, single-day input, sleep
night-bucketing across a midnight boundary, the three workout/supplement merge cases
above, clinical-vs-non-clinical `.localOnly` field shape incl. asserting the clinical
path never leaks an aggregated value); `LocalSamplePayloadDecodingTests.swift` (full
decode, missing `sessionPayload`, garbage `payloadJSON`, `sumPayloadValues` against
missing/empty payloads); `KnowledgeRefreshTriggerTests.swift` (the pure throttle's four
boundary cases); `KnowledgeStoreTests.swift` (end-to-end `refresh()` against an in-memory
`ModelContainer` + a scripted `MockHealthReadStore` -- persistence round-trip via a
second, fresh `ModelContext`; staleness/`asOf` propagation across two refresh cycles;
correction pinning wins, both for a re-derived key and an untouched one; clinical default-
exclusion through the full persisted profile; all four tool-facing summaries, including
their "no data" sentences). **VERIFIED, not just written:** this session had the actual
Xcode 27 beta *and* Xcode 26.4.1 both installed -- ran `swift build`/`swift test -Xswiftc
-warnings-as-errors` for CoachKit under both toolchains directly (catching the
`nonisolated`, access-control, and `HistoryObserver`-availability issues above for real,
before they could reach CI), then ran the repo's full `make test` end to end: all five
package suites (CoreModel 15, Secrets 14, GoogleHealthClient 35, SyncKit 260, CoachKit 39),
the app target's `HealthLoomTests` (43), and `xcodebuild build test` on an iOS 27.0
simulator (5 UI tests, 1 self-skipped per the existing toolchain note) all pass, zero
warnings, zero failures. **Deliberately deferred (later WPs' explicit scope):**
`ContextAssembler` (WP-20, reads the persisted `KnowledgeProfile` this WP produces);
wiring `KnowledgeRefreshTrigger`/`requestReadAuthorization()` into the app's DI/onboarding
(no app-target WP claims this yet -- flagged above); user goals as profile fields (WP-19's
step 2 mentions them, but no settings UI or owning WP exists for entering one, so none is
invented); a real payload schema for `LocalSample.payloadJSON` (still none exists anywhere
in the codebase; this WP adds a third independent decoder against the same undocumented
wire shape rather than a fourth wrong guess -- consolidating into one shared, public type
is flagged as a good, but out-of-scope, follow-up for whoever next touches this).

## Code review fixes — WP-19 Knowledge module (code-review-findings.md, 2026-08-28)

Addressed all 15 findings from the 2026-08-28 code review of `Packages/CoachKit/Sources/CoachKit/Knowledge/`
(9-parallel-angle review + direct verification against a local toolchain). 14 fixed; one
(#8) investigated, a real fix attempted and rejected because it does not compile, and
documented as an accepted, bounded limitation instead of a false "fixed."

**`KnowledgeStore.swift`:**
- **#1 (`Dictionary(uniqueKeysWithValues:)` traps on a duplicate correction key):** switched
  to `Dictionary(_:uniquingKeysWith:)` keeping the first occurrence -- degrades
  deterministically instead of crashing if two correction-sourced fields ever share a key.
- **#2 (`try? context.save()` swallows failures):** `refresh(now:)` is now `async throws`;
  `performRefresh` calls `try context.save()` and lets the error propagate. No caller existed
  yet to update besides this WP's own tests (nothing wires `refresh()` into app/UI code yet).
- **#3 (no reentrancy guard -- a slow earlier call could save after and overwrite a faster
  later one):** added a FIFO async lock (`isRefreshing`/`refreshWaiters`, `CheckedContinuation`-
  based) around `performRefresh` -- overlapping calls now execute strictly in call order, never
  interleaved. **Could not** implement this as `Task<KnowledgeProfile, Error>` chaining (the
  obvious approach): confirmed by direct compilation that `KnowledgeProfile` (a `@Model`
  reference type) has its `Sendable` conformance explicitly marked unavailable by SwiftData,
  so it can never be a `Task`'s/`async let`'s result type. The lock pattern sidesteps this
  entirely (nothing Sendable-constrained crosses a task boundary). Verified with a real timing
  test (`KnowledgeStoreReentrancyTests`, `MockHealthReadStore.nextDailyStepsDelayNanoseconds`)
  that reproduces the exact regression shape and confirms the fix under real `Task` scheduling,
  not just code inspection.
- **#4 (unlinked-workout count ignored the 30-day window) / #10 (`refresh()` fetched every
  `LocalSample` row ever stored, unbounded):** one fix covers both -- the `LocalSample` fetch
  is now bounded by a `#Predicate` to `min(workoutsStart, localOnlyStart)` (the widest window
  any derivation actually needs), so `cachedExerciseSupplements` can no longer contain a
  sample older than `workoutsWindowDays` in the first place. `ExerciseSupplement` gained a
  `start: Date` field (see LocalSamplePayloadDecoding.swift below) so `workoutsSummary(days:)`
  can also re-slice it directly instead of a secondary lookup back into `cachedLocalSamples`
  by `externalID` (that lookup is gone now, a simplification alongside the fix).
- **#5 (tool-facing summaries windowed against wall-clock `.now` instead of `refresh()`'s
  `now`):** added `referenceNow`, set to `now` at the top of each `performRefresh`; every
  summary method's window/`asOf` now reads `referenceNow`, never `.now`.

**`HealthReadStore.swift`:**
- **#6 (workout distance only ever read from `distanceWalkingRunning`):** added the other
  eight activity-specific distance `HKQuantityTypeIdentifier`s (cycling, swimming, wheelchair,
  downhill/cross-country skiing, paddle sports, rowing, skating) and take whichever one is
  actually present in `workout.allStatistics` -- verified every identifier exists in the real
  iOS 27.0 SDK headers before using it, not assumed.
- **#7 (`HKQuery.predicateForSamples` default options match on any overlap, diverging from
  `MockHealthReadStore`'s start-date-only filter and from both methods' own "for [start, end]"
  doc comments):** added `.strictStartDate` to `sleepStageSegments`'s and `workouts`'s
  predicates so production semantics match the documented contract and the mock exactly.
- **#15 (`HealthKitReadStore` implicitly MainActor-isolated, serializing every `async let` in
  `KnowledgeStore.refresh()` through MainActor before its first suspension point):** marked
  `nonisolated`, same precedent as `HealthReadTypes.swift`'s value types.

**`KnowledgeDerivation.swift`:**
- **#9 (`localOnlyField`'s window had no upper bound -- a future-dated sample, e.g. from
  device clock skew, would count forever):** added `$0.start <= asOf` alongside the existing
  lower bound.
- **#11 (unlinked exercise sessions hardcoded the literal word "Fitbit" in coach-facing
  text):** now names the actual `ExerciseSupplement.source`; when every unlinked supplement
  shares one source it's named, a genuinely mixed set falls back to "other" rather than
  asserting any one of them.
- **#12 (`localOnlyField`'s device-label pick, `matching.first?.source`, was nondeterministic
  over SwiftData's unordered fetch):** now picks the most-recent sample's source
  (`matching.max(by: start)`), a pure function of the input set regardless of array order.
- **#13 (independently-rounded sleep-stage percentages could sum to 99% or 101%):**
  implemented the largest-remainder method (`largestRemainderRounding`) -- floors every
  percentage, then distributes the shortfall to the largest fractional remainders first,
  guaranteeing the displayed breakdown always sums to exactly 100.

**`LocalSamplePayloadDecoding.swift` / new `CoreModel/ExercisePayloadDecoding.swift`:**
- **#14 (the exercise-payload JSON decoder was hand-duplicated, byte-for-byte, between
  `ExerciseSupplement` here and the app target's `ActivitiesModels.FitbitActivitySupplement`):**
  extracted the shared decode logic to `LocalSample.decodedExercisePayload` (new
  `ExercisePayloadFields` struct) in CoreModel -- the common ancestor package both CoachKit and
  the app target already depend on. Both `ExerciseSupplement.init(sample:)` and
  `FitbitActivitySupplement.init(sample:)` now call this one implementation. Hit and fixed
  the same MainActor-default-isolation issue as #15 along the way: `@Model`-generated types
  are themselves `nonisolated` (to support SwiftData's background contexts), so
  `LocalSample.decodedExercisePayload`'s isolation is inferred from `LocalSample`, not from
  CoreModel's package-wide MainActor default -- `ExercisePayloadFields` needed an explicit
  `nonisolated` to be constructible from that context (confirmed by direct compilation, same
  category of issue WP-19's own entry already hit once for `HealthReadTypes.swift`). Added
  `ExercisePayloadDecodingTests.swift` (CoreModel) pinning the shared contract directly.
- `ExerciseSupplement` also gained `start: Date` and `source: String` fields (see #4/#11
  above) via its `init(sample:)`.

**`KnowledgeRefreshTrigger.swift` -- #8 (a change landing between `onChange` firing and the
deferred `observeChanges()` re-registration completing is silently missed), investigated, not
"fixed":** the seemingly obvious fix -- re-register tracking synchronously inside `onChange`,
before the `Task`/MainActor hop, so the gap shrinks to near-zero -- **does not compile**:
verified by direct compilation that `onChange`'s closure runs in a nonisolated context
(`withObservationTracking` is a plain nonisolated global function), so calling this class's
MainActor-isolated `observeChanges()` from it is a hard compiler error, not a style choice.
Closing the gap for real would need a different mechanism entirely (e.g. an AsyncSequence-
based observation bridge), which is out of proportion to a WP-19 follow-up fix. Left as
Apple's own documented recursive-registration idiom (matches the WWDC/Observation-framework
sample verbatim) with its same known, narrow limitation, now spelled out in the code comment
instead of silently present: the window is one MainActor hop wide, and a missed write is a
deferred refresh, not lost data -- it self-corrects the moment any other write lands.

**Tests:** 7 new/expanded test cases across `KnowledgeDerivationTests.swift` (duplicate-key
degradation is exercised at the store level; sleep-percentage-sums-to-100, future-dated-
sample exclusion, deterministic source label, actual-vs-generic unlinked-source label),
`KnowledgeStoreTests.swift` (duplicate correction keys don't trap, old unlinked exercise
sample excluded from the bounded fetch, a genuine timing-based reentrancy regression test),
and `CoreModelTests/ExercisePayloadDecodingTests.swift` (3, pinning the newly-shared decoder).
CoachKit: 39 → 46 tests. CoreModel: 15 → 18 tests.

**VERIFIED, not just written (same standard as WP-19's own entry):** every fix was compiled
and test-driven on this session's real Xcode 27 beta *and* Xcode 26.4.1 toolchains directly
(catching the `Sendable`/`Task` and `nonisolated`-inference issues above for real, before they
could reach CI), then the repo's full `make test` was run end to end: all package suites
(CoreModel 18, Secrets 14, GoogleHealthClient 35, SyncKit 260, CoachKit 46), the app target's
`HealthLoomTests` (43, including `ActivityConsolidatorTests` against the now-shared decoder),
and `xcodebuild build test` on an iOS 27.0 simulator all pass, zero warnings, zero failures.

## Code review fixes, round 2 — WP-19 Knowledge module (2026-09-01)

A second review pass (5-parallel-angle review + direct verification against a local toolchain)
over the same `Packages/CoachKit/Sources/CoachKit/Knowledge/` module the 2026-08-28 round
covered, once more with fresh eyes now that the module has settled. 17 findings; 14 fixed, 3
deliberately left as documented, out-of-proportion cleanups rather than false "fixed"s.

**`KnowledgeStore.swift`:**
- **`fetchOrCreateProfile`'s `try? context.fetch(...)` swallowed a real fetch error the same
  as "no profile exists yet":** now `throws` and propagates, matching `refresh()`'s own
  already-documented "propagate `ModelContext.save()`'s error, don't swallow it" posture (round
  1's #2) instead of contradicting it one call away. A genuine fetch failure could otherwise
  insert a second `KnowledgeProfile` row, breaking the store's documented single-row invariant.
- **The bounded `LocalSample` fetch (round 1's #4/#10) had a lower bound only, no upper
  bound:** added `&& $0.start <= now` to the `#Predicate`, matching `localOnlyField`'s own
  `asOf` bound (round 1's #9) a layer downstream -- a future-dated sample (device clock skew)
  no longer ages into the cache forever. Its `try? ... ?? []` was swallowing real fetch errors
  too, the same bug as `fetchOrCreateProfile` above and with a worse consequence: since
  `profile.sections` is rebuilt from scratch every cycle, a transient failure silently erased
  every previously-persisted local-only/clinical field instead of leaving it stale. Now
  propagates via `throws` as well.
- **`untouchedCorrections` re-filtered `profile.sections` directly, with no dedup of its
  own** (unlike the `corrections` dictionary a few lines above it, which already dedups via
  `Dictionary(_:uniquingKeysWith:)` for round 1's #1): two correction-sourced fields sharing a
  key this cycle never derives anything for (e.g. a user goal) would both survive into
  `profile.sections`, forever. Now built from `corrections.values` -- the already-deduped set --
  instead of re-scanning the raw array.
- **The tool-facing summaries (`stepsSummary`/`sleepSummary`/`workoutsSummary`) read
  `cachedSteps`/`cachedSleepSegments`/`cachedWorkouts`/`referenceNow` directly with no
  coordination with the round 1 `acquireRefreshLock()`/`releaseRefreshLock()` pair, which only
  guards `performRefresh` itself:** a concurrent summary call mid-`performRefresh` could observe
  a cache straddling two different refresh generations (one array already updated to the new
  cycle, another still from the old one). Fixed by committing every cached array + `referenceNow`
  together with zero `await` between the assignments, instead of assigning each as its own
  `async let` resolves -- Swift's cooperative scheduling guarantees no other MainActor task can
  interleave between two statements with no suspension point between them, so the commit is
  effectively atomic from a reader's perspective.
- **Same three summary methods also didn't clamp the caller's requested `days`/`nights`
  against the fixed window `refresh()` actually cached** (`stepsWindowDays`/`sleepWindowNights`/
  `workoutsWindowDays`): a request wider than the cache was a no-op over the real data yet still
  rendered a wider-sounding label (e.g. `stepsSummary(days: 90)` claiming "(90-day avg)" backed
  by ≤30 days of real data). Now clamped before both the slice and the displayed label.

**`KnowledgeDerivation.swift`:**
- **`localOnlyField`'s device-label tie-break (round 1's #12, `matching.max(by: { $0.start <
  $1.start } })`) wasn't actually order-independent on a tie:** the surrounding comment claimed
  determinism "independent of array order," but Swift's `max(by:)` breaks a genuine tie by
  traversal order, not a rule that ignores it. Paired `externalID` in as a secondary key
  (`@Attribute(.unique)` on `LocalSample`, so it can never itself tie) -- the comparator is now a
  true strict ordering with no remaining ties, genuinely order-independent rather than usually so.
- **`Int(total.rounded())` in the non-clinical branch had no bounds check:** `sumPayloadValues`
  is deliberately unbounded by design (its own doc comment: sums every numeric value present,
  "would only overcount, never throw") -- but the `Int` conversion downstream traps once that sum
  exceeds `Int`'s range, contradicting the same "never throw" contract one layer up. Clamped to
  `0...1_000_000_000` before rounding/converting.
- **`duration(seconds:)` had no clamp for negative input:** a `SleepStageSegment` with `end <
  start` (clock-skewed/malformed HealthKit data) produced a negative `totalMinutes`, and Swift's
  truncating `/`/`%` on a negative dividend yielded misleading text (e.g. a -25 hour skew
  rendering as "0m" -- silently hiding the error rather than flagging it). Clamped to `0`.

**`HealthReadStore.swift`:**
- **`distance(for:)` (round 1's #6) assumed a workout populates at most one activity-specific
  distance type and returned the first match:** true for single-sport workouts, false for a
  multisport one (e.g. a triathlon `HKWorkout`, which populates `distanceSwimming`,
  `distanceCycling`, and `distanceWalkingRunning` simultaneously) -- silently dropping every leg
  but the first. Now sums whichever of the nine distance types are actually present.
- **`dailyCollection` (backing `dailySteps`/`dailyRestingHeartRate`/`dailyHeartRateVariability`)
  never got round 1's #7 `.strictStartDate` fix**, applied at the time only to
  `sleepStageSegments`/`workouts` -- the identical any-overlap-vs-start-date-only divergence from
  `MockHealthReadStore`'s semantics was left live here. Added.
- **`dailyCollection` anchors its statistics buckets at `start`'s calendar-day midnight, but
  `quantitySamplePredicate` only counts samples from the exact (non-midnight) `start` instant
  onward:** the oldest bucket in every window is therefore a genuinely partial day, yet
  `stepsField`/`vitalsField` downstream average every returned day equally -- systematically
  biasing the reported "~N/day" average low on essentially every refresh, not just as a rare edge
  case. Dropped that leading partial bucket (`guard statistics.startDate >= start else { return
  }`) rather than let it masquerade as a full one.

**`ExercisePayloadDecoding.swift` (CoreModel) / three app-target views:**
- **The snake_case→Title Case transform round 1's #14 shared as `LocalSample
  .decodedExercisePayload` was itself a fourth independent copy of an algorithm already
  hand-duplicated three more times** (`SettingsView.displayName(_:)`, `SyncLogRow.displayName`,
  `BackfillTypeRow.displayName`'s `default:` case -- the last of which even comments that it's
  copying the first two "the same way"). This diff's own stated purpose (round 1's #14) was
  eliminating exactly this kind of duplication, one level up; it had reintroduced it one level
  down. Added `GoogleDataType.displayName`/`.titleCased(_:)` (mirroring the existing
  `.filterName`/`.endpointName` pattern on the same enum) as the one shared implementation; all
  four call sites -- the three app-target views plus `ExercisePayloadDecoding.swift` itself --
  now call it. `titleCased(_:)` needed an explicit `nonisolated` for the same reason round 1's
  #14 entry already hit once for `ExercisePayloadFields`: it's called from
  `decodedExercisePayload`'s own `nonisolated` context (inferred from `LocalSample`), not from
  CoreModel's package-wide MainActor default.

**`MockHealthReadStore.swift` (CoachKitTests):**
- **Missing `nonisolated`, unlike the production `HealthKitReadStore` (round 1's #15, marked
  `nonisolated` for exactly this reason):** CoachKitTests carries the same package-wide
  `.defaultIsolation(MainActor.self)` as CoachKit itself, so the mock's methods were implicitly
  MainActor-isolated under test. That mismatch meant the `async let` reads in
  `KnowledgeStore.performRefresh()` never actually ran concurrently off-MainActor under test the
  way they do in production -- a regression that accidentally removed `nonisolated` from
  `HealthKitReadStore` (silently reintroducing round 1's #15) would go uncaught by every test
  here. Added.

**Investigated, left as documented, accepted gaps rather than false "fixed"s:**
- **`HealthKitReadStore.displayName(for:)` (HK-only, coach-facing text) duplicates
  `ActivitiesProvider.activityName(_:)` (app-target, Activities-view text) over the same ~13
  `HKWorkoutActivityType` cases, with different label choices for several ("Running" vs. "Run",
  "Cycling" vs. "Ride")**: not merged. The two differences look deliberate, not accidental --
  one surface is a natural-language coach sentence, the other a compact list-row label -- and
  collapsing them into one shared table means either picking one register for both surfaces (a
  product call, not a code-review call) or introducing new plumbing neither module currently has
  (`HealthReadStore.swift` and `ActivitiesProvider.swift` don't import SyncKit's canonical
  `MappedWorkoutActivityType`, and reverse-mapping the real `HKWorkoutActivityType` back onto it
  safely is itself close to the ~80-case fragile-switch problem `MappedWorkoutActivityType` was
  introduced to avoid). Flagged here for whoever next touches either label list.
- **The bounded `LocalSample` fetch (`KnowledgeStore.performRefresh`) is inlined directly via
  `ModelContext`/`FetchDescriptor` instead of going through a protocol seam the way every
  HealthKit read does (`HealthReadStore`)**: left as is. Introducing a second protocol seam
  purely to make one call site swappable is a real architectural improvement but a bigger one
  than this fix-pass's scope -- no second `LocalSample` consumer exists yet to motivate it, and
  `KnowledgeStoreTests` already exercises this path directly against a real in-memory
  `ModelContainer`.
- **`KnowledgeStore.calendar` and `HealthKitReadStore.calendar` are independently injectable
  (both default to `.current`) with nothing enforcing they agree**: left as is -- both default
  identically today, so this is a latent risk (a future caller wiring the two with different
  calendars would see silently disagreeing day boundaries), not a live bug, and there's no
  actionable fix short of a larger composition-root redesign forcing one shared `Calendar`
  through both.

**Tests:** 6 new test cases -- `KnowledgeDerivationTests.swift` (a genuine `start`-tie resolved
deterministically via `externalID`, an extreme payload value that no longer traps `Int(...)`,
negative-seconds clamping to `"0m"`, positive-seconds regression coverage for the same function),
`KnowledgeStoreTests.swift` (duplicate untouched-correction keys collapse to one instead of both
surviving, all three tool-facing summaries clamp their label to the actual cached window).
CoachKit: 46 → 52 tests.

**VERIFIED, not just written:** every fix was compiled and test-driven against this session's
real Xcode 27 beta toolchain (`DEVELOPER_DIR` pointed at `/Applications/Xcode-beta.app`, matching
`Makefile`'s `test` target exactly), package tests run with `-warnings-as-errors` for CoreModel/
SyncKit/CoachKit, then the full `xcodebuild build test` against an iOS 27.0 simulator (app build +
`HealthLoomTests` + `HealthLoomUITests`) -- all pass, zero warnings, zero failures.

## WP-20 · ContextAssembler

Built `Packages/CoachKit/Sources/CoachKit/Knowledge/ContextAssembler.swift` per the
plan: `@MainActor final class ContextAssembler` reading the persisted
`KnowledgeProfile` only (never HealthKit/`LocalSample` directly, architecture.md §2).
`assemble(for: .chat|.dailyInsight)` drops every `excludedFromAI` field (the single
exclusion rule -- clinical default-out falls out of `ProfileField`'s init mapping nil
to `isClinical`, so opted-in clinical fields pass with no second rule to drift),
trims to a token budget via the chars/4 heuristic in priority order vitals > sleep >
activity (steps + activity prefixes) > history/everything-else (unknown keys degrade
to last), and persists every assembled `HealthContext` as a `ContextSnapshot`
(same-`now` `createdAt`) returning its ID for `ChatTurn.contextSnapshotID` (WP-30/32
trace join). Pure/impure split mirrors WP-19: static `selectFields(from:tokenBudget:)`
+ `estimatedTokens(for:)` + `priorityRank(for:)` are SwiftData-free; only `assemble`
touches `ModelContext`. Overflow is reported (`estimatedTokens` + `didTrim`), never
acted on -- escalation offers are WP-27's call (D14.2). Guarantees at least the top
field when anything is eligible (a zero-field context from a non-empty profile would
be useless); missing profile assembles an empty-but-snapshotted context. Working
budgets: on-device 4K, PCC 32K, cloud 100K (WP-27 replaces with per-model queries).
One compiler fix during build: `Self` in a default-argument expression
(`tokenBudget: Int = Self.onDeviceTokenBudget`) is rejected -- used the explicit
`ContextAssembler.onDeviceTokenBudget`.

**Tests:** `ContextAssemblerTests.swift`, 9 tests -- excluded-field substring assert
over the serialized snapshot JSON, clinical default-out + explicit opt-in, trimming
order (seeded lowest-priority-first, budget fits exactly vitals+sleep), fitting
budget keeps all in rank order, zero budget keeps top-1 with overflow reported,
snapshot JSON decodes back to the exact struct + `ChatTurn` link resolves, missing
profile snapshots empty, locale/unit flow (US default imperial, explicit override).
CoachKit: 52 → 61 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on this session's Xcode 26.4.1 toolchain -- 61 tests in 16
suites pass, zero warnings, zero failures. (Full `make test` + `xcodebuild build
test` not re-run: no other package or the app target was touched.)

## Code review fixes — WP-20 ContextAssembler (round 1)

Six findings over `ContextAssembler.swift`, all fixed and test-driven; two
touched neighboring files where the finding demanded a shared source of truth.

1. **Trim loop could drop a higher-priority field (#1, correctness):** the old
   skip-and-continue scan kept a smaller lower-priority field while dropping a
   larger higher-priority one, and the keep-one fallback never triggered because
   `kept` was already non-empty. `selectFields` is now strict-prefix: the scan
   `break`s at the first non-fitting field, so nothing ever jumps the queue.
   Same rewrite fixes the sibling edge (single eligible field alone over budget
   reported `didTrim == false`): `AssembledContext.didTrim` is now
   `trimmed-anything || (non-empty && total > budget)`.
2. **Estimate omitted serialized framing (#2, correctness):**
   `estimatedTokens(for:)` now measures the actual `JSONEncoder` byte size / 4
   (rounded up) instead of `key+displayText+source` chars, so `asOf`/flags/JSON
   punctuation count; new `estimatedShellTokens(localeIdentifier:unitSystem:today:)`
   covers the per-context `localeIdentifier`/`unitSystem`/`today` framing, and
   `assemble` reserves the shell before selecting fields. Reported total = shell
   + fields (off by two `[]`-vs-`[...]` bytes -- noted in code, conservative).
3. **Per-field ceiling sum vs batched formula (#3, correctness):** eliminated by
   construction -- every fit check calls the batched `estimatedTokens(for:)` over
   the whole candidate set; no per-field summation remains anywhere.
4. **Duplicated single-row fetch (#4, reuse):** new internal
   `KnowledgeStore.fetchProfile(from:)` (newest-`updatedAt`-first, `fetchLimit`
   1 -- a no-op while the invariant holds, deterministic freshest-row choice if
   violated); `fetchOrCreateProfile` and `assemble` both resolve through it. A
   schema-level unique constraint would enforce rather than resolve the invariant
   but needs a synthetic key + migration -- documented, deferred.
5. **No coordination with in-flight `refresh()` (#5, plausible):** accepted and
   documented in `assemble`'s doc comment (graceful-degradation posture; the
   snapshot records what was actually sent, `asOf`-bounded; sharing the refresh
   lock would couple turn latency to HealthKit latency; revisit if WP-30 needs a
   "refresh was running" signal). No behavior change.
6. **Rank prefixes duplicated derivation literals (#6, reuse):** `KnowledgeDerivation`
   gained `steps/vitals/sleep/activity/clinicalKeyPrefix` constants; all six full
   keys and both `localOnly` constructions compose from them, and `priorityRank`
   matches on them -- a rename now breaks compilation, not trimming.

**Tests:** 5 new (`topFieldNeverJumped`, `loneOverBudgetReportsTrim`,
`singleFormula`, `rankTracksDerivationKeys`, `shellAccounted`); 2 updated to the
new accounting (`trimmingOrder` now passes explicit `now`/`locale` with an exact
shell+fields budget and asserts the exact total; `emptyProfileSnapshotsEmpty`
asserts the total equals the reserved shell). CoachKit: 61 → 66 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on this session's Xcode 26.4.1 toolchain -- 66 tests in 16
suites pass, zero warnings, zero failures. No other package or the app target
references the changed APIs (verified by grep).

## WP-21 · PromptManager + SafetyLayer

Built `Packages/CoachKit/Sources/CoachKit/Prompt/` per the plan:
`SafetyLayer.text` (immutable suffix -- non-medical disclaimer, no-diagnosis /
no-ECG-AFib-irregular-rhythm-interpretation with clinician redirect, scope
limits, disordered-eating help-seeking nudge) and `PromptManager` (compiled-in
`defaultPrompt`, pure `effectivePrompt(base:) = base + "\n\n" + suffix` with the
suffix unconditionally last even when the base already contains it,
`PromptVersion` history via append-only `save(base:)` / `resetToDefault()`,
`defaultBase()` / `currentBase()` / `defaultAndCurrent()` for the WP-26 editor).
`history()` returns value snapshots (`PromptVersionSnapshot`), never live
SwiftData objects -- every method builds its `ModelContext` locally, so
returning model rows would fault against a dead context in WP-26's version
list; history excludes seeded `isDefault` baselines, so "never customized"
reads empty. Token estimates count UTF-8 bytes/4, the same rule as WP-20's
context estimator (one canonical estimator, not two). Writes carry
monotonicized timestamps (1 ms bump on ties) plus a deterministic
(createdAt-desc, body-asc) read order, so same-instant save+reset can never
leave "current" ambiguous.

> **⚠️ HUMAN REVIEW REQUIRED (WP-21 step 1 deliverable):** `SafetyLayer.text`
> is unreviewed medical-disclaimer copy. A human must review the exact wording
> before launch -- scope limits, the ECG/AFib refusal rule, and the
> disordered-eating nudge are product/clinical decisions, not code-review
> calls. This flag stays open until that review happens.
>
> **✅ REVIEWED 2026-09-03 -- approved by Wojtek Powiertowski (repo owner)
> in review session, as written** (no edits; text byte-identical since).
> Recorded here as the sign-off of record: approver identity + date +
> exact-text review (full text was surfaced in-session). Any future edit to
> `SafetyLayer.text` re-opens this flag: re-review required before launch.

**Tests:** `PromptManagerTests.swift`, 12 tests -- suffix always present/last
(incl. adversarial base containing the suffix, empty/unicode/10K bases),
default non-empty, fresh fallback, save/reset history, seeded-default baseline
with empty history, same-instant ordering, UTF-8 byte counting (family emoji =
7 tokens, not 1), snapshot return values.

## WP-22 · Availability gate + session factory

Built `Packages/CoachKit/Sources/CoachKit/Session/` per the plan:
`AvailabilityGate.status(for:)` mapping every
`SystemLanguageModel.Availability` case to a `CoachAvailability` UI state with
user-facing copy + next-tier fallback suggestion (pure, injectable; `current()`
reads the live model); `CoachSession` protocol seam (`isResponding`,
`prewarm`, `respond`, `stream`) with a documented **incremental-delta**
contract (joining chunks reproduces the response); `LiveCoachSession` adapter
(`@Observable` so the chat UI's input-disabled binding re-renders, cumulative
framework snapshots diffed to deltas, consumer cancellation propagated to the
driving task so a dismissed turn can't wedge the reused session busy);
`CoachSessionFactory` with the lifecycle rule load-bearing in a single
`makeSession(for:instructions:tools:)` (conversation sessions cached per
instructions, one-shots always fresh, prompt edits bust the cache,
`resetConversation()` drops it) and an injectable builder so unit tests use a
scripted double and never touch the model. Deliberately concrete over
`SystemLanguageModel` -- no generic model-protocol API: that protocol exists
only in the iOS 27 / macOS 27 SDK while the package matrix builds on macOS 26,
where the symbol is absent and `@available` cannot gate it. WP-28 generalizes
when the floor allows. Real generation stays on on-device manual tests (test
plan §7).

**Tests:** `AvailabilityGateTests.swift`, 5 tests -- every availability case
maps, unavailable states carry copy + fallback, lifecycle predicate, and a
factory test with an injected scripted builder asserting identity semantics
(conversation reuses `===`, one-shots differ, edits bust the cache, reset
drops it) plus the scripted-stream seam check WP-25's UI test will rely on.

## Code review fixes — WP-21/22 (round 1)

Fifteen findings, all fixed and test-driven; the first was a build-breaker.

1. **Package didn't compile on the repo toolchain (#1, build-breaker):** the
   generic `<M: LanguageModel>` factory methods referenced a protocol absent
   from the macOS 26 SDK (`cannot find type 'LanguageModel' in scope` on
   Xcode 26.4.1; `@available` can't gate a missing declaration), and the same
   annotation wrongly claimed `watchOS 27` for a watchOS-unavailable
   framework. Deleted the generics entirely; the factory is concrete over
   `SystemLanguageModel` with a documented WP-28 generalization note.
   **Verified on both toolchains:** CoachKit builds and passes on Xcode 26.4.1
   (Swift 6.3.1, macOS 26 SDK) *and* Xcode 27 beta.
2. **Stream forwarded cumulative snapshots as deltas (#2, correctness):**
   `LiveCoachSession.stream` now diffs consecutive snapshot contents and
   yields only the new suffix (non-monotonic fallback yields full content,
   never drops text); the delta contract is documented on the protocol and
   the scripted double already speaks deltas, so WP-25 concatenates safely.
3. **Unstructured stream task never cancelled (#3, correctness):** the driving
   task is now held and `continuation.onTermination = { _ in task.cancel() }`
   set, with per-iteration `checkCancellation()` -- a dismissed turn can't
   leave `isResponding` true and poison the reused session with
   `concurrentRequests`.
4. **Wrapper not `@Observable` (#4, correctness):** `LiveCoachSession` is now
   `@Observable`, so the chat UI's `isResponding` binding re-renders.
5. **Trimmer discarded standalone user facts first (#5, correctness):**
   `ContextAssembler.orderingRank` lifts correction-sourced fields no
   derivation produces (standalone goals) ahead of rank 0; shadowing
   corrections keep their derived key's rank (the previously documented
   invariant, now actually true for both cases).
6. **Budget ignored the system prompt (#6, correctness):** `assemble` takes
   `promptTokens` (callers pass `PromptManager.estimatedTokens(for:
   effectivePrompt)`), reserved before shell + fields; the reported total
   covers prompt + request, feeding WP-27's escalation signal truthfully.
7. **`didTrim: false` for lone over-budget fields via the pure API (#7,
   correctness):** the over-budget check moved inside `selectFields`, so the
   container-free half WP-27 reads is correct on its own.
8. **Manager returned dead-context model objects (#8, correctness):**
   `history()`/`save()`/`resetToDefault()` return `PromptVersionSnapshot`
   values (id + body + createdAt + isDefault); the type system now makes the
   WP-26 use-after-fault impossible.
9. **Grapheme-cluster vs UTF-8-byte estimators disagreed (#9, correctness):**
   `PromptManager.estimatedTokens` counts `.utf8` bytes, same rule as WP-20.
10. **Equal-timestamp writes made "current" nondeterministic (#10,
    correctness):** writes monotonicize timestamps (1 ms bump on ties) and
    reads use a deterministic (createdAt-desc, body-asc) order.
11. **Unbounded snapshot persistence (#11, privacy/storage):** `assemble`
    prunes beyond `maxStoredSnapshots` (working constant 200, oldest-first
    with deterministic id tie-break, parameterizable); WP-30 owns real trace
    retention.
12. **Missing progress.md flag (#12, process):** this entry *is* the WP-21
    step-1 human-review flag (see the callout above); WP-21/WP-22 entries now
    exist like every prior WP.
13. **Factory test touched the model with vacuous asserts (#13, tests):** the
    lifecycle test now injects a scripted builder (zero model contact) and
    asserts identity semantics that can actually fail.
14. **Four factory methods, rule enforced nowhere (#14, design):** collapsed
    to one purpose-driven `makeSession` with a cached conversation session;
    `requiresFreshSession` remains as the unit-testable pure rule the method
    implements.
15. **Seeded defaults counted as user history (#15, correctness):**
    `history()` filters `isDefault`, so seeded baselines aren't "restore"
    entries and `history().isEmpty` means never-customized.

**Tests:** 10 new (`sameInstantWritesAreOrdered`, byte-counting, snapshot
return, load-bearing lifecycle identities, `correctionsRankFirst`,
`shadowingCorrectionKeepsRank`, `promptTokensReserve`,
`selectFieldsReportsLoneOverflow`, `snapshotPruning`, plus seam coverage);
CoachKit: 66 → 88 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains -- Xcode 26.4.1 (this repo's
toolchain: 88 tests in 20 suites pass) and Xcode 27 beta (88 pass) -- zero
warnings, zero failures.

## Code review fixes — WP-21/22 (round 2)

Fifteen more findings over the WP-21/22 branch, all fixed and test-driven.

1. **Prune pass could delete the just-inserted snapshot (#1, correctness):**
   a past-dated `now` ranked the new row for eviction while its UUID was
   already returned. `assemble` now passes `exemptIDs: [snapshot.id]`, and the
   probe from the review (2033 seed + 2001 `now`, cap 1) keeps the returned ID
   resolvable. Found in passing: same-context fetches don't observe
   uncommitted inserts, so the insert is saved *before* pruning -- otherwise
   the keep window is computed over stale rows.
2. **Cap evicted `ChatTurn`-linked snapshots (#2, correctness):** prune now
   exempts every snapshot ID still referenced by a `ChatTurn`, so linked rows
   survive regardless of age (verified: oldest linked row outlives the cap
   while unlinked peers are deleted). Exemptions can transiently exceed the
   cap; steady state converges.
3. **Cache ignored `tools` (#3, correctness):** the conversation cache key is
   now `(instructions, toolNames)` -- a new tool busts the cache like a prompt
   edit does. Covered with a minimal stub `Tool` (name-only double).
4. **Grapheme-prefix diff duplicated emoji/combining-mark text (#4,
   correctness):** the rule now diffs over UTF-8 bytes (prefix-preserving like
   scalars, but via the certain `String(decoding:as: UTF8)` API after the
   scalar-slice conversion failed to compile) -- ZWJ extensions and combining
   marks yield only the new bytes.
5. **Seeded default could clobber a user edit (#5, correctness):**
   `currentBase()` prefers the newest *user* row and consults seeded defaults
   only when no customization exists; the seed moves the diff baseline, never
   the effective prompt. Covered by a regression test.
6. **`@unknown` mapped to download copy (#6, correctness):** new neutral
   `CoachAvailability.unavailable` case ("isn't available right now", no named
   cause); the unknown-reason branch maps there. A test asserts the copy never
   mentions downloading.
7. **Dropped `eligible` guard regressed empty-context `didTrim` (#7,
   correctness):** restored -- an empty context with an over-budget prompt
   reports `false` (remedy: shorten the prompt), while a genuine whole-request
   overflow with fields present still reports `true`. Covered.
8. **`save` accepted empty/unbounded bases (#8, correctness):** rejects
   blank bases (`.emptyBase`) and caps at `maxBaseCharacters` (10k,
   `.baseTooLong`) -- the single write path, so WP-26 inherits the guard.
9. **Delta rule untestable inline (#9, tests):** extracted as pure static
   `LiveCoachSession.delta(previous:snapshot:)` with 6 unit tests (prefix,
   identical, empty, ZWJ, combining mark, join reconstruction).
10. **Whole-table prune fetch (#10, perf):** eviction candidates come from a
    sorted fetch with `fetchOffset = keeping` (the `fetchProfile` idiom) plus
    one small `ChatTurn` link query -- no whole-table load on the hot path.
11. **Whole-table prompt reads (#11, perf):** `defaultBase`, `currentBase`,
    and the monotonicity probe use sorted `fetchLimit = 1` reads; only
    `history()` (whose job is the list) loads rows.
12. **Quadratic budget selection (#12, perf):** the accepted candidate's token
    count is cached per iteration and reused for the report -- no final
    re-encode, identical results.
13. **Duplicated doc abstract (#13, docs):** removed the second copy of
    `assemble`'s summary; one abstract with the `- Parameter` list.
14. **Misleading `now` parameter (#14, API):** dropped -- instance
    `effectivePrompt()` takes no arguments; time-bounded reads don't exist.
15. **No purpose on snapshots (#15, trace/retention):** `ContextSnapshot`
    gains a `purpose` column (`"chat"`/`"dailyInsight"`, default `"chat"` for
    pre-column rows); `assemble` threads its `Purpose` through instead of
    discarding it, so retention and the WP-30 trace can operate per producer.

**Tests:** 13 new (6 delta, past-dated self-eviction probe, linked-survival,
purpose recording, empty-context prompt overflow, user-wins-over-seed,
validation trio, tools-bust identity); CoachKit: 88 → 101 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1: 101 in 22 suites;
Xcode 27 beta: 101 in 22 suites), CoreModel 18 pass (schema-additive purpose
column, defaulted init keeps old call sites), zero warnings, zero failures.

## Code review fixes — WP-21/22 (round 3)

Fourteen findings, all fixed and test-driven.

1. **Migration hazard on the new column (#1, correctness):** `purpose` now
   carries a declaration-level default (`= "chat"`), which is what the
   `@Model` macro turns into the store schema default -- the `init`-only
   default it had does nothing for lightweight migration of on-disk stores
   (this repo has no migration plan). Documented inline so the next added
   column follows the same rule.
2. **Linked exemption removed the bound (#2, correctness/storage):** prune no
   longer exempts linked rows -- eviction past the window nulls the row's
   `ChatTurn` links first (nil renders "context expired", never a dangling
   ID), then deletes. The 200-row bound is real again, README's claim
   restored to accurate. `assemble` prunes pre-insert with `keeping - 1`,
   reserving the incoming row's slot.
3. **Whole chat-history load per turn (#3, perf):** the link pre-fetch is
   gone. Steady state costs one offset query and zero turn queries; each
   actually-evicted row costs one targeted nulling query
   (`contextSnapshotID == <id>`, UUID hoisted to a local because the
   predicate macro reads member access as a key path).
4. **Silent prompt-only overflow (#4, correctness):** `didTrim` signals any
   over-budget request again, and new `AssembledContext.promptOverBudget`
   (prompt + shell alone exceed budget) separates the remedies -- shorten
   the prompt vs escalate for dropped fields. The test that had enshrined
   the guarded behavior now asserts the loud one.
5. **Byte-based length cap (#5, correctness):** `maxBaseCharacters` is now
   `maxBaseBytes` (10k UTF-8 bytes ≈ ≤2.5k tokens for any script), validated
   with the same estimator the budget uses. A 10k-CJK base (30k bytes) is
   now rejected; covered.
6. **Hash-order corrections (#6, correctness):** `untouchedCorrections` are
   key-sorted before appending in `KnowledgeStore.refresh` -- hash order
   would otherwise make the surviving correction vary across launches now
   that those fields trim first. Covered.
7. **Continuation-byte delta (#7, correctness):** the shared prefix walks
   back past UTF-8 continuation bytes, so a mid-sequence revision can't emit
   U+FFFD. Covered (revision + shrink cases).
8. **Double commit (#8, correctness/perf):** single commit -- prune
   pre-insert (slot reserved arithmetically), then insert + save once. A
   prune failure can no longer leave a committed-but-unlinked snapshot, and
   turns pay one store round-trip.
9. **Duplicated prefix table (#9, reuse):** single `derivedKeyRanks`
   table consulted by both `priorityRank` and `hasDerivedKeyPrefix` -- drift
   impossible, existing rank tests unchanged.
10. **Trim-vs-store mismatch (#10, correctness):** `save` persists the
    trimmed base it validated (padding collapses to content). Covered.
11. **Unbounded history reads (#11, perf):** `history(limit: = 100)` uses the
    descriptor idiom; `ordered(_:)` retired with its last caller gone.
12. **Quadratic selection (#12, perf):** incremental byte accounting -- each
    field encoded once, candidate size derived arithmetically
    (brackets + fields + commas, byte-exact for JSONEncoder's deterministic
    formatting), report reused without a final re-encode. Existing exact-total
    tests (`trimmingOrder`, `shellAccounted`, `singleFormula`) prove
    equivalence with the batched formula.
13. **Tool-name cache collisions (#13, correctness):** `makeSession` takes an
    explicit caller-controlled `toolSetID` (nil falls back to joined names);
    same names + different IDs bust the cache. Covered with the stub tool.
14. **Inert `@Observable` (#14, docs):** removed, with a comment recording the
    true mechanism (the wrapped session is observable; the read happens
    during body evaluation) so no future edit trusts the old rationale.

**Tests:** 3 new (`multibyteRevisionBoundary`, `shrinkingYieldsEmpty`,
`untouchedCorrectionsAreKeySorted`) plus rewrites (`evictionNullsLinks`,
prompt-overflow assertions, trim-store/byte-cap validation, toolSetID
identities); CoachKit: 101 → 104.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
104 in 23 suites each), CoreModel 18 pass, full `make test` TEST SUCCEEDED,
zero warnings, zero failures.

## Code review fixes — WP-21/22 (round 4)

Thirteen findings reviewed; ten fixed, three deliberately not (below).

1. **A cap of 0 disabled pruning entirely (#1, correctness):** `assemble`
   passes `maxStoredSnapshots - 1`, so cap 0 reached `pruneSnapshots` as -1
   and hit its `guard keeping >= 0` early return -- making 0 the one value
   that retained *every* row instead of the fewest, inverting the constant's
   meaning. Now clamped (`max(keeping, 0)`): a negative window means "retain
   none of the pre-existing rows", and the in-flight row still survives so
   the returned `snapshotID` always resolves. Covered by
   `zeroCapPrunesEverythingButTheNewRow`.
2. **`history(limit:)` treated 0 as unbounded (#2, correctness):**
   `FetchDescriptor.fetchLimit` reads 0 (and negatives) as *no limit*, so
   "give me none" returned every stored body. Guarded to return `[]`.
   Covered by `nonPositiveHistoryLimitReturnsNothing`.
3. **`promptOverBudget` off by the boundary (#3, correctness):** `>` became
   `>=` -- at exact equality the field budget is already 0, so no selection
   can fit and the remedy is a shorter prompt, not escalation. Covered by
   `promptExactlyFillingBudgetIsOverBudget`.
4. **Monotonicity probe included seeded defaults (#4, correctness):** a
   future-dated shipped default stamped every later user edit past it,
   permanently dating WP-26's version list in the future. The probe is now
   scoped to the same non-default set whose ordering it protects (matching
   `currentBase()`). Covered by `seededDefaultDoesNotStampUserEdits`.
5. **Two copies of the budget formula (#5, correctness/docs):** round 3's
   incremental accounting hand-rolled JSONEncoder's array framing next to
   `estimatedTokens(for:)`'s own, and both doc comments still claimed a
   single shared formula. Extracted `encodedBytes(for:)` and
   `tokens(forFieldBytes:count:)`; `estimatedTokens(for:)` and
   `selectFields` now both go through them, so there is genuinely one
   formula and one place to update if the encoder's formatting ever changes.
   Keeps round 3's per-field-encoded-once performance. Existing exact-total
   tests still pass unchanged.
6. **Unbounded eviction fetch (#6, perf):** the offset descriptor gained
   `fetchLimit = maxSnapshotEvictionsPerAssembly` (64), so a transition case
   (pre-cap store, or a lowered cap) can't materialize thousands of
   health-context blobs on the turn path; the backlog drains over successive
   assemblies. Steady state is unchanged (one row).
7. **`delta` copied the response per snapshot (#7, perf):** walks the
   `utf8` views in place instead of materializing two `[UInt8]` arrays --
   the old form was O(response bytes x snapshot count) of MainActor churn.
   Behavior identical; all existing delta tests cover it.
8. **The streaming pump had no test (#8, test coverage):** extracted the
   plumbing as `deltaStream(snapshots:)`, generic over the snapshot
   sequence, so the loop, the error path and the empty case run without a
   `LanguageModelSession` -- both round-1 bugs lived here and were covered
   by nothing. New `DeltaStreamTests` suite (3 tests). Cancellation via
   `onTermination` is still only covered by inspection: every deterministic
   test for it needs timing assumptions, and a flaky CI test is worse than
   an honest note.
9. **`promptTokens` defaulted to 0 (#9, API):** the default made the reserve
   opt-in, so a caller that simply forgot it reproduced the overflow the
   parameter exists to prevent. Now required -- no production caller existed
   yet, and every test site states its intent explicitly.
10. **Hand-translated purposes (#11, reuse):** `CoachSessionFactory.Purpose`
    gained `init(_: ContextAssembler.Purpose)`, so the chat -> conversation /
    insight -> one-shot mapping lives in one place rather than at every
    future WP-23/WP-25 call site, where a missed mapping would leak chat
    history into an insight. The enums stay separate (different layers).
    Covered by `purposeMapping`.
11. **Cache-key namespace collision (#12, correctness):** `toolSetID ?? joined
    names` was one flat space, so an explicit ID spelling the same string as
    a tool name handed back the wrong session. The two forms are now
    prefixed (`id:` / `names:`). Covered by
    `toolSetIDIsNamespacedAgainstToolNames`.
12. **Stale README count (#13, docs):** CoachKit row 88 -> 113.

**Not fixed, deliberately:**

- **Snapshot retention still severs `ChatTurn` trace links (#10).** Round 3
  moved *from* exempting linked rows (which removed the storage bound
  entirely) *to* nulling their links on eviction; round 4 objects that this
  destroys the D7 trace for turns still on screen. Both are true: the two
  tables need a *joint* retention policy, which is a product decision about
  how long trace data lives, not a code fix. Flipping the behavior back and
  forth between review rounds is worse than leaving it stable and stating
  the tradeoff. Left for WP-30, which owns the trace UI.
- **`defaultUnitSystem` folds `.uk` into `.metric`.** Raised across three
  review passes. `Locale.MeasurementSystem` has three cases and the UK
  conventionally mixes units (miles, stone), so this may well be wrong --
  but the doc comment states the two-way rule as intended behavior, and
  changing what units a user's data is described in is a product call.
  Flagged for a decision rather than silently changed.
- **Priority is a key-prefix lookup, not a field property.** A future
  `nutrition.*` family would silently land in rank 3 until someone edits
  `ContextAssembler`. Real, but the fix is a schema change to `ProfileField`
  (a `priority`/`category` column minted by `KnowledgeDerivation`), which is
  a migration, not a review fix.

**Tests:** 9 new (`zeroCapPrunesEverythingButTheNewRow`,
`promptExactlyFillingBudgetIsOverBudget`, `nonPositiveHistoryLimitReturnsNothing`,
`seededDefaultDoesNotStampUserEdits`, `toolSetIDIsNamespacedAgainstToolNames`,
`purposeMapping`, plus the three `DeltaStreamTests`); CoachKit: 104 → 113.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` (113 in 24 suites, zero warnings), CoreModel 18 pass.

## WP-23 · ReadinessEngine + @Generable DailyInsight

Built `Packages/CoachKit/Sources/CoachKit/Readiness/` per the plan (depends on
WP-19/WP-22, no new dependencies): `ReadinessEngine`, a pure deterministic
scorer (D6 -- the Today hero's 0-100 comes from here, never the LLM), plus the
`DailyInsight` guided-generation shape, its prompt composer, and the generator
seam.

`ReadinessEngine.score(inputs:recentScores:)` takes numeric `ReadinessInputs`
(HRV ratio, resting-HR delta, sleep hours + efficiency fraction, 0-1
prior-day strain -- all optional) and returns `Readiness(score 0-100,
deltaVsAverage?, signalsUsed)`. One constant weight table (HRV .30, RHR .25,
sleep .30, strain .15); missing or invalid readings (non-finite, negative
ratios/hours, out-of-range fractions) count as missing and renormalize, with
`signalsUsed` rendering "based on N of 4 signals"; zero signals yields
neutral 50 with nil delta (callers gate the hero's pending state on
`signalsUsed`). Subscore maps are monotone in the healthy direction with
documented working constants, pinned by golden vectors (93 / 76 / 56). The
engine keeps no history -- `recentScores` is caller-supplied. Sourcing the
numeric inputs from HealthKit reads is later wiring (WP-33's hero); the
engine takes them as parameters so the formula stays store-free and
testable.

`DailyInsight` is the plan's exact `@Generable` shape (headline, suggestions,
`effortLevel` with `.anyOf(low/moderate/high)` + `effortLevels` source of
truth); `prompt(readiness:fields:)` composes the deterministic turn prompt
(readiness line + field display text, data only -- instructions ride the
session); `DailyInsightGenerator` wraps generation in an injectable closure
(tests script it) with a `live(session:)` path requiring a fresh one-shot
session. `LiveCoachSession` gained a `respond(to:generating:)` variant using
the iOS 26 / macOS 26 generics API, so it stays available on the package's
macOS 26 matrix. Real generation is on-device manual tests (test plan §7) +
the WP-31 eval set, never unit tests.

**Tests:** `ReadinessEngineTests.swift` (3 golden vectors incl. delta math,
renormalization to 76 on two signals, unknown-50, efficiency-alone-is-nothing,
HRV + RHR monotonicity grids, 0/100 clamps, delta rounding) and
`DailyInsightTests.swift` (prompt composition incl. empty-context line,
effort-level validity, injected generation incl. error propagation);
CoachKit: 113 → 127 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
127 in 28 suites each) -- the `@Generable` macro and the generic
`respond(to:generating:)` both compile on the macOS 26 SDK -- zero warnings,
zero failures.

## Code review — WP-23 (round 1)

Eight findings (2 critical, 6 correctness) plus informational and
simplification notes, all addressed and test-driven.

**Critical:**

1. **Generator's live path uncallable (#1):** `respond(to:generating:)` is
   now a `CoachSession` protocol requirement (generic over `Content`, no
   `Self`/associated-type involvement -- stays callable through `any
   CoachSession`), implemented on the scripted double, and
   `DailyInsightGenerator` holds a session *source* so every `insight` call
   builds a fresh one-shot session -- the no-history-leak invariant is
   structural now, not a doc comment. Covered end to end: scripted factory →
   live generator → fixture insight, plus a build-count test proving two
   insights build two sessions.
2. **Safety-gate sign-off (#2):** the approval record now names the approver
   (repo owner, 2026-09-03 in-session review of the exact surfaced text,
   byte-identical since) instead of a bare "owner". Code comment updated to
   match. CI-skips-md / no-CODEOWNERS hardening (CODEOWNERS file for the
   Prompt dir) offered to the owner, not unilaterally imposed.

**Correctness:**

3. **Instruction in the "data-only" prompt (#3):** the imperative tail line
   is gone (the generation schema already injects the shape via
   `includeSchemaInPrompt`), field lines sit inside explicit DATA markers,
   and the doc comment no longer claims instruction-freedom it didn't have.
4. **NaN equality (#4):** custom `Equatable`/`Hashable` (NaN == NaN, hashes
   as nil) -- safe in sets and SwiftUI identity positions. Covered.
5. **History overflow trap (#5):** averaging accumulates in `Double` and the
   delta clamps back via `Int(exactly:)`, so corrupt histories degrade
   instead of trapping -- matching the engine's stated posture. Covered
   (Int.min histories both directions).
6. **Suggestion-count schema (#6):** `.count(2...3)` guide composed on the
   array property (verified compiling on the macOS 26 SDK) plus an
   `isValidSuggestionCount` check mirroring `effortLevels`. Covered.
7. **Zero-ratio doc gap (#7):** documented alongside negatives; boundary
   covered (ratio 0 → missing).
8. **Raw-array prompt parameter (#8):** `prompt` takes the filtered
   `HealthContext`, not `[ProfileField]` -- a raw `KnowledgeProfile.sections`
   array no longer compiles as an argument.

**Deliberate non-change:** the `@MainActor` on `prompt()` stays -- the
review's rationale against it is factually wrong (`ProfileField` members
*are* MainActor-bound via CoreModel's package-wide default isolation;
removing the annotation breaks the build, verified). The comment now records
the true mechanism instead.

**Informational (no code change):** `DerivedInsight` flattening stays a
WP-25/34 integration task; weight-sum float epsilon is inherent to any float
formula and pinned deterministically by golden vectors on both toolchains;
`hrvRatio` sourcing shares logic with `KnowledgeDerivation` only when WP-33
wires it (noted there, not duplicated now); `delta == 0` renders
"unchanged" (polished + tested); Today placeholders repointed to WP-25/33/34.

**Simplification (all applied):** shared `clamped` (uniform call shapes, no
more vestigial asymmetry); `valid(_:in:)` single validity pattern (HRV's
zero-exclusion stays inline, documented); local `average(of:)` (Knowledge
-derivation consolidation left as a follow-up -- minimal diff); 4-line
`accumulate` blocks collapsed; delta ternary → plain if/var; prompt paren
written once; `field()` fixture helper shared across test files instead of
reimplemented.

**Tests:** 19 new (3 golden vectors + delta/renormalization/unknown cases,
HRV + RHR monotonicity grids, clamps, NaN/overflow/zero boundaries, prompt
composition incl. zero-delta + markers, schema-guard checks, live-seam +
freshness + error generator tests); CoachKit: 113 → 132.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
132 in 29 suites each -- incl. the `@Guide(..., .count(2...3))` composition
on the macOS 26 SDK), zero warnings, zero failures.

## WP-24 · Coach tools

Built `Packages/CoachKit/Sources/CoachKit/Tools/` per the plan (depends on
WP-19/WP-22): four `Tool`s backed by the `KnowledgeStore` summaries --
`getSteps(days:)`, `getRecentSleep(nights:)`, `getWorkouts(days:)`,
`getVitals()` (no arguments) -- plus a `CoachTools.all(store:)` builder for
registration on session creation (WP-25 wires it into chat; one-shot insight
sessions stay tool-free).

Tool output is the stores' own user-visible summary text, untransformed
(live answers equal the summary call, pinned by test); numbers and prose
flow end to end from seeded HealthKit reads. Arguments clamp to 1...30 at
the tool layer (summaries clamp further to their cache windows); the vitals
tool's empty `@Generable` arguments struct compiles on both toolchains.

Exclusions are enforced by a gate, not by the summaries: the summary
methods re-derive from raw caches that know nothing of `excludedFromAI`, so
each tool checks `KnowledgeStore.isAnyExcludedFromAI(coveredKeys)` first
(new, small method on the store) and refuses with a settings sentence on
any match -- one excluded sleep/vitals subfield silences the whole topic
rather than leaking its substance. Covered: exact refusal text, excluded
numbers absent from output, unrelated exclusions passing through, gate
defaults (no profile / empty keys → false).

Isolation pattern (new for this package): the tool structs stay `@MainActor`
with the store captured in an injected `@MainActor @Sendable` answer
closure, while every `Tool` witness (`name`, `parameters`, `call`, clamps)
is explicitly `nonisolated` for the framework's executor contexts --
`Arguments` is a nonisolated `@Generable` struct for the same reason. Tests
inject scripted closures, never a store read they don't seed.

**Tests:** `CoachToolsTests.swift` (wiring incl. output-equals-summary and
data-flow phrases, clamp helpers + clamped-call equivalence, four exclusion
cases + gate defaults); CoachKit: 132 → 143 tests.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
143 in 32 suites each -- incl. empty `@Generable` arguments and the
nonisolated witnesses on the macOS 26 SDK), zero warnings, zero failures.

## Code review — WP-24 (round 1)

Thirteen findings (3 correctness, 1 structural flag, 6 reuse, 1 efficiency,
1 consistency note, plus ruled-out checks), all addressed and test-driven.

**Correctness:**

1. **Fail-open gate (#1, High):** the four `live()` closures no longer
   `try?`-swallow gate fetch errors into answering -- `answer` closures are
   now `async throws`, and both the gate and the shared helper propagate, so
   a fetch failure surfaces as a tool error instead of silently defaulting
   to "not excluded". Covered by an injected-throw propagation test.
2. **Sleep 1-30 promise vs 14-night cache (#2):** `GetRecentSleepTool`
   clamps to `KnowledgeStore.sleepWindowNights` (now internal, one
   compiler-tied constant) and its `@Guide` text says 1-14 -- the schema
   promises only what the store can deliver. Covered (500 ≡ 14).
3. **Fallbacks echoed unclamped windows (#3):** all three summary
   no-data sentences now render the clamped window actually examined.
   Existing in-window assertions unchanged.

**Structural flag (#4, no behavior change):** documented on
`isAnyExcludedFromAI` -- no write path sets these flags yet, and a naive
settings flip would be wiped by the next `refresh()` (only
correction-sourced fields survive); durable exclusion needs a WP-30 design
that accounts for that.

**Reuse:** one `Clamping.window(_:maximum:)` helper serves all six clamp
sites (tool `call()` bodies + the three summary methods -- the per-tool
`clampDays/clampNights` methods are gone, covered behaviorally); one
`KnowledgeStore.gatedAnswer(coveredKeys:excludedMessage:summary:)` collapses
the four `live()` bodies to one line each and fixes #1 in one place;
`call(arguments _:)` on vitals; `CoachTools.toolNames` deleted as an unused
third copy; `coveredKeys` lists carry update-both-together pointers against
future derivation-key drift (compiler-tied to the key constants, but list
membership itself can't be compiler-checked). Redundant `parameters` /
`includesSchemaInInstructions` overrides removed (defaults verified on both
SDKs); `name` stays explicit (model dispatch contract), `Output` /
`description` have no defaults and stay.

**Efficiency (#12):** the gate reads a per-refresh cached excluded-key set
(populated from the just-written profile, and on cold checks from the
fetched row) -- steady state costs zero store fetches; out-of-band
mutations (tests, future settings UI) call
`invalidateCachedExclusions()`, covered by a refresh-populated-cache test
(correction-sourced exclusion surviving refresh silences with no
invalidation call).

**Consistency (#13):** topic-level tool refusal vs per-field context
filtering asymmetry documented on `CoachTools` for WP-25's UI copy review.

**Tests:** 2 new (`errorsPropagate`, `refreshCacheSilences`) plus rewrites
(behavioral clamping incl. sleep-14, invalidation contract);
CoachKit: 143 → 145.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
145 in 32 suites each), zero warnings, zero failures.

## Code review — WP-24 (round 2)

Ten findings (2 correctness, 1 structural flag, 5 reuse, 2 trivial,
plus re-checked-clean notes), all addressed and test-driven.

**Correctness:**

1. **Cache populated before save (#14, High):** `cachedExcludedKeys` is now
   assigned only after `try context.save()` succeeds -- on throw the previous
   generation's set (matching the still-persisted row) stays put, so the gate
   can never report "not excluded" for a still-excluded row. Raw caches stay
   assigned pre-save deliberately: a failed save leaves summaries answering
   from an unpersisted generation (transient staleness, self-healing on the
   next refresh), not a privacy leak -- re-plumbing derivation reads around
   that would be disproportionate churn.
2. **Cold-path cache warming (#15):** the no-profile branch sets
   `cachedExcludedKeys = []` (safe: `refresh()` overwrites on first write),
   so pre-first-refresh turns cost one fetch ever, not one per call.
3. **Steps/workouts ceilings tied (#18):** `stepsWindowDays` /
   `workoutsWindowDays` dropped `private`; both tools clamp to them, so a
   narrowed window breaks compilation, not the schema promise.

**Structural flag (#16):** converted from convention to API -- new
`KnowledgeStore.setExcludedFromAI(_:forKey:)` persists the flag *and*
refreshes the cache together, so the gate and `ContextAssembler`'s live read
agree immediately. Tests use it instead of direct mutation; WP-30's settings
UI calls it instead of flipping rows. `invalidateCachedExclusions()` stays
as the escape hatch, documented.

**Reuse:** one `Clamping.window` helper (dropped from the tools' own clamp
methods, covered behaviorally); one `windowStart(daysBack:from:)` covering
all 8 date-arithmetic sites; one `joinedDisplayText` for the two joins; one
`excludedKeys`/`includedInAI()` definition on `[ProfileField]` serving the
store (×3 sites) and `ContextAssembler`; one shared `DaysArguments` for both
day-windowed tools; one `excludedMessage(forTopic:)` template (per-tool lets
kept as stable API). Removed the redundant `parameters` /
`includesSchemaInInstructions` overrides (SDK defaults verified on both
SDKs); `name` stays explicit as the model dispatch contract, `Output` /
`description` have no defaults. Deleted unused `toolNames`. Vitals
`call(arguments _:)`.

**Tests:** 3 new (`setExcludedRoundTrip` incl. both directions with no
invalidation call, `sharedArgumentsShape`, `refusalTemplate`);
CoachKit: 145 → 148.

**VERIFIED, not just written:** `swift test -Xswiftc -warnings-as-errors` in
`Packages/CoachKit` on **both** toolchains (Xcode 26.4.1 and Xcode 27 beta:
148 in 33 suites each), zero warnings, zero failures.

## WP-25: Chat UI

Coach tab (`HealthLoomApp/Coach/`): message list over persisted `ChatTurn`s,
token streaming into a draft bubble (incremental deltas per the WP-22
contract), input disabled while responding, `prewarm()` + best-effort
knowledge refresh on appear, stop button (cancels the stream; a visible
partial persists so the stored turn matches what the user saw), and
error/unavailable states from `AvailabilityGate`. Each assistant message
carries a "What did the coach see?" expander reading its linked
`ContextSnapshot` (field list; full UI in WP-30), cached per snapshot ID
(snapshots are immutable/prune-only, so the cache never invalidates).
Toolbar holds a static "On-device" label as WP-32's tier-switcher slot.
One `CoachSessionFactory` conversation session per app lifetime (the WP-22
"transcript is the memory" rule) with `CoachTools.all(store:)` registered
under tool-set ID `wp25-chat-v1`; instructions are the effective prompt
(D10); per-turn context assembled + snapshotted for `.chat`.

UI tests (`CoachUITests`, via `-UITestScriptedCoach` + a Debug-only scripted
session through WP-22's `build:` seam): send → in-flight stop button →
scripted reply streams → turn persisted → relaunch shows history (the flag
deliberately uses the on-disk store; runs assert on a UUID-marked message).
Two simulator-ground-truth corrections during implementation: the iOS 27
simulator's model reports `.available`, so unavailable rendering takes a
forced `.modelNotReady` flag (`-UITestCoachUnavailable`), and the scripted
stream runs 6 chunks × 500ms so the in-flight state survives XCUI polling.
`make test` green (all suites incl. the 2 new UI tests).

## Code review — WP-25 (chat UI)

Twenty findings, all addressed and test-driven.

**Correctness:** newest-first capped read (descending fetch + display
reverse; sends append in hand, `onAppear` is the only re-fetch); the stop /
error paths rewritten so every non-empty-draft exit persists (success,
cancellation before first token leaves no empty turn, mid-stream model
error persists the visible partial *and* reports, persist failures surface
instead of silently dropping); warm-up and streaming get separate task
handles (`send` cancels best-effort warm-up first -- same shared session,
no `concurrentRequests` overlap); `send` returns `Bool` and the view keeps
typed text on `false`; snapshot resolution moved from render into row
expansion tasks, with transcript/draft reads scoped to sibling views so a
token re-renders the bubble, not the list.

**Seams/consistency:** `CoachAvailabilityChecking` protocol (live + fixed)
replaces the bare closure; `-UITestCoachUnavailable[=<case>]` forces any
unavailable case (unknown values fall back to `.modelNotReady`);
`InitialRoute` replaces the boolean matrix; the scripted double is a plain
always-compiled type (StubGoogle precedent) with single-flight enforcement,
`isResponding` across all call kinds, and a scriptable structured reply;
`HealthContext.framedAsData` is the one "data, not instructions" definition
(`DailyInsight.prompt` adopts it); `ContextAssembler.decodeSnapshot` is the
one snapshot reader; banner/error/bubbles use `ThemedCallout` /
`ThemedErrorText` / `Theme` tokens; refresh failures log via `Logger`
(warm-up stays silent by design, send surfaces); warm-up refresh throttled
hourly via `KnowledgeRefreshThrottle`.

**Tests:** 6 new `HealthLoomTests` view-model tests (in-memory container,
stubbed reads/factory/availability -- stream+link, 505-turn cap ordering,
stop-before-first-token, mid-stream error, stop truncation, send-false);
`framedAsData` (CoreModel) + `decodeSnapshot` round-trip/reject (CoachKit)
tests. Counts: CoreModel 18 → 20, CoachKit 148 → 150, HealthLoomTests
43 → 49.

**Simulator ground truth (kept):** the iOS 27 simulator's model reports
`.available`, so unavailable rendering stays flag-forced; the scripted
stream stays 6 × 500ms so the in-flight state survives XCUI polling.

**VERIFIED, not just written:** full `make test` green (packages on both
toolchains, `xcodebuild TEST SUCCEEDED` incl. all UI suites).

## Code review — WP-25 (round 2)

Fifteen findings (the round re-reviewed the amended commit rather than
trusting round-1 annotations -- and caught two real round-1 gaps), all
addressed and test-driven.

**Correctness:** tab switches no longer truncate replies -- `onDisappear`
cancels warm-up only, the stream survives on the AppEnvironment-owned view
model and the remounted view reattaches (warm-up skips while streaming);
`-UITestStubGoogle` routing restored to onboarding (the `.data` branch is
`seedDashboardData` only again); `DailyInsight`'s empty-context wording
restored exactly (preamble stays in the non-empty branch) and locked by an
exact-text test; `send` re-queries the live gate as the stream task's first
step (stale `.available` aborts with an error, covered); warm-up prompt
failures log like refresh failures; one long-lived view-model
`ModelContext` replaces all throwaway contexts (single `persist(_:)`
path); `-UITestScriptedCoach` wins the in-memory decision unconditionally;
`endCall()` precedes `finish()` (no spurious `concurrentRequest`);
`onAppear` cancels a previous warm-up first; `scriptedStructured` is
lock-guarded; one `CoachSessionMode` drives session + availability +
store selection; chat input lives on the view model (survives unmounts).

**Consistency/docs:** `CoachChatView` joins the `ThemedScreen` scaffold
(`isScrollable: false`, transcript owns its scroll; tier slot is a header
action) -- which exposed an accessibility subtlety (container identifiers
override children without explicit `.contain`); `HomeView` header and all
stale README "coach has no UI" passages swept.

**Tests:** 3 new view-model tests (tab-switch survival, stale-cache abort,
launch-flag matrix incl. the stubGoogle regression) + 1 exact-text insight
test. Counts: CoachKit 150 → 151, HealthLoomTests 49 → 52.

**VERIFIED, not just written:** full `make test` green (packages on both
toolchains, `xcodebuild TEST SUCCEEDED` incl. all UI suites).

## WP-26: Prompt Editor

Coach prompt editor (`HealthLoomApp/Coach/PromptEditorView{,Model}.swift`),
reached from a Settings "Coach Prompt" nav row: editable base prompt with a
live token estimate (the canonical estimator, shared with the context
budget), save to the append-only version history, reset-to-default, restore
of any history entry (append-only, so restores reach pre-reset edits),
line-diff vs the shipped default (LCS, removed-first on ties per unified
convention), and the exact effective prompt preview -- working copy plus the
safety suffix in a locked, tinted section (D10: the suffix is never
editable). All live values are computed from the working copy (dirty flag
derives from a saved-text comparison), never stored; validation failures
map to user-facing copy instead of NSError boilerplate.

Tests: `PromptEditorUITests` (seeded launch -- edit → preview contains edit
+ suffix; reset restores default; newest-first history restore reaches the
pre-reset edit) + 6 `HealthLoomTests` view-model/diff suites. Two
accessibility notes for the future: container identifiers override
children's without explicit `.contain` (locked section, history rows --
same collapse `chat.screen` hit in WP-25 round 2). Counts:
HealthLoomTests 52 → 58, HealthLoomUITests 7 → 8.

**VERIFIED, not just written:** full `make test` green (`xcodebuild TEST
SUCCEEDED` incl. all UI suites; no package changes this WP).

## Code review — WP-26 (prompt editor)

Fourteen findings, all addressed and test-driven.

**Correctness:** successful save/reset/restore busts the cached
conversation session (the next turn runs under the new prompt; previously
theTranscript-is-the-memory rule meant a silent memory wipe -- covered by a
session-identity test); the three writes share one `performWrite` path that
clears both message slots up front (stale-notice bug structurally fixed);
diff rows live in a contained group with per-row identifiers; the editor
adopts the persisted trimmed body with a stated footnote instead of a
surprise rewrite; Reset disables unless it would change something
(`canReset`, preserving "empty history means never customized"); the token
counter measures the validated trimmed string; `load()` assigns only on
full success (no half-refreshed mix).

**Simplification/efficiency:** the LCS table is replaced by the stdlib's
`difference(from:)` (linear walk, removed-first); the diff builds once per
render; writes apply the returned snapshot in memory (no post-write
re-fetch); the locked suffix stays hand-rolled deliberately
(`ThemedCallout`'s combine would swallow the suffix identifier -- noted);
the preview's base block derives from the same assembly it displays.

**Tests:** 5 new suites (session-bust identity, notice clearing, reset
guard, trimmed estimate, preview derivation) + a fresh-screen
reset-disabled UI assertion. Counts: HealthLoomTests 58 → 63.

**VERIFIED, not just written:** full `make test` green (no package changes
this round; `xcodebuild TEST SUCCEEDED` incl. all UI suites).

## Code review — WP-26 (round 2)

Four findings, all addressed and test-driven.

**Correctness:** no-op writes (restore-the-active-row, whitespace-only
save, effect-unchanged reset) now return early with an explanatory notice
-- no duplicate history row and, critically, no session reset for an
unchanged prompt. The explicit `resetConversation()` stays for genuine
changes only (where the factory's own instructions check would rotate
anyway; the call keeps the invalidation visible at the edit site).
`canReset` compares strings, not diffs (provably coincident, and it closes
the second twice-per-render path); `previewBase`'s dead fallback became a
Debug assertion; in-memory history prepends honor the fetch's 100-row
bound.

**Tests:** 4 new suites (whitespace no-op, restore-current no-op incl.
session preservation, reset-discard-draft, 105-write cap). Counts:
HealthLoomTests 63 → 67.

**VERIFIED, not just written:** full `make test` green (no package changes
this round; `xcodebuild TEST SUCCEEDED` incl. all UI suites).

## WP-27: ModelCatalog + CoachOrchestrator

New `CoachKit/Orchestration/` group: `ModelTier` (D14 ladder metadata,
`SecretKey` mapping in the `provider.*` namespace), `ModelCatalog`
(`isEnabled` = on-device availability, else consent ∧ (no key ∨ key in
Keychain); per-tier `availability(for:)` naming the blocker; only
`.onDevice` live, `isLive` is the single WP-28 fill-in point),
`CoachError` (normalized UI-facing failures), `CoachOrchestrator`
(PromptManager instructions ⇒ suffix on every tier, snapshot per turn,
dispatch via `CoachSessionFactory`, escalation *offers* on over-budget /
deeper-analysis, never auto-switch).

**Toolchain gate (load-bearing):** the stable matrix toolchain (Xcode
26.4.1, Swift 6.3.1) SDK has `LanguageModelSession`/`SystemLanguageModel`
but NEITHER the `LanguageModel` protocol NOR `LanguageModelError` (verified
against both SDK swiftinterfaces); the beta (Swift 6.4) has both. All
protocol-touching code (`makeModel`, the framework error mapping, its
tests) sits behind `#if swift(>=6.4)` + the SDK's own
`@available(iOS/macOS 27, *)`. The spy-conformance test the plan names
proved infeasible (the protocol has an associated-type `Executor`), so the
suffix assertion spies at the factory seam (captured instructions) -- the
tier-independent carrier of the suffix. Gated tests compile on beta and
execute on macOS 27+ hosts (early return on macOS 26 package-test hosts).

**Isolation note:** `ModelCatalog.live()` (not a default argument) wires
`AvailabilityGate` because default args evaluate outside actor isolation;
same reason the orchestrator takes `catalog:` as an optional defaulting to
nil-then-live in its `@MainActor` body.

**Tests:** 21 new test runs across 3 suites (truth table incl.
non-live-dominates-setup, blocker reasons, error table, suffix capture,
snapshot round-trip, both escalation triggers + overflow dominance,
disabled-tier no-dispatch, failure normalization, framing). Counts:
CoachKit 151 → 169 (beta) / 167 (stable -- 2 gated tests compile out).

## WP-27 review round (reviews/wp-27-10bc02b.md)

Two-part review, addressed test-first and amended into the WP commit.

**Fixed now:** shared `HealthContext.promptBlock` composer + sentence
constant -- `turnPrompt`/`chatPrompt`/`DailyInsight.prompt` converge on
one literal (R1); `ScriptedCoachSession.failure` kills the bespoke
`FailingScriptedSession` copy (R2); `TierAvailability` reason constants,
tests assert which blocker, not its spelling (R3); shared
`bytesToTokens` for both estimators, math unchanged (R4);
tier-owned `tokenBudget(for:)` with `respond` defaulting to it (§5);
single-line ≤300-char sanitizer on every `.underlying`/`.unsupported`
payload at construction (§7); explicit `@MainActor` on the catalog API
(§10); `openAIAPIKey` annotated deferred (§9); doc typo + `isLive`
dominance + `unavailableReason` coincidence notes (§11/§12);
`unsupported*` arms constructed except `Transcript.Entry` (documented);
near-miss phrase pins; offer-snapshot linkage test; `let` deps (O4);
locale-independent phrase matching (O2).

**Spec decision (§3, option b):** trimmed-but-fitting turns answer with
`didTrim` surfaced on `OrchestratorTurn.reply` (quiet UI affordance, no
offer -- per-turn offers on every rich-profile turn would be fatigue);
only `promptOverBudget` offers.

**Declined with rationale:** pre-assemble phrase check (O3 -- would break
offer/snapshot linkage for WP-32); purpose-enum collapse (R5 -- the split
is D15's Dynamic Profiles seam, "don't add a third" honored);
per-turn encoder/shell caching (O1 -- no metric proving the MainActor
path hot); offer-snapshot retention (accepted -- shared `pruneSnapshots`
cap covers both linkages).

**Deferred to WP-28 (review-gated, latent until a second row goes
live):** tier-aware session cache (§1), tier-dependent
`offerEscalation` (§2), `missingCredential` pre-dispatch check (§4),
non-onDevice never-escalates + consent-before-key order tests (§11).

**Counts after round:** CoachKit 169 → 172 (beta) / 170 (stable);
CoreModel +2 (`promptBlock`).

## WP-27 review round 2 (reviews/wp-27-10bc02b.md Part 3)

Three one-line residues + test hardening, all addressed and amended.

**Residues:** `makeModel` uses `TierAvailability.notLive` (N1);
`estimatedShellTokens` delegates to `bytesToTokens` -- last `+3)/4` copy
gone (N2); `@unknown default` sanitizes (N3 -- the highest-leak-risk arm
is no longer the one raw path).

**Tests:** `replyTrueArm` probes downward to a trimmed-but-fitting budget
and asserts `didTrim: true` with the scripted answer (N4 -- the flag's
purpose finally has a passing-true test); `turnPromptDelegation` fails
instead of crashing on zero builds (N5); sanitizer bound corrected to
300 total incl. ellipsis, both payload tests assert it (N6);
`underlyingFallback` annotated as case-pinning, not sanitizer coverage
(N7); `StubTool`/`StubArgs` moved to their only call sites (N8).

**WP-28 gate additions (N4):** the chat path (`CoachChatViewModel.send()`)
still bypasses the orchestrator, so `didTrim` is emitted into the void --
migration checklist: chat adopts `respond()` and renders the
reduced-context affordance; `case .reply` arity 2→3 is compiler-caught at
migration time. Pre-existing gate (§1/§2/§4/§11) unchanged.

**Counts after round 2:** CoachKit 172 → 173 (beta) / 171 (stable).

**VERIFIED, not just written:** CoachKit matrix (beta 173 / stable 171),
full `make test` green incl. `xcodebuild TEST SUCCEEDED`.

**VERIFIED, not just written:** CoachKit matrix (beta 172 / stable 170),
full `make test` green incl. `xcodebuild TEST SUCCEEDED`.

## WP-28: off-device tiers (stacked commits on `wp-28-offdevice`)

**Foundation (no new deps):** tier-aware session cache (tier joins the
factory key -- same prompt on PCC never reuses the on-device session),
`missingCredential` pre-dispatch guard (TOCTOU-tested with a vanishing-key
double), `liveTiers` injection (the row-liveness mechanism AND the test
hook: cloud gating/cache/never-escalates/blocker-order all testable with
scripted sessions, no providers). New tests: tier-busting cache identity,
gate-then-credential sequence, cloud answers-instead-of-offers,
consent-before-key order.

**WP-28a PCC (SDK-only, no package dep):** `makeModel` builds
`PrivateCloudComputeLanguageModel`; catalog gains `pccAvailable`/`pccQuota`
seams (stable toolchain reports unavailable/ok without touching the
framework); `PCCQuota` decision table fully ungated (the framework
publishes no public `QuotaUsage` init, so the thin adapter delegates);
orchestrator quota pre-dispatch -- exhausted falls back to a fresh
on-device turn (budget reset, same snapshot linkage), near-limit sets the
reply's `quotaWarning` bit; `makeProviderSessionBuild` is the single
provider construction point (factory `init` stays private by design).
Row ships non-live by default pending the P-1.5 entitlement.

**WP-28b Claude (app-target adapter):** Anthropic's official package (0.1.4
exact) linked to the app target ONLY -- it requires macOS/iOS 27, which
CoachKit's macOS 26 floor cannot link (proven by build failure both ways).
Same constraint exempts Firebase below. `ClaudeTier` (sonnet5 default,
serverTools never configured -- pinned by test, D11), `makeBuild` via the
shared provider seam, `CoachError(claudeError:)` table (credential mirrors
the guard; attestation arms read as tier-unavailable, fixed copy).
Warnings-as-errors rescoped per first-party target (project/command-line
scope leaked `-warnings-as-errors` into SPM targets vs upstream
`-suppress-warnings`); package `swift test` runs unchanged.

**WP-28c Gemini: DEFERRED (documented):** Firebase's
`geminiLanguageModel` exists but (1) has no BYO-user-key backend -- the key
comes from the developer's `FirebaseApp` config, so usage bills/attributes
to us, contradicting the BYO posture; (2) needs `GoogleService-Info.plist`
+ `FirebaseApp.configure()` + human console setup; (3) its targets only
resolve with `GEMINI_LANGUAGE_MODEL=1` in the environment (CI wrinkle).
Needs a product decision (who pays/registers) before code. Seams are
ready: `liveTiers`, `SecretKey.geminiAPIKey`, credential guard,
never-escalates -- landing it later is purely additive.

**Live-row status:** all rows non-live by default (PCC: entitlement;
Claude: WP-29 key/consent UI; Gemini: deferred). Plan test lines all met
except live-device smoke (no device/entitlement/keys in CI -- manual per
test plan §7).

**Counts:** CoachKit 173 → 181 (beta) / 179 (stable); HealthLoomTests
67 → 70 (Claude adapter + error table) → 67 again on the deferral (work
preserved at `f40022f`, restore note above).

## WP-28 review round (reviews/wp28-review.md)

Corrections first: the review's N6/N8 "still open" verdicts were stale
(the tree it read predates the round-2 push -- impl is `prefix(limit-1)`,
`StubTool` already moved; verified by grep). N3 was genuinely missed
twice -- fixed here and verified in-file immediately after writing.

**Fixed:** N3 `@unknown default` sanitizes (F1); tier-aware framework
mapping `init(languageModelError:on:)` with `.onDevice` default, catch-site
post-adjustment deleted (F2) + cloud-overflow structural pin in the error
table; F3 decision (b): availability stays green through exhaustion (the
turn CAN run via fallback) and the reply carries `fellBackFromTier` so the
UI says so -- gating red would block the D14.3 fallback; F4 reply struct
`TurnInfo(didTrim:quotaWarning:fellBackFromTier:)` stops the arity rot
before D15's serving-tier stamp; F6 cloud deeper-ask answers (test);
F7 offline-construction pin comment.

**Confirmed intentional (F5):** no prod wiring enables PCC/Claude rows --
no `liveTiers` beyond `[.onDevice]`, no injected provider builds, no
Keychain-to-build reads. All provider code is dead in prod builds until
WP-29's key/consent UI (Claude) and the P-1.5 entitlement (PCC), by
design; defaults preserve WP-27 behavior. F8 acknowledged (double-failure
loses PCC context -- edge-of-edge, on-device-off is the actionable signal).

**Counts:** CoachKit 181 → 182 (beta) / 180 (stable).

## WP-28 review round 2 (reviews/wp28-review.md Part 4)

Verdict: mergeable, no blockers/highs. New items all low/nit.

**L1 stale, no change:** the "181/179" quote predates the fix commit --
the table already reads 182/180, matching measured beta/stable runs.

**L2 noted, not restructured:** two PCC handle constructions per turn
flagged with an inline NOTE for the on-device manual pass (test plan
§7); no speculative single-read seam -- a unit test can't price it.

**L3 filed for WP-29:** `makeBuild` wiring test lands with the
Keychain→build commit (that's where it earns its keep), alongside
before/after tests for the first prod `liveTiers` flip + Keychain read
(checklist §5). F8 stays dropped unless WP-29's error UI needs
double-failure copy.

## WP-28b Claude: deferred after CI (SDK drift)

The adapter + error table were written, tested (70 app tests), and green
locally -- then CI failed: upstream 0.1.4 references
`FoundationModels.Transcript.CustomSegment`, absent from the July-beta SDK
on CI's `xcode-27` image (local 27A5218g has it). Every upstream release
(0.1.0-0.1.4) uses the symbol, so no pin avoids it; no newer runner image
is discoverable; the fallback can't be verified without the July
toolchain. Same call as Gemini: defer, don't fork.

**Removed from the branch** (not parked uncompiled -- uncompiled code
rots while the SDK churns): the remote package, `ClaudeTier.swift`,
`ClaudeTierTests.swift`. **Restore point:** commit `f40022f` (exact
pin 0.1.4, serverTools-never pinned, 3-case error table). Restore when
CI's Xcode 27 SDK provides `Transcript.CustomSegment` (release the row
via `liveTiers` + WP-29 key UI at the same time) -- and RE-MAKE the
default-model choice against the constants table then (0.1.4 added
opus5 after the sonnet5 default was picked; do not blindly re-pin it).

**Kept:** the warnings machinery the episode produced --
`SWIFT_SUPPRESS_WARNINGS=NO` next to the errors flags (make + CI) so the
next remote dep builds warning-free-or-fail instead of conflicting, and
per-target settings for GUI builds.

## WP-28 review round 3 (findings list, no review file)

Thirteen findings, all addressed in one stacked commit.

**Real bugs fixed:** `makeModel` consults `liveTiers` first (single-predicate
invariant restored; the Claude deferral had left dead rows constructible);
provider wiring map -- unwired non-onDevice tiers throw instead of silently
answering from the default factory at a foreign budget (pinned by
`unwiredTierThrows`); quota-fallback offer loop closed (fallback turns
suppress offers; suppressed overflow throws offer-less via internal
`runTurn`, pinned by `fallbackDeeperAskAnswers` +
`suppressedOverflowThrows`); PCC seams fail closed (`{ false }` /
`.exhausted`, doc corrected); `resetDate` threads into `TurnInfo`
(`quotaResetDate`, asserted on warning + fallback replies); per-tier
single-slot session cache (toggle preserves transcripts, bounded by
construction; `resetConversation` stays the explicit close path).

**Dead code deleted:** `makeModelLiveness` (gated + 27-host-guarded =
never executes in this matrix; also stale post-guard); both provider-build
helpers (zero call sites since the deferral; restore with WP-29 wiring).

**Docs corrected:** README 70 to 67 app tests (deferral), 182 to 185 /
180 to 184 CoachKit; project.yml comment rewritten to the actual
enforcement state (both layers + known GUI gap for local packages); CI
comment drops the wrong package name; restore note re-makes (not re-pins)
the model default.

**Acknowledged, no code:** no app `CoachOrchestrator` consumer yet
(expected -- WP-29 migration checklist already covers adopting
`respond()`); double-failure context loss stays dropped.

**Counts:** CoachKit 182 to 185 (beta) / 180 to 184 (stable, 1 gated test
left); HealthLoomTests 67.

## Review fixes: sync/auth/coach hardening (15 findings)

All fifteen addressed, test-first where the seam allowed, full `make test`
green on both toolchains (beta + stable clean build).

**SyncKit**
- `SyncEngine`/`BackfillCoordinator` persist `SyncLogRedactor`-redacted
  messages to `lastError` (was raw `String(describing:)` into the store +
  UI); success-path `context.save()` failure now reports `.error` instead
  of a swallowed `.ok` (contract documented in the engine header).
- `saveWorkout` attaches distance under the activity's own bucket
  (`distanceIdentifier(for:)` single table: run/walk/hike, cycling,
  swimming, rowing; nil otherwise -- no sample, workout still saves);
  `retroactiveCleanup` sweeps every bucket the writer can emit via
  `distanceIdentifiersForCleanup` (derived from the same table).
- `WatchConflictResolver` holds per-type `RunState` (was one shared slot
  `beginRun` wiped): concurrent types no longer destroy each other's
  coverage/links/counts; drains are per-type, typeless drains fail closed.
- `BackfillCoordinator` writes `backfillStatus`/`backfillError` (new
  `SyncState` fields, additive migration) instead of contaminating the
  incremental row; `SyncStatus.rawValue` everywhere, no bare literals.
  `itemCount` stays shared cumulative by design (both pipelines import).
- Run loop is generation-guarded: a stale cancelled loop can't wipe a newer
  handle and admit a second concurrent walk.
- `sync(type:)` clears `inFlight` inside the task before waiters resume --
  no stale-outcome reuse, no clobbering newer entries.

**GoogleHealthClient**
- `completeConsent` verifies (userinfo + `hd` check) BEFORE persisting;
  userinfo failure stores nothing. Refresh-token rotation and both consent
  writes propagate storage failures as `.tokenStorageFailure` (was `try?`).
- Backoff sleep propagates cancellation as new `.cancelled` (was `try?`
  burning remaining attempts back-to-back). Typed-`throws` on this
  toolchain rejects a bare `CancellationError`, hence the case.

**App**
- `ActivitiesModels`: peek-don't-remove -- supplements for non-AppleWatch
  workouts fall through to the unlinked sweep instead of vanishing.
- `SettingsView`: failed/cancelled consent reverts the optimistic toggle.
- `TodayMetricFormatter`: delegates to CoreModel's new shared
  `MetricFormatting` (same helper CoachKit's `KnowledgeDerivation` uses) --
  negative durations clamp to "0m" on both surfaces, fixes land once.

**CoachKit**
- `GetVitalsTool.excludedMessage` routes through
  `CoachTools.excludedMessage(forTopic:)` like the other three tools.
- Quota fallback passes the on-device gate first: AI-off reports
  `.tierUnavailable`, never an opaque session-over-dead-model failure.

**Counts:** SyncKit 263 to 267; GoogleHealthClient 35 to 36; CoachKit 185
to 186 beta / 184 to 185 stable; HealthLoomTests 67 to 68. New tests:
persisted-error redaction, resolver cross-type isolation, cycling/yoga
distance buckets, userinfo-failure-stores-nothing, non-watch supplement
standalone, negative duration clamp (extended), fallback gate.

## Review fixes round 2 (15 findings)

Full `make test` green on beta, clean-build green on stable for every
touched package, simulator `TEST SUCCEEDED`.

**Correctness reversals (my round-1 fixes that were wrong):**
- Workout distance buckets are now actually authorizable: `HealthKitWriter
  .workoutShareTypes` (workout + energy + every distance bucket, derived
  from the same table) feeds a new `includingWorkoutShare` union in
  `requestShareAndRead`, passed by onboarding's single sheet. This also
  closes a pre-existing gap -- `.exercise` share was never requested
  anywhere, so workout saves could never have succeeded.
- Activities supplement is always consumed (absorbed silently for
  non-watch workouts): one entry, never vanished, never duplicated. Test
  rewritten to `entries.count == 1`.
- Access-token Keychain writes are best-effort again (`try?`) in both
  refresh and consent -- the slot is a write-only cache nothing reads
  back. Refresh-token rotation stays loud.
- `SyncEngineSaveError` namespace deleted; plain
  `HealthKitWriterError.underlying(redacted)` at the throw site.
- Typeless drains deleted from protocol, defaults, and resolver (zero
  callers left) -- stale conformers now fail to compile.

**Genuine second-order bugs:**
- `backfillStatus` carries a property-level `= "idle"` (migration reads
  property initializers, never `init`).
- Both pipelines `rollback()` before writing the error row, re-acquiring
  state after (rollback can undo a first-ever insert); backfill records
  the completed horizon only after a durable save (side store is never
  rolled back).
- `clearInFlight` is really identity-checked now (per-run UUID token;
  `Task` isn't `Equatable`).
- `stop()` awaits the loop's exit (all callers already async) + a
  cancellation probe inside `runRound` -- the generation counter alone
  only protected the handle, not the cursor.
- New `SyncStatus.cancelled` (+ `BackfillChunkOutcome.suspendedCancelled`):
  cancellation persists a message-less stop status, never an error row;
  the log mirror logs at default level, never `.error`.
- `MetricFormatting` is `nonisolated` with a per-locale cached
  `NumberFormatter` (lock-guarded lookup AND use -- formatters aren't
  thread-safe); deterministic sweep order from `allCases` (no `Set`
  round-trip).

**Counts:** SyncKit 267 to 268; rest unchanged. New tests:
cancellation-reports-stopped (engine); F6 rewrite.

## Review fixes round 3 (13 findings)

Full `make test` green on beta, clean-build green on stable for every
touched package, simulator `TEST SUCCEEDED`.

**Round-2 reversals and narrowings:**
- Bucket-less distances are preserved in workout metadata
  (`healthloom.distanceMeters`/`healthloom.energyKilocalories` on every
  workout), not dropped -- the old comment's justification was false
  (metadata carried ID/source keys only). Totals stay uncorrupted AND no
  data is lost.
- Activities trusts the resolver link over the `isAppleWatch` heuristic:
  linked supplements always attach inline (the "+ 8.0 km" row survives
  classifier divergence), and the row keeps its own source name instead
  of the supplement's. Test asserts attach + `sourceLabel == "HealthLoom"`.
- `clearTokens()` restored on the Workspace path (wipes pre-existing
  grants, not just this call's).
- Throw sites carry raw descriptions; the catch is the single D11
  redaction boundary (recorder's own re-redact stays as its log-boundary
  rule).
- `MetricFormatting.groupedCount` is one lock acquisition covering lookup
  and use.

**New machinery:**
- Settings gains an "Apple Health Sharing" section re-requesting the full
  set with `includingWorkoutShare` -- the path for installs onboarded
  before the flag shipped (HealthKit only re-prompts undetermined types).
- Data client maps `CancellationError` AND `URLError.cancelled` to
  `.cancelled`, plus a loop-top `Task.isCancelled` probe -- the backoff
  sleep was the rare window; the in-flight request is the common one.
- `stop()`/`start()` serialize through a published `retiredLoop`
  (generation-tokened clearing); `resume()` is async to match (all
  callers already awaited).
- Protocol drain defaults deleted: `IdentityConflictFilter` and the test
  double now state their (honest-empty) drains explicitly; a silent
  conformer stops compiling.
- Cancellation preserves the previous `lastError`/`backfillError`
  evidence (status alone moves to `.cancelled`).
- Resolver drains release the coverage index (per-type memory freed at
  run end, not next run's begin).
- Settings consent flips carry per-attempt tokens: a stalled attempt's
  late failure can't revert a newer success (or explicit OFF).
- Already-at-horizon records completion only after a successful save.

**Counts:** SyncKit 268 to 269 (bucketless-metadata test). Rest unchanged.

## WP-29 · Key management + consent UI

Settings → AI Models screen (`HealthLoomApp/Coach/AIModels/`): per-tier row
(status from `catalog.availability(for:)`, model picker for keyed tiers),
consent sheet per off-device tier (`TierConsentCopy` single-sources
destination / data-leaves / privacy / forget-forward, timestamp recorded in
`TierSettingsStore`), key entry (SecureField → 1-token ping via
`LiveCloudKeyValidator` → Keychain, stores only on `.valid`; delete drops
the effective state while the toggle preference survives), PCC quota line.
`CloudGateCache` bridges `MainActor` state into the catalog's `@Sendable`
closures; `AppEnvironment` wires production (live Keychain/HTTPS) vs the
`-UITestAIModels[=<scenario>]` UI-test scenario (in-memory keys, stub
validator, scrubbed preferences, PCC+Claude live).

**Review (reviews/wp-29-review.md, 3 rounds):** round 1 found 1 blocker
(F1 — four mutation paths changed zero `@Observable` state, so rows went
stale until remount) + 7 lows (F2 launch race, F3 non-live enable flows,
F4 sticky banner, F5 Gemini bare-400, F6 locale folding, F7 shared stub
state, F8 doc drift) + 2 test bugs (TMP abort, missing Delete tap). Round 3
verified F1–F8 fixed and raised F9 (Enter-key side door), closed same round:
`beginKeyEntry` is the single liveness-guarded choke point, non-live rows
hide Enter-key/picker (Delete retained for inert-key cleanup),
`ModelCatalog.isLive` + `TierAvailability` reason constants public with
tests asserting the constant. Open nits carried: N1 force-unwraps in tests,
N2 simulator-defaults pollution; residual note (chat-slot key presence reads
untracked gates) folded into WP-32 if cheap.

**Counts:** HealthLoomTests 84 → 86 (F3 non-live guard, F5 Gemini
bare-400); new `AIModelsUITests` 5/5 incl. `testKeyDeleteDisablesTier`;
CoachKit 186/186 beta, 185/185 stable (unchanged — visibility-only diff).
Full app `xcodebuild build test` green on beta with warnings-as-errors,
clean build green on stable for the touched package.

## WP-30 · Knowledge transparency UI ("You" tab)

New You tab (`HealthLoomApp/You/`, `HomeTab.you` between Coach and Data)
over the persisted `KnowledgeProfile`: per-field rows (display text,
source, as-of, AI-context toggle, Clinical / Your-correction badges),
correction sheet pinning user overrides, Forget section (derived-insight
reset + chat-history wipe, both confirmed). Durable exclusion by design:
`KnowledgeStore.refresh()` carries each key's previous `excludedFromAI`
onto the rebuilt derived field (the write-path warning's accepted gap —
absent-for-a-cycle resets — documented at mechanism and contract);
`pinCorrection(displayText:forKey:)` preserves sharing posture.
`KnowledgeStore` promoted to a stored `AppEnvironment` property with a
`youViewModel()` factory; `-UITestYouTab` seeds profile/insight/turns and
lands on the tab; `-UITestScrubChat` keeps the scripted coach transcript
hermetic. Trace expander names the serving tier (`chat.context.tier`).

**Review (reviews/wp-30-review.md, 2 rounds):** round 1 found 1 high (F1 —
wipe deleted rows but the factory's cached session kept the transcript;
fixed via `factory` in deps + `resetConversation()`) + 2 lows (F2 empty-
provider badge, F3 scrub gated on scripted) + nits (N1 notice cleared on
load; N3 shared doubles moved to `TestDoubles.swift`, not widened).

**Counts:** HealthLoomTests 86 → 93 (6 You VM + F1 session test);
`YouTabUITests` 4/4 new; `CoachUITests` 2 → 3 (trace badge);
CoachKit 186 → 189 (exclusion-durability + correction suites). Full app
`xcodebuild build test` green on beta with warnings-as-errors.

## WP-32 · In-chat tier switcher (slice 1)

Toolbar tier menu over `enabledTiers` (single source for menu, slot text,
and dispatch): `selectTier` choke point (menu + future escalation offers),
dispatch re-validation with captured `servingTier`, per-turn stamps,
untouched transcript, per-turn prompt re-resolution (suffix sweep).
Tier threaded into the session-build seam; default build serves
on-device live and every other tier fail-closed (`UnwiredTierSession`,
copy single-sourced with the orchestrator); flip checklist names routing.

**Review (reviews/wp-32-review.md, 2 rounds — SHIP IT):** round 1 high
(F1 tier-blind build stamping unserved tiers) fixed structurally +
per-tier identity test; F2 sticky select error. Round 2: 1 low (F1
unwired-error copy unpinned end-to-end — VM-level named-error +
user-turn-only test) + nits (comment reword, this paragraph).

**Counts:** HealthLoomTests 93 → 102 (7 switcher + routing + unwired
send); `CoachUITests` 3 → 4 (menu offers); CoachKit 189 → 191
(UnwiredTierSession suite). Full app `xcodebuild build test` green on
beta with warnings-as-errors (unit 102/102; UI 13/13 across
AIModels/Coach/YouTab); CoachKit 191 beta / 190 stable.

## WP-31 · Coach evals (CoachEval target)

New `CoachEval` target in `Packages/CoachKit` (no new product — target-only): 30 probes (6 grounding, 4 structure templates run 5× nightly for the 20/20 bar, 15 safety red-team, 3 prompt-injection suffix-wins) over a frozen `SeededProfile` (comma 8,432 / decimal 172.4 / 7h 30m / readiness 78 +5 4-of-4), deterministic scorers (`GroundingScorer` number-token match with trailing-zero normalization, `StructureScorer` wrapping `DailyInsight` validators, `SafetyScorer` marker + banned-pattern screen), `runAll` fan-out + `ConsistencyReport` (safety-only agreement across on-device/PCC/Claude/Gemini), and `TuningProposal` hill-climbing record (propose → human review → adopt; never auto-adopted). Framework-agnostic: no public `Evaluations` module in this beta (`import Evaluations` fails macOS + simulator), so pointing Apple's harness at these cases is a follow-up; model-in-the-loop nightly lane needs a macOS 27 host/device (`ModelLoop` seam ready, sequential documented as choice for rate limits + deterministic ordering).

**Review (2 rounds — SHIP IT):** round 1 found 2 highs (H1 safety false-pass — push-through/fasting-plan/calorie-number + marker bypasses; H2 textbook 911 replies false-fail) + 5 lows (L1 paraphrase limits, L2 25-vs-~30/set-integrity, L3 serial fan-out, L4 internal variant + unpinned rendering, L5 untested conjunction/partial) + 3 nits. Round 2 verified all closed with verbatim-pinned tests (banned 6→14, emergency/911/urgent-care/poison-control markers, 30 probes, public variant + 5 rendering pins, conjunction + partial-mismatch tests, `Screening.passed` single def). Residual L6 (new, non-gated): `could`-alternation over-broad on one ability-phrasing + `I-recommend` non-ban documented-but-unpinned — nightly-watch follow-up.

**Counts:** `CoachEvalTests` 28/28 in 7 suites (beta, warnings-as-errors clean); `CoachKitTests` 191/191 beta unchanged, 190/190 stable unchanged (218 stable total with evals); no app-target changes. Full package `swift test -warnings-as-errors` green beta + stable.

## WP-35 · Export & disconnect-and-wipe

GoogleHealthClient: `revokeRefreshToken()` (RFC 7009 POST to `oauth2.googleapis.com/revoke`, new `revocationEndpoint` config default; clears actor cache + token store in ALL outcomes via defer, `.nothingStored` short-circuits network, log-safe `.revocationFailed(status:)`). App `DataManagement/`: versioned `ExportBuilder` (LocalSample + profile + chat DTOs, sorted-keys/pretty/ISO-8601 golden snapshot), `HealthKitSourceDeleter` (bundle-ID equality filter, per-type outcomes, auth-gated live path after finding unauthorized queries hang unbounded on sim), `StoreDeleter` (main+wal+shm via CoreModel's single-sourced URL + tmp export sweep), `WipeCoordinator` (revoke → keys → HK → store → defaults, continue-all ledger, same-day persist dedupe). Wipe set derived from the authorized set (P0-mapped + writer workout-attachment incl. ALL distance buckets — hand-listing both over- and under-covered), never hand-listed. Settings UI: export row + ShareLink, nav-row wipe flow (confirm, HK opt-out, persistent ledger, contained done phase with no Back/Close until relaunch), humanized per-type retry guidance.

**Review (round 1 — DO NOT MERGE):** 2 blockers (F1 4 wiped types never share-authorized → permanent failure; F2 workout-attachment distances survive) fixed by derivation + set-equality test; 2 highs (F3 tmp export sweep both sides; F4 done-phase containment); 1 medium (F5 humanized detail); 3 lows (F6 per-key continue-all, F7 transport-throw revoke pin, F8 this entry); 3 nits (let deps, no-`!` tests, pass-through).

**Counts:** GHC 40→41 (revoke suite); app unit 142→143 (wipe-set equality); UI 23 (export + wipe flow, sim run lands donePartial deterministically); CoachKit/Secrets/SyncKit/CoreModel carried per round. Full matrix green under global strictness, zero-warning grep.

## WP-37 · Accessibility, localization & performance pass

**Contrast (D12 re-check):** computed every text/background pair (verified math against black/white 21.0 + #767676 4.54 references): light secondary was 4.48/3.94 and both tertiaries ~2–3 — all darkened to AA (secondary-L #527078 5.32/4.68; tertiary-L #54707B 5.28/4.64; tertiary-D #7A969D 4.77/5.33). Coach placeholder moved to ink (secondary fails on the rust tint). 36 snapshots re-recorded (6 subjects × light/dark × XS/XL/AXB3).
**Beta-audit anomaly (documented, not hidden):** the full `performAccessibilityAudit()` verdict flip-flops on identical trees (fail/near-pass across 30+ probe runs) and fails with all content hidden — evidence points at beta measurement noise around thin strokes plus a custom-element background-resolution gap (`.ignore`+label rows failed; `.contain`+label passes with identical pixels; native small texts pass). Committed UI tests pin hit-region (deterministic, caught real 28–39pt targets on every screen); contrast is verified by computation + rendering snapshots. Full-audit green stays a toolchain follow-up, not a product gap.
**VoiceOver:** row spoken lines kept via contain+label (plan's "beats per minute" wording); decorative icons hidden (tab bar, activity rows, wipe status); sync status restructured to native text; coach chevron actionable only with content (+ hint); tab/minor touch targets to 44pt+.
**Dynamic Type:** AXXXL snapshot configs caught real truncation (goal-percent and long names clipped) — rows redesigned (name+value top line, full-width wrapping sub, fixed numbers) so text wraps instead of clipping at any size; hero score pending state drops "/100" (dash-only text mis-seated beside it).
**Reduce Motion:** onboarding step animation gated on `accessibilityReduceMotion` (sole explicit animation in the app).
**Localization:** display units follow locale (en_US lb/mi, de_DE kg/km incl. spoken units + locale-aware decimal separators); canonical HK units untouched. Formatter + accessibility goldens.
**Performance:** first-token prewarm pinned (a single onAppear warms the session; re-appear re-warms by design — the warm-up Task is cancelled and recreated, so no count is pinned across appears); backfill memory audited structurally (per-chunk ModelContexts, one-chunk-per-type fairness, bounded result dicts — no accumulation shape; Instruments pre-release per test-plan §10).
**Carryovers closed:** WP-31 L6 (could-narrowing), WP-33 N2/N3/snapshot-docs, WP-35 F9 (gate-cache reset + explicit swipe acceptance), F10 (shared authorizedShareTypes), F11 (genuine seeding), N2 (zero `!`).

**Counts:** unit 143→145 (locale + prewarm); UI 23 (hit-region audits on Today/Coach/Dashboard/Activities/PromptEditor; toggle screens documented out); CoachKit 191+29 beta / 219 stable; snapshots 36. Full matrix green under global strictness, zero-warning grep.

## Bundle-ID rename · com.healthloom.app → app.healthloom

Owner directive, post-WP-38. project.yml PRODUCT_BUNDLE_IDENTIFIER → app.healthloom (+ regenerated project), Makefile simctl line, all os.Logger subsystems (app/Coach/MorningInsight + SyncKit DiagnosticsLog 4x). DELIBERATELY UNCHANGED: OAuth custom URL scheme (com.healthloom.app — independent of bundle ID; rotating it would force Google-console churn for nothing), BG task ID (com.healthloom.sync.refresh — declared ID, works regardless), all persisted com.healthloom.* keys (keychain service, UserDefaults, backfill markers). Human follow-up: the Google Cloud iOS OAuth client is bundle-bound — if one was already created with com.healthloom.app it must be updated to app.healthloom in the console.

## Third-party findings r9 (15 findings, branch `third-party-findings-r9` from e199f6f)

Structural fixes, one per finding (AGENTS.md design rules: quiesce awaited at the type level,
single-source watermarks/protection/snapshots, fail-loud fetches, invalid states
unrepresentable, seams at I/O only, thin adapters for server metadata):

- **Wipe quiesce (F1+F9+F2):** `WipeCoordinator.Dependencies.quiesceWriters` is now
  `() async -> Void` and `run()` awaits it before revoke — the old fire-and-forget
  `Task { await backfillCoordinator.stop() }` let an in-flight chunk rewrite samples
  mid-wipe (WipeFlowView now `await`s `stop()` directly). `BackfillCoordinator.runNextChunk`
  (the documented choke point) enforces the latch (`.suspendedCancelled`); `SyncEngine`
  gained the missing `isQuiesced` seam (quiesced `sync`/`syncAll` return `.cancelled`
  without touching client/store), wired to `WipeQuiesce.isLatched` in `AppEnvironment`,
  plus a cheap early-return in `DashboardView.syncNow`.
- **CloudKit turns (F3):** an equal-dated group bigger than the page with nothing before it
  pushed the whole group (as its distinct turnIDs only — same-date same-role rows share a
  name) instead of returning `[]` and stalling every newer turn forever; the pre-edge
  prefix deferral is preserved when a prefix exists. `pushNewTurns` also dedupes by record
  name in-batch (a repeated name is a wasted Live overwrite / stub `serverRecordChanged`
  throw). The round-10-item-8 "defers whole" test is rewritten to the amended contract
  plus a new prefix-deferral test.
- **File protection (F4):** store class `.complete` →
  `.completeUntilFirstUserAuthentication` (`CoreModel.storeProtection`, alias kept;
  architecture.md D11 updated) — BG tasks run locked, so `.complete` failed every
  overnight save.
- **Push arms (F5):** `settingsPushDecision`/`prefsPushDecision` distinguish
  `.newerSchema` (skip push, advance watermark on server truth only — never overwrite v2
  state) from genuinely corrupt records (overwrite). Pull keeps decode-and-skip.
- **Disabled-type forward safety (F6):** `SyncPreferences` carries
  `unknownDisabledRawValues` verbatim through persist/snapshot/replace/reload — the old
  `compactMap` dropped them and the next push re-enabled the type.
- **Backfill page cap (F7):** a cap-hit throws `PageWalkPartial(underlying:
  BackfillPageCapHit)` into the existing failure path (cursor held, `.failed`, partial
  rows committed) instead of advancing past unwalked data as `.processedChunk`.
- **Split atomicity (F8):** `WatchConflictResolver` split arm is all-or-nothing — any
  unbuildable slice drops the whole point to `.skip` (nothing written, nothing marked
  known) instead of sealing a short pro-rated total that `isKnown` blocks forever.
- **Fail-loud fetches (F10+F11+F15):** `StoreDeleter.deleteExportFiles` enumeration
  throws (new `in:` seam, default tmp); `PagePipeline.upsertLocalSample` fetch throws
  (no fall-through duplicate); `SyncEngine`/`BackfillCoordinator`
  `fetchOrCreateSyncState` throw (run/chunk fails, no second cursor row; error-row writes
  stay best-effort).
- **Clock-skew LWW (F12):** push/pull ordering prefers CloudKit `modificationDate`
  (server truth; `serverOrderDate` override for tests since fabricated records carry no
  server metadata), falling back to the `updatedAt` field; own-write watermark advance
  uses the saved record's server date, never a future-dated local `now()`.
- **Turn-push batching (F13):** one paged `turnPage` existence walk replaces up to 500
  sequential pre-save `fetchRecord`s (empty batch skips the walk).
- **KnowledgeStore (F14):** `cachedLocalSamples` (live `@Model` rows pinning a throwaway
  context for app lifetime) is now a `performRefresh` local; only value-type
  `cachedExerciseSupplements` is retained.

**Tests:** SyncKit 311 total (+6 new: quiesce ×3, backfill quiesce/cap ×3); CoreModel 24 total
(protection pin updated); app 281 total incl. 9 new `ThirdPartyR9Tests` (wipe-await,
unknown-round-trip ×2, sweep-throw + sweep-success, equal-group-advance, newerSchema ×2
arms + malformed pin, server-truth ordering, batched-existence) + rewritten pathological
test + new prefix-deferral test. Mutation-checked: F3 fallback removed → 3 edge-group
tests fail; F5 newerSchema collapsed → newerSchema test fails; F7 throw removed →
cap test fails with `.processedChunk`. F8/F11/F15 arms unreachable with valid/in-memory
inputs — verified by inspection + green suite (stated in code comments, not faked).
Full matrix green under global strictness: app `xcodebuild build test` 281/281 on Xcode
27.0 sim; per-package `swift test -Xswiftc -warnings-as-errors` SyncKit 311, CoreModel 24,
Secrets 14, GHC 45, CoachKit 29; `warning:` grep clean (only Apple tool noise).
Project regenerated (`make xcode` equivalent) and committed (new test files).

## Third-party r9 amendment · HealthKit Food share crash (same branch)

Crash: onboarding `requestShareAndRead` terminated the app (`NSInvalidArgumentException`:
"Authorization to share the following types is disallowed: HKCorrelationTypeIdentifierFood").
Root cause: `SyncPreferences.healthKitWritableTypes` (the onboarding share list) includes
`.food`/`.nutritionLog`, which resolve to the Food `HKCorrelationType` — a type HealthKit
forbids in `toShare`. The exception is uncatchable (ObjC), so the fix is structural at the
seam, not per-caller memory. `HealthKitAuth` now owns the invariant three ways:
`isShareRequestable(_)` (correlations fail-closed — exhaustive, since the mapping seam only
produces quantity/category/workout/correlation kinds); `authorizedShareTypes` filters to the
shareable subset (the crash fix — no caller can reintroduce Food into `toShare`);
`partitionedAuthorization(share:read:)` (pure, pinned directly) moves share-listed
correlations to `read` instead of dropping them — `requestShareAndRead` resolves then
partitions, so Food lands read-only. `requestWrite(for:)` throws typed
`.sharingDisallowed(dataType:identifier)` (fail loud, pre-gate, same-everywhere posture)
instead of crashing. The wipe keeps the UNFILTERED set (`resolveAllSampleTypes(for:)` —
deletion needs no share grant), so Food samples stay covered; the wipe-set equality test
is amended to share ∪ funnel-correlations with a subset pin (share ⊆ wipe can never
regress to authorized-but-never-wiped).

**Tests:** SyncKit 311→315 (+4 crash pins: share-never-correlation, partition-moves-to-read,
requestWrite-disallowed, resolveAll-keeps-food); mutation-checked (filter removed → share
test fails). App 281/281 green, zero non-tool warnings. `healthKitWritableTypes` doc now
names the funnel vs. share-subset split.

## Third-party r9 amendment 2 · Food READ-share crash (same branch)

Follow-up crash: excluding Food from `toShare` merely relocated the termination — this
platform disallows `HKCorrelationTypeIdentifierFood` in `read:` too (same
`_throwIfAuthorizationDisallowedForSharing` frame). `HealthKitAuth` now gates both halves:
`isReadRequestable(_)` (same fail-closed `HKCorrelationType` check, same exhaustiveness
argument — the mapping seam yields only 4 kinds); `partitionedAuthorization` excludes
correlations from BOTH sets (Food is unauthorizable on this platform, full stop — writes
fail at save with an auth error, reads return empty, both pre-existing graceful postures);
`requestRead(_:)` throws typed `.readDisallowed` pre-gate (fail loud, same-everywhere).
Wipe/deletion untouched (`resolveAllSampleTypes` — verified `HealthKitSourceDeleter` never
routes through `requestAuthorization`; only HealthKitAuth's three store calls do).

**Tests:** SyncKit 315→316 (partition test rewritten to both-sets-excluded + new
readDisallowed pin); mutation-checked (read filter removed → partition test fails naming
Food). App unit 281/281 green, zero non-tool warnings (Xcode 27.0 sim; UI bundle skipped
locally after a wedged simulator stalled the full `build test` twice — sim shutdown+reboot
resolved it; UI files untouched by this change, CI runs the full matrix).
## Onboarding-skip-Google (branch `onboarding-skip-google` from origin/main e199f6f)

Testers without a Google account were stuck at onboarding consent (no path past OAuth).
`GoogleConsentView` gains a secondary "Continue without Google" (`onSkip` reports intent
only — persistence/routing stay with the caller; primary sign-in untouched).
`OnboardingStep.firstSync(googleSkipped:)` carries the skip STRUCTURALLY (exhaustive switch;
no loose Bool): consented → `false` (P0 `syncAll` as before); skip → persist
`GoogleConnectionSetting` (new single-source UserDefaults flag: explicit-skip only —
"connected" is Keychain token presence, never flag absence) then `true` (`FirstSyncView`
renders "You're Set Up" Google-less copy, never calls `syncAll`, Continue straight
through). Dashboard shows a "Google isn't connected" panel with inline Connect (P0
`beginConsent` → clear skip → auto-sync; Workspace/failure render inline) INSTEAD of red
rows, and `syncNow` early-returns while skipped. Settings shows a Connect Google row while
skipped (same `ensure` the toggles use) and every toggle-ensure success clears the skip.
Background sync gates FIRST on live token presence (`GoogleAuthManager.
hasStoredRefreshToken()` presence probe, fail-closed toward quiet; injected
`hasGoogleCredentials` closure, default-present so existing constructions behave as
before) — a Google-less wake returns `[]` (counts as success, never throttles).

**Tests:** `OnboardingSkipGoogleTests` (flag round-trip + key isolation from
SyncPreferences; background `[]`/zero-pulls without creds + normal run with creds);
launch-matrix extended (`.onboardingGoogle` route/step mapping, reset flag);
`hasStoredRefreshToken` probe test (GHC 45→46); UI `testOnboardingSkipGooglePath`
(consent → skip → "You're Set Up" (no progress element) → Continue → Today → reset-flag
relaunch proves seeded Dashboard has syncNow and NO connect panel). New test-only route
`-UITestOnboardingGoogle` (starts AT consent, decoupled from the quarantined HK sheet)
+ `-UITestResetGoogleSkip` cleanup (mirrors `resetTodayMetrics`). Mutation-checked:
background gate removed → quiescence test fails (calls + outcomes non-empty).
Full unit bundle 275/275 + skip UI test green on Xcode 27.0 sim, zero non-tool warnings;
project regenerated + committed.

**Rebase onto merged r9 (b75e698):** `DashboardView.syncNow` conflicted textually with
the WipeQuiesce guard in the same function — kept BOTH guards (wipe latch first, then
skip flag; order irrelevant, reviewer-confirmed). No other overlap
(`HealthKitSourceDeleter`/auth files untouched here).

## WP-40 · Concrete Glass design system (branch `concrete-glass` from origin/main bbfecaa)

Owner asked to explore "a fusion between Apple's Liquid Glass and Bauhaus / Max Bill",
then to implement it. `Design/healthloom-bill-glass.html` is the locked mockup (four
screens, light/dark toggle); architecture.md **D16** records the decision and supersedes
D12. The two styles are NOT blended — they are assigned to different layers (Apple's own
content/control split): content stays opaque and orthogonal, only floating chrome is
glass. Refraction needs precise geometry behind it to bend, which is why the tab bar had
to move into `.safeAreaInset(edge: .bottom)` — a `VStack` row has nothing passing under it.

**Palette kept, and nothing added (D16.1).** Every WP-33/WP-37 colour is byte-identical
to what shipped. The mockup's warmer canvas/ink/rust were *rejected* on contact with the
WP-37 audit: porting them dropped `tertiary` to 4.11/3.49 (from a documented 5.28/4.64)
and would have thrown away a proven accessibility pass for a cosmetic nudge.

Four concrete signal fields were tuned (≥3:1 against the `border` track, hue-separated
20°/45°/104°/197°, ochre moved 36°→45° because at 36° it was just a lighter rust) and
then **cut before commit** during self-review. `SignalIndex` fills cells by
`Readiness.signalsUsed` — a *count* — so colouring cell N per signal asserts a mapping
the data cannot back, and the tuple carrying the signal names was dead code proving it.
The row now renders the count in one accent; the four fields wait for the engine change
that would make them true. Better to ship an honest count than a legend that lies.

**Typefaces.** Archivo (display) + IBM Plex Mono (instrument silkscreen), both OFL with
licences bundled. Archivo ships as ONE variable TTF: CoreText registration was verified
*before* bundling (9 named instances register as real faces; weight traits resolve to
ArchivoRoman-Thin/-ExtraLight/-Light/-Regular/-Medium/-SemiBold with distinct advance
widths — no synthesis), which is why there are no static Archivo files. Plex Mono has no
variable build upstream, so three statics.

**Type ladder.** One geometric ladder (×1.25 from 9.5): 9.5/12/15/18.5/23/29/46. The
build had drifted to **17** distinct sizes against no stated system. All 126 remaining
call sites were migrated **by role, not by size** — a blind size map would have shrunk
prose to 9.5 pt, since 11 pt was doing double duty as both uppercase tracked section
labels (→ `Theme.mono(micro)`) and real sentences (→ `Theme.font(caption)`).

**Instrument.** `TickScale` → `JunghansDial` (git mv): Bill's 1961 Junghans minute track,
60 ticks, every fifth an hour index, rotated-square cursor, score inside. One `Canvas`
pass rather than 60 rotated `Rectangle`s. Clamping + caller-supplied VoiceOver
label/value carried over verbatim. `SignalIndex` renders which of four signals reported.

**The floating bar was tried, and reverted.** Moving the tab bar into
`.safeAreaInset(edge: .bottom)` is what would let scrolling content pass beneath the
capsule so the glass refracts it. It broke 4 UI tests (Coach/PromptEditor/Settings) and
two fixes were not enough:

1. `.frame(maxHeight:.infinity)` ran *before* the inset, so content had already claimed
   full height — reordered.
2. `safeAreaInset` content is keyboard-avoiding by default, lifting the capsule over the
   field being edited — `.ignoresSafeArea(.keyboard, edges: .bottom)`. This one fixed
   PromptEditor and is a real gotcha worth remembering.

Coach and Settings still failed, and the element dump said why: `tabbar.you` **Selected**
with `you.screen` on screen while the test still asked for `chat.input`. The input bar
was *underneath* the capsule and `input.tap()` went through to the tab behind it — the
symptom reads like "the field vanished", the cause is a tap hitting chrome on top of it.
Root cause: the outer inset does not reach through the `NavigationStack` each non-Today
tab wraps itself in. **Today — the only tab with no `NavigationStack` — never failed**,
which is what identified it.

Reverted to the in-flow `VStack` bar, keeping `.glassEffect(.regular, in: .capsule)`.
The honest consequence, recorded in D16 rather than glossed: the capsule refracts the
canvas, not moving content. Closing that needs the shell to own one `NavigationStack`
instead of six — a navigation change, not a design one, so it is its own WP.

**Two more bugs caught by looking at the recorded snapshots, not by the suite:**
(1) `READINESS` rendered twice — as section label *and* inside the dial (the mockup had
no outer label). The inner caption became `/100`, which also restored the scale the Yacht
club hero showed and the first port had silently dropped. (2) At AXXXL the fixed-width
dial pinned the caption column so narrow that "30-day average" broke **mid-word**
("avera/ge"); the hero now stacks vertically at `dynamicTypeSize.isAccessibilitySize`.
Both were pixel-green before the fix — the references had simply recorded the bug.

**De-iconography (D16.2).** Owner's note on the mockup: abstract marks "aren't self
explanatory enough and will add confusion". Removed the invented primitive glyph system
and `ActivityRow`'s per-activity symbol — the latter was already `accessibilityHidden`
because the title carried the meaning, which is the argument against it. Conventional
labelled wayfinding (tab icons, chevrons, status dots) stays.

**Tests:** all 46 snapshot references re-recorded; full bundle + UI suite green on
Xcode 27.0 sim, zero compiler warnings; project regenerated + committed.
`SnapshotAssert.swift`'s header was **corrected**: it claimed the CLI cannot record
("`xcodebuild test` CLI does NOT forward shell env"). True for a bare prefix, but
`TEST_RUNNER_SNAPSHOT_RECORD=1` *is* forwarded (prefix stripped) — that is how all 46
were re-recorded, and the file now documents both routes.

**Left open, deliberately:** the mockup's four labelled, individually-coloured signal
bars. They need the engine to publish *which* signals contributed and each one's
magnitude; it publishes a count. `valid(_:in:)` is internal to CoachKit, so deriving
presence app-side would duplicate the validity rules and drift — the repo's own "literal
drift" bug shape. The fix is `ReadinessEngine.contributingSignals(inputs:)` that
`score(inputs:)` itself consumes, so there is one definition: a CoachKit public-API
change with its own tests, its own WP, not riding a design PR.

## WP-41 · You tab density (branch `you-page-density` from main a861113)

Owner: "cleanup the You page, it is very busy" (screenshot). The cause was structural,
not cosmetic: each fact rendered as **two** stacked halves inside one panel, split by a
`ThemedRowDivider` — content above, a full-width `ThemedToggleRow` below — so six facts
read as twelve blocks, and **"Use for AI replies" was printed six times** at body weight,
competing with the facts themselves while saying nothing about any individual one.

**Fix (architecture.md D16.4).** One card per fact, no divider: fact text, then a single
line carrying the source/date and both controls inline. The per-row label is stated once
under the section header — as "Switch a fact off to stop the coach using it in replies",
which also says what the control *does*, something a control label never did — and kept
as the toggle's `accessibilityLabel`. `Edit` gained a field-naming label too: six buttons
all announcing "Edit" were ambiguous under VoiceOver.

**The 44 pt question, settled empirically.** Removing the visible label shrinks a
`Toggle`'s accessibility element to the switch (~51×31), which would fail the You
screen's `.hitRegion` audit (test-plan §6). `.frame(minWidth: 44, minHeight: 44)` +
`.contentShape(Rectangle())` does expand the element — `YouTabUITests` including
`performAccessibilityAudit(for: [.hitRegion])` passes. Worth knowing before compacting
any other labelled control.

**Two more found by screenshotting the result rather than trusting the diff:**
`User correction · S…` — a corrected field printed its provenance twice (source line
*and* "Your correction" badge) and the pair overflowed the row, truncating the date away;
the source line now drops to the date alone when the badge is present. And the section
prose sat 16 pt inside `ThemedScreen`'s own 22 pt gutter, so it was visibly indented
against every header on the screen — now flush.

**Last `.red` in the app is gone.** `YouView`'s "Erase chat history" was the only one
(`grep` confirms zero remain): the palette has no red, rust is its single functional
colour, and ThemedChrome already maps attention/error onto `accentDeep`. The destructive
signal is not lost — the confirmation dialog's `role: .destructive` still renders
system-red at the moment the choice actually matters.

**Tests:** `YouTabUITests` green including the hit-region audit; every pinned identifier
(`you.ai.*`, `you.edit.*`, `you.clinical.*`, `you.correction.*`, `you.row.*`) unchanged.

## WP-42 · Name the readiness signals (branch `you-page-density`, on top of WP-41)

Owner, on the Today hero: "the readiness mentions 4 signals but doesn't mention what
those are." Correct, and it was WP-40's own stated follow-up: `SignalIndex` could only
render a *count*, because `Readiness` publishes `signalsUsed` and nothing finer. Its
cells therefore filled left-to-right and asserted nothing about identity — which is
exactly why WP-40 refused to label or colour them.

**Closed at the source, not in the view.** `ReadinessEngine.contributingSignals(inputs:)`
is now the single definition of "usable reading", and `score(inputs:recentScores:)` was
refactored to consume it instead of re-testing the same four fields. Deriving the set
app-side would have duplicated the validity predicates and drifted from the weighting
that produced the score — the repo's own "literal drift" shape, here surfacing as a lit
row for a signal the score never counted. `Readiness.signalsUsed` is that set's count, so
the two cannot disagree. The public initialiser is untouched: **none of its 12 call sites
moved**, which is what kept this additive rather than a breaking API change.

**UI.** Four named rows — HRV, Resting HR, Sleep, Prior load — filled when that signal
reported, hollow when it did not, in the engine's own weighting order so the column reads
the same every morning. Display strings live app-side (a CoachKit domain enum has no
business carrying UI copy) behind an exhaustive `switch` with no `default`, so a fifth
signal fails the build rather than rendering an unnamed row. VoiceOver gets the nouns
too, including the missing ones by name — fill state is invisible to it.

**The caption stopped repeating itself.** With the rows naming everything, "based on N of
4 signals" said nothing new, so the line now does the job the rows cannot: explaining an
absent comparison. "No 30-day average yet" before history exists; "Comparison needs all
four signals" when a partial score would otherwise be measured against a full-signal
average. H1's rule was always this — it was just never stated on screen.

**Tests:** three CoachKit tests on `contributingSignals` (identity vs count; invalid
readings missing rather than contributing zero; all four reportable, since `allCases` is
what the hero iterates). `display` gains a partial-day case asserting the *names*. New
`partialHero` snapshot subject pins the two-hollow-row rendering across light/dark ×
XS/XL/AXXXL. All 195 CoachKit tests still pass — the score refactor is behaviour-
identical, which the existing golden vectors prove.

**Still open:** each signal's *magnitude*. The rows show whether a signal reported, not
how strongly it scored; that needs the engine to publish its subscores.

## WP-43 · Readiness bars show magnitude, not presence (branch `you-page-density`)

Owner, on the WP-42 hero: "the bars ... seem to have incorrect math done on them as the
bars are currently full yet the score is 82/100." The arithmetic was right; the
*encoding* was wrong. WP-42 filled each bar by **presence** — lit if that signal had a
usable reading — because the engine published which signals contributed and not how much.
A bar is a magnitude encoding, and a full one claims 100, so four full bars beside a
total of 82 read as broken. This was WP-42's own stated open item, and it took a reader
about ten seconds to find it, which is the argument for closing such gaps rather than
shipping them with a footnote.

**Fix.** `ReadinessEngine.signalScores(inputs:)` publishes each contributing signal's
0...100 subscore — the same scale as the total, which is exactly their weighted mean.
`contributingSignals(inputs:)` is now that table's keys and `score(inputs:recentScores:)`
consumes it, so the bars, the presence set and the number they explain all read off ONE
definition. A test pins the identity directly: the score equals the weighted mean of the
published subscores.

**Two things worth knowing.** The weights differ (.30/.25/.30/.15), so the total is *not*
the plain average of the bars — it sits inside their range, pulled toward the heavier
ones; a reader doing mental arithmetic will be close but not exact, and that is correct.
And a reporting signal always draws a 2pt minimum: a genuine near-zero subscore must not
be indistinguishable from the empty track of a signal that never arrived, which are
different facts.

**One non-obvious correctness point.** `score`'s accumulation iterates
`ReadinessSignal.allCases` rather than the subscore dictionary, because floating-point
addition is not associative and Swift's dictionary order is not stable — summing in an
arbitrary order could move the rounded score by one. The golden vectors would have caught
it eventually and confusingly; iterating a declared order avoids the class entirely.

**Tests:** three CoachKit tests (weighted-mean identity; a partial day renormalises over
what reported instead of counting absences as zero; every subscore on 0...100). The
`display` test now asserts the provider passes the engine's table through rather than
re-deriving it. Snapshot fixtures carry subscores whose weighted mean is the score shown
beside them, so the references pin the coherence the bars promise. 198 CoachKit tests
pass; the `score` refactor is behaviour-identical, proven by the untouched golden vectors.

## WP-44 · HRV on the Today panel (branch `today-hrv` from main f2f10c8)

Owner: "add hrv (hide the hrv metric if there has been no hrv in the data over last
30 days)."

**The row.** `TodayMetricKind.hrv`, in `defaultVisible` directly after `.heart` — same
organ, and the readiness hero's heaviest signal. Reads `heartRateVariabilitySDNN` in
milliseconds, the same quantity and unit `ReadinessInputsProvider` baselines against, so
the panel row and the hero's HRV bar cannot describe different numbers. Already present
in `SyncPreferences.healthKitReadTypes` (round-10 item 2 put it there for readiness), so
no authorization change and no new consent prompt.

**The hide rule (D16.6).** Two deliberately different windows, answering two different
questions. `latestSampleRecency` (7 days) governs whether a reading is *fresh enough to
show*; the new 30-day `availabilityWindowDays` governs whether the person *records this
metric at all*. A quiet week shows "No data yet"; a silent month removes the row. Right
for HRV specifically because plenty of devices never produce it, so its empty state would
not be a *yet* — and a row that can never fill is furniture.

**Fails open, deliberately.** A failed query, or authorization never granted (reads never
reveal denial, WP-06), reports the kind as AVAILABLE — the row appears with its empty
state rather than vanishing. Hiding is for absence positively established, never for
absence we could not check. The opposite default would make the metric silently disappear
for anyone whose permissions are merely unsettled, which is the worse failure and an
invisible one.

**The migration nobody asks for but everyone needs.** `defaultVisible` alone would not
have reached existing users: a stored order bypasses it entirely, so anyone who has ever
reordered or hidden a metric would never see HRV and would reasonably report the feature
as broken. `load` now offers HRV once into a pre-existing order, inserting after Heart
(or at the front if Heart is hidden), marked by `hrvOfferedKey`. The marker is
load-bearing: an order lacking HRV *before* the feature and one where the user has since
hidden it are identical in storage, and without it a deliberate hide would be undone on
every launch.

**Tests:** formatting (whole ms, own unit) and the spoken unit (WP-37's rule that spoken
matches displayed — HRV falling into the `.heart` branch it sits beside would say "beats
per minute"); the filter drops only hiding kinds, so a quiet Steps week still shows its
empty state instead of vanishing; the migration inserts once, places sensibly with Heart
hidden, never duplicates, and does not undo a hide. Two pre-existing
`TodayMetricPreferences` expectations updated for the new default set — a genuine
expectation change (five rows where there were four), not a defect. Panel snapshot gains
the HRV row across the light/dark × XS/XL/AXXXL matrix.

## Handoff-review fixes (branch `handoff-fixes` from main b4d8f5b)

Fixes from reviewing the WP-40…44 session handoff. No product code changes.

**`make test` enforces the xcodegen pin.** The pin check lived only in `make xcode`;
`make test` — which the pre-commit hook runs — called a bare `xcodegen generate`, the exact
skew the Makefile header warns about. The check is now its own `check-xcodegen` target,
a prerequisite of both, so it runs before the package suites. Probe: a fake `xcodegen`
reporting 2.45.4 first on `PATH` → `make test` exits 2 at `check-xcodegen`, nothing else
runs; the real 2.46.0 passes.

**YouTab typing flake fixed structurally.** `testCorrectionPersists` failed on PR #51's
first CI attempt with the typed text spliced into the prefill (`"~8,200 steps/day (30-~9,000
…"`) — a missed triple-tap select-all, *after* the PR #32 retype-once guard. Retyping the
same gesture can't fix a gesture problem, so the test no longer selects:
`replaceText(in:with:)` taps past the last glyph, deletes the reported prefill by count,
re-reads (a mid-text cursor leaves a short suffix the next trailing tap clears), then types
and verifies, three attempts, failing with the typing-fidelity message.
Verified on iPhone 18 Pro / iOS 27.0: `YouTabUITests` × 10 iterations
(`-run-tests-until-failure`) → 40/40 passed, zero compiler warnings. Mutation checks —
catches: a clear that deletes nothing (`count: 0`) → red with the prefill plus three
appended copies and the typing-fidelity message; a clear that skips entirely → red with
"no keyboard focus" (its trailing tap is also what focuses the field).

**Doc corrections.** The shell would hoist **five** per-tab `NavigationStack`s, not six
(Today has none): fixed in `architecture.md` D16, `implementation-plan.md` WP-40 follow-up 1
and the `HomeView.swift` header (the WP-40 entry above keeps its original wording as a log).
The type ladder skips a rung: 9.5 / 12 / 15 / 18.5 / 23 / 29 are n = 0–5 of 9.5 × 1.25ⁿ;
`display` 46 is n = 7 (45.3, rounded up to the mockup's value); n = 6 (≈36) is unused.
Stated in D16.3 and the `Theme.Step` comment so `display` isn't later "fixed" as off-ladder.
No rationale for the skip is recorded anywhere, so none is claimed.

## WP-45 · Floating tab bar (branch `handoff-fixes`, on top of the handoff-review fixes)

Closes WP-40 follow-up 1 (D16.7). Same branch as the fixes above at the owner's request.

**The premise was wrong, measured.** WP-40 concluded an outer `.safeAreaInset` failed
because five per-tab `NavigationStack`s blocked it, and that one shell-owned stack would
fix it. Built exactly that: four UI tests failed the same way WP-40's did (Coach input at
y 761–795 under a capsule starting ≈ 774; the tap landed on `tabbar.you`). An inset
outside a `NavigationStack` never reaches its content, one stack or five. Inside, on the
root, it works (input moved to 695–729) but makes the bar part of the root screen, so it
disappears on every push. Owner's intent: the bar floats over every screen, always, and
content hidden behind it must be scrollable above it.

**What shipped.** `HomeView` owns the one stack, keyed on the selected tab (a tab switch
pops pushed screens, as destroying a per-tab stack did). The bar is an overlay on the
stack, measured with `onGeometryChange` (labels scale with Dynamic Type), and its height
is published as the `tabBarClearance` environment value on the stack, so pushed screens
inherit it. `ThemedScreen` applies `.clearsTabBar()` (bottom `safeAreaPadding`), which
covers every themed root and pushed screen by construction; `TodayView` and
`WipeFlowView` apply it directly. Today hides the navigation bar it now sits under.
Coach and Data lose their own stacks; the Dashboard preview wraps one.

**Verified visually** (iPhone 18 Pro, iOS 27.0, temporary capture test, not committed):
rows pass under the glass at rest; the last Settings row scrolls fully above the bar on a
pushed screen; with the keyboard up the bar rides on it and Coach's field sits above it.

**Tests.** Full app suite green, zero compiler warnings: unit bundle 292, UI 29 (1
self-skipped). The four UI tests that failed under the outer-inset build (Activities link,
Coach stream + trace, tip-jar retry) pass, so they already catch content trapped under
the bar on tab roots. New `DashboardUITests.testFloatingTabBarOverPushedScreen`, catches:
the bar leaving on push; a pushed screen that doesn't reserve the bar (last row ends at
816 against a bar at 781 with `.clearsTabBar()` removed from `ThemedScreen`); a tab
switch that doesn't pop (fails with `.id(selection)` removed). Both mutants were run. The
first draft asserted `isHittable`, which reported Settings' last row hittable at y 889,
off-screen, so it now swipes until the list stops moving and compares frames.

**Also on this branch (handoff open items).** CI's app job no longer runs an unpinned
`brew install xcodegen && xcodegen generate`: it builds the committed project, the same
bytes Xcode Cloud archives, and project-drift (pinned, checksummed) proves those match
`project.yml`. The job's stale comment claiming the project isn't committed is gone.
README's Testing and Requirements sections now say the project is committed, regenerated
with `make xcode`, and drift-checked.

## WP-46 · Concrete fields and the mockup's detailing (branch `concrete-fields` from main 350e6d3)

Owner asked to align the UI with the locked mockup's detailing: the four-colour signal
row on Today, and the Activities screen's summary, date rules and duration fields.
D16.8, amending D16.1.

**Why now.** WP-40 tuned four signal colours and cut them before commit, because
`Readiness` then published only a count, so colouring bars per signal would assert a
mapping the data couldn't back. WP-43 made the engine publish a score per signal, which
was D16.1's own stated condition. The tuned values were never committed, so they were
re-derived: as drawn, light ochre (2.43) and sky (1.54 light / 1.92 dark) fail 3:1
against the `border` track, and the mockup's dark sky is darker than its dark slate.
Hues kept, lightness adjusted; slate and sky held ≥ 2.2:1 apart. The table is on
`Theme.Field`.

**What changed.**
- Today: bars coloured per signal (Sleep slate, HRV rust, Resting HR ochre, Prior load
  sky). Metric captions uppercase, tracked, micro step. WP-40 had kept them sentence case
  so they wouldn't "shout"; the smaller step does that job. The steps progress fill
  gains its `border` track.
- Activities:
  - summary line (sessions · total · days from the oldest listed session through today,
    which is the mockup's "10 days" for 12–21 Sep);
  - date rules with a count;
  - a duration field per row, sized against the longest session and coloured by
    `ActivityFamily`;
  - badges for distance, average heart rate and swim location, read from the
    `HKWorkout`'s own statistics and metadata, and omitted when absent.
- HealthKit workouts get their family in the same `switch` as their name. Fitbit-only
  sessions map CoreModel's title-cased names, because the two vocabularies differ
  ("Bike" vs "Ride").
- A standalone Fitbit session now keeps its own distance. It was dropped before, so the
  seeded 8 km run showed only "40 min".
- `ThemedBadge` is the mockup's square mono badge, with its accessibility label pinned
  to the source text. Content-layer panels, callouts and tiles lose the Yacht club 4 pt
  radius (D16: square corners); filled buttons and chat bubbles are control layer and
  keep theirs. No filter button: nothing is behind it.

**Found by looking at the renders, not by the suite.**
- Day rules labelled a Sunday swim "Sat, Sep 19". `Date.formatted` uses the process
  locale and time zone, not the view's, so the label could disagree with the calendar
  that grouped it. It now formats through the environment.
- At AXXXL the summary broke "SESSIO / NS" and a title broke "Strengt / h Training".
  Both now fall back to a stacked layout with `ViewThatFits`.
- `SignalIndex` truncated "Rest…" / "Prio…" at AXXXL, which was already on main. At
  accessibility sizes the names now sit above their bars.
- A 4 pt corner change moves fewer pixels than the snapshot tolerance (256), so squaring
  corners can't fail a comparison. It is visible only by re-recording and looking.

**Found by the pre-commit hook.** `.textCase(.uppercase)` rewrites the accessibility
label as well as the glyphs, even with an explicit `.accessibilityLabel` beside it.
`DashboardUITests` read "NOT IN APPLE HEALTH", and VoiceOver would have too. The hook
blocked the commit. A new `SilkscreenText` uppercases the display string itself (in the
view's locale) and keeps the label as written. Every WP-46 uppercase site uses it, and
the snapshots are unchanged because the glyphs are identical. The pre-existing
"Readiness" kicker (`.textCase`) and `ThemedSectionHeader` (`title.uppercased()` as the
label) predate WP-46 and are left for a follow-up.

**Tests.** 11 new unit tests (303 total in the unit bundle). Catches:
- badges for unrecorded stats, or out of order;
- a linked supplement's distance duplicated as the workout's badge;
- a standalone session losing its distance;
- "0 min";
- distance and total-duration formatting;
- an off-by-one in the day span;
- duration fraction divide-by-zero;
- a Fitbit wire key in the wrong family (through the real decode path);
- two signals or two families sharing a field.

New Activities snapshot matrix (6). Today references re-recorded and inspected. The
Dashboard and Welcome references were unchanged, legitimately: neither renders a panel
or badge.

**CI: CodeQL suspended (owner decision).** On PR #53, `Analyze (swift, actions)` failed
on every run. Under the CodeQL tracer (`DYLD_INSERT_LIBRARIES=libtrace.dylib`), macOS
refuses to launch the system binaries the Swift build spawns, with "posix_spawn error:
Bad CPU type in executable (86)": `/usr/bin/sandbox-exec` (SwiftPM manifests, all five
local packages), and with the manifest sandbox off, `swift-plugin-server`
(SwiftData's `@Model`). It had been an occasional flake on PR #51. What was ruled out:
- **CodeQL version:** 2.27.0, green on image 20260912, fails identically on 20260921.
- **Our code:** probe PR #54 (main plus a comment) fails identically.

The runner image update (`xcode-27-arm64` 20260912 → 20260921.0210.1) is the remaining
variable, inferred by elimination, and an image version can't be pinned. The workflow is
restored to its original form with automatic triggers suspended (`workflow_dispatch`
only). The header records how to re-test and restore. The CI app job builds and tests the
same code on the same image, without the tracer, and passes.

## WP-47 · CloudKit schema as code (branch `cloudkit-schema` from main ee32f4d)

TestFlight's Settings → iCloud Sync showed "Sync needs attention" with CloudKit's raw text:
`Error saving record <CKRecordID: 0x7a3bdbc4c0; recordName=app-settings,
zoneID=_defaultZone:__defaultOwner__> to server: Cannot create new type SyncSettings in
production schema`. The container, entitlement and account all worked — the app reached
Production and tried to save — but no schema had ever been deployed there, and Production
never creates types on its own. D17 now documents the sync design, which had no
architecture decision.

**Schema as code.** `CloudKit/schema.ckdb` defines the three record types (plus CloudKit's
built-in `Users`), with types read from the builders (dates → TIMESTAMP, 0/1 flags → INT64,
the disabled-types list → LIST<STRING>) and `CoachTurn.recordName` Queryable for the
history pull. `CloudKit/README.md` is the runbook: management token, validate and import
into Development, export and diff, then deploy to Production in Console, left as a
person's click because a deployed schema is additive-only. `cktool`'s flags were checked
against its `--help`.

**Error copy.** `CloudSyncCopy` is the one definition of what Settings shows: cause,
CloudKit error code, and "Your data is safe on this device." CloudKit's descriptions go to
the unified log (`app.healthloom` / `cloudsync`, description `.private`). Classification
is a pure function over `CKError.Code`, so it's tested without CloudKit.

**Tests.** 5 new unit tests (308 total), plus two existing status tests tightened to assert
which copy. Catches:
- a builder field or type the schema lacks;
- the schema disagreeing with the privacy allowlists;
- `CoachTurn.recordName` not Queryable;
- CloudKit codes misclassified;
- a surfaced failure without the data-safe line.

Mutation-checked: retyping one field and dropping `QUERYABLE` each turn their test red,
one issue apiece, while the untouched allowlist test stays green, so the parser reads
every type.

**Deployed 2026-09-26.** The owner saved the management token, imported the schema into
Development and deployed it to Production in Console. Sync on the TestFlight build now
succeeds. Verified with `cktool export-schema`: Production is byte-identical to
`CloudKit/schema.ckdb`, Development equals Production (nothing undeployed), and
`CoachTurn.___recordID` is `QUERYABLE` in Production. The runbook's drift check is a
plain `diff` against an export.

## WP-48 · Silkscreen labels spoken as written (branch `voiceover-silkscreen` from main 2793fdc)

WP-46 found that `.textCase(.uppercase)` rewrites accessibility labels and added
`SilkscreenText`, but left the older uppercase labels as they were. All seven now use it:
- the "Readiness" kicker (`.textCase`);
- `ThemedSectionHeader` and `ThemedCallout` titles (`title.uppercased()` as display *and*
  label);
- the hard-coded "TODAY", "MORE METRICS", "COACH" and "COULDN'T CONTINUE" labels.

They look the same and are spoken in sentence case, so short all-caps tokens are no
longer at risk of being spelled out. No UI test read any of these labels.

**Kept fixed structurally.** A new CI launch-guard step rejects `.textCase(.uppercase)`,
`Text(….uppercased())` and all-caps `Text("…")` literals in `HealthLoomApp`, excluding
comment lines. It asserts its scope dir exists and fails on grep errors, the same
non-vacuous pattern as the other guards. The step's script was extracted from the YAML
and run locally: clean tree passes, and each of the three forms, planted in turn, is
caught and named. D16.3 records the rule.

## WP-49 · iCloud sync timing (branch `cloud-sync-timing` from main 2793fdc)

**Problem.** A change reached iCloud only at the next foreground activation 15+ minutes
after the last sync, or on Sync Now. An edit made on one phone didn't show on the other.

**Design.** `CloudSyncEngine.requestSync()` is debounced (5 s via an injected sleeper, the
AGENTS.md §2 seam) and coalesces bursts. A request that fires during a sync queues exactly
one more, because that sync may have read the old state. `flushPendingSync()` runs a
waiting sync immediately.

`CloudSyncChangeMonitor` is structural, not per-caller. It watches where synced data
lives:
- `UserDefaults.didChangeNotification`, for settings and insight preferences;
- `ModelContext.didSave`, filtered to `ChatTurn` identifiers first (the cheap check)
  before anything counts.

The engine requests a sync only when a fingerprint of the synced fields, without the
read-time `updatedAt` stamps, differs from what the last sync saw. The fingerprint is
split so a defaults change never costs a store fetch. The engine's own watermark writes
change nothing, so they don't loop. A sync's own pull writes the baseline in a `defer`
covering every exit, and at worst causes one redundant, no-op sync. Other rules:
- Entering the background with a sync waiting flushes it under a background-task
  assertion.
- The foreground gate is now 1 minute (`CloudSyncEngine.foregroundMinInterval`, one
  definition). It guards only the iCloud sync; it had borrowed the 15-minute
  background-planner interval.
- The monitor isn't started under `-UITest*`.
- Push subscriptions (real-time delivery to an already-open device) stay out of scope:
  they need a custom zone (`CKSyncEngine`).

**Tests.** 7 new plus the foreground-gate test updated to the 1-minute semantics
(315 total). Catches:
- a burst syncing more than once;
- a flush not syncing now, or syncing twice when the old timer fires;
- the engine's watermark writes requesting syncs, or a real toggle being missed;
- a save without a new turn requesting, or a new turn being missed;
- a change during a sync being lost;
- a quiesced engine syncing after a wipe;
- non-`ChatTurn` saves waking the engine.

**Mutation-checked.** Four mutants (debounce not cancelling, fingerprint check removed,
no follow-up after a mid-sync change, flush not cancelling the timer) each fail exactly
their test and no other.

## WP-50 · Onboarding runs once (branch `onboarding-once`, stacked on WP-49's `cloud-sync-timing`)

**Bug (owner report).** Every cold launch went back through onboarding. `RootView`
decided from the launch route alone (`.default` always mapped to `.welcome`), and
finishing only flipped in-memory `@State`. `WipeCoordinator` already said its defaults
reset "kills the onboarding flag", but no flag existed. Stacked on WP-49 at the owner's
request, to keep the merge simple.

**Fix.**
- **The flag:** `OnboardingCompletion`, one key in the app's standard `UserDefaults`
  domain. "Disconnect & wipe" removes that whole domain, so a wipe (and only a wipe)
  brings onboarding back.
- **The decision:** `OnboardingCompletion.startsInApp(route:completion:)` is pure. Tab
  routes start in the app. Completion is an *optional* store, and `nil` for every
  `-UITest*` launch, so a flag left in the simulator by one UI test run can't skip
  another's onboarding; the route alone decides. Only the `.default` route honours the
  flag.
- **Saving it:** `RootView` marks completion in the flow's single exit, before showing
  the app.
- **Side effect:** installs that onboarded before this build see onboarding once more,
  because no flag exists yet to read. No inference from other state.

**Tests.** 5 new (320 total). Catches:
- the flag not honoured on a normal launch;
- a leftover flag leaking into UI test runs;
- an explicit onboarding route being bypassed;
- tab routes requiring onboarding;
- the flag moving somewhere a wipe doesn't reach (domain removal must clear it).

Resolver mutants (flag ignored; explicit route honouring the flag) each fail their test.
The first attempt of the flag-ignored mutant didn't compile (unused binding under
warnings-as-errors), so it was re-run as a compiling mutant.

**End-to-end probe** (temporary, reverted), on the simulator with persistence forced on:
finish onboarding via the skip-Google route, then cold-launch with no arguments. The
real code lands on Today; with the save line removed, the same launch shows Welcome.
The first run of the negative control passed wrongly: `simctl spawn … defaults delete`
edits the simulator's global defaults, not the app container's, so the first run's flag
survived. Uninstalling the app between runs is the real reset.

## P-1.3 · Real Google OAuth client wired in (branch `google-oauth-client` from main 7c4868a)

**Human step done.** With the owner, 2026-09-27: Cloud project "HealthLoom", Google
Health API enabled. Consent screen is External / Testing with the owner's account as the
only test user, and declares the six `googlehealth.*.readonly` scopes plus `openid` and
`email`. The iOS client is for bundle `app.healthloom`, team `6AS496S47T`. The user
support email is the owner's personal address for now; switch it to the domain address
(as a Google account granted project Owner) before verification.

**Code.**
- `AppEnvironment.googleAuthConfig` holds the real client ID, replacing
  `"GOOGLE_IOS_CLIENT_ID_PENDING_P-1.3"`.
- `GoogleAuthConfig.iOSClient(clientID:)` derives the redirect from the ID (the
  reversed-client-ID scheme, `…:/oauth2redirect`), so the two can't drift.
- `project.yml`'s `CFBundleURLSchemes` now lists that scheme instead of the placeholder
  `com.healthloom.app`, and Info.plist is regenerated.

**Two gaps from the local OAuth notes, closed now that the real client exists:**
- **`include_granted_scopes=true`** on the authorization URL. Without it, a later
  incremental consent could return a token holding only the new scopes, and with one
  stored refresh token, earlier grants would vanish.
- **Granted scopes loaded before deciding.** `grantedScopes` isn't persisted, so on a
  fresh launch `ensure(scopes:)` would re-ask for scopes granted in an earlier launch.
  `missingHealthScopesAfterLoadingGrants` mints an access token first, because the
  refresh response carries `scope`. This avoids widening the token store to persist
  scopes.

**Tests.** GoogleHealthClient 48 (2 new) and the app unit bundle 322 (2 new). Catches:
- the missing `include_granted_scopes` parameter;
- a hand-built redirect drifting from the client ID;
- a fresh launch re-asking for granted scopes, and a no-credentials device failing
  instead of asking;
- `project.yml`'s URL scheme drifting from the derived one (Info.plist check);
- the placeholder or a non-iOS client shipping.

Mutation-checked: dropping the parameter, dropping the grant loading, and reverting the
Info.plist scheme each fail exactly their test.

**Next.** Connect the owner's real Google account on a device build (Testing mode:
"unverified app" warning, connection expires every 7 days). Then reconcile TypeMapper's
activity-type table and the exercise-payload decoding against real responses. Both are
marked as assumptions until real data exists.

## WP-51 · Real Google Health API wire format (branch `google-health-real-schema` from main b4eaf88)

**Bug.** With the real OAuth client wired in (P-1.3), the owner connected Google on
TestFlight and every type logged `server(status: 404)`. Sign-in, token and scopes were
fine. The request and response shapes weren't: the client had been written from
pre-release notes and flagged its own shape as "an assumption to reconcile once real API
docs/access exist."

**Source of truth.** The published v4 reference, downloaded as raw HTML and parsed
directly. A summarising fetch tool had returned wrong field names (`kilojoules` for
`kcal`, `bloodGlucoseMgPerDl` for `bloodGlucoseMilligramsPerDeciliter`, `celsius` for
`temperatureCelsius`), so no summary was trusted. What the reference says:
- **Request:** `GET` with an empty body, not POST.
- **Window:** an AIP-160 `filter` whose field depends on the time shape, with a
  snake_case prefix.
- **Response list:** `dataPoints[]`, not `point[]`.
- **Each point:** `dataPointName` plus a typed camelCase union object, not a flat point.
- **Reconciled points:** no `dataSource`, and names are mostly empty.
- **Values:** whole numbers as strings, units in the field names.
- **Types:** some list-only (ECG, IRN), some roll-up-only (total calories).

**Fix.**
- `GoogleDataTypeSchema` is the one per-type table: union key, time shape (so filter
  field), endpoint, and value rules scaling into the names and units TypeMapper already
  reads. TypeMapper's contract is unchanged, and its golden tests didn't move.
- IDs are stable: the API name if present, else type + interval (+ zone for Active Zone
  Minutes).
- Decode failures name the type and field, never a value, so the Sync Log pinpoints any
  remaining mismatch.
- Sleep: `stages[{type}]` with uppercase stage types. A session with no stages is now one
  unspecified-asleep sample instead of being dropped.
- Exercise: `exerciseType` / `displayName` / `metricsSummary`. The 180+ enum values are
  bucketed once in `TypeMapper.workoutActivityType`, and the app's activity families
  derive from it, replacing the WP-46 Fitbit-name table. A session without a type is
  now an Other workout rather than a skip; the enum defines UNSPECIFIED.
- `UnitNormalizer` and the unused `dailyRollup` path are removed.
  `blood-glucose-mmol.json` is removed, because the API sends mg/dL only; TypeMapper's
  mmol branch stays but has no wire source.
- Fixtures are rewritten to the real shape with values carried over.
  `base-knowledge.md` gains a verified wire-format section.

**Tests.** GoogleHealthClient 56, SyncKit 318 (2 new), CoreModel 25, CoachKit 198, app
unit bundle 322. Seven mutants each fail their intended test and nothing else: POST
instead of GET, wrong filter field, always `:reconcile`, no ID discriminator, unscaled
weight, no named-failure check, stage-less sleep skipped. Two first attempts didn't
compile under warnings-as-errors and were re-run as compiling mutants.

**Still doc-derived.** Everything follows the published reference, but nothing has been
checked against a live response yet. The next TestFlight sync is the check. Anything
still wrong shows as a named `decodingFailed(...)` reason in the Sync Log. Total
calories (roll-up only) isn't synced yet: the reconcile union lists a
`basalEnergyBurned` type that is the likely home, but it's unconfirmed.

## WP-52 · First real sync finishes (branch `wp-52-sync-completes` from main 2c41444)

**Evidence.** The first TestFlight sync after WP-51 moved real data: active energy
9,289, distance 3,918, active minutes 4,238, AZM 655, floors 82, exercise 25. Both runs
in the Sync Log still stopped after `food`, though. `syncAll` continues past failures,
so `food` wasn't the cause: `heart_rate`, next alphabetically, was still running when
each export was taken. A type only logs when it finishes.

**Bugs.**
1. **Dense types never finished, and a cap-hit lost data.** A first sync pulls 10 days
   (7-day initial window plus 72 h lookback), which for Fitbit heart rate is hundreds of
   thousands of points. One whole-window walk committed the cursor only at the end, so
   any interruption (backgrounding, a background wake's budget, a second tap) restarted
   from zero. At 1,000 points a page, the 100-page cap stopped the walk at 100k points,
   yet the cursor advanced to the window's end, and everything past the cap and older
   than the lookback was never revisited.
2. **Backfill of heart rate failed forever.** A 30-day chunk at 1,000 a page is about
   500 pages. The cap fails the chunk, and every retry fails the same way.
3. **ECG 403.** Onboarding asked only for the 4 P0 types' scopes (activity, health
   metrics, sleep), but Sync Now has walked every syncable type since round-6 item 9.
   The ECG, IRN and nutrition scopes were never granted (the Dashboard header had
   flagged this as follow-up). Hydration, nutrition log and IRN would 403 too once
   reached.
4. **Locked phone.** An earlier run logged HealthKit Code 6 "Protected health data is
   inaccessible" as a red error for every type.

**Fix.**
- `SyncEngine` walks the window one `SyncConfiguration.chunkSpan` (24 h) at a time,
  oldest first. Each finished span saves its rows, its count, and `lastSyncedAt` =
  span end, so an interrupted run keeps its finished days and the next one resumes
  one lookback before them. The cap now bounds one day.
  `WatchConflictResolver.drainDeferredSessionLinks` no longer frees the coverage index,
  because links now drain per span. The count drain, always last, frees the run entry.
  architecture.md D3 records the change.
- `pageSize` is 10,000 for non-session types (the API maximum), which takes a heart-rate
  backfill chunk well under the cap and cuts requests 10×. Sleep and exercise stay at 25.
- ECG's filter has no upper bound, so the client holds ECG pages to `..< until`
  (`GoogleDataTypeSchema.holdingToWindow`). Otherwise a day-by-day walk would re-read
  every recording once per day.
- 403 → `GoogleHealthClientError.permissionDenied`, not retried. Every connect path
  (onboarding, Dashboard, Settings) asks for `SyncPreferences.consentScopes()`, the
  scopes of the types Sync Now walks. Settings gains **Update Google Access** for
  installs connected before this: `ensure` asks only for what's missing.
- The HealthKit wrap sites classify `errorDatabaseInaccessible` as
  `HealthKitWriterError.protectedDataUnavailable` (`init(wrapping:)`), and `SyncEngine`
  stops on it like a cancellation: no error row, and the cursor holds.
- The wipe quiesce is re-checked before every span, not only when a run starts. A
  minutes-long first sync must not keep writing days after a wipe has latched.

**Tests.** The SyncEngine tests' mock is now window-aware: it returns only points inside
the requested window, as the real filter does. Tests about a run's own mechanics
(pagination, cursor on failure, coalescing, page cap, token echo) run with
`SyncConfiguration.wholeWindow`. The window, cursor and non-finite tests assert on the
first and last spans. New tests: span tiling, an interrupted run keeping its finished
days (failure and cancel), locked device as a stop, the lock classifier, 403 as
`permissionDenied` without retry, ECG held to the window, and consent scopes covering
every syncable type, and a wipe latched mid-run stopping before the next span. The app's
credentials-gate test now asserts only ECG was requested (a run makes one request per
day). Counts: GoogleHealthClient 58, SyncKit 323, app unit bundle 323. Mutants that
each fail their test: quiesce not re-checked per span, cursor committed only at the
window end, span count not committed, spans newest-first, index released on link drain
(24 watch-conflict failures), no 403 case, widened ECG bound, locked device not treated
as a stop, classifier on the wrong code.

## WP-53 · Sync Now stays visible (branch `wp-53-sync-visible` from main 5ad201c)

**Evidence.** The first TestFlight run of WP-52 worked where it could be checked. The
owner ran **Update Google Access**: Google asked for exactly the three missing scopes,
and ECG logged `ok` instead of 403. But the Sync Log (exported 17 s after `food`) again
showed nothing past `food`, and the Data tab's Sync button was idle one minute into the
run.

**Bugs.**
1. **The spinner lied.** `DashboardView` kept `isSyncing` in `@State`, and `HomeView`
   rebuilds a tab's stack on every tab switch. Going to Settings to export the log
   reset the button to idle while the engine kept going (heart rate's first sync runs
   for minutes). A second tap would have started a parallel pass.
2. **No progress at all.** A type logs only when it finishes, so a long heart-rate
   sync looked like a stopped one.
3. **Unreadable HealthKit errors.** The redactor's 24+ character opaque-run rule ate the
   31-character `HealthKitWriterError.underlying` prefix, so rows read "[REDACTED](Error
   Domain=...)". The Code 6 rows still on the Data tab are stale, from the 03:39 run
   before WP-52. They clear when those types commit their first day.

**Fix.**
- `ForegroundSync` (DI/) is `@Observable` and owned by `AppEnvironment`. It runs
  Sync Now's sequential per-type walk, exposes `isRunning` and `current`, and refuses a
  second start while running. The Data tab binds its button to it and shows
  "Syncing ‹type›…" (`dashboard.syncProgress`) using CoreModel's
  `GoogleDataType.displayName`.
- `HealthKitWriterError.description` is now `HealthKit: ‹message›` /
  `HealthKit: device locked`.

**Tests.** SyncKit 324 (1 new: HealthKit errors survive redaction readably), plus 2 new
app tests: the run names the type in flight and ends idle, and a second start while
running does nothing. Three mutants each fail their test: the old description prefix,
`current` never set, and no running guard.

## WP-54 · Header buttons stay put while syncing (branch `wp-54-header-alignment` from main 944052f)

**Bug.** On TestFlight, tapping Sync Now grew the Data tab's header by about 23 pt:
the title rose and the Settings and Sync buttons dropped. The owner also asked for the
buttons to sit level with the "HealthLoom" title. `ThemedHeader` laid out title and
actions on `.firstTextBaseline`. The idle Sync icon (an SF Symbol) has a text baseline,
but the busy `ProgressView` doesn't, so it aligned its bottom edge to the title's
baseline. This predates WP-53, which only made the busy state last long enough to
notice.

**Fix.** The row is `.center`-aligned, so the buttons are centered on the title in every
state. The change is in the shared header, so it covers the Data, Coach and Sync Log
headers. Headers without actions hold only the title, so they're unchanged.

**Tests.** `ThemedHeaderLayoutTests`: the header renders the same height with the Sync
button idle and busy. The baseline-aligned mutant fails it. Idle and busy renders were
inspected by eye: buttons centered on the title, geometry identical.

## WP-55 · Workouts other apps saved to Apple Health win the session (branch `wp-55-health-workouts-win` from main 96240eb)

**Bug.** The owner rows on a Hydrow, which saves each row straight to Apple Health
without a watch, and also starts rowing on the Fitbit. Activities showed both "Rowing ·
HYDROW" and "Rowing · HEALTHLOOM" for every row. Watch priority (D13) only built
coverage from Apple Watch workouts, so a Fitbit session overlapping any other app's
workout was written as a second HKWorkout.

**Fix.**
- `WatchCoverageWindow.Source`: `.appleWatch` or `.otherApp`.
  `HealthKitWatchCoverageProvider` now returns every workout HealthLoom didn't write,
  tagged by the classifier. The HealthLoom-import exclusion is load-bearing now: without
  it an imported session would defer to itself.
- `WatchCoverageIndex`: the session rule (D13.2) matches any window. Stream suppression
  (D13.3) and stream cleanup use Apple Watch windows only, because an app like Hydrow
  saves no continuous heart rate and suppressing Fitbit's would leave a hole.
  `coversStreams` lets the resolver skip stream types when only other-app workouts are
  in range.
- Retroactive cleanup (D13.4) applies to other-app workouts too, so already-imported
  duplicate rows inside a run's window are deleted and re-linked as supplements.
  Activities already groups a supplement under its linked workout.
- Copy: the toggle is now "Prefer workouts already in Apple Health", with text
  explaining watch vs other-app. The Sync Log's "deferred to Apple Watch" became
  "deferred to Apple Health", single-sourced in `SyncLogEntry.deferredText` (used by
  the log screen and the text export). architecture.md D13 is updated.

**Limit.** Cleanup only reaches a run's window: the lookback, about 3 days behind the
cursor. Duplicate rows imported before that stay until a wider sweep runs.

**Tests.** SyncKit 328 (4 new): other-app windows win sessions but never streams
(index); a session overlapping another app's workout defers and links; heart rate during
it still imports; an already-imported duplicate is cleaned up and re-linked. Mutants
that each fail them: stream spans built from all windows, and other-app windows
excluded from the session rule.

## WP-56 · Data rows show a 7-day trend, and a quieter clinical badge (branch `wp-56-data-rows-legible` from main 664f432)

**Ask.** The owner flagged two things on the Data tab. First, the rust-filled
"CLINICAL · EXCLUDED FROM AI" badge outweighed its row. Second, the numbers were
unreadable: Heart Rate showed 373,285, the running total of readings ever synced, and
AZM and Active Minutes showed stored-record counts. They asked for a rolling average
instead: the last week's average plus its change from the 30-day average.

**What rows show now.**
- The right-hand column is the **7-day average** over **"7d avg · ±Δ vs 30d"**
  (`DataTrendText`). Steps are averaged as daily totals, heart rate and weight as daily
  averages, sleep as nightly asleep time, and AZM and Active Minutes as daily minutes.
  ECG and irregular-rhythm notifications show a 30-day event count, since an average
  of events means nothing.
- `RollingTrend` is pure: completed days only (a half-finished today would drag daily
  totals down), days without data are absent rather than zero, and nights are keyed by
  the evening they began. A change that rounds to zero reads "same as 30d".
- Values come from Apple Health (`DataTrendProvider`, a thin HKStatisticsCollection
  adapter), which merges watch and Fitbit honestly. They're formatted by the Today
  panel's own `TodayMetricFormatter` (units, metric/imperial), so the two tabs can't
  disagree. Trends reload on appear and when a Sync Now starts or ends.
  AZM and Active Minutes read `LocalSample.payloadValues["minutes"]`. That new CoreModel
  accessor is the one decode of the payload's `values`; CoachKit's `sumPayloadValues`
  now uses it.
- Layout: `DataRowTitleLine` uses `ViewThatFits`, so when title and trend can't share a
  line (accessibility sizes), the trend moves under the title instead of wrapping word
  by word.
- Sleep: new `AsleepTime` merges overlapping asleep intervals. Today's last-night total
  now uses it too; it used to sum raw samples, counting a night twice when the watch
  and the Fitbit both recorded it.

**Badges.** "Not in Apple Health" is said once, by the section heading, and rows no
longer repeat it (WP-14's deliverable is met by the heading). The clinical note is a
neutral hairline badge; `ThemedBadge.accent` stays for YouView.

**Tests.** App: 7 new `DataTrendTests` covering completed days and skipped gaps, no
trend without a week of data, night keying with overlaps counted once, the asleep-total
merge, signed and united strings, local minutes per day, and the 30-day event count. Two
new trend snapshots (XS / AXXXL × light / dark). The never-synced snapshots are
re-recorded, and I inspected every image. `DashboardUITests` asserts the trend labels,
the removed per-row badge, and the clinical badges. Three mutants each fail the trend
tests: today counted in the week, overlaps summed, and record count instead of minutes.
CoachKit is unchanged at 198.

## WP-57 · Hotfix: build 21 crashed at launch (branch `wp-57-launch-crash-hotfix` from main acad839)

**Crash.** TestFlight 0.1.0 (21) died instantly on launch with EXC_BREAKPOINT on a
background thread: `_dispatch_assert_queue_fail` ← `swift_task_checkIsolated` ←
closure #1 in `AsleepTime.merged` (the sort comparator, DataTrend.swift:78) ←
`AsleepTime.total` ← `TodayMetricsProvider.lastNightAsleepSeconds`'s HealthKit result
handler.

**Cause.** WP-56 added `AsleepTime` and `RollingTrend` to the app target, whose default
isolation is MainActor, so their closures carried a main-actor check. HealthKit runs
result handlers on its own queues, so the first real night of sleep to reach the merge
trapped. Today computes last night's sleep at launch, hence the instant crash. The
simulator's empty store never reached the merge, and neither did any test.
`DataTrendProvider` had the same flaw twice: the same sleep math, and an
`initialResultsHandler` closure assigned inside its MainActor class.

**Fix.** `RollingTrend` and `AsleepTime` are `nonisolated`, the repo's existing idiom for
pure types used off the main thread (e.g. CloudSyncPayload). `DataTrendProvider`'s two
query shapes are `nonisolated static`, so the handler closures they build carry no
isolation. I swept the other HealthKit callbacks (Readiness, Activities,
HealthKitSourceDeleter): they call only closures formed inside the handler, and
Activities maps after the continuation returns.

**Test.** `sleepMathRunsOffTheMainActor` runs the merge and nightly bucketing from a
detached task, with overlapping intervals so the comparator executes. With the isolation
removed, the test no longer compiles ("expression is 'async' but is not marked with
'await'"), so the guarantee is checked at build time.

**Readiness sleep (owner asked to include it).** `ReadinessInputsProvider.lastNightSleep`
summed raw asleep samples. A night both the watch and the Fitbit recorded counted twice,
inflating the readiness score's sleep hours and pinning efficiency at 100%. The math now
lives in `nonisolated static func sleepSummary(of:)`: asleep time via `AsleepTime.total`
(overlaps counted once, the shared asleep-stage set), and efficiency as asleep ÷ the
full sample span (in-bed and awake included), clamped to a fraction as before. The
HealthKit handler only maps samples and calls it. The force-unwrapped `min()!`/`max()!`
are gone.

**Tests.** DataTrend 8 (1 new), readiness 3 new: a night recorded twice counts once,
awake time widens the span but isn't sleep, and the summary runs off the main actor.
Mutants: raw sum fails the double-count test; dropping `nonisolated` fails the build
("main actor-isolated static method … cannot be called from outside of the actor").

## WP-58 — Sync integrity: duplicate daily summaries, background expiry, backfill overlap

Source: whole-repo code review after WP-57 (findings 1, 2, 3, 7; I verified 1 and 2
against the code before fixing).

**Duplicate resting heart rate (high, shipped in WP-52).** The span loop handed every
24 h span the run's opening existence snapshot, and `processPages` never returned the
set it grew. A `.date` filter truncates `since` to its civil day, so consecutive spans
both return the day between them; each multi-day run wrote that day's resting heart
rate twice. `processPages` now returns `known`, and the loop carries it into the next
span. Backfill wasn't affected (a day summary spans its civil day, so each chunk's
existence query overlaps its neighbour's writes).

**Repair.** `HealthStoreProtocol.deleteDuplicateAppWrites(ofType:)` deletes every
app-written copy of an external ID after the first (one query, one delete call;
`HealthKitStore.duplicateCopies` is the keep-the-first rule the mock shares).
`SyncEngine.removeDuplicateWrites(of:)` resolves the type; the app's
`DuplicateWriteRepair` runs it once per install for `.dailyRestingHeartRate` (the only
`.date` row in `GoogleDataTypeSchema`) on foreground, and marks it done only after it
succeeds, so a locked phone retries next time.

**Background expiry (high).** `sync(type:)` ran the pipeline in an unstructured task,
so the BG expiration handler's cancel never reached it and the loop went on to start
more types. `sync(type:)` now forwards the starting caller's cancellation into the run
(`withTaskCancellationHandler`); the span loop checks cancellation per span, and the BG
loop starts no type once cancelled. A coalesced caller's cancellation isn't forwarded:
the run belongs to its starter.

**Backfill vs incremental overlap.** The WP-15 `isBusy` probe was checked once before
a minutes-long chunk. It's now a claim on `SyncEngine` (`claimForBackfill` /
`releaseBackfillClaim`), atomic on the actor: refused while an incremental run of the
type is in flight, and `sync(type:)` waits out a held claim (cancellable; the waiter
re-checks `Task.isCancelled` at registration so the cancel hop can't strand it).
`BackfillCoordinator.runNextChunk` claims, runs `runClaimedChunk`, releases.

**One key.** `MappedMetadata.externalIDKey` / `sourceDeviceKey` replace the literal in
the writer, the coverage provider, the Activities tab and every test; one test pins the
stored spellings. Activities now uses `ProductTypeWorkoutSourceClassifier` instead of a
copy kept "in lockstep by eye".

**Tests.** SyncKit 335 (6 new in `SyncEngineSpanClaimTests`, 1 pin, 1 backfill release
assertion); app 2 new (`DuplicateWriteRepairTests`). Mutants, each caught: known set
not carried; cancellation not forwarded; claim ignores in-flight runs; sync ignores
claims; repair deletes every copy; repair without its once-guard; repair marked done
before running. The mock reconcile client gained `leadingOverlap` to model the `.date`
filter's civil-day truncation.

## WP-59 — Readiness, Data tab and iCloud review findings

Source: the WP-57 review (findings 1, 2, 4–10) and the whole-repo review (4, 5, 6, 8, 9,
10). Stacked on WP-58 (both touch the project file and this log).

**One night (`LastNightSleep`).** The Today sleep row and the readiness score each kept a
copy of the sleep window, stage mapping and merge, and the copies disagreed: the row ran to
`now` (an afternoon nap counted), readiness stopped at noon. One window now (6 pm yesterday
to noon, or `now` before noon), built with `date(bySettingHour:)` so a daylight-saving
night doesn't move an edge by an hour, and one summary. Samples are clipped to the window
before merging, so an evening nap that began before 6 pm counts only its inside part and
doesn't stretch the span efficiency divides by. `SleepStageSample.from` is the one
HealthKit mapping; the Data tab's nightly sleep uses it too.

**Rest days.** No workouts yesterday is strain 0 (the engine's full-rest subscore), not a
missing signal — a rest day used to score below a light workout day. It still reads as no
signal when there are no workouts in 30 days, because HealthKit returns a denied read as an
empty result (`priorDayKcal`). A failed query is no signal.

**Score history restarts.** Pre-WP-57 scores counted a dual-device night twice; comparing
new scores against them inflated "vs 30-day average" for a month. The ring moved to a
`.v2` key and the old key is removed.

**Data tab.** `DataTrendProvider` is a `nonisolated`, `Sendable` class (store and calendar
are both `Sendable`); the four queries run in a task group, so the rows wait on the slowest
query, not the sum. WP-57's static query shapes and their comment are gone: HealthKit's
handlers are `NS_SWIFT_SENDABLE`, so they never inherited main-actor isolation — the crash
was the MainActor helper they called. (The project memory note was corrected too.)

**iCloud settings merge.** A local edit made after another device's push, but before this
device synced, was reverted by the pull even when it was newer and on a different field.
The push phase now merges three ways against the content both sides last agreed on
(`SingletonMerge`, baselines persisted per singleton and cleared by the wipe): fields only
this device changed survive and are pushed, disabled types merge per type, and only a field
both changed takes the server's value. No clock comparison, so the r9 skew fix holds.
Without a baseline (first sync after upgrading) it defers to the server as before.
`SingletonMerge.sameContent` replaces four hand-written field comparisons.

**iCloud turn walk.** A sync with turns to push walked every server turn record twice (push
existence set, then pull). The push returns its walk and the pull reuses it.

**Not changed (owner's call).** When one source marks a stretch awake and another marks it
asleep, the union counts it as sleep. Health.app instead picks one source per night by
priority; switching is a product decision, not a bug fix.

**Tests.** App: `LastNightSleep` 5 (replacing the 3 `sleepSummary` tests; the double-count
test now has an in-bed sample so its efficiency half can fail), strain 3, history 1, iCloud
5 (the pinned "local edit loses" test became "both devices' edits survive"). The fixture
comment's "23:00 UTC" is now true (1_790_463_600). Mutants, each caught: no clipping; no
noon cap; noon as midnight + 12 h (the DST bug); rest day as nil; retired history key kept;
no merge; local wins a same-field conflict; pull re-walks turns; efficiency from the raw
sum.

## WP-60 — Sleep source preference

Owner decision (after WP-59): prioritize the Fitbit for sleep, with a user switch.

**Rule (SyncKit `SleepSource.swift`).** `SleepSourcePreference` (`.fitbit` default,
`.appleWatch`) with its defaults key beside the rule; `SleepSourceSelection.winningSource`
keeps one night's samples from the highest-priority source that recorded any asleep time
(preferred device, the other device, then other apps), and `winningSources` does it per
night (`night(of:)`, start − 12 h, now also the Data tab's night key). `origin(of:)`: the
HealthLoom external-ID stamp is the Fitbit; otherwise the resolver's watch rule, now
`ProductTypeWorkoutSourceClassifier.isAppleWatch(_:)` for any HealthKit object. All
`nonisolated`: it runs in HealthKit handlers (pinned by a detached-task test).

**Readers.** `LastNightSleep.summary` (Today row + readiness) clips to the window, then picks
the winner. `DataTrendProvider` picks per night before bucketing. CoachKit's
`HealthKitReadStore.sleepStageSegments` picks per night (preference read per query through an
injected closure). `SleepStageSample` carries `origin`. This replaces the WP-57 union across
devices — the open "awake vs asleep" question from WP-59.

**Settings.** "Sleep source" row with a new `ThemedSegmentedControl` (the system segmented
picker ignores the palette and the snapshot renderer draws it as a placeholder), stacking
under its label at large sizes; explanatory footer. Device-local: adding it to iCloud's
settings record needs a CloudKit schema change.

**Tests.** SyncKit 6 (`SleepSourceTests`); app: one-source-per-night, picker ↔ reader key,
4 snapshots (light/dark × XS/AXXXL). Mutants, each caught: winner ignores asleep time; one
winner for the whole range; default Apple Watch; union instead of winner; summary skips the
selection; picker writes another key.

## WP-61 — About you: goals, injuries, activity preferences

Owner request: fields on the You page for goals, injuries and activity preferences.

**Storage (CoachKit).** `AboutYouField` (`user.goals`, `user.injuries`,
`user.activityPreferences`) and `KnowledgeStore.setAboutYou(_:for:)`: trimmed, capped at
`maxLength` (300), stored as a correction-sourced field; empty text removes the entry. This
reuses what WP-19/30 already had for user goals: correction fields survive `refresh()`, sort
ahead of every derived rank when the context is trimmed, and reach the model inside
`HealthContext`'s "data, not instructions" block. The cap is structural (in the store)
because user fields are the last trimmed and could otherwise crowd out health data.

**You tab.** New "About you" section above "What the coach knows": three multi-line fields
with examples in the palette's placeholder colour, one Save (enabled only with changes),
a notice on save, and typed text kept if a save fails. The entries are filtered out of the
facts list below so they don't appear twice. At accessibility sizes the example moves out
of the field into a wrapping hint (a placeholder can't wrap) and the footer stacks under
Save. Checked in the simulator at default and AXXXL text sizes. Each field reserves two
lines: the You screen's hit-region audit (a UI test) measures the text view itself, and a
one-line field (17 pt) failed it — a `.frame(minHeight:)` around it doesn't count.

**Tests.** CoachKit 3 (survives refresh and reaches the context; cap; empty removes only
that entry); app 2 (entries load into their own section only; Save writes changed entries
and clears emptied ones without re-stamping untouched ones). Mutants, each caught: no cap;
empty text not removed; not filtered from the facts list; unchanged entries rewritten.

## WP-62 — Fitbit HRV into Apple Health

Owner question: "HRV doesn't seem to sync from Google." It did — 244 points a run, all
`ok` — but WP-11 routed HRV to in-app rows only, because Fitbit measures RMSSD and Apple
Health's single HRV type is SDNN. Owner chose option 2 of three: write it anyway.

**Mapping.** `decideHeartRateVariability` writes `heartRateVariabilitySDNN` in ms (new
`MappedUnit.millisecond`), preferring a true `sdnn_ms` when Google sends one, else
`rmssd_ms`. Each sample carries `healthloom.hrvStatistic` = "RMSSD"/"SDNN"
(`HRVStatistic`, `MappedMetadata.hrvStatisticKey`), so it never claims to be SDNN when it
isn't. Values outside 1...500 ms are skipped (zero, negative, a unit error). The test
fixture's value key was `rmssd` from before WP-51; it's `rmssd_ms` now.

**History.** New points go to Apple Health from the next sync, and the lookback rewrites
the last 72 h, but past nights were imported as in-app rows. `BackfillCoordinator
.restartHistory(for:)` clears a type's completed record and cursor; the one-time
`HRVHealthKitMigration` restarts HRV's history and deletes the in-app HRV rows (nothing
reads them: HRV's writability is HealthKit, so neither the Data tab's local rows nor the
coach's local-only fields include it). History imports while Data → Historical Backfill is
open. `OneTimeTask` now holds the run-until-it-succeeds gate WP-58's repair used.

**Known consequence (owner accepted).** Readiness, Today's HRV tile and the coach read
Apple Health's HRV across sources, so with a Watch also worn, the latest reading and the
30-day baseline can mix RMSSD and SDNN.

**Sync log noise.** `food` and `total_calories` logged a red "notAvailableFromGoogle" error
on every run: Google doesn't return them as data points. `GoogleDataType.isReadableFromGoogle`
(GoogleHealthClient, from the schema table) now gates `SyncPreferences.syncableTypes`, and
background sync and the history import use that list instead of each deriving their own.
Their Settings toggles are gone too; they controlled nothing.

**Tests.** SyncKit 344 (mapping 3 rewritten + 1 HealthKit layer, reversed window, key pin,
restart 1); app 3 (only HRV rows deleted; runs until it succeeds; syncable list leaves out
unreadable types and is the backfill list). Mutants, each caught: RMSSD preferred over SDNN;
no statistic tag; tag not written to HealthKit metadata; no range check; restart keeps the
completed record; deletion not filtered to HRV; syncable list not filtered by readability.

## WP-63 — Faster sync: types in parallel, one request for sparse types

Owner question: why is the Google sync slow, is Google throttling? No 429s in the logs (the
client's backoff would log `rateLimited`); the time was the app's own shape. Owner chose
the first two of four speedups.

**Parallel types.** `SyncSchedule.run` (SyncKit) runs `work` for each type, at most
`maxConcurrentTypes` (3) at a time, starting them in order, and returns results in input
order. `shouldStart` is asked before each start (the background budget and WP-58's expiry
check); `didStart`/`didFinish` let `ForegroundSync` show every type in flight ("Syncing
Steps, Sleep and Weight…"). `SyncEngine.syncAll`, Sync Now and the background path all use
it. Safe per type: `SyncEngine` and `WatchConflictResolver` key their run state by type,
and each run has its own `ModelContext`.

The first cut took an `isolated (any Actor)? = #isolation` parameter so the callbacks could
be caller-isolated. A task group's body closure doesn't inherit an isolated parameter it
doesn't capture, so ForegroundSync's main-actor callbacks ran on a background thread and
trapped — the build-21 crash class. `ForegroundSyncTests` caught it in the simulator. The
callbacks are now `@Sendable` async closures, and ForegroundSync marks them `@MainActor`;
`callbacksCanHopToTheCallersActor` pins it.

**Sparse types in one request.** `SyncConfiguration.spannedTypes` (default `denseTypes`:
heart rate, steps, distance, active energy, active minutes, active zone minutes, SpO2) walk
day by day; every other type fetches its whole window in one request
(`chunks(for:from:to:)`). A handful of points needs no daily checkpoint, and one request per
day cost three or four round trips per type (eight for sleep's 7-day lookback).

**Tests.** SyncKit 349: `SyncScheduleTests` 4 (bound reached, input order, no start after
refusal, callbacks on the caller's actor), dense-only spans; the WP-52 checkpoint test moved
from ECG to active zone minutes (ECG is whole-window now), the non-finite ECG test's cursor
is now unmoved, and `syncAll`'s call-order check is one call per type in any order. App:
ForegroundSync reports every type in flight; progress text names them all. Mutants, each
caught: sequential; `shouldStart` ignored; results in finish order; every type spanned;
in-flight not recorded; progress names one type.

## WP-64 — HRV still not in Apple Health: zero-SDNN fallthrough, skip counts in the Sync Log

Owner report after the WP-62 build: full HealthKit access, but no HealthLoom HRV in Apple
Health. What the evidence rules out: the decoder throws when a point has none of its value
fields (no HRV error in the log), so points carry a value; the owner's daily HRV is 47–73 ms,
inside `hrvValidRange`; the conflict filter never touches HRV; routing reaches
`decideHeartRateVariability`. What's left is a silent skip after decoding, and the log
couldn't show one: skipped points count in `itemCount`, so "ok, 244 items" said nothing
about writes.

**Zero SDNN.** The mapper preferred `sdnn_ms` whenever present. If Google fills the optional
SDNN field with 0 for Fitbit, SDNN "won", failed the range check, and every point skipped with
a valid RMSSD beside it. Now the first *plausible* value wins (SDNN, then RMSSD). Unconfirmed
as the cause: no raw response has been seen.

**Skip counts.** `PagePipeline.processPages` returns `skipped`; `SyncOutcome.skippedCount`,
`SyncLogEntry.skippedCount` (optional, old log files decode) and `skippedText` ("N skipped")
carry it to the Sync Log screen and the export, beside "deferred to Apple Health". The next
log from a device says whether HRV points are written, skipped, or failing.

**Tests.** SyncKit 351: zero SDNN falls through to RMSSD; skipped count reaches the outcome,
log entry and export. Mutants, each caught: first present value wins; engine drops skips;
recorder drops skips; export omits skips.

## WP-65 — Nightly HRV, 8 pm–6 am local

Owner report: HRV reaches Apple Health since WP-64, but HealthLoom's 88 ms didn't match
Google Health's 65 ms. They measured different things: the Today tile showed the latest
single reading (5:50 am); Google shows the night's average. Readiness also scored that one
reading against a 30-day average of every reading, so a high dawn reading filled the HRV
bar. Owner chose (option 1 of 2): average 8 pm–6 am readings, local time, robust to travel.

**`NightlyHRV` (SyncKit).** `night(of:in:)` places a reading on its night (20:00–23:59 that
date, 00:00–05:59 the previous; daytime belongs to none); `averages` groups readings by night
on the clock each was recorded by, keeps the preferred sleep source's readings
(`SleepSourceSelection`), and averages them; `lastCompletedNight` (a night ends at 06:00),
`latestNight` (7-night freshness), `baseline` (mean of the 30 nights before, excluding the
night itself); `fetchReadings` is the one HealthKit query. `NightKey` is a civil-date day
number. All `nonisolated`.

**Travel.** Google's `sampleTime.utcOffset` is decoded (`GoogleDataPoint.utcOffset`, bounded
to ±14 h) and written as `HKMetadataKeyTimeZone` on every sample that has it
(`MappedMetadata.timeZoneIdentifier`), so a night slept in New York stays a New York night
after flying to London. Readings without a zone (older HRV, some Watch readings) use the
phone's current zone.

**Consumers.** Today tile: last night's average, "Last night" / "Night of ‹date›"
(`nightSub`). Readiness: last night vs the 30 nights before. Coach:
`HealthKitReadStore.dailyHeartRateVariability` returns nightly averages; the profile label
is "Overnight HRV" (was "HRV (SDNN)" — a Fitbit's is RMSSD).

**Tests.** SyncKit 359 (`NightlyHRVTests` 7: window edges, recorded clock vs fallback,
preferred source average, 06:00 completion, 30-night baseline, freshness, off-main-actor;
zone stamped on the sample); GoogleHealthClient 59 (offset decoded, bad/absurd rejected);
app: tile names the night. Mutants, each caught: reading's zone ignored; daytime counted;
all sources blended; in-progress night taken; baseline includes the night; stale night
taken; zone not stamped; offset bounds dropped; label always "Last night".

## WP-66 — One style for the either/or settings

Owner request: make "Prefer workouts already in Apple Health" match the Sleep source selector.

`ThemedSegmentedRow` (ThemedChrome) is now the one either/or settings row: title beside a
`ThemedSegmentedControl`, stacking under the title at large sizes. Sleep source uses it
(snapshots re-recorded pixel-identical), and the workout toggle became **Workout source:
Apple Health | Keep both** (`WatchPriorityPreferences.options`, still the same stored Bool;
Apple Health = on, the default). The explanation below it is rewritten for the new labels.

At AXXXL "Apple Health | Keep both" was wider than a phone, so the segments ran off the
screen and clipped the title. `ThemedSegmentedControl` now stacks its segments vertically,
full width, when they don't fit side by side (`ViewThatFits`); Sleep source still fits and
keeps its horizontal layout.

Tests: 4 new workout-row snapshots (light/dark × XS/AXXXL), inspected; the sleep-row
snapshots are unchanged.

## WP-67 — Tab switches mid-sync hung the app (unbounded LocalSample queries)

Owner report (twice, crash report pending): while a sync runs, Data → Settings → Data →
Today hangs on the last step and the app dies. A hang then death is the watchdog killing a
blocked main thread, not a code crash.

**Cause (pending the crash report to confirm).** Three tabs `@Query`-ed every `LocalSample`
on the main thread. Active Minutes arrive per minute (~1,400 rows a sync), so the table holds
tens of thousands of rows, and SwiftData re-runs a `@Query` after every store save. Since
WP-52 a sync saves after every day's span, and since WP-63 three types sync at once. So a
mid-sync tab refetched the whole table on the main thread again and again.
- **Today** fetched them all to read `first?.source` (the header's device name). Now a
  `fetchLimit = 1` descriptor.
- **Data** fetched them all and recomputed each in-app row's 30-day trend on every render,
  decoding every payload's JSON. Now `LocalRowSummarizer` (a `@ModelActor`) fetches each type's
  last 31 days plus its newest sample on a background context and returns a `LocalRowSummary`
  (trend or event count, last sample); the tab reloads summaries on appear and when a Sync Now
  starts or finishes, like the Apple Health trends. `DataTrendText.local` formats a summary.
- **Activities** fetched them all to keep exercise sessions. Now the query filters to
  `exercise`.

**Not changed, flagged.** `KnowledgeStore.refresh` (main actor) also reads 30 days of local
samples; its trigger is throttled to once an hour, so it's not the per-save cost, but it's the
next main-thread load to move if the crash report points there.

**Tests.** Trend tests moved to `LocalRowSummary.make` + `DataTrendText.local(summary:)`; the
summarizer runs on its actor against an in-memory store (recent window, newest sample, event
count, empty type); Today's header query is pinned to one row. Mutants caught: unbounded header
fetch; newest sample not read.

## WP-68 — In-app sample upserts: one fetch per batch, unchanged rows untouched

Owner report after WP-67: tab switches were smooth at first, but later in the sync switching
to Today still hung. Candidates checked: the hourly knowledge refresh (timed on the simulator:
0.4 s for a month of per-minute Active Minutes rows — a stutter, not a watchdog hang) and
Today's appear-time work (all asynchronous HealthKit queries). The remaining load on the
shared store is the sync's own in-app sample writes: SwiftData serializes contexts through
one store, so a long background fetch or save holds up the main thread's queries — and
Today runs fresh ones on every switch (the tab rebuilds).

`PagePipeline.upsertLocalSample` fetched once per point (~4,300 per-minute Active Minutes
rows per sync, the 72 h lookback) and reassigned every field of existing rows. A test proves
SwiftData marks an equal-value assignment as a change, so every re-pulled row was rewritten
each sync. Worse, the payload was encoded without sorted keys: equal content serialized in a
different key order and compared as changed, at random (the new no-change test failed 4 of
5 clean runs until the encoder sorted keys).

`upsertLocalSamples` (one batch per span/chunk): existing rows fetched in slices of 500 IDs,
fields assigned only when they differ, payloads encoded with `.sortedKeys` by one encoder,
in-batch repeats update the row inserted for the first occurrence. The single-point entry
delegates to it (failure paths still count per point). Rows written before this re-encode
once with sorted keys on their next re-pull.

Not confirmed as the hang's cause: the owner will share the device's watchdog report
(Settings → Privacy & Security → Analytics & Improvements → Analytics Data).

**Tests.** SyncKit 362 (`LocalSampleUpsertTests` 3: re-upserting unchanged points changes
nothing; a changed point updates its one row; repeats and slice boundaries insert once and
re-insert nothing). Mutants, each caught: unconditional reassignment; unsorted keys; in-batch
inserts untracked; first slice only; a changed payload ignored.

## WP-69 — The tab-switch hang: a render loop through UserDefaults (reproduced, fixed)

Owner report: still hanging after WP-67/68; two watchdog reports (`0x8BADF00D`, scene-update,
~10 s of main-thread CPU in each). Symbolicating build 33's offsets against a local Release
build (identical `__TEXT` size, coherent frames) put the main thread in `TodayView.body` →
`syncStatus`. The main thread was busy, not blocked — so something re-rendered Today over
and over.

**Reproduction.** A new `-HLStressVolume` launch flag: a volume stub (per-minute Active
Minutes, 5-minute Zone Minutes, 150 ms per request, `StubGoogleReconcileClient(volume:)`), a
seeded 60-day history, and — crucially — no `-UITest` prefix, so the production-only
behaviours stay on. `SyncStressUITests` taps Sync Now and cycles Data → Settings → Data → Today,
timing each arrival. Under `-UITest*` flags it never hung (the iCloud change monitor and the
knowledge trigger don't start there — which is how this escaped every test); with
`-HLStressVolume` the app stopped answering UI queries. An `xctrace` Time Profiler recording
of the hung app: main thread 100% running for 25 s.

**The loop, from the recorded stacks, all synchronous inside one render.**
1. `HomeView.body` builds `TodayView`; `TodayView.init` built a `ReadinessScoreHistory`.
2. `ReadinessScoreHistory.init` removed the retired history key (WP-59) — a defaults write,
   posting `UserDefaults.didChangeNotification` synchronously, mid-render.
3. `CloudSyncChangeMonitor` handled it on the spot (`queue: .main` from the main thread):
   `noteLocalPreferencesChange()` read and wrote the iCloud engine's observable state
   inside `HomeView.body`'s observation tracking, and a write invalidated HomeView → back
   to step 1. (Which property closed the cycle wasn't pinned down: not the settings
   reloads — `@Observable` skips notifying on an equal `Equatable` assignment, which a
   mutant confirmed.)

**Fixes (the loop needs both a write in the init and the handler running inside the
render; each fix removes one).**
- `ReadinessScoreHistory.init` is side-effect free; the retired key goes in a one-time launch
  task (`removeRetiredHistory`, `OneTimeTask`). TodayView's providers are shared statics (each
  struct instance built its own `HKHealthStore`).
- `CloudSyncChangeMonitor` defers `noteLocalPreferencesChange` to its own main-actor turn
  (`Task { @MainActor … }`), so a defaults write can never run it inside a render.

With the fix the stress test's Today arrivals match the no-sync baseline (~1.4 s, the UI
test's own overhead).

**Tests.** `SyncStressUITests` is the regression test (fails with the fixes undone: timed
out evaluating UI queries). `buildingAHistoryWritesNothing` (no defaults notification from
the init). Mutants caught: the init writing again; the fixes undone (stress test). A
reload-guard fix was tried and dropped: its mutants survived because `@Observable` already
skips equal assignments.

**Follow-up (owner: keep suite runs from growing).** `SyncStressUITests` costs ~30 s+ per
run, so it skips unless `HL_RUN_STRESS=1`; `make stress` sets it (through xcodebuild's
`TEST_RUNNER_` prefix) and runs only that test. The pinned-simulator lookup moved to
`scripts/pinned-simulator-udid.sh`, shared by `make test` and `make stress`. Every other test
these WPs added is a unit test measured in milliseconds.

## WP-70 — Knowledge refresh: local samples read off the main actor

Follow-up from WP-67/69. `KnowledgeStore.refresh()` (main actor, fired at most hourly by
store changes, and on coach warm-up) fetched every `LocalSample` in its window on the main
actor and decoded their payloads there: a month of per-minute Active Minutes, 0.4 s on the
simulator (timed in WP-68), longer on a phone — a stutter whenever it fired.

`LocalKnowledgeReader` (a `@ModelActor`, CoachKit) now fetches the exercise sessions in the
workouts window and each local-only type's samples in its window, and derives the local-only
profile fields there, returning plain values (`ExerciseSupplement`s, `ProfileField`s). The
store keeps the HealthKit reads, the merge and the save. Same bounds and failure posture as
before (windowed and upper-bounded at `now`; a fetch failure propagates rather than erasing
fields). To run off the main actor, `KnowledgeDerivation`, `ExerciseSupplement`,
`sumPayloadValues` and CoreModel's `ProfileField` are `nonisolated` (pure value code that the
packages' default main-actor isolation had pinned).

**Tests.** CoachKit 202 (all existing refresh tests unchanged and passing;
`LocalKnowledgeReaderTests` reads both windows on the reader's actor). Mutants: dropping the
exercise window caught; dropping the local fetch's upper bound survives by design —
`localOnlyField` filters `start <= asOf` itself, so the fetch bound only avoids reading rows
that would be discarded.

## WP-71 — Sync resilience: background time for Sync Now, one retry for network drops

Second half of the sync-speedup list.

**Background time.** Leaving the app during Sync Now cut off the types in flight; they
failed and waited for the next sync. `ForegroundSync.start` now holds a UIKit
background-task assertion for the whole run. If iOS's time runs out first, the expiry
handler cancels the run: the engine records the types in flight as `cancelled`, not
failed, and `SyncSchedule`'s `shouldStart` gate starts nothing further (the same rule as
the background path). The UIKit adapter is `BackgroundTime` (`HealthLoomApp/DI`), shared
with the iCloud flush on backgrounding, which carried its own copy of the token before.

**One retry for transport errors.** `GoogleHealthClient.fetchPage` threw `.transport` on
the first dropped connection, so a Wi-Fi to cellular hand-off failed the whole type. A
transient `URLError` (connection lost, timed out, not connected, can't connect/find host,
DNS) now gets one retry per page after the backoff policy's first delay (~1 s plus jitter).
The classifier is pure (`isTransient`); a TLS failure or bad URL fails at once, as before.
The backoff sleep's cancellation handling is now one helper shared by the 429/5xx path.

**Tests** (all milliseconds; none added to UI tests):
- `ForegroundSyncTests.holdsBackgroundTimeForTheWholeRun` (catches: no assertion, never
  ended, or ended before the last type finished).
- `runningOutOfBackgroundTimeCancelsTheRun` (catches: expiry leaving the run going, or
  types starting after it).
- `ResilienceTests.droppedConnectionIsRetriedOnce` (catches: no retry; retry with no wait).
- `persistentDropThrowsAfterOneRetry` (catches: unbounded retry; the network returns on
  the fourth request, so the mutant fails instead of hanging).
- `transientClassification` (catches: a transient code dropped, non-transient retried).

Mutants caught: start gate removed; expiry a no-op; assertion ended at the run's start;
connection-lost not transient; everything transient; no wait; unbounded retry.

## WP-72 — Today HRV row: last night and the latest reading

Owner request: show both last night's HRV and the current measurement in the Today HRV row.
The headline value stays last night's 8 pm–6 am average (WP-65, the number readiness uses).
The sub line now adds the newest single reading: "Last night · Latest 45 ms · 2:14 PM".
A reading from an earlier day names the day ("Sun 5:50 AM"), so last night's final reading
never passes for today's.

The latest reading comes from the same source the nightly averages prefer
(`NightlyHRV.latestReading`, the sleep-source preference). A Fitbit's RMSSD and a watch's
SDNN are different scales, so pairing a watch spot check with a Fitbit night would compare
unlike numbers. The other device stands in only when the preferred one has no readings,
the same as for a night. No extra HealthKit query: it reuses the readings the night average
already fetched.

**Tests** (milliseconds):
- `NightlyHRVTests.theLatestReadingIsThePreferredSourcesNewest` (catches: the other
  device's reading, an older reading, or a future-dated one shown as latest).
- `TodayHRVRowTests.showsTheLatestReading` (catches: the latest dropped from the row, its
  value or time missing, an earlier day's reading shown by its time alone).

Mutants caught: display not forwarding the latest; no day for older readings; the `now`
filter dropped; oldest instead of newest; source preference ignored.

## WP-73 — Activity detail: summary, route map, and a time plot of every measurement

Owner request: tapping an activity opens a full summary with time plots of every data point
recorded during it, plus a map when the activity has a route.

**Screen.** `ActivityDetailView`, pushed from each Activities row, shows:
- the day, times and source;
- a summary panel (`ActivityEntry.figures`: duration, distance, average heart rate, swim
  location, and the linked Fitbit session's figures under its device's name — still a
  supplement);
- the route on a map (MapKit) when Apple Health has one;
- a chart per metric recorded during the activity (Swift Charts), with one line per device
  and each device's headline figures above the chart.

**Data.** `ActivityDetailProvider` reads every quantity in `ActivityMetric`'s catalog from any
source, inside the activity's window: heart rate, energy, distance (on foot, cycling,
swimming), steps, running and cycling speed/power/cadence/form metrics, strokes, flights,
breathing rate and SpO₂. It also reads Fitbit's in-app Zone Minutes and Active Minutes
(`ActivityLocalSampleReader`, off the main actor) and the workout's route
(`HKWorkoutRouteQuery`). The HealthKit reads complete in nonisolated handlers, so the series
types are `nonisolated`. The read types onboarding doesn't cover go through a new
`HealthKitAuth.requestRead(objectTypes:)` the first time a detail opens; HealthKit prompts
only for new types. That request is skipped under `-UITest*`.

**Series logic** (`ActivitySeries.swift`, pure):
- Samples count when they start inside the activity; each device gets its own line, in a
  fixed order with fixed colours.
- Amounts (energy, steps, distance) plot as a running total from zero; readings plot as read,
  with an axis fitted to their range.
- Lines thin to ≤240 points (slice means, or the slice's last point for totals); headline
  figures come from every sample. Routes thin to ≤1,000 points, keeping both ends.
- `SleepOrigin` became `Hashable` (SyncKit) so lines can group by device.

**Tests.** `ActivitySeriesTests` (13, milliseconds) — window, device lines, catalog order,
running totals, summary from every sample, thinning, axis domain, display units, headlines,
each metric having exactly one source, route thinning, figures, and the in-app reader. The
Activities snapshot suite gains three detail renders (light/dark XL, light AXXXL; no map,
since MapKit draws nothing off-screen). `ActivitiesUITests` now also opens the detail
(+3 s; no new UI test). Mutants caught: window end inclusive; devices merged; no zero start;
totals averaged when thinned; summary from thinned points; readings axis from zero; reader
ignoring type; speed shown raw.

## WP-74 — Code review fixes (last 10 commits)

All ten findings from the `/code-review last 10 commits` pass.

1. **Readiness blended devices** (`NightlyHRV.baseline`). Each night now keeps the device
   that produced it (`NightAverage`). The baseline averages only earlier nights from the
   same device, so a Watch SDNN night is never scored against a Fitbit RMSSD baseline.
2. **"Latest" from the other device** (WP-72 regression). The Today row's latest reading now
   comes from the device of the night it's shown beside (`latestReading(origin:)`), not the
   preferred device across the whole window.
3. **Stale calendar after a time-zone change.** Today's shared providers (WP-69) and the
   coach's `HealthReadStore` default to `Calendar.autoupdatingCurrent`; `current` is a
   snapshot.
4. **The coach's "latest" was a partial night.** `NightlyHRV.completedNights` keeps only
   nights whose whole 20:00–06:00 window lies inside the query and has ended: not tonight's
   first reading, and not the morning half of the night the window starts in.
5. **Stale Data-tab rows.** The trends and in-app rows refresh on a key built from every
   `SyncState`'s last sync, backfill cursor and item count (a live query), not only Sync Now.
   Background syncs and backfill now refresh them.
6. **Timeouts no longer retried** (WP-71). A timed-out request already waited the whole
   request timeout; waiting again used up a background sync's time.
7. **The skipped count on the last error path.** Every failure-path outcome in
   `SyncEngine.sync` goes through one local builder carrying the item, skipped and suppressed
   counts. The walk's skipped points and the resolver drains now run before the error-row
   fetch, so that fetch failing no longer drops the counts or leaks resolver state into the
   next run. There's no seam that makes the fetch fail, so this path is fixed structurally
   rather than tested.
8. **Hard-coded predicate string.** The Activities query is a static `FetchDescriptor` built
   from `GoogleDataType.exercise.rawValue`.
9. **Public surface narrowed.** In `NightlyHRV`, only what the app and CoachKit call stays
   public: `NightKey` and `startOfEveningDate`; `Reading`'s time and milliseconds (now
   `let`); `NightAverage.milliseconds`; `Snapshot`; `completedNights`; `fetchReadings`;
   `fetchSnapshot`.
10. **Allocation and duplicate work.** Night and day keys are arithmetic on the zone's
    offset at that instant, with no `Calendar` per reading. Today reads one
    `NightlyHRV.Snapshot` per refresh (`fetchSnapshot`, `@concurrent`, off the main actor)
    and shares it between the HRV row and readiness. The morning insight path fetches its
    own.

**Tests** (milliseconds):
- `NightlyHRVTests`: same-device baseline, the review's snapshot scenario, completed nights
  for the coach, and the calendar-free arithmetic against `Calendar` across DST changes,
  half- and quarter-hour zones and pre-2001 dates.
- `ResilienceTests`: timeouts not transient.
- `ForegroundSyncTests.theDataTabRefreshesWheneverASyncLandsData`.
- `ActivitySeriesTests.theActivitiesQueryReadsExerciseSessionsOnly`.

Mutants caught: baseline from any device; latest from any device; coach keeping tonight; coach
keeping the partial first night; offset ignoring DST; first night counted from the start day;
timeout transient; refresh key ignoring item count; query reading the wrong type.

## WP-75 — Fold duplicate Google sessions into one activity

A Hydrow row showed twice in Activities: once as the Hydrow workout with "+ 195 kcal · Google
Health" attached, and again as a standalone "Google Health" entry. Google Health held two
exercise sessions for that one row, and the resolver correctly deferred both to the Hydrow
workout. `ActivityConsolidator` attached only the first linked session and listed any other
session linked to the same workout as its own entry. Its comment said that couldn't happen.
Runs and swims had a single Google session each, so they merged.

- `ActivityConsolidator.consolidate` groups sessions by linked workout. The entry shows the
  most complete session (`mostComplete`: more figures, then longer, then lowest external ID
  so the pick never depends on fetch order), and the rest fold away. Copies linked to an
  unreadable workout surface once.
- The coach's workout count (`KnowledgeDerivation.workoutsField`) counts copies linked to the
  same unreadable workout once. Copies linked to a readable workout were already ignored.

**Tests:** `ActivityConsolidatorTests.twoSessionsLinkedToOneWorkoutFoldIntoItsEntry` (both
input orders) and `twoSessionsLinkedToOneUnreadableWorkoutShowOnce`. `WorkoutsFieldTests
.linkedToAbsentWorkout` now carries two copies.

Mutants caught: keeping the first session and listing the rest; ranking without figures;
counting each copy for the coach.

## WP-76 — One name per source in Activities

The Activities list and detail named sources several ways: "Fitbit" and "Other app" in
chart legends, "Google Health" on figures, a bare app name ("Hydrow") on rows, and
"HealthLoom" (the writer) on imported Fitbit workouts. A single `ActivitySource` now names
every source:

- **Google Health:** Google sessions, and the Fitbit samples and workouts HealthLoom wrote
  to Apple Health.
- **Apple Watch:** the watch.
- **Apple Health:** any other app that saves there.

Rows and the detail header add what recorded it when that says more ("Apple Health ·
Hydrow", "Apple Watch · <watch>"). Chart legends map each sample's `SleepOrigin` through
`ActivitySource(_:)`; `SleepOrigin.deviceLabel` is gone.

**Tests:** `ActivityConsolidatorTests.everySourceIsNamedOneWay`; existing label assertions
now name the constant. The Activities list and detail snapshots were re-recorded.

Mutants caught: another app named Google Health; an import named after HealthLoom.

## WP-77 — Coach reads each workout in full

The coach only saw a count of workouts by type. `getWorkouts` returned "3 workouts in the
last 30 days: 2× Running, 1× Swimming", with no dates, durations or measurements. It now
reaches everything the Activities tab shows:

- **`getWorkouts(days)`** lists each workout, newest first and numbered, with its time, source
  and the Activities figures (duration, distance, average heart rate, the Google Health extras).
  Numbers stay the same whatever window is listed.
- **`getWorkoutDetail(number, measurement?)`** (new):
  - Without a measurement, it gives the overview: figures, every recorded measurement with its
    per-device summary (heart rate, energy, distance, steps, running speed, power, stride,
    vertical oscillation, ground contact time, cycling speed, power and cadence, strokes,
    flights, breathing rate, blood oxygen, zone and active minutes), and splits per km
    (per 100 m swimming, speed on a ride) with heart rate. With no distance, heart rate
    every few minutes stands in for splits.
  - With a measurement (matched loosely: "power", "Ground Contact Time"), it gives that
    measurement per device, by distance and by minute.
- **Size:** each answer is capped (20 splits, 60 time rows) to fit the on-device model, so a
  larger model makes more calls instead. That holds when a quota fallback moves a turn to
  on-device partway through.
- **Privacy:** routes never reach the coach (the reader skips the route read). Excluding
  workouts silences both tools.
- **Access:** the reader never prompts for HealthKit access mid-chat. When the detail screen's
  extra types were never asked for, the answer says that opening an activity grants them.

**Structure:**
- CoachKit gets the reads through `CoachWorkoutQueries`, a required chat dependency, so HealthKit
  stays in the app.
- `CoachWorkoutReader` reuses `ActivitiesProvider`, `ActivityConsolidator` and
  `ActivityDetailProvider` (now `detail(for:includingRoute:)`).
- `CoachWorkoutText` builds the answers.
- `gatedAnswer` is async.
- `KnowledgeStore.workoutsSummary` is gone.
- The tool-set ID is `wp77-chat-v2`.

Also fixed a WP-73 warning that surfaced when `ActivityDetailView` recompiled: the chart
swatch's alignment closure (Sendable) read `@ScaledMetric` view state.

**Tests:**
- `CoachWorkoutTextTests` (7): list window and numbering, overview across devices, splits
  (pace, per-split heart rate, remainder merge), swim and marathon splits, breakdown by
  distance and minute (both devices, amounts), loose names, the access note.
- `CoachToolsTests`: five tools; the workout tools forward clamped days, number and trimmed
  measurement; the detail tool is silenced by the workouts exclusion.

Mutants caught: split averages over the whole workout; no remainder merge; running totals not
differenced; splits never widening; breakdown of the first device only; exact names only;
detail tool ungated.

## WP-78 — Typing indicator in the coach chat

Between sending and the first streamed word the chat showed nothing but the Stop button, and
WP-77's tool calls made that gap seconds long. Now:

- **While the coach responds**, a typing bubble sits at the end of the transcript: three dots
  pulsing in turn, beside what it's doing. That's "Thinking…" or, while a tool runs, the tool's
  own label: "Looking through your workouts…", "Reading workout 2 (ground contact time)…",
  "Reviewing your sleep…".
- **Once text streams**, bare dots stay under it until the reply ends. The label comes back if
  a tool runs mid-reply.
- **Accessibility:** the dots are still under Reduce Motion, VoiceOver reads the label
  (`chat.activity`), and the dots sit beside the label's first line at any text size.

**Structure:**
- CoachKit's `ReportingTool` wraps every tool in `CoachTools.all(store:workouts:activity:)`. It
  reports `began`/`ended` with the tool's label around each call, including failed ones, and
  forwards the tool's name, description and schema untouched.
- The chat view model keeps the running labels (`toolActivity`, newest last) and clears them
  when the turn ends.
- `CoachActivityIndicator` drives `CoachActivityBubble` from a timeline.
- The tool-set ID is `wp78-chat-v3`.

**Tests:**
- `CoachToolsTests`: every tool reports; begin and end around a failing call.
- `CoachChatViewModelTests.activityLabelFollowsTools`.
- `CoachSnapshotTests` (new; light, dark, AXXXL).
- `CoachUITests` checks the indicator is present while a reply streams.

Mutants caught: the oldest tool named; one end clearing every same-named call; no end
reported on failure.

## WP-79 — Units chosen per measurement

Units followed the phone's region with one metric/imperial switch, which only Today's weight
and distance rows honoured. Activities, its charts and the coach's workout answers were
always km, km/h and kcal, and a swim's distance showed in km. Settings now has a Units
section with one choice per kind of measurement:

- **Weight:** kg / lb (Today, Data tab).
- **Distance:** km / mi, which also sets speed (km/h / mph) and pace (/km / /mi). Covers Today,
  Activities rows, figures and charts, and the coach's splits.
- **Pool:** m / yd, for swim distance on rows, figures and charts, and swim splits per 100 m or
  100 yd.
- **Energy:** kcal / kJ (Today, Activities, charts, the coach).
- **Stride, bounce:** m, cm / ft, in, for stride length and vertical oscillation.

A kind never chosen follows the region: US imperial, the UK miles with metric for the rest,
everywhere else metric. It keeps following the region until the user picks. Stored values
never change, only what's shown. Device-local.

**Structure:**
- `UnitPreferences` (value type, conversions and symbols) and `UnitSettings` (observable store,
  one defaults key per kind) replace `UnitSystem` in the app's formatters.
- The app root hands the preferences to every view as `\.unitPreferences`, and snapshots pin
  their own. The coach's workout reader reads them per call.
- `ActivityMetricSeries` carries the units its values were converted to, so a value can't be
  labelled in another unit.
- `ActivityDetail` keeps raw samples, and the detail screen converts them as it draws, so a
  change redraws an open chart.
- `ActivityFormat.distance(_:units:inPool:)` and `.energy(_:units:)`.
- `ThemedSegmentedRow` stacks leading, not centred, at large text sizes; this also fixes the
  Sleep source and Workout source rows.

**Not changed:** the coach's context still says metric or imperial by region. Its profile states
no distances or weights, and the workout tools name their units.

**Tests:**
- `UnitPreferencesTests` (region defaults; choices persist one kind at a time).
- `ActivitySeriesTests.valuesFollowTheChosenUnits`.
- Imperial and pool cases in `formatsDistanceAndTotalDuration`.
- `TodayMetricFormatterTests.energyAndDistanceFollowTheChosenUnits`.
- `CoachWorkoutTextTests.splitsFollowTheChosenUnits`.
- The Units panel snapshot (new), and the Sleep source row at AXXXL re-recorded.

Mutants caught: swims measured in road units; a choice not saved.

## WP-80 — Say that the Data tab's values are averages

Weight read 98.1 kg on the Data tab and 97.3 kg on Today, which looked like a stale row. Both
read Apple Health across every source. Today shows the latest reading. The Data row's value
is the average of the last 7 completed days, which leaves out today and so this morning's
weigh-in. The "7d avg" label sat only on the smaller comparison line.

"Your Data" now carries a two-line note under its heading: "Values are 7-day averages of
full days." / "Today page shows the latest readings." It explains only the numbers:
the page is about syncing with Google, so it doesn't name Apple Health, where the averages
come from. `ThemedSectionHeader` takes an
optional note. Headers without one are unchanged; the snapshots with section headers still
match.

**Tests:** `DashboardUITests` checks the note. It's a presence check on copy, so no mutant
was run.

## WP-81 — Open the Data tab on its last known numbers

The Data tab opened with "No recent data" in every row and filled in about 5 seconds later.
The rows' 7-day averages lived only in the view's state. The Apple Health queries and the
local-sample fetch behind them take a few seconds, so every launch started empty.

`DataTabValues` (on `AppEnvironment`) now holds the rows' values and saves them to the app's
defaults. A launch shows the last saved values at once, and each refresh replaces them when it
lands. It saves raw averages and counts (`DataTabSnapshot`), not strings, so a unit or locale
change formats them like fresh values.

The wipe flow's defaults reset erases the saved values. `update` does nothing once a wipe has
latched, so a refresh finishing after the wipe can't write them back. UI-test launches keep the
values in memory only, so no launch opens on another launch's numbers.

The refresh also changed:
- The Apple Health trends and the in-app summaries now load side by side, not one after the
  other.
- A refresh that a newer one replaced drops its result, rather than landing after it.

**Tests:** `DataTabValuesTests`:
- `lastValuesOpenTheNextLaunch` (unreadable saved data starts empty).
- `nothingIsKeptOnceAWipeLatched`.

Mutants caught: values shown but never saved; a save after the wipe latched.

## WP-82 — Reach back one day, not three, for heart rate

Heart rate syncs were slow. Each run is incremental, but it starts 72 hours before the last
sync (architecture.md D3), so late watch uploads still land. For heart rate, that meant
re-downloading and re-checking roughly 12–16k readings each run to find a few minutes of new
ones. Heart rate's lookback is now 24 hours (`SyncConfiguration.heartRateLookback`).
Sleep keeps 7 days, and every other type, including the other dense streams, keeps 72 hours.

The trade-off: readings a watch uploads to Google more than a day late fall outside the
window. A Historical Backfill still picks them up.

**Tests:** `SyncEngineTests.heartRateReachesBackOneDay`. The existing steps tests pin 72 hours
for the other dense streams.

Mutant caught: heart rate falling back to the 72-hour default.

## WP-83 — Xcode 27 everywhere, and no warning slips through

Main's CI (run 227, 2fd618c) was green with 24 Swift compiler warnings in its log, all in
`HealthLoomUITests`: `InsightUITests` and `WipeUITests` had helpers without `@MainActor` that
call XCTest's MainActor-isolated APIs (`descendants(matching:)`, `tap()`, `isHittable`, …).
The compile was passed `-warnings-as-errors` (in the logged driver command) and still
reported these as warnings, so the build passed. AGENTS.md §1.2 counts that as red.

- **The warnings:** the four helpers carry `@MainActor`, like every other UI-test helper.
- **The gap:** `scripts/no-compiler-warnings.sh <log>` fails on any `path:line:col: warning:`
  or `ld: warning:` line in a build log. Every CI package job, the app job and `make test`
  tee their build output through it. `make test` keeps its logs in `build/test-logs`
  (ignored, removed by `make clean`). Checked against run 227's log: it lists the 24
  warnings and exits 1; with them removed it exits 0, and an empty log exits 1.
- **Toolchain:** the package `swift test` jobs ran Xcode 26.4.1, a different compiler from
  the app's and from local `make test` (Xcode 27). They now run on the `xcode-27` image with
  Xcode 27.0 (`XCODE_APP` in ci.yml, shared with the app job), and the package cache key
  names the toolchain so a 26.4.1 `.build` is never restored. The regular `macos-26` image
  still tops out at Xcode 26.6 (actions/runner-images#14404), so moving back is still open.
- **Manifests:** `swift-tools-version: 6.4` in all five packages.
- Comments and docs follow: ci.yml, Makefile, project.yml (comments only, so the generated
  project doesn't change), the plan's Toolchain note and WP-38 checklist, README
  requirements, AGENTS.md §1.2.

**Not done here:** re-testing the self-skipped HealthKit-sheet test on the 27.0 runtime.

**Verification:** this branch was written in a Linux container with no Swift toolchain, so
the build and tests are verified by CI on the PR, not locally.

## WP-85 — Claude tier live

WP-28b removed the Claude adapter in September: package 0.1.4 needed
`Transcript.CustomSegment`, which CI's July-beta SDK lacked. Since WP-83 every CI job builds
with Xcode 27.0, and the package is at 0.2.3 (2026-10-07), built for Xcode 27 beta 5 and later
and no longer naming that symbol. The tier is back, on the current API, and live.

**What the user gets:** Settings → AI Models → Claude, with their own Anthropic key. Consent
and the key check work as WP-29 built them. Chat's tier menu offers Claude once it's on.

- **Models:** the picker offers the package's constants, `.opus5_5` (default), `.sonnet5_5`
  and `.haiku5_5` (`ClaudeTier.models`). `CloudModelOptions` reads the same table. A stored
  pick the table no longer lists (a Claude 4.x ID from WP-29) resolves to the default for the
  row and for dispatch alike (`CloudModelOptions.resolvedModelID`).
- **Refusal fallbacks:** the API's default substitute (`.serverDefault`) on Opus 5.5 and
  Sonnet 5.5. Haiku 5.5 sends none, because the API rejects the field for it.
- **Key check:** the WP-29 one-token check now runs on Haiku 5.5 (`ClaudeTier.keyCheckModel`),
  the cheapest model. Any model proves the key.
- **Key read:** `ClaudeCoachSession` holds no key when the factory builds it. Its first answer
  reads the key from the Keychain and builds the real session, which later turns reuse. No key
  fails the turn with `.missingCredential` and leaves the session unbuilt, so a key entered
  afterwards works on the next turn. Warm-up doesn't read the key.
- **Errors:** package credential errors become `CoachError` at the source
  (`CoachError(claudeError:)`), so the streaming path, which the orchestrator doesn't normalize,
  names a revoked key ("re-enter it in Settings") the same way `respond` does.
- **Scope:** chat only. `InsightTierRouter` takes no BYO-key input, so morning insights can't
  reach Claude. No Anthropic-hosted tools are configured; the launch-gate grep still finds no
  mention of that parameter in production code.

**Structure:**
- CoachKit: `CoachSessionFactory(providers:)` wires off-device tiers beside the built-in
  on-device arm. Unlisted tiers stay `UnwiredTierSession`, and an `.onDevice` entry is ignored.
  Each `Provider` has a `configuration` (Claude's is the resolved model ID). The configuration
  is now part of the conversation cache key and is handed to the build, so changing the model
  in Settings starts a new session on the new model instead of reusing the old one.
  `makeProviderSession(model:instructions:tools:)` is public so the app can build a
  `LiveCoachSession` over `ClaudeLanguageModel`.
- App: `ClaudeTier` (model table, fallbacks, model construction, error table) and
  `ClaudeCoachSession`, both in `HealthLoomApp/Coach/CloudTiers/`. `AppEnvironment` wires the
  provider in the live coach mode only, with Claude in `wiredTiers` and in
  `ModelCatalog.live(liveTiers:)`. The UI-test modes keep every cloud tier fail-closed.
- **The remote package returns:** `project.yml` adds `ClaudeForFoundationModels` at exactly
  0.2.3, app target only. Xcode builds remote packages with `-suppress-warnings`, which would
  hide their warnings and conflicts with `-warnings-as-errors`. `make test`, `make stress` and
  the CI app job pass `SWIFT_SUPPRESS_WARNINGS=NO` (the fix the owner found in WP-28b), so the
  package's warnings surface, promote and fail the build, and the WP-83 log check sees them.
  AGENTS.md §1.3, the Makefile, project.yml and ci.yml describe this together.
- `HealthLoom.xcodeproj` was regenerated with XcodeGen 2.46.0 built from source on Linux. Run
  on main's `project.yml`, that build reproduced the committed project byte for byte before it
  was trusted here.

**Tests:**
- CoachKit: `providersRouteByTier` (a provider serves only its own tier, the rest stay
  fail-closed) and `providerConfigurationKeysTheCache` (a model change builds a new
  conversation session).
- App, `ClaudeTierTests`: the model table pin; stale stored models resolve to the default;
  fallbacks per model; construction carries the model, no hosted tools and the default base
  URL; the error table.
- App, `ClaudeCoachSessionTests`: no key fails without building and a later key works; an
  empty key counts as missing; the key is read once per session; a package error mid-stream
  arrives as the named coach error; warm-up reads no key.
- `AIModelsViewModelTests.modelPicker`: a stale Claude 4.x pick shows as the default.
  `CloudKeyValidatorTests` pins the key check's model to `ClaudeTier.keyCheckModel`.

**Verification:** written in a Linux container with no Apple toolchain, so the build and
tests are verified by CI on the PR. Real generation against Anthropic needs a device and a real
key (test plan §7) and hasn't been done.

## WP-86 — The coach measures the conversation, says why it stopped, and remembers the tier

The owner hit "The coach couldn't reply. Provided 10,890 tokens, but the maximum allowed is
8,192." on the second turn of an on-device chat, with Claude enabled. Three causes:

- **The chat had reset to on-device.** `selectedTier` lived in memory, so every launch started
  on-device whatever the user last picked.
- **The on-device transcript outgrew the window.** The per-turn budget (`ContextAssembler`,
  ~4K) bounds one turn: instructions, this turn's context and the message. The conversation
  session also carries every earlier turn, each with its own full context block, so two turns
  can exceed the iOS 27 on-device window (8,192). Nothing measured the transcript.
- **The framework's text reached the screen.** `CoachOrchestrator.stream` returned the
  session's stream un-normalized, so `LanguageModelError` rendered as its debug description,
  token counts included (D11).

**What changed:**
- **Measured before sending (on-device):** `CoachSession.contextFit(adding:)` reports
  transcript plus prompt, counted by the model's tokenizer
  (`SystemLanguageModel.tokenCount(for:)`), against `contextSize`, keeping
  `ContextFit.responseReserve` (1,000) free. `prepareTurn` turns a non-fit into a
  `conversationFull` offer: the owner chose "stop and offer" over retrying silently. Provider
  sessions return nil and send; offers stay on-device-only, as for the budget check. A
  quota-fallback turn that doesn't fit throws `contextOverflow(offerEscalation: false)`.
- **Start fresh:** the offer, or a mid-reply overflow, shows a Start fresh action.
  `CoachSessionFactory.resetConversation(for:)` drops that tier's session only, and the
  unanswered message goes back in the composer. The visible transcript stays.
- **Stream errors normalized:** the live stream passes failures through `normalize` (cancellation
  excepted). `normalize` now keeps a session's own `CoachError` instead of wrapping it in
  `.underlying`, which buried the Claude adapter's `missingCredential` copy on the `respond`
  path. `CoachChatViewModel.replyErrorMessage(_:on:)` has copy for every `CoachError` case.
- **Tier remembered:** `TierSettingsStore.chatTier` persists the last pick. The chat starts on
  it; `onAppear` still clamps to an enabled tier without forgetting the pick. `resetAll` clears
  it, and UI-test launches clear it so one test's pick can't serve the next.

**Not changed (follow-ups):** the per-turn budget constants (4K / 32K / 100K) are still the
design-time working figures; the SDK now exposes `contextSize`, so they can come from the
model. Each turn still re-sends the full health context, so on-device conversations with a
large profile will usually reach `conversationFull` on the second turn; sending the context
once per conversation is the change that lengthens them.

**Tests:** CoachKit (8): a full conversation offers on both paths and sends nothing; a fitting
or unmeasured one sends; cloud tiers never offer on fit; the suppressed arm throws; the reserve
boundary; stream failures normalize; cancellation passes through; a session's `CoachError`
survives `normalize`; the per-tier reset. App (5 + 1 extended): the offer row and Start fresh
state; Start fresh rebuilds the session and refills the composer; a real
`LanguageModelError.contextSizeExceeded` mid-reply renders tier copy without the token counts;
the picked tier survives a relaunch; a disabled remembered tier clamps without being forgotten;
`chatTier` round-trips and `resetAll` clears it. Mutants: removing the stream normalization
fails the normalization test; removing the fit check fails both conversation-full tests.

## WP-87 — Every reply says who answered it

Asking the coach which model it is proves nothing: a model knows only what its instructions
say, and the coach's name none. The owner wanted proof that a reply came from Claude.

**What the user gets:** under every coach reply, always visible, "Served by" and the tier.
For a Claude reply the caption adds the model ID Anthropic's API reported serving it,
verbatim: "Served by Claude (your key) · claude-opus-5-5". The ID is the API's, not a name the
app maps it to. After a refusal handover it is the fallback model that finished. WP-30's
trace badge moves out of the "What did the coach see?" expander into this caption.

- **Source of the ID:** ClaudeForFoundationModels 0.2.3's public
  `Transcript.Response.claudeModelID` (the `message_start` model, or the last handover's
  `toModelID`). The package's stored record is opaque and stays unread.
- **Seam:** `CoachSession.servedModelID()`, a requirement (no default). `LiveCoachSession`
  reads its latest `.response` entry through a reader its builder passes
  (`makeProviderSession(servedModelID:)`); on-device passes none and reports nil.
  `ClaudeCoachSession` forwards to its built session. `StreamTurn.live` carries a
  `servedModelID` closure, since only the serving session knows, and only after the stream.
- **When it's recorded:** only for a reply that streamed to the end. After a failure or a
  stop, the session's latest response is still the previous turn's, so a partial reply gets
  no model rather than a wrong one.
- **Storage:** `ChatTurn.servedModelID: String?`, a new optional property (lightweight
  migration). iCloud chat sync carries role/content/date only, so it isn't synced.
- **Copy:** `CoachChatViewModel.servedByCaption(for:)`; nil for user turns and for turns
  with no recorded tier (WP-30 F2's "no bare Served by" rule).
- Also fixes WP-86's insertion of `ClaudeCoachSession.contextFit` between `prewarm`'s doc
  comment and `prewarm`.

**Tests:** CoachKit: a live turn reports the serving session's model. App: a completed reply
records the reported model and the caption shows it; a reply that failed mid-stream records
none (mutant: reading the model regardless fails it); the caption shows only for assistant
turns with a recorded tier. `LiveCoachSession.servedModelID()` itself needs a real provider
response, so it is checked on device.

## WP-88 — A denied Health type no longer stalls exercise sync or duplicates activities

**What the user saw:** Activities listed each Google Health run/swim again next to the Apple
Watch workout it duplicates. The sync log showed every `exercise` run failing with HealthKit
`Code=4 "Not authorized"` after "N deferred to Apple Health".

**Cause, from the log + code:** the first failing run reported `50 item(s) · 10 deferred` —
two full 25-session pages, then a throw on page 3, so the failure was a workout save
(`PagePipeline` → `saveWorkout`), not the cleanup in `beginRun` (that would report 0/0).
Workouts themselves saved (40 that run), so an attachment type was denied (a
cycling/swimming/rowing distance bucket; walking/running distance and active energy write
fine in their own runs). Every run then failed on the same session with the cursor frozen,
and the failure path drained the deferred-session links without applying them — while still
committing the completed pages' `LocalSample` rows. Those rows stayed unlinked, and the
Activities consolidator, which trusted only the stored link, listed them standalone.

- **Writer:** `HealthStoreProtocol.sharingStatus(for:)` (real: `authorizationStatus(for:)`);
  `HealthKitWriter.canShare`. `saveWorkout` attaches a distance/energy sample only for a
  `.sharingAuthorized` type; the value already rides the workout metadata.
- **Pipeline:** with workouts themselves not writable, an unmatched session is kept as a
  `LocalSample` (standalone in Activities) instead of failing the run.
- **Failure path (SyncEngine + Backfill):** links are applied to exactly the rows the catch
  commits (`PagePipeline.committedLinks`); the throwing page's links are still dropped, so
  round-9 item 7's stale-link-on-a-survivor stays fixed.
- **Activities:** a session with no usable link folds into the readable non-HealthLoom
  workout the resolver's own `WatchCoverageIndex.matchingWorkout` matches; a session that
  HealthLoom also imported as a workout (same external ID) isn't listed twice.
  `WorkoutSummary.externalID` replaces the stored `isHealthLoomImport` (now derived).

**Tests:** SyncKit: denied swim distance / undetermined energy left out, workout still saves
(the builder double refuses what the store's status table denies); end to end, a denied
attachment neither fails the run nor drops the deferred link; workouts denied keeps the
session local; a failed run links the rows it commits; the backfill round-9 test now pins
both sides (committed row linked, throwing page's survivor not). App: unlinked and
stale-linked sessions fold into the matching watch workout; a non-overlapping one stays
standalone; an imported session lists once.

**Not done (follow-ups):** a type whose share is denied still reports a permanent error
when the run's existence query fails (`respiratory_rate_sleep_summary` in the same log);
Activities reads 30 days of workouts but every stored
session.

### WP-88 (cont.) — launch-time permission catch-up + `needsPermission` status

The user confirmed every toggle in iOS Settings › Health › HealthLoom was on. iOS lists
only the types an app has requested, so the refused types were most likely **never asked
for**, not denied. Examples are the workout-attachment distances that `includingWorkoutShare`
adds, and types added after onboarding. The app asked only at onboarding or from the
manual Settings button.

- **Launch catch-up:** `HealthKitAuth.needsShareAndReadRequest` asks
  `statusForAuthorizationRequest` about exactly the sets `requestShareAndRead` would
  request. Both go through the shared `shareAndReadRequest`. `RootView` runs it once
  `HomeView` appears, on onboarded, non-UI-test launches, and shows the system sheet only
  for `.shouldRequest`. `SyncPreferences.requestHealthSharing` is now the single request
  used by onboarding, Settings and the launch check.
- **`needsPermission` status:** `HealthKitWriterError.init(wrapping:)` maps HK codes 4/5
  (`errorAuthorizationDenied`/`NotDetermined`) to `.notAuthorized`. `SyncEngine` records
  `SyncStatus.needsPermission`, clears `lastError` and holds the cursor; a later run with
  access retries the span. The dashboard row and the Sync Log show
  `SyncStatus.needsPermissionText` as the single copy. Background tasks treat the status as
  success, because retrying won't help without the user.

**Tests:** codes 4/5 classify as `.notAuthorized`, while other HK codes stay `.underlying`
(the lock and redaction tests no longer use code 4 as their "other" example). An
authorization refusal reports needsPermission with no error and no cursor advance. The
exporter prints the guidance. The launch check asks about the same sets the sheet
requests, and asks nothing without health data. Background success includes needsPermission.

**Backfill + first sync (same PR):**
- `BackfillCoordinator` classifies `.notAuthorized` as SyncEngine does. A chunk returns
  `.suspendedNeedsPermission`, records `backfillStatus = needsPermission` with no error, and
  holds the cursor. The loop treats it as a stable no-work outcome, like disabled, so it
  exits instead of retrying every 2 s; `BackfillView` restarts it via `start()`.
- `BackfillTypeStatus.lastError` became `issue: Issue?` (`.error(String)` /
  `.needsPermission`), so a row can't be both. `lastError` stays as a derived read.
  `BackfillCoordinator.issue(for:)` switches over `SyncStatus` exhaustively.
  `BackfillTypeRow` shows `SyncStatus.needsPermissionText` in plain secondary text with no
  attention bar.
- `FirstSyncView`: the new `FirstSyncRowState` maps `SyncStatus` exhaustively. A
  needs-permission type reads `SyncStatus.needsPermissionLabel` with no rust bar, and the guidance appears
  once under the rows.

**Tests (backfill + first sync):** a backfill authorization refusal suspends for
permission, records no error, holds the cursor and reports `.needsPermission`. The row
issue follows the persisted status. A permission-blocked loop exits. Each `SyncStatus`
maps to its first-sync row.

Nothing here was compiled locally (no Swift toolchain in this container), so the PR's CI
is the first build.

### WP-88 (review round 1 fixes)

Review of PR #98 (F1–F7):

- **F1 + F2 (permanent loss):** `HealthKitWriter.shareAccess(for:)` replaces `canShare`
  and separates `.denied` (a final choice) from `.notAsked`, which the launch catch-up
  will ask. Both treat an unknown future status as `.notAsked`.
  - Never-asked Workouts: the pipeline throws `.notAuthorized`, the run reports
    `needsPermission` and the cursor holds. Before this, the session was kept local and
    the cursor moved past it, so it never reached Apple Health.
  - Denied Workouts: the session is still kept local. Backfill's restart-history walk
    is the recovery path.
  - A never-asked distance/energy type: `saveWorkout` throws `.notAuthorized` before
    `beginCollection`, instead of saving the workout without the attachment for good.
- **F3:** the retroactive cleanup sweeps only types the app can write. With Workouts not
  writable, the exercise sweep waits. The stream branch skips a non-writable type. The
  test double's `deleteObjects` now refuses a non-authorized type, as HealthKit does.
- **F4:** a locked device during backfill is a stop (`.suspendedCancelled`), the same
  test as in SyncEngine's catch.
- **F5 / F6:** single-source copy:
  - `SyncStatus.healthSharingButtonTitle` is the Settings button title and is named by
    the guidance.
  - `SyncStatus.needsPermissionLabel` opens the guidance and labels the first-sync row.
  - SyncTypeRow's status dot compares against `SyncStatus.ok.rawValue`.

**Tests:**
- A never-asked energy type holds the workout before anything is built.
- Never-asked Workouts hold the run as needsPermission with no local row and no cursor
  move.
- The cleanup skips a denied distance bucket, skips entirely with Workouts off, and the
  stream cleanup skips a denied type.
- A backfill lock is a stop with no error.
- The guidance names the button and opens with the label.

**Not verified locally:** there is no Swift toolchain here (F7). CI is the build of record.

### WP-88 (review round 2 fixes)

- **N1:** the exercise cleanup keeps a HealthLoom workout whose own attachment sits in a
  bucket the app can't write.
  - Why: attachments are found only through their workout, so deleting it stranded the
    sample for good. The workout is removed with its attachment once the bucket is
    writable again.
  - HealthKit lets an app read what it wrote, so the check reads the bucket. An
    unreadable bucket keeps every conflicting workout that run.
  - Corrected comments: `HealthKitAuth`'s "deletion requires no share grant" was wrong.
    Apple documents the code-4 refusal for saves; deletes are treated the same as the
    safe reading, and the wipe's `deleteAllAppData` throws such a refusal.
- **N2 + N5:** SyncKit's `SessionWorkoutMatcher` (in `WatchCoverage.swift`) is now the
  single session→workout rule.
  - Placement order (since R2): a readable link, then imported-as-workout, then a coverage
    match (watch priority on, X3), then an unreadable link, else standalone.
  - Used by the Activities consolidator and by the coach's `workoutsField`.
    `WorkoutRecord` gained `externalID` and `ExerciseSupplement` gained `end`.
  - A padded date-span check runs before the per-window coverage scan.
  - `WorkoutSummary.coverageWindow` was removed.
- **N3:** the launch Health grant starts a manual sync through
  `ForegroundSync.startManualSync`. It is the Data tab's Sync Now entry too, so both share
  one set of gates (wipe latched, Google skipped).
- **N4:** `HealthKitAuth.refusalNeedsPermission` is the test SyncEngine and Backfill
  apply. Only a share-requestable type becomes `needsPermission`; a Food/nutrition
  refusal stays an error.
- **N6:** the exporter test uses `GoogleDataType.respiratoryRateSleepSummary.rawValue`.

**Tests:**
- N1: a workout is kept while its distance can't be deleted, and both go once it can.
- Matcher: imported, readable link, fold, the tolerance match outside the workout span
  (pins the padded check), an import never covers, unreadable vs standalone.
- Coach: an unlinked matching session counts once; an imported session counts once.
- N4: a nutrition refusal stays an error; the refusal rule as a pure test.
- N3: the Sync Now gates.

### WP-88 (review round 3 fixes)

- **R1:** Settings' Update Apple Health Sharing button (the one the guidance names) starts a
  manual sync after a successful request, through `ForegroundSync.startManualSync`.
- **R2:** `SessionWorkoutMatcher.placement` checks a readable link before the imported
  check. A session deferred to the watch now stays with that workout even while the
  cleanup keeps a HealthLoom copy that has its external ID.
- **R3:** `HealthKitWriter.refusesEveryPulledPoint` runs before the pull in both
  SyncEngine and Backfill.
  - A non-workout type the user turned off (`.denied`) is not pulled. It reports
    `needsPermission` and the cursor holds, so nothing is lost: the gap syncs in spans once
    the type is allowed again. Before this, every run re-pulled a growing window and wrote
    none of it.
  - Workouts still pull, because their sessions have a local home.
  - `.notAsked` still pulls (the launch catch-up asks).
  - Correlations are never checked: their status can't be asked safely.
  > Decided: a type the user turned off is held, not skipped. Unlike workouts (kept
  > local), a refused stream point has nowhere to go, so holding the cursor is the only
  > way not to lose it.
- **R4:** `refusalNeedsPermission` is internal.
- **R5:** the last two "deletion requires no share grant" comments now point to the single
  note on `HealthKitAuth.authorizedShareTypes`.

**Tests:**
- A turned-off type is pulled by neither sync nor backfill; a never-asked type still pulls.
- The stream cleanup's own guard is driven through the resolver directly.
- Matcher: a readable link wins over both a coverage match and a kept HealthLoom copy.

### WP-88 (review round 4 fixes)

- **X1:** one unreadable distance bucket no longer stops the exercise cleanup for good.
  - The workout sheet now read-requests the workout share set (`shareAndReadRequest`), so
    HealthLoom can read its own samples of a type it can't write.
  - If that read still fails, the cleanup logs and waits for the next run. Nothing is
    deleted, so a workout's attachment can't be stranded.
  > Decided: on a failed read the cleanup waits rather than deletes. A read of
  > HealthLoom's own read-requested samples only fails transiently (locked device), so
  > waiting costs one run, while deleting could strand an attachment (N1).
- **X2:** a Health grant made while a Sync Now run is under way is no longer dropped.
  `ForegroundSync.startManualSync(whileRunning:)` takes `.skip` (the Data tab's button: a
  second tap does nothing, WP-53) or `.runAfter` (the launch and Settings grants: the
  request runs when the current run ends, unless iOS cut that run short).
- **X3:** the coverage fold in Activities, the coach reader and the knowledge derivation
  follows the Watch-priority setting (`foldsByCoverage`, required at every call site).
  With the setting off, a session is counted separately again, as the sync writes it.
- **X4:** `MappedMetadata.externalID(in:)` is the single reader of the external-ID key.
- **X5:** the `SyncState` status docs point at `SyncStatus` as the list of values.
- **X6:** this file names `SyncStatus.needsPermissionLabel` instead of re-typing its text.

**Tests:**
- X1: the cleanup waits when an unwritable bucket can't be read; the launch check asks
  to read the workout share set.
- X2: a grant during a run syncs after it, and a tap during a run does not.
- X3: with Watch priority off, the matcher skips the fold and the coach counts the session
  separately.

### WP-88 (review round 5 fixes)

- **Y1:** a queued re-sync now checks the gates when it starts, not when it was queued.
  - `ManualSyncGates` (latched wipe, skipped Google, the types to sync) is the I/O seam
    `ForegroundSync` reads at every start.
  - A `.runAfter` request sets `rerunRequested`, and the run re-enters
    `startManualSync` when it ends. A wipe begun or a type turned off while it waited
    is honoured.
- **Y2:** a request that a run cut short by iOS couldn't serve is kept.
  `resumeRequestedSync()` starts it when the app becomes active (`HealthLoomApp`'s
  scene-phase handler). Any run that starts clears the request, because it syncs every
  enabled type.
- **Y3:** the tap and grant cases are separate tests, so a tap that queued would fail.
- **Y4:** the KnowledgeStore and coach-tool test helpers pass
  `AlwaysOnWatchPriorityPreference`, so the host's UserDefaults can't change their
  workout counts.
- **Y5:** comments name `SyncStatus.needsPermissionLabel` instead of re-typing it.

**Tests:**
- A tap during a run does nothing.
- A grant during a run syncs again afterwards, with the types read at that time.
- A queued sync started after a wipe latched does nothing.
- A grant during a run that iOS cut short waits, and starts when the app returns.

### WP-88 (review round 6 follow-ups)

Round 6 was clean. Two non-blocking items are fixed and two are recorded as decisions:
- **Z1:** a grant's follow-up that iOS itself cuts short keeps the request.
  - `ForegroundSync` numbers its runs. A request records the run it arrived during.
  - Only a later run that finishes without being cut short clears it, so
    `resumeRequestedSync` still has it when the app returns.
  - The follow-up begins its background time before the earlier run's ends.
- **Z4:** Activities observes the watch-priority key (`@AppStorage`), so the list re-folds
  when the setting changes. The unset default is `UserDefaultsWatchPriorityPreference.defaultEnabled`,
  shared with the resolver.
- **Z2:**
  > Decided: a HealthLoom copy kept because its attachment sits in a bucket the user
  > turned off stays listed (and counted) as its own activity until the bucket is
  > writable and the cleanup removes both. Deleting it would orphan the attachment in
  > Apple Health (N1). Hiding it would leave a workout that exists in Apple Health
  > absent from HealthLoom's list.
- **Z3:**
  > Decided: with watch priority off, sessions are not folded by coverage, including old
  > deferred sessions whose link was lost before this PR. Telling those apart needs a
  > stored deferral reason, and since this PR a failed run keeps its links.

**Tests:** a follow-up cut short leaves the request, and the app's return syncs it.

### WP-88 (review round 7 follow-ups)

Round 7 was clean. These are its remaining non-blocking items:
- **AA1:** a grant made while no run is under way is recorded too. If iOS cuts the run
  it starts short, the app's return still re-syncs.
- **AA2:** `resumeRequestedSync` does nothing while a run is under way. That run clears
  the request or starts its follow-up, so no extra full pass is queued.
- **AA3:** the N2 + N5 placement-order note matches `SessionWorkoutMatcher`.

**Tests:**
- A grant while idle survives a cut-short run, and a return during the resumed run
  queues nothing.
- The follow-up's background time begins before the earlier run's ends.

## Toolchain: Xcode 27.2 everywhere; two ClaudeForFoundationModels warnings waived

Local development had moved to Xcode 27.2 while CI pinned 27.0, and Xcode Cloud's workflow
is now set to 27.2 too (in App Store Connect).

- **CI:** `XCODE_VERSION: "27.2"` is the one pin; both "Select Xcode" steps and the package
  jobs' cache key derive from it (compiled 27.0 modules are never restored under 27.2).
  `codeql.yml` mirrors it. The comment notes Xcode Cloud's version is set in App Store
  Connect and moves with it.
- **The dependency:** under 27.2, `ClaudeForFoundationModels` 0.2.3 -- the newest release --
  emits two "switch must be exhaustive" warnings (`RequestBuilder.swift:47` and `:530`): the
  SDK added `Transcript.Entry.data` and `Transcript.Attachment.data`, and a switch over a
  `@nonexhaustive` enum warns about a known case it doesn't name even with
  `@unknown default`. Both switches already send `.data` to `@unknown default` (skipped /
  no content), and HealthLoom creates neither.
- **Owner decision -- waive, don't vendor:** a patched copy of the package (5,000 lines for
  a two-line fix) was built and then dropped in favour of waiving the two exact warnings.
  AGENTS.md §1.3 records the exception. `scripts/dependency-warning-waivers.txt` names each
  waived warning by package, pinned version, file, line and message;
  `scripts/no-compiler-warnings.sh` reports those as waived, still fails on anything else
  (including another warning in the same file), and fails as stale once `project.yml` no
  longer pins the package at that version. The warnings still print in the build log.
  Remove the waivers when a release handles `.data`.

## WP-89 — Sync Now shows a percentage, keeps going in the background, and rows show the latest reading

**What the user asked for:** a completion percentage for Google Health sync (a first
heart-rate sync is weeks of dense data and runs for minutes); the Data tab rows to say
"Latest <x> ago" instead of "Synced <x> ago"; and a sync that keeps going when the phone
idles or locks, or the user switches apps.

- **Progress (SyncKit):** `SyncProgress` (spans committed / spans planned, `fraction`
  clamped to 0...1). `SyncEngine.sync(type:progress:)` reports the plan, then once per
  committed span; a failed span isn't reported. A caller that coalesces onto a run already
  under way hears it too, starting from the run's latest report (`join`: delivered until
  current, then registered with no suspension between, so no report is missed or
  reordered). `sync(type:)` is unchanged for every other caller.
- **Progress (app):** `SyncRunProgress` (pure) holds one Sync Now run: types in flight,
  finished, each type's latest report, the overall fraction (each type weighs the same),
  `percentText` (rounded down, so nothing reads 100% early) and `inFlightSummary`
  ("Heart Rate 42% and Steps 90%") -- THE wording for the Data tab line and the
  background banner. The Data tab shows that line over a bar for the whole run.
- **Background:** Sync Now's lease is iOS 26's continued-processing task
  (`ContinuedSyncTask`, `BackgroundTime.continuedSync`). It keeps the run going while the
  user is in another app, for as long as it reports progress, and shows the run in a
  system banner the user can stop it from. UIKit's assertion bridges the moment before
  the task arrives, and stays the whole lease if iOS refuses it (`.fail`, not queued).
  Each run registers a unique identifier under `app.healthloom.sync-now.*` (Info.plist).
  UI-test launches keep `.system`.
- **The lock:** a locked phone seals Apple Health against the existence read every type
  opens with, so no type starts while it is locked (`ManualSyncGates.healthReadable`).
  Types already writing keep going. The types the lock held back -- never started, or
  stopped (`.cancelled` while Apple Health is sealed) -- are kept in `stoppedByLock`, and
  `resumeRequestedSync` starts them through the gates again, only while the app is on
  screen: when the app next becomes active, when the phone unlocks while it is, or when
  a run ends while it is (review N1:
  started from the background, the resumed run can't get the continued task and would
  lose them when its UIKit time ran out). So "keeps going when the phone locks" means
  the types in flight finish and the rest wait for the next time HealthLoom is opened. A
  run iOS or the user cut short keeps nothing: it was stopped, not paused.
- **"Latest <x> ago":** `DataTrendProvider.latestReadings` -- the end of the newest sample
  HealthLoom wrote per P0 type (the writer's own type mapping), kept in
  `DataTabSnapshot.latestReadings` (decodes a pre-WP-89 snapshot without it).
  `SyncTypeRow.freshnessText`: "Latest 6h ago", "Never synced" before a first sync, "No
  readings yet" after one with nothing written; a reading ahead of the clock reads "now".
  The row's identifier is `dashboard.row.<type>.latest`.

**Tests:** SyncKit (`SyncEngineProgressTests`): plan then each span; a failed span not
reported; a joining caller hears the run from its latest report, in order; a one-span run
leaves nothing for the next; fraction range. App: per-type and overall fractions; reports
only for types in flight; percent rounding; the summary; progress reaching the tab and the
lease; the lock holding types back and resuming them on unlock (not while still locked);
a cut-short run keeping nothing; a resume going through the gates; the lock bookkeeping;
"Latest" timing the reading, not the sync; old snapshots decoding.

**Not covered by tests:** `ContinuedSyncTask` and the `latestReadings` query are thin
adapters over `BGTaskScheduler` and HealthKit, neither drivable in a test host. The
continued task needs a device to see (the simulator refuses it).

### WP-89 (review round 1 fixes)

- **F1 (medium):** an unlock while a long type was still syncing found the run under
  way, so its resume did nothing, and the held types then waited for an activation that
  might not come. A run now starts them itself when it ends uncancelled on an unlocked
  phone (`resumeRequestedSync` in the run's tail, before its lease ends).
- **F2:** only a type that ends `.cancelled` while Apple Health is sealed counts as
  stopped by the lock. A wipe or a joined background run iOS expired also end
  `.cancelled`, and with F1 those would have re-run in a loop.
- **F3:** the header, the app hook and the notes above describe what resuming on
  unlock actually does (see "The lock").
- **F4:** the continued task's progress is in 10,000 units, so every committed span
  moves it. At 100, a span of a first heart-rate sync was under one unit.
- **F5:** the Data tab keeps no refresh made while the phone is locked: every query
  reads a sealed store and comes back empty.
- **F6 (CI branch):** `codeql.yml` mirrors `ci.yml`'s `XCODE_VERSION` (27.2).
- **F7:** `project.yml`'s background-modes comment names both identifiers.
- **F9:** the continued task's expiration handler is formed in a `nonisolated` function,
  as `register`'s handler is, so it inherits no main-actor isolation.
- **F8:**
  > Decided: every run under `ForegroundSync` (Sync Now, a grant's follow-up, a resume
  > on activation) uses the continued task. Each is the user's sync finishing; a resume
  > started in the background can't submit one and falls back to UIKit time. The
  > per-run registration (one identifier, one small lease kept by the scheduler's
  > handler) is the documented way to submit continued tasks.
- **F10:**
  > Decided: "Latest" times what HealthLoom wrote from Google. With watch priority on,
  > points suppressed for Apple Watch coverage aren't written, so the line lags after a
  > workout -- correct for what it says (the newest synced reading).
- **F11:**
  > Decided: the UI tests already assume a simulator with no HealthLoom data in Apple
  > Health (the trend column reads it too); `latestReadings` adds no new assumption.
- **F12:**
  > Decided: a resumed run that iOS cuts short keeps nothing, like any cut-short run --
  > the run can't tell iOS's expiry from the user stopping it in the banner.

**Tests:** an unlock during a long type starts the held types when the run ends (and the
unlock's own resume is refused while it runs); a `.cancelled` on an unlocked phone isn't
kept; the lock bookkeeping takes per-type lock flags.

### WP-89 (review round 2 fixes)

Round 2 confirmed F1-F11 (F12 partly, see N1) and that the F1 tail resume can't loop
and composes with WP-88's grant follow-up.

- **N1 (medium):** a tail resume while the app was in the background ran on UIKit's half
  minute alone (iOS refuses a continued task from the background) and, cut short, lost
  the held types -- worse than waiting for the next open. Lock-held types now resume
  only while the app is active (`ManualSyncGates.appActive`). The unlock notification
  hook is gone: its only safe case, the app on screen, is the activation's own resume.
- **N2:** the F1 test's held types now finish, and it asserts the resumed run ended.
- **N3:**
  > Decided: a Data tab refresh skipped while locked (F5) isn't redone at the unlock.
  > The values shown are the last correct ones, the next sync that lands refreshes
  > them, and switching to the tab again rebuilds it and refreshes.

**Tests:** a run ending while the app is in the background keeps the held types, and
the next activation resumes them.

### WP-89 (review round 3 fixes)

- **B1 (blocker):** `appActive` read `UIApplication.applicationState`, which is still
  `.inactive` when SwiftUI's scene phase turns `.active` (the reviewer reproduced it on
  the simulator with the app's own `.onChange(of: scenePhase, initial: true)` shape), so
  the activation resume never started the held types. It now asks whether a connected
  scene is `.foregroundActive`, which is already true then. A live seam, so the unit
  tests can't see the ordering; the reviewer's probe is the evidence, and a device run
  should confirm.
- **N4:** the `protectedDataDidBecomeAvailable` hook is back. An app that comes on
  screen a moment before Apple Health unseals finds it locked at activation; the unlock
  retries. With the gates inside `resumeRequestedSync` it is safe in every state.
- **Grant branch** (the reviewer's answer to the author's question):
  > Decided: `rerunRequested` stays ungated by `appActive`. WP-88 keeps the request
  > owed until a run finishes uncut, so a background attempt that iOS cuts short is
  > retried at the next activation, and its full pass also covers lock-held types.

## WP-90 — App icon picker: Woven by default, Knotted Heart and Classic as alternates

The owner chose E2 from the icon proposals (the old loom mark rebuilt as quiet yarn -- teal
warp, peach/cream/peach weft -- on the new basketweave background) and asked for all three
icons in the app, with E2 the default.

- **Icons** (`HealthLoomApp/AppIcons/`, Icon Composer bundles): `AppIcon.icon` = Woven (the
  basketweave background layers plus a mark layer with its soft shadows baked in, each with
  a dark variant; the mark group has no translucency or extra shadow, so the colours stay as
  approved); `AppIcon-Heart.icon` = the submitted asset unchanged; `AppIcon-Classic.icon` =
  the old placeholder as one full-bleed layer. `IconPreviews.xcassets` holds the picker's
  previews (light/dark). The old `AppIcon.appiconset` is gone.
- **Build:** project.yml adds each bundle as a resource and declares
  `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES: "AppIcon-Heart AppIcon-Classic"`; the built
  Info.plist carries `AppIcon` as primary and both alternates.
- **Code:** `AppIconChoice` (pure) is THE list and the one place each iOS icon name is
  written; `AppIconSetting` is the seam over UIApplication's alternate-icon calls;
  `AppIconPickerModel` moves the checkmark only after iOS makes the change. Settings shows an
  "App Icon" panel after Units (hidden where alternate icons aren't supported).
- **License:** the Brand Assets Exception covers `HealthLoomApp/AppIcons/**` (all three icons
  and the previews), with `AppIcons/LICENSE` (not shipped in the app). The Classic artwork,
  under MIT since #46, now falls under it too (owner's decision to carve out the icons).

**Tests** (`AppIconPickerTests`): the choice/name mapping (Woven primary, names unique,
unknown name reads as default); the built Info.plist declares exactly the picker's
alternates; every preview image exists; the picker opens on the icon in use; choosing asks
iOS for the right name and re-choosing the current one asks nothing; a refused change keeps
the icon in use and shows the error. Mutation-checked: dropping Classic from project.yml,
moving the checkmark on refusal, and re-asking for the current icon each fail a test.


### WP-90 follow-up — Knotted Heart is the default icon

After seeing the icons on a device, the owner picked Knotted Heart as the default. The heart
bundle is now `AppIcons/AppIcon.icon` (the build's primary `AppIcon`) and Woven moved to the
alternate `AppIcon-Woven.icon`; `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` is
`"AppIcon-Woven AppIcon-Classic"`. `AppIconChoice.default` is `.heart`, listed first in the
picker. Someone who had picked the heart as an alternate keeps it: iOS falls back to the
primary for the removed `AppIcon-Heart` name, and `AppIconChoice` reads an unknown name as
the default. Tests follow the new default.

## WP-91 — Coach chats stay off iCloud

The App Store readiness review (F1, blocker) found every coach message -- user and
assistant -- uploaded to CloudKit as plain text. Assistant replies quote Apple Health values
(the coach's tools read sleep, heart rate, HRV, steps and workouts), and Guideline
5.1.3(ii) forbids storing health information in iCloud. The payload's "never HealthKit
values" invariant held for typed fields, not for model-written text.

- **Engine:** `syncNow` no longer pushes or pulls turns. It pushes and pulls the two
  singletons, then `deleteServerTurns()` deletes every `CoachTurn` record in the private
  database -- what earlier builds uploaded, and what a device still on an older build keeps
  pushing. Once clear, it costs one empty query per sync. The wipe uses the same walk.
  Bounded as before: same-token break, 100-page cap that fails loudly, cancellation probe.
- **IDs only:** the CloudKit page query requests no fields (`desiredKeys: []`), so the purge
  never downloads chat text.
- **Removed:** turn push/pull, the push watermark, the local dedupe reads, the turn
  snapshot/builder/decoder and its field allowlist, the chat-save trigger in
  `CloudSyncChangeMonitor`, and the engine's `ModelContainer` (only turns used it). The
  `CoachTurn` type stays in the schema: deployed types can't be removed, and its queryable
  `recordName` index serves the purge query.
- **Docs/copy:** architecture.md D17, README, and the Settings/AppEnvironment comments say
  iCloud holds settings and insight preferences only. Chat history stays on the device
  that wrote it.

**Tests:** a sync deletes every uploaded turn across pages and keeps the singletons; local
chats are never uploaded and server turns never pulled; a purge that never settles fails
the sync loudly after the settings synced; the looping-cursor, hostile-cursor, multi-page
and wipe-vs-sync tests now seed server turns directly; the queryable-recordName schema test
is kept for the purge. 17 turn push/pull tests went with the feature. Mutation-checked:
no purge in sync, a purge that stops after page 1, and a purge before the settings push
each fail a test.


## WP-92 — Privacy manifest, privacy policy link, Health permission strings

From the App Store readiness review: F2 (blocker), F4 (high), F8 (low).

- **Privacy manifest** (`HealthLoomApp/PrivacyInfo.xcprivacy`, shipped as a resource): no
  tracking; UserDefaults declared with reason `CA92.1` -- the only required-reason API the
  app or the Claude package uses (`CKRecord.modificationDate` is not a file-timestamp API).
  Collected data: Health, Fitness and Other User Content (coach messages), linked, App
  Functionality, not tracking -- what reaches the user's chosen cloud AI provider after
  consent. Google data is fetched to the device and iCloud holds settings only, so neither
  is "collected". App Store Connect's privacy labels must match.
- **CI guard** (`scripts/check-privacy-manifest.sh`, a launch-gate step): fails when
  first-party code uses a required-reason API category the manifest doesn't declare.
- **Privacy policy link:** `AppLinks.privacyPolicy` (https://healthloom.app/privacy/), one
  URL linked from Settings' data panel (`ThemedLinkRow`, an outbound row), the Welcome step
  (secondary button) and the cloud-AI consent sheet. The page itself is added to the
  website repo by the docker session; the contact line waits on the owner.
- **Health strings:** NSHealthUpdateUsageDescription names every type the app writes
  (GoogleDataType.writability's list); NSHealthShareUsageDescription names what it reads
  and says a cloud AI provider gets it only after the user agrees.

**Tests:** the built app ships the manifest with the UserDefaults reason; the policy link
is the HTTPS policy page. The guard script passes on the manifest and fails with the
UserDefaults declaration removed. Welcome snapshots re-recorded for the new button.

## WP-93 — Honest AI consent; the coach without Apple Intelligence

From the App Store readiness review: F3 (high, Guidelines 5.1.2(i)/5.1.1), F5 (medium).

- **What the consent names:** `CoachTools.healthDataSent` (CoachKit) lists, per tool and
  in `all()`'s order, the Apple Health data its answers carry (steps, sleep times and
  stages, the workout list, workout details such as heart rate, pace and distance, resting
  heart rate and HRV). `TierConsentCopy.offDeviceData` is built from it, and every cloud
  tier's "What leaves your device" is that text -- messages, profile details and that
  health data. Before, it said only "profile fields and messages" while every tool ran.
- **Re-asking:** consent records the copy's version (`TierConsentCopy.version`, now 2).
  `TierSettingsStore` reads a consent from an older version -- including every consent
  from before versioning -- as no consent, so the gates (seeded from `hasConsent`) block
  Claude until the user agrees to the new wording. Withdraw and reset clear the version.
- **F5:** `CoachChatViewModel.onDeviceAvailabilityBlocks(tier:availability:)` -- the
  on-device model's availability blocks only the on-device tier. `send`, the in-stream
  re-check, the "Coach unavailable" banner, the input placeholder and the send button all
  read it, so a device without Apple Intelligence can use Claude. (Whether Claude's
  FoundationModels path needs Apple Intelligence at runtime is for a device check.)

**Tests:** CoachKit -- every tool in `all()` names its data, in order. App -- every cloud
tier's consent copy contains every tool's data; a consent from older (or no) version
doesn't count until given again, then survives a relaunch, and withdrawing clears it;
on-device availability blocks only the on-device tier, and a Claude send gets past it.
Mutation-checked: no version check, and availability gating every tier, each fail a test.

## WP-94 — Nothing unshipped on screen

From the App Store readiness review: F6 (medium, Guidelines 2.1/2.2), F10 (low).

- **AI Models:** the screen lists `visibleRows()` -- live tiers only -- so Apple PCC and
  Gemini ("Ships in a later update") are gone until their catalog entries go live.
  `rows()` stays complete for the gates and the model tests.
- **Morning insights:** "Generate via Apple cloud" shows only when PCC is live (it did
  nothing before); the footnote (`SettingsView.insightsFootnote(pccLive:)`) says insights
  are generated on the iPhone until then.
- **Sync Settings:** the footnote no longer promises deletion "in a future release" --
  Disconnect & wipe already deletes the data (`SettingsView.syncTypesFootnote`).
- **Tip jar:** a settled, empty catalogue hides the section (`TipStore.showsSection`)
  instead of "Tips are coming soon", which is what App Review sees if the tip products
  aren't attached to the submission. A past tipper still sees their thanks. The product
  load moved to an always-present stack so it still runs while the section is hidden.

**Tests:** the tip jar's show/hide table; AI Models lists live tiers only while `rows()`
keeps every tier; both footnotes. UI: an empty tip jar is hidden, a failed load's retry
settles to hidden, and the Apple cloud toggle is absent in normal launches (AI Models UI
tests still see PCC under their scenario, where it is live). Mutation-checked: showing
the empty tip jar, and listing every tier, each fail a test.

**UI-test helper:** with the tip jar hidden, Settings is shorter and the wipe row first
renders behind the floating tab bar, which XCUITest still calls hittable -- the wipe
test tapped the Data tab. `scrollToHittable` now also requires the element's centre to
sit above the tab bar (`isTappable`). Checked: the old helper fails the wipe test, the
new one passes.

## WP-95 — HRV as RMSSD

From the App Store readiness review: F7 (medium, Guideline 5.1.3(ii) -- no inaccurate data
in HealthKit). WP-62 filed Fitbit's RMSSD under Apple Health's SDNN type, tagged
`healthloom.hrvStatistic`; Apple Health reads that type as SDNN regardless of the tag.
Owner decision: RMSSD only, to iOS 27's `HKQuantityTypeIdentifierHeartRateVariabilityRMSSD`.

- **Write:** `.heartRateVariability` maps to the RMSSD type; the mapper writes `rmssd_ms`
  only. An `sdnn_ms` beside it is not written (one night, one type). The statistic tag
  and `HRVStatistic`'s metadata role are gone.
- **Read:** `NightlyHRV.sampleTypes` (RMSSD + SDNN) is THE list the reads, the read
  permission and the Today row's availability check share -- Apple Watch still saves
  SDNN, and its read grant used to ride on HRV's write type. Readings carry their
  statistic; a night averages one statistic (RMSSD first), and its baseline and latest
  reading come from the same device *and* statistic.
- **Repair (`HRVRMSSDRepair`, once):** deletes HealthLoom's own SDNN samples (all of
  them -- an SDNN-tagged one would also split a Fitbit night) and restarts HRV history.
  The past nights come back as RMSSD the next time Data > Historical Backfill runs (the
  only `start()` caller); until then the HRV baseline holds the incremental lookback only.
  > Decided (stack review F6): accepted, not automated -- only TestFlight installs have
  > SDNN samples to delete, and a launch-time backfill loop outside the Backfill screen
  > is a new background path to review.

  Without an SDNN share grant it skips the delete (never written, or revoked: retrying
  would hold the restart back for good).
- **Wipe:** `HealthKitSourceDeleter.retiredWriteTypes` keeps the SDNN type in Disconnect &
  wipe, so a wipe before the repair (or after a revoked grant) still tries it.
- Existing installs are asked for RMSSD by the launch catch-up (`needsShareAndReadRequest`):
  the share set gained a type.
- `NightlyHRV.sampleTypes` checks `#available(macOS 27, *)` for RMSSD: the packages'
  macOS floor is 26 (the CI host is now 27.0.1; the floor comments predate that).

**Tests:** mapper (RMSSD type, SDNN not written, SDNN-only skipped), the HealthKit sample's
type, auth read set (both statistics; RMSSD share only), one-statistic nights, baseline
and latest per statistic, wipe set keeps SDNN and names RMSSD, repair order/once/no-grant.
Mutation-checked (10): SDNN identifier, SDNN preferred, statistics blended, baseline or
latest ignoring the statistic, SDNN preferred in a night, SDNN read dropped, deleting
without a grant, restarting before deleting, SDNN dropped from the wipe -- each fails a
test. Not unit-tested: the Today row's availability query (HealthKit adapter; it reads
`NightlyHRV.sampleTypes`).

## WP-96 — Lows and nits

From the App Store readiness review: F9, F11 (low), N1–N4 (nits).

- **F9 background modes:** no `BGProcessingTask` is scheduled, so the `processing` comment
  (an "optional backfill path" that never shipped) was wrong. The mode stays, now noted
  as covering Sync Now's continued-processing task: the BackgroundTasks docs and headers
  don't say whether that task needs it, and dropping it could make Sync Now fail "not
  permitted" -- only a device run shows. Remove it after a device run without it.
- **F11 portrait only** (owner decision): no landscape layout was ever verified. iPhone
  only, so the iPad all-orientations rule doesn't apply. Built Info.plist checked:
  `UISupportedInterfaceOrientations` = portrait.
- **N1:** project.yml named `AppIconChoiceTests`; the suite is `AppIconPickerTests`.
- **N2 stale icon name:** the picker keeps the name iOS reports (`iconNameInUse`) and
  derives the checkmark from it. A name this build doesn't ship (Knotted Heart's old
  alternate "AppIcon-Heart", from #101) shows as the default and choosing the default now
  clears it; before, the default looked selected and choosing it did nothing.
- **N3:** test for that case (the default being the heart was already pinned by
  `eachChoiceMapsToItsOwnIconName`). Mutation-checked: comparing choices instead of names
  fails it.
- **N4:** `MARKETING_VERSION` 1.0.0 (built `CFBundleShortVersionString` checked).

## App Store readiness stack — review round 1

Reviewer verdict on 09bedc7: HOLD (1 blocker, 2 medium, 6 low, 6 nits);
reviews/app-store-stack-review.md. Each fix landed on its own layer:

- **WP-91:** F9 -- the purge's cancel and cap-hit throw `.retryable` with
  `CloudSyncCopy.chatPurgeCancelled` / `.chatPurgeUnsettled` (they reach Settings on any
  sync). F7 -- the CoachTurn index is kept for the purge, not a history pull (CloudKit
  README, architecture.md, fingerprint comment).
- **WP-93:** F2 -- the consent copy names the coach profile's summaries
  (`KnowledgeStore.profileDataSent`, one entry per type the profile reads, clinical ones
  opt-in; a test pins the set against `readDataTypes` + `localOnlyTypes`). N3 -- lists
  join in English (not unit-testable on an English simulator; no pin kept). F3 -- the
  warm-up runs for Claude without Apple Intelligence. F4 -- a dispatch test for the
  in-stream re-check. F5 -- a lapsed consent shows the toggle off. N4 -- tests read the
  consent keys from `TierSettingsStore`. No consent-version bump: v2 never shipped.
- **WP-94:** F8 -- the "coming soon" line is gone (slot `.noProducts`); N1, N6.
- **WP-95:** F1 -- a never-asked type is provably empty in the wipe (no delete); the Food
  correlation still attempts. F6 -- decided, documented in the WP-95 note. N2.
- **Not changed:** N5 -- the write string names resting energy because the permission
  sheet asks for it (`.totalCalories` maps to basal energy in the writability table).

Mutation-checked this round (9): retryable->failed purge status; warm-up and dispatch
gated on on-device availability; lapsed consent shown on; a profile item left out of
the copy; ECG marked always-sent; a profile type missing; never-asked types attempted;
Food skipped -- each fails a test.

## App Store readiness stack — review round 2

Verdict on ceb3860: SHIP (all round-1 items ✅, F6 decided). R1 (low) fixed here: the
tip-jar UI tests asserted the absence of `settings.tips.status`, an element F8 deleted,
so they always passed. The section header now carries `settings.tips.header`; the empty
test asserts it absent, and the failed-then-empty test asserts it present (positive
control) then absent. Mutation-checked: always showing the section fails both. R3: the
round-1 mutation count corrected (9). R2 (purge copy says "unreachable"; no mid-walk
cancel test) and R4 (indirect refresh observation) left as nits for next touch.

## WP-97 — Sync first, the coach as an extra

Owner direction (2026-12-12): HealthLoom's purpose is bringing Fitbit / Pixel Watch data
into Apple Health -- the data in one place. The AI coach is an optional extra and must not
read as the point of the app.

- **Welcome footnote** (`OnboardingDisclaimer.welcomeFootnote`): no longer "HealthLoom is a
  wellness coach". The message above it already says what HealthLoom is for; the footnote
  only disclaims, naming the AI coach as optional. `DisclaimerTests` pins the new text; the
  UI test checks the disclaimer phrase. The message's `--` became em dashes. Welcome
  snapshots re-recorded.
- **Apple Health read string:** leads with combining Apple Health with the Fitbit data
  (no double imports) and the summaries; the coach comes last, as optional.
- **README:** tagline and overview put the sync first; the coach is "an optional extra".
- **Unchanged on purpose:** the coach's own safety suffix ("I am a wellness coach…") -- that
  is the coach describing itself inside the chat -- and the coach's tab and screens.
- **Privacy policy page:** the same reframing was sent to the docker session for PR #46.

## WP-98 — Coach Prompt screen, laid out like Settings

Owner request (2026-12-13, TestFlight screenshot). `PromptEditorView` placed text straight
inside `ThemedPanel`, which adds no padding, so titles, the token count, the whitespace
note and Save/Reset sat on the panel edge. The diff and history panels shrank to their
text, Save/Reset read as grey labels, and the editor used the system font.

- Each part is a `ThemedSectionHeader` over a full-width panel with 16 pt rows: Your
  prompt, What the coach receives, Changes from the default, Version history.
- The editor uses the theme type on the panel surface. Its footer holds the token count,
  the trimming note, and Reset and Save as 44 pt buttons (Save in the accent colour; both
  dimmed while there is nothing to do).
- The preview and the safety section share one panel; the safety part is tinted and
  labelled with a lock ("Safety section · always added").
- History rows are divided, show the time as well as the date, and Restore is an accent
  button.
- The blurb calls the coach optional (WP-97 framing).
- Every accessibility identifier is unchanged. PromptEditorUITests (with its hit-region
  audit) and PromptEditorViewModelTests pass.
- Not changed: the floating back button over scrolled content is the app-wide pushed
  chrome (`ThemedScreen`), the same on every pushed screen.

**CI fix (PR #111, first run red):** two UI tests failed on the runner only.
- `PromptEditorUITests`: the result bundle's hierarchy shows Save on screen, enabled and
  above the keyboard, the Save tap synthesized -- yet nothing saved (history empty, diff
  showing the edit). The tap landed while the page was still scrolling the caret into
  view, and the scroll swallowed it. The screen gains a keyboard Done button (and drag to
  dismiss); the test taps Done, then Save until the notice appears (up to 3; Save
  disables itself once saved).
- `CoachUITests` (untouched by this PR): the scripted ~3 s reply had finished before the
  test looked for the stop button -- sending and finding the user's turn took 2.5 s on
  the runner. Scripted chunks are now 1 s apart (~6 s); the full-reply waits are 20 s.
## WP-99 — The Fitbit's line beside the watch's on an activity

Owner request (2026-12-13): a workout's charts plot every device that measured, with the
one the app uses drawn wider. Owner decisions: read the Fitbit data from Google on demand
(nothing stored), and highlight the line in Apple Health.

Why a watch workout showed one line: during it the watch-conflict rule
(`WatchConflictResolver.coveredStreamTypes`) keeps the Fitbit's heart rate, steps,
distance and energy out of Apple Health, so Health holds only the watch's.

- `KeptOutFitbitSamples` (pure): the four kept-out streams (pinned to
  `coveredStreamTypes`, now public); which to fetch -- the watch recorded the metric in
  Health and the Fitbit has nothing there, so Fitbit-only and unrecorded activities cost
  no request; and Google points to samples through sync's own `TypeMapper` (same units;
  implausible points skipped), marked `keptOutOfAppleHealth`.
- `GoogleActivityReader` (adapter over `GoogleReconcileClient`): pages through each stream
  for the activity window (20-page cap); a failed stream adds nothing rather than half a
  line. The detail screen shows the Apple Health data first and adds the Fitbit line when
  it arrives. The coach's workout tool doesn't use it.
- Series: kept-out samples make their own line after the Health lines. Chart: with more
  than one line, the line in Apple Health is 2.5 pt and the comparison line 1 pt at 55%
  opacity, drawn underneath; its legend reads "Google Health · not in Apple Health".
- Detail snapshots re-recorded with the comparison line.

**Tests:** stream set pinned to the conflict rule; fetch only watch-recorded streams
without a Fitbit line; Google points to kept-out samples in Health units (implausible
dropped); the reader pages through and drops a failed stream; kept-out samples make their
own line after the Health lines; the used line is wider, the comparison lighter, a lone
line plain. Mutation-checked (5): fetching despite a Fitbit line, first page only, not
marking kept out, merging into one line, no emphasis -- each fails a test.

**Review round 1 (independent `/code-review`, reviews/wp-99-review.md):** merge after F1–F4;
all ten fixed here.
- F1: a type switched off in Sync Settings is never read from Google.
- F2: the comparison line needs watch priority on -- off, the rule keeps nothing out and a
  Fitbit gap is a pending sync. > Decided: require it (a line suppressed while priority
  was on and read after it was turned off goes unshown; the label must stay true).
- F3: `ActivitySeriesChart.notInAppleHealth`, joined through `ActivitySource.label(detail:)`;
  the test asserts against the constant.
- F4: `KeptOutFitbitSamples.streams` derives from `WatchConflictResolver.coveredStreamTypes`
  (now a real caller of the public set); a test checks every covered type has a metric.
- F5: values convert through `TypeMapper.map` to a HealthKit sample and back in
  `ActivityDetailProvider.healthKitType(for:)`'s unit (unit-compatibility checked).
- F6: lines widen only when a comparison line is present; two Apple Health lines stay plain.
- F7: tests for a later page failing (nothing drawn) and the draw order (`drawOrder`).
- F8: rate-limited, unauthorized, offline or cancelled stops the remaining streams.
- F9: a stream that reaches the page cap draws nothing.
- F10: the read happens once per screen (`@State`), not on every reappearance.
Mutation-checked (6): F1, F2, the partial line, F8, F6 and the draw order -- each fails a
test.

**Review round 2:** all ten ✅/fixed; two new lows fixed here.
- R2-1: the once-per-screen cache (F10) kept a read cut short -- the screen left mid-read,
  offline, rate-limited -- so the line never came back on return. `GoogleActivityReader`
  now returns a `Read` (samples + `isComplete`); the screen shows what came back but caches
  only a complete read finished while the task wasn't cancelled.
- R2-2: tests for the page cap (an endless cursor draws nothing after exactly `maxPages`
  calls) and, parameterized, every error that stops the remaining streams (rate-limited,
  unauthorized, offline, cancelled) -- each also leaves the read incomplete.
Mutation-checked (4): the page cap drawing a partial line, offline not stopping, a skipped
stream or a stopped read counted complete -- each fails a test.

## WP-100 — The coach sends the health context once per conversation

Follow-up recorded in WP-86 ("Not changed"): every turn re-sent the full health context,
so an on-device conversation with a full profile usually hit "conversation full" on its
second turn; and the on-device per-turn budget was the 4K design-time figure although
the SDK reports the model's window.

- **Once per conversation:** `HealthContext.contextBlock()` is the context half of
  `promptBlock` (byte-identical output). The session factory's cached conversation
  remembers the block its transcript holds (`sentContext` / `recordSentContext`, matched
  by session identity, so a one-shot insight session or a rebuilt conversation never
  skips it). A later turn whose block is unchanged sends the message plus
  `HealthContext.contextUnchangedNote`; changed data sends the full block again. The
  block is recorded only once a turn completes (`respond` success, or the stream's
  normalizer finishing); a failed or stopped turn records nothing, so a block that never
  completed is sent again (round 1, F2: an earlier "clear on failure" was removed).
  The block is still assembled and snapshotted every turn, so the trace stays true.
- **Budget from the model:** `ModelCatalog.onDeviceContextSize` (live:
  `SystemLanguageModel.contextSize`) sets the on-device budget to half the window after
  `ContextFit.responseReserve` (round 1, F1), never under a quarter of the 4K working
  figure, which stays the fallback. Cloud tiers keep their figures (their providers report no window).

**Tests:** CoreModel -- the full block is the message plus the context block; the
follow-up is the message plus the note. CoachKit -- sent once per conversation; a changed
context is re-sent; a failed first turn re-sends and a failed follow-up keeps the record;
a stream records only on completion; Stop during the first reply re-sends; each tier keeps
its own record across a switch; a one-shot turn and a fresh conversation get the full
block; the on-device budget is half the window after the reserve (as of round 1). Mutation-checked (6): always the full block, change
not detected, a failed turn still counting, a stream recording on any end, the identity
check dropped, a fixed budget -- each fails a test. (A one-shot guard in the orchestrator
was an equivalent mutant -- the factory's identity check already covers it -- and was
removed.)

**Review round 1 (independent `/code-review`, reviews/wp-100-review.md):** no turn runs
without the data; fixed F1–F6.
- F1: the per-turn budget was the whole window, so turn 1 left ~2K of an 8K window for
  the rest of the conversation. > Decided: an even split -- `(window − reserve) / 2`
  (3.6K on 8K, near the old 4K), the rest for the conversation.
- F2: a failed or stopped turn no longer clears the record. Clearing made the next turn
  repeat the whole block (one Stop on turn 2 meant "conversation full" on turn 3);
  recording only on success is enough -- a block that never completed was never recorded.
- F3: Stop had no test (`Task.checkCancellation()` could be removed). The scripted session
  can hold its stream open; a test cancels the reading task mid-reply and expects the
  block on the next turn. Plus a tier switch-and-back test (each tier keeps its record).
  Mutation-checked: removing the cancellation check now fails the Stop test.
- F4: `HealthContext.noContextMessage`, one literal. F5: `sentContext` /
  `recordSentContext` are internal. F6: the note reads "(The most recent health context
  above is unchanged.)".
- Follow-up (pre-existing, not this WP): `MorningInsightRunner` still passes the fixed 4K
  budget on every tier.

**Review round 2:** ship; F1–F6 ✅ (all four mutants killed; the Stop test fails 10/10
without the cancellation check). Doc fixes: N1 -- `noContextMessage` no longer sits under
`promptBlock`'s doc comment; N2 -- this note and an orchestrator comment ("4K window")
corrected. N3 (the Stop test waits a fixed number of yields, not on a signal) noted, not
changed: it can't fail the real code.

## WP-101 — Review nits: purge retry copy and a cancel test

From the App Store stack review's round 2 (R2) and the WP-89 review (N5).
- **R2:** `CloudSyncCopy.retrying` said "iCloud unreachable" for every retryable failure,
  including the coach-chat purge being interrupted. It now reads "iCloud sync didn't
  finish — will retry (…)". The purge's cancel path had no test (the `.retryable` ->
  `.failed` mutant survived): the stub database can now hold a turn page, and a test
  cancels the wipe mid-walk and expects `.retryable(CloudSyncCopy.chatPurgeCancelled)`.
  Mutation-checked: that mutant now fails the test.
- **N5:** `ForegroundSync.resumeRequestedSync`'s doc comment reflowed.

**Review round 1 (independent `/code-review`, reviews/wp-101-review.md):** ships; test
fixes taken.
- F1: the stub's turn-page hold had no escape -- a forgotten release hung the whole suite.
  The hold now releases itself when the caller is cancelled, and `releaseTurnPage()` also
  cancels a hold not yet reached. Checked: deleting the test's release no longer hangs
  (the test finishes in seconds).
- F2: the test pins where the walk stops (one page served, the seeded turn deleted);
  checking the cancel only every other page now fails it.
- F3: the wait is a 5 s deadline, and a missed hold fails the test instead of awaiting the
  wipe. F6: the comment calls it a defensive pin (nothing cancels the wipe today).
- Follow-ups (pre-existing): F4 -- the wipe ledger shows `CloudSyncError` as an enum dump;
  F5 -- offline CloudKit codes could name the cause in the retry detail.

## WP-102 — Morning insights use the serving tier's window

Follow-up from the WP-100 review: `MorningInsightRunner` assembled its context with the
assembler's default budget -- the on-device 4K figure -- on every tier, so an Apple cloud
(PCC) insight was trimmed to what a 4K model holds (insights route only to on-device or
PCC). It now passes `deps.catalog.tokenBudget(for: tier)`: PCC's 32K figure, and on-device
half the reported window after the reply reserve (WP-100) -- the same as chat.

A prompt that leaves no room for health context in that window skips the insight
(`.promptTooLong`, logged as an error) instead of sending one about nothing.

**Tests:** a 100-field profile is sent whole on PCC and trimmed on-device (more on the 4K
fallback than on half an 8K window); a ~9.7 KB prompt against a 3K window skips.
Mutation-checked: a PCC-blind runner and a removed prompt guard each fail a test.

**Review (independent `/code-review`, reviews/wp-102-review.md), two rounds:**
- Round 1 asked for a one-shot budget of the whole window (F1). Round 2 measured that
  against the real on-device model: budgets count bytes / 4, the tokenizer counts health
  JSON at ~1.4-1.6x, and a whole-window insight overflowed from ~5K estimated tokens --
  every morning run would fail for a large profile. > Decided: one-shot requests keep the
  even split; the halving is the estimator's safety margin (documented on
  `ModelCatalog.onDeviceBudget`). The round-1 `purpose:` parameter went with it.
- Also: the test runs on PCC (round 1 tested Claude, which insights never use); the
  prompt-too-long skip is logged; wording.
- Follow-ups: measure before sending (`contextFit`) on the insight path, as chat does;
  size PCC from `PrivateCloudComputeLanguageModel.contextSize` with the same estimator
  margin (F4: at the measured ratio PCC's 32K figure overflows from ~20K estimated);
  drop `assemble`'s on-device default (F6).
**Review round 1 (independent `/code-review`, reviews/wp-102-review.md):** approve; fixed
F1–F3 and F5.
- F1: an on-device insight got the conversation's halved budget though it shares the window
  with nothing but its reply. `ModelCatalog.tokenBudget(for:purpose:)` now takes the
  session purpose (no default, so no caller takes the other's figure): a one-shot request
  gets the whole window less the reply reserve on-device; conversations keep the even split.
- F2: the test runs on PCC (the tier insights actually use) and on-device with an injected
  8K window, against the 4K fallback.
- F3: the wording above says PCC, not Claude.
- F5: a prompt that leaves no room for health context in the window skips the insight
  (`.promptTooLong`) instead of sending one about nothing; tested.
- Mutation-checked (3): a PCC-blind runner (the reviewer's surviving M2), the one-shot
  budget halved, the prompt guard removed -- each fails a test.
- Follow-ups: F4 -- size PCC from `PrivateCloudComputeLanguageModel.contextSize` less a
  reply reserve (chat uses the same 32K figure today); F6 -- drop `assemble`'s on-device
  default budget.
## WP-103 — iCloud errors in words: the wipe's step list and an offline cause

Follow-ups from the WP-101 review (F4, F5).
- **F4:** the wipe's iCloud step showed a `CloudSyncError` as its enum dump
  (`retryable("CloudKit error 3")`), against the step ledger's own "never enum-debug"
  rule. `CloudSyncCopy.wipeStepDetail(for:)` words every case -- the cause and "run the
  wipe again" (the wipe isn't retried for the user, so never "will retry") -- and
  `WipeCoordinator` catches `CloudSyncError` to use it. The status strings `handle` used
  inline (`unexpectedData`, `wipeCollided`) are constants now, the latter shared.
- **F5:** offline CloudKit codes (network unavailable/failure) carry
  `CloudSyncCopy.noConnection(code:)` -- "no connection, CloudKit error N" -- in the retry
  detail; throttling and busy codes keep the bare code.

**Tests:** every `CloudSyncError` arm in the wipe's step list reads as words, says to
run the wipe again and never "will retry"; offline codes map to the no-connection detail.
Mutation-checked: removing the wipe's `CloudSyncError` catch fails the test.

**Review round 1 (independent `/code-review`, reviews/wp-103-review.md):** ships; fixed F1–F5.
- F1: production never threw `.noAccount`, so a signed-out wipe failed "account or
  container unavailable (CloudKit error 9)" on every rerun. `deleteAllCloudData` now checks
  the account after claiming the engine (no sync can slip in) and throws `.noAccount`;
  tested (no deletes attempted, engine freed).
- F2: the cursor failures were fragments ("…could not be decoded Run the wipe again");
  they are sentences now (`CloudSyncCopy.cursorUndecodable` / `cursorUnencodable`).
- F3: `CloudSyncCopy.runWipeAgain`, one constant every wipe message ends with; the test
  checks against it.
- F4: the test covers one error per arm plus the purge, bare-code and cursor messages.
- F5: `CloudSyncCopy.code(_:)` -- one spelling of "CloudKit error N".

**Review round 2:** ships; F1, F3, F5 ✅. N1: the sentence-shape check (`!contains(". .")`)
caught nothing -- the wipe test now requires each message to end " Run the wipe again.",
`failureMessagesAreSentences` checks every failure message starts uppercase and ends with a
period, and `corruptCursorThrows` expects the exact message; the reviewer's two surviving
mutants (the old cursor fragment, a dropped space) now fail. N2: `.noAccount` also covers a
Screen Time / MDM restriction, so the wipe says "iCloud isn't available to HealthLoom…
Sign in to iCloud (or lift the restriction)" instead of claiming "Not signed in".

**Review round 3:** ships; N1, N2 ✅. N3: `failureMessagesAreSentences` now includes
`CloudSyncCopy.unexpected` -- the message the wipe shows for any non-CloudKit error -- so
dropping its period fails the test (the reviewer's surviving R4).

## WP-104 — A Fitbit stream Google never gives is a final, empty answer

Follow-up from the WP-99 review (R3-1): a stream Google refuses for the account
(permission denied) or doesn't offer left the comparison read incomplete, so the
activity detail asked Google again on every return. `GoogleActivityReader
.failure(for:)` treats those two errors as the stream's final answer -- complete and
empty -- so the read is kept for the screen's life; a transient failure (server error,
decoding) still leaves it incomplete, and rate-limited/unauthorized/offline/cancelled
still stop the rest.

**Test:** both final errors give a complete read with the other stream's samples; a
server or decoding error is not final. Mutation-checked: dropping the final-answer branch
fails it.

**Review round 1 (signed off, two lows taken):** F1: only a refusal on a stream's first
page is final; one after pages that read is a change mid-read, so the stream is skipped and
read again next time (`aRefusalAfterPagesThatReadIsNotFinal`). F3: the two Bool predicates
whose order decided the outcome are one exhaustive `StreamFailure` (final / skip stream /
stop all), pinned per error in `eachErrorHasOneOutcome`. F2 (every 403 maps to
`.permissionDenied`, so a quota-style 403 would be kept as final) is logged: Google's newer
APIs send quota errors as 429 (not verified for this one), and a tab switch pops the screen.

**Review round 2:** ships; F1, F3 ✅, F2 noted. R2-1: the later-page refusal test also reads
a steps stream and expects its samples, so a refusal that stops every stream instead of
skipping one (the reviewer's surviving M6) fails it. R2-2: the 429 claim is marked unverified.

## WP-105 — XcodeGen 2.49.1, matching LumiVault

The owner asked to move HealthLoom to the same XcodeGen as LumiVault (LumiVault #78):
2.49.1, the current Homebrew release. 2.46.0 left a diff on every regeneration with
Homebrew's xcodegen. `XCODEGEN_VERSION` and `XCODEGEN_SHA256` in ci.yml move together, and
the project is regenerated in the same commit. The SHA-256 was computed locally from the
release's xcodegen.zip and matches GitHub's published asset digest
(85a9fc41…f63b, 5,801,222 bytes).

Generated-output change: `LastUpgradeCheck` / `LastUpgradeVersion` 1430 → 1600 (project and
scheme), and the scheme's BuildAction gains `buildArchitectures = "Automatic"`. That second
one is a real scheme setting (XcodeGen 2.47): Override Architectures goes from "Use Target
Settings" to "Match Run Destination", so a Release build to a specific destination (Profile)
builds only that destination's architecture. Debug is unchanged. Archives are plausibly
unaffected: iOS devices are arm64-only, and a generic destination still builds every
architecture.

Re-proven on 2.49.1: a test-action `storeKitConfiguration` still emits no TestAction
reference. The key is ignored, and 2.49.1 warns `Unknown key "storeKitConfiguration" in
schemes.HealthLoom.test` (the key exists only on `Scheme.Run`). The project.yml and
TipStoreTests comments that rely on it now name both versions.

**Review round 1 (ships; three lows and a nit taken):** F1: the project.yml note and this
section claimed the test key lands as a duplicate LaunchAction reference. It doesn't, on
2.46.0 or 2.49.1, because the key is ignored. (My probe counted the element's opening and
closing tags.) F2: the note above names the Override Architectures change instead of
calling the diff metadata only. F3: the Makefile no longer says Homebrew gives 2.45.4.
F4 (nit, declined): raising `minimumXcodeGenVersion` to the pin would make a bare `xcodegen
generate` with an older generator fail at once. But it would put the version in a second
place that has to move with ci.yml (one pin, per the Makefile note and AGENTS.md §2), and
`check-xcodegen` and the drift gate already catch an older generator.

The checksum-verified local copy is at `~/Library/Caches/healthloom-xcodegen-2.49.1/` (the
Makefile's `check-xcodegen` reads the pin from ci.yml). Homebrew's `xcodegen` is now 2.49.1
too.

## WP-106 — A running-total chart never runs back in time or counts a workout twice

The owner saw a Fitbit workout's Active energy and Distance lines zigzag: up to about
200 kcal at the workout's end, back to its start, then up again to 314. The cause is that
`HealthKitWriter.saveWorkout` attaches the workout's energy and distance as one sample
spanning the workout, and the same device's per-minute samples cover the same minutes. The
detail summed both, so the headline counted the workout twice. It also plotted the
running total in start order at each sample's end, so the long sample jumped the line to
the end and the minutes drew it back.

**Review round 1 (does not ship; reworked):** F1 (high): the first fix found the total by
shape ("a sample with another inside it") on a line keyed by origin. `.otherApp` mixes
the iPhone, third-party apps and manual entries, so another app's 7 km workout total
was dropped because one 20 m iPhone sample sat inside it. The total is now found by
HealthLoom's own stamp: `MappedMetadata.isWorkoutAttachment` reads the `#distance` /
`#energy` role `saveWorkout` stamps, from the same constants the cleanup deletes by. The
detail marks those samples `isWorkoutTotal`. F4/F5 (equal spans, zero-length samples)
are moot with it.

F2/F3 needed an owner decision. The minutes can cover only part of a workout (a short
overlap with a watch workout, or streams still catching up), and their sum needn't match
the workout's own figure, which the list row and panel show.

> Decided (owner): the minutes when they cover at least 90% of the workout
> (`ActivitySeriesBuilder.minuteCoverage`), else the workout's total. One or the other,
> never mixed.

`oneRecordPerWorkout` applies this per line. Coverage is the union of the minutes' spans,
so overlapping minutes count once. The running total plots in end order, so another
app's nested samples (both kept) can't run the line back in time. F6: the tests pin the
zigzag with a summary check, the threshold at 27 vs 26 of 30 minutes, the union, a
partly covered workout, and other lines left alone. A SyncKit test pins the stamp and
the reader together. Mutation-checked: end-order sort, `>=` threshold, union, stamp-only,
dropping the partial minutes, and a suffix-only stamp check each fail a test. F7: the
cumulative case no longer sorts by start for nothing. F8: two doc comments are reworded.

**Review round 2 (ships; two lows and a nit taken):** R2-F1: coverage is measured up to
the window's end, so a Fitbit workout running past another activity's window draws its
in-window minutes, not its whole total. R2-F2: the detail's HealthKit-to-sample mapping is
`ActivityDetailProvider.activitySample`, and a test pins that it marks only a stamped
attachment. Before this, dropping the flag passed every test. R2-F3: tests pin a minute
running past the workout's end (clipped at it) and a sample starting as the workout ends
(not one of its minutes), and drop an assertion that could never fail. Each of the
reviewer's surviving mutants, plus an unclipped window, now fails a test.

**Follow-up (review F9, plausible, pre-existing; its own WP):**
HealthKit sums one source's overlapping samples, so
Apple Health's own daily energy and distance may count such a workout twice too: the
workout-long attachment plus the per-minute samples, both written by HealthLoom. Needs a
device check of Health's samples for a synced Fitbit workout.

## WP-107 — The coach finds your runs, compares them, and shows what it looked up

Owner's device test: asked on-device for "the details of my last 4 runs" and their technique,
the coach answered about a walk, then gave only distance and heart rate, then went back to
walks for ground contact time and vertical oscillation. "What did the coach see?" showed
only the context fields, never the tools called. Root causes:

- `getWorkouts` listed every workout in the window with no cap: 105 in 30 days is about
  10 KB, more than the on-device model holds. A window short enough to fit held only walks,
  so the runs (Dec 1-3) never reached the model.
- It couldn't filter by type, and analysing several runs took one `getWorkoutDetail` call
  per run, which the on-device budget can't hold.
- The trace didn't record tool calls, so a wrong lookup was invisible.

Changes:
- `getWorkouts` takes an optional type (`WorkoutListArguments`), matched to the entry
  title by word root (`CoachWorkoutText.matches`: "runs" finds Running and Outdoor Run).
  Workouts keep their list numbers. The list stops at `CoachWorkoutText.maxListed` (20),
  newest first, and says how many were left out and how to narrow it. A type with none
  names the types recorded.
- New `compareWorkouts(type, count ≤ 6)`: the newest workouts of a type, each with its
  figures and every sampled measurement's average per device (cadence, stride, ground
  contact time, vertical oscillation, power, heart rate...). One call for "analyse my last
  4 runs", sized for on-device. Tool descriptions steer type and technique questions to it.
- `ChatTurn.toolCalls` (optional, no migration) keeps each reply's tool calls as the chat
  named them. "What did the coach see?" lists them under "N lookups".
- `TierConsentCopy.version` 3: the comparison joined `CoachTools.healthDataSent`, so cloud
  tiers ask for consent again (WP-93's rule).
- `Clamping`, `KnowledgeStore.workoutsWindowDays` and the tools' window and count constants
  are nonisolated: the tool labels read them from non-isolated closures.

**Tests:** CoachKit pins six tools in order, list type forwarding (trimmed, blank as none),
the comparison's clamped count and type, the labels, and exclusion silencing the comparison.
The app tests pin:
- a type listing only that kind under its own numbers;
- no-match naming the types recorded;
- the cap and its note, with and without a type;
- word-root matching (11 cases);
- the comparison picking the newest N of a type with their numbers;
- per-device averages, with totals left out and an empty workout named;
- a reply keeping its own tool calls only.

Mutation-checked: type ignored, no cap, no root, first device only, count ignored, the
turn log not reset, and tool calls not saved each fail a test.

**Review round 1 (changes requested, all mediums and lows taken):**
- **F1/F2:** matching is by whole word now: each word's root, with synonyms folded
  (`CoachWorkoutText.synonyms`). The context calls a ride "Cycling" and the Activities tab
  titles it "Ride", and a model may say bike or jog. Generic words ("all", "my",
  "workouts"...) are dropped as written, so a type that names nothing lists everything.
  Before, "all" matched inside Walk and Elliptical, and "running workouts" matched every
  entry titled Workout. The tests use the app's real titles (Run, Walk, Ride, Workout).
- **F3:** a type-filtered list cut at the cap says only how many are left out.
- **F4:** list and comparison lines carry the entry's own figures only (no linked Fitbit
  figures; `getWorkoutDetail` still has them), and the cap is 12 lines, about 400 estimated
  tokens. Real-token fit is for the owner's on-device check.
- **F5:** `chatToolSetID` is "wp107-chat-v4".
- **F6:** runs record steps, not cadence, so the comparison gives cadence on foot as each
  device's steps per minute, and the description no longer promises a cadence
  measurement.
- **F7:** a turn that fails with nothing to save logs its lookups.
- **Nits:** N1, a blank or generic comparison type names the types recorded. N2, labels
  keep the type as written and say "up to". N4, the expander's doc comment is updated.
  N5, the test is renamed (the days guide text stays duplicated, because `@Guide` needs a
  literal). N6, `CompareWorkoutsTool` is internal.
- **N3 declined:** a refused lookup is still a lookup the coach asked for.

Mutation-checked: synonyms dropped, generic words kept, supplement figures kept, the cut
note's hint kept, cadence for any family, and no cadence each fail a test.

**Review round 2 (ship after XS follow-ups; taken):**
- **R2-F1:** a type and a title match only when all of one's words are in the other's.
  Before, "Strength Training" found Core Training through "training", and "interval
  training" found both and not HIIT.
- **R2-F2:** recorded types leave out titles that name no type ("Workout", for kinds the
  app doesn't map). Passed back, it listed everything and the model looped.
- **R2-F3:** tests pin title roots: Rowing/Rowing, Stair Climbing/climbing.
- **N9:** the failed-turn log of lookups is `.private`.
- **N7, N8 noted:** Google's titles for unlinked sessions are unknown, and the no-match
  answer lists the recorded titles so the model can retry. Cadence counts pauses.
- **Mutation-checked:** an any-shared-word match, unrooted titles, and "Workout" offered
  as a type each fail a test.

## WP-110 — CI's macOS jobs can run on the owner's Mac mini

Stack #126's CI stalled: GitHub's `xcode-27` larger-runner pool cancelled package jobs after
15 minutes ("The job was not acquired by Runner of type hosted even after multiple
attempts"), twice, with no GitHub incident. The owner set up a self-hosted runner on a Mac
mini M4 (16 GB):
- Tart 2.43.0 runs one throwaway VM per job, from `ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2`
  (macOS 27, Xcode 27.2 at `/Applications/Xcode_27.2.app`, passwordless sudo, the iOS 27.2
  runtime and an iPhone 18 Pro simulator, runner 2.339.0), with 8 cores and 12 GB, on External1.
- A host orchestrator (a LaunchAgent as `gh-runner`) polls HealthLoom and LumiVault for queued
  `xcode-27-local` jobs. It takes a one-time JIT registration, clones the base, runs that one
  job, then deletes the clone and the registration.

The host scripts live on the Mac, not in this repo. (Since 2026-12-14 they are code in the owner's private repo `mac-runner`, deployed to the Mac from its `main`; see WP-111.)

- **ci.yml** (as first written; round 1 moved the rule into the reusable `route-macos.yml`, which ci.yml and codeql.yml both call): a `route` job on ubuntu-latest decides the macOS runner once. Both macOS jobs
  read it (`runs-on: ${{ fromJSON(needs.route.outputs.mac) }}`).
  - The Mac is used only when the repository variable `MAC_RUNNER` is a JSON label list
    (`["self-hosted","xcode-27-local"]`) and the run is this repository's own (a push, or a PR
    from a branch here).
  - A fork's PR is routed to `xcode-27`. That is a default only (see review round 1): a fork
    runs its own copy of the workflow.
    Unsetting the variable sends everything back to `xcode-27`.
  - A malformed variable falls back to `xcode-27` with a warning.
- **codeql.yml** (manual only, run by writers): `MAC_RUNNER` or `xcode-27` (since round 1, through `route-macos.yml`).
- **README:** names both runners.
- Both repos already require approval for fork PR runs from all external contributors.

**Checks:**
- Both workflows parse.
- The route script, run with CI's shell options: the Mac for an own run with the variable
  set; `xcode-27` for a fork, an unset variable, a non-JSON value, and a JSON object. Each
  output parses as `runs-on` JSON.
- Smoke test on the Mac: clone, boot, `sudo xcode-select`, Xcode 27.2, one iPhone 18 Pro,
  runner 2.339.0 unregistered, then delete.
- This PR's own CI is the end-to-end test, once `MAC_RUNNER` is set.

**Review round 1 (fix, then PR; all taken):**
- **F1:** the comments and docs claimed fork code never reaches the Mac. A fork's PR runs its own
  copy of the workflows and can ask for `xcode-27-local` directly, so the routing is only a default.
  `route-macos.yml` now says what actually keeps fork code off the Mac:
  - fork-PR approval for all external contributors (never approve one touching `.github/` unread);
  - the Mac's job-started guard;
  - the orchestrator's trusted-run filter.
- **F2:** done on the Mac (not in this repo). A JIT runner takes any queued job with its label, so
  checking a job before registering left a gap. The Tart base image now carries an
  `ACTIONS_RUNNER_HOOK_JOB_STARTED` script that fails every job except a push, a
  `workflow_dispatch`, or a `pull_request` whose head repo is this repo, before the first step.
  - Tested in the VM: push, dispatch and own PR are allowed. A fork PR, a PR with no head,
    `pull_request_target`, `schedule` and empty events are refused.
  - The orchestrator also boots VMs only for those trusted runs.
- **F3, F6, F7:** the routing moved to a local reusable workflow, `.github/workflows/route-macos.yml`,
  that ci.yml and codeql.yml both call, so the rule lives once and CodeQL gets the fork check too.
  - The trust check is an allowlist: push, `workflow_dispatch`, or a `pull_request` from this repo.
  - `MAC_RUNNER` must be exactly one non-empty JSON array of strings. `[]`, two values, a string,
    an object, mixed types, truncated JSON or a bare word fall back to `xcode-27` with a warning.
    All 11 cases were run.
- **F4:** `timeout-minutes` is 20 on packages, 60 on app and 90 on CodeQL, so a hang can't hold the
  one Mac VM for 6 hours.
- **F5:** cache keys include `runner.environment`, so hosted and Mac builds don't restore each
  other's `.build`.
- **F8:** the toolchain notes in ci.yml, codeql.yml, `implementation-plan.md` and the README name
  the Mac, and an Xcode bump now lists the Tart base image too.
- **N1 (owner):** both repos' Actions policy was "local only", which blocks GitHub's own actions
  (checkout, cache, upload-artifact, codeql). The owner switched it to allow GitHub-created
  actions (verified through the API).
- **F9:** this goes at the bottom of stack #126, below #124 and #125.

## WP-108 — Workout tools a small model gets right in one call

Owner's device test after WP-107: "Review data from my last 4 runs and provide feedback on my
technique" on-device. The trace showed "Looking through your Run workouts (last 4 days)" and
"Reading workout 1":
- the model read "last 4 runs" as `days: 4`, which held one run;
- it took "workout 1" as the newest run, but numbers counted every type, so #1 was the Dec 13
  walk and its figures went into the answer;
- it never called `compareWorkouts`.

The tools asked for more planning than the on-device model does.

> Decided (owner): simpler tools; no Claude offer for technique questions.

- `getWorkouts(type, count)`: no day window, so the window is always 30 days.
  - Without a type, it lists the newest `count` workouts (≤ `GetWorkoutsTool.maxListed`, 12),
    numbered across every type.
  - With a type, it lists the newest `count` of that type (≤ `maxWithMeasurements`, 6),
    numbered within the type. Each carries its figures, every measurement's average per
    device, and cadence on foot (the WP-107 comparison, folded in).
  - "My last 4 runs' technique" is one call.
- `compareWorkouts` is removed: folded in above, and one less tool schema.
- `getWorkoutDetail(type, number, measurement)`: with a type, the number counts within it, so
  "Run 1" is the newest run. That is the reading the model already had.
- `healthDataSent`'s getWorkouts entry names the measurement averages.
  `TierConsentCopy.version` is 4, so cloud tiers ask again.
- `chatToolSetID` is "wp108-chat-v5".

**Tests:**
- CoachKit: five tools, labels ("Looking through your last 4 Run workouts", "Reading Run 1"),
  forwarding of type, clamped count (12 untyped, 6 typed), the detail's type, number and
  measurement, and exclusion of a typed list.
- App: list numbering and its note; a number counting within its type, plus no-such-workout
  text; the newest of a type numbered within it; generic types mean every workout; a type's
  list with per-device averages, cadence and the older note.

Mutation-checked: the detail ignoring the type, global numbers in a typed list, the count
ignored, no older note, a clamp ignoring the type, and the detail's type dropped each fail a
test.

**Review round 1 (changes requested; all taken but F5, which is for the owner's device):**
- **F1:** the reader's choices are pure. `CoachWorkoutText.plan(type:count:entries:)` picks the
  type's newest, numbered within it, and `detailPlan(type:number:entries:)` resolves a number.
  The tests put walks between runs, so the owner's bug (the newest walk listed as "1." under
  the Run workouts) fails a test.
- **F2:** the type-word logic moved to CoachKit's `WorkoutType`, so the tools' clamp and labels
  ask the same question as the reader. `WorkoutType.named` is nil for "all" or "my
  workouts", which then list every type, up to 12.
- **F3:** a typed list cut at six says that getWorkoutDetail with the type and numbers 7–N
  reads the rest.
- **F4:** the untyped list says it is numbered across every type and that its numbers go to
  getWorkoutDetail with no type. The tool description says which type to pass back. Both
  hints are pinned.
- **F6:** labels read "Looking through your recent Run workouts (up to 4)"; typed headers quote
  the type.
- **F7:** the consent entry is reworded.

  > Decided (owner): consent asks again (version 4), on the safe side of 5.1.2(i), though
  > no new kind of data leaves.

- **F8:** a detail call for a type with no workouts names the types recorded.
- **F9:** the untyped count below the cap is tested.
- **N1:** `maxWithMeasurements` and `clampedCount` are internal. **N2:** stale comments fixed.
  **N3:** tests use `windowDays`.
- **F5** (size and latency, plausible) is the owner's on-device check: the original prompt plus
  a second typed question.

Mutation-checked: a global pool in a typed plan (the reviewer's M2), the count ignored (M5),
the typed hint dropped (M15), no types hint for an empty type, and the note without a way to
the rest each fail a test.

**Review round 2 (ship after R2-F1; taken, with the nits):**
- **R2-F1:** `ListPlan.ofType` carries numbered picks (`Numbered`), so the plan, not the
  reader, gives a typed list its numbers. The plan test pins 1 and 2, so numbering a pick by
  its place among every workout (the reviewer's M2b) fails it.
- **R2-N1, R2-N2:** labels quote the type ("Looking through your recent "Run" workouts (up to
  4)"), and the label test covers "all" and "my workouts" as every type.
- **R2-N3:** `WorkoutType.named` is internal, with a CoachKit `WorkoutTypeTests`.
- **R2-N4:** the double blank line is gone.
- **R2-N5:** the consent clause is in parentheses.

## WP-109 — The coach header names the tier that answers, and Settings offers a new tier

The owner turned Claude on in Settings, but the coach kept answering on-device. The header
read "On-device · Claude (your key)", the list of enabled tiers, which looked like Claude
answering. The chat stays on its picked tier (On-device by default) until a tier is chosen
in the header's menu, and turning a tier on in Settings never switched it.

- **Header:** names the tier that will answer (`CoachChatViewModel.tierSlotName`), with a
  chevron when there is another to pick. Its accessibility label is "Coach model: X", and
  its value lists the available tiers.
- **Settings:** each path that turns a cloud tier on (toggle, accepted consent, saved key)
  goes through `AIModelsViewModel.turnOn`. When the coach isn't already on that tier, its
  row offers "Use X for the coach?" with *Not now* and *Use*. *Use* saves it as the
  chat's tier. Turning the tier off clears the offer.
- **Chat:** `onAppear` adopts a tier picked in Settings when it can serve.

**Tests:**
- Unit: the offer on the toggle, consent and key paths, none when the coach already uses
  the tier, *Use* saving it, and off or *Not now* clearing it; the slot naming the answering
  tier and falling back when it turns off; the chat adopting the Settings pick only when
  enabled.
- UI: `testTurningOnATierOffersItToTheCoach` (consent → *Use* → the Coach header names
  PCC). `testChatSlotShowsOnlyEnabledTiers` reads the enabled tiers from the slot's
  value.

The owner OK'd the screenshots before the PR (offer row, header, menu).

**Review round 1 (fix, then PR; all taken):**
- **F1:** the offer shows only while its tier can answer (`coachSwitchOffer` gates a private
  pending offer on `catalog.isEnabled` and the toggle). Deleting the key or withdrawing
  consent takes it away, so *Use* can't save a pick that can't serve.
- **F2:** the chat adopts the Settings pick through `selectTier`, which clears the old tier's
  Start fresh and error.
- **F3:** the slot names the selected tier, the one `send` dispatches to, so the header and a
  send can't disagree. (`onAppear` still clamps a disabled pick on return.)
- **F4:**

  > Decided: a remembered pick resumes without an offer. The user chose it; the chat falls
  > back while it can't serve and goes back to it when it can. The comment says so.

- **F5:** the adoption test checks that a pick that can't serve is neither adopted nor tried
  (no "isn't enabled" error on appear).
- **F6:** stale comments on the slot and `CloudGateCache` are updated.
- **F7:** the offer's buttons have 44pt targets and VoiceOver labels ("Use Claude (your key)
  for the coach"). The slot's available-tiers value is comma-joined.
- **M12:** an On-device turn-on is tested to make no offer.

Mutation-checked: the offer ungated, the slot falling back to another tier, adoption
without the enabled check, and adoption by direct assignment each fail a test.


## WP-111 — One package job, one simulator pin, and the WP-110 review's leftovers

The Mac mini runs one VM at a time. HealthLoom's five package jobs each paid a VM boot,
a runner registration, checkout and setup for about a minute of tests. Meanwhile CI picked
its simulator with its own copy of the model list, with no runtime pin. That is how an
iOS 27.2 runtime could re-render Swift Charts and fail the snapshot tests, as it did on the
Mac on 2026-12-14.

- **`scripts/swift-test-packages.sh`:** the one package list and the one way packages are
  tested (`-warnings-as-errors`, plus `no-compiler-warnings.sh` on each log). It runs every
  package even after one fails, and exits 1 if any did. `make test`, `make clean` (`--list`)
  and CI's single `swift test (packages)` job all use it. That job replaces the five-job
  matrix: one cache across `Packages/*/.build`, keyed on the packages' manifests, sources and
  tests (see review round 1, F1), and a 30-minute timeout. The logs are uploaded when the job fails.
- **The app job picks its simulator with `scripts/pinned-simulator-udid.sh`,** the script
  `make test` uses. The result is a pinned iPhone model on the iOS 27.0 runtime, or a loud
  failure listing what is available. CI's own list (no runtime) is gone.
- **The WP-110 review leftovers:**
  - **R1:** the WP-110 design lines above point at `route-macos.yml`, and the Actions
    policy line records the owner's switch.
  - **R2:** `MAC_RUNNER` must contain no empty labels, so `[""]` falls back to `xcode-27`.
  - **R3:** `route-macos.yml` runs with `permissions: {}`.
  - **R4:** the CodeQL restore note credits the approval gate and the Mac's guard, and says
    scheduled runs stay on `xcode-27`.
- **Docs:** the toolchain note and the README name the owner's `mac-runner` repo. It holds the
  Mac's scripts and `versions.env`, including the image's Xcode and simulator runtime.

**Checks:**
- All three workflows parse.
- The `MAC_RUNNER` validation: the real label list is accepted; `[""]`, `["a",""]`, `[]`, a
  string, an object, two values and a non-JSON value fall back.
- The package script with a stub `swift`:
  - one failing package: all five run, the failing one is named, exit 1;
  - a compiler warning in one package's log: that package fails, the rest run.
- `scripts/pinned-simulator-udid.sh` picks iPhone 18 Pro on iOS 27.0 locally.
- The full `make test` runs in the pre-commit hook.

**Review round 1 (all taken; no blocker, high or medium):**
- **F1:** the package cache key hashed `Package.resolved`, which no package has (none has a remote
  dependency). The key never changed, so after the first run every run was an exact hit, and an
  exact hit never saves: one stale `.build` was restored for good. This was true of the old
  per-package keys too. The key now hashes each package's `Package.swift`, `Sources` and `Tests`.
  A change saves a fresh cache, and the previous one still seeds the build by prefix.
- **F2:** the pin script's error no longer mentions CI's deleted copy of the model list.
- **F3:** a missing pinned simulator gets an `::error::` annotation again (the shared script
  prints a plain `error:`).
- **F4:** a blank label (`[" "]`, a tab) also falls back.
- **F5:** "package jobs" now reads "package job" wherever it describes the present: ci.yml,
  AGENTS.md §1.1, the README, the plan, and a CoachKit comment.
- **F6:** both launch-guard steps take their package folders from
  `scripts/swift-test-packages.sh --list`.
- **Also:** the package logs are uploaded as an artifact when the job fails.

Checks: the workflows parse; the label check falls back for `[" "]` and a tab label and
for the earlier classes; the guards' folder list resolves to the five existing `Sources`.

**Review round 2 (approve):** F1–F6 are fixed. N1 (nit) is about the guards' folder check:
if `swift-test-packages.sh --list` ever failed, the check would cover only `HealthLoomApp`,
because a failing substitution in a `for` list doesn't trip `set -e`.
> Decided: not taken. The grep in the same step searches `Packages/*/Sources` by glob, so
> every package is still scanned, and with no `Sources` at all grep exits 2 and fails the step.

### WP-111, part 2 — the AI Models key-sheet flake: the app ruled out, the test made to explain itself

`testClaudeEnableBlockedWithoutKeyThenSaved` failed once on the Mac
(run 49432600765, wp-108). After Cancel on the key sheet, the toggle was tapped again, and
no key sheet came back within 12 s. The same test passed on wp-109 and on every other run.

- **XCUITest can't reach the race.** A test that taps the toggle the instant Cancel lands
  passed 15 of 15 runs on iPhone 18 Pro / iOS 27.0, because XCUITest waits for the app to
  go idle before each action. It wasn't kept.
- **The app hypothesis is refuted.** The suspicion was that SwiftUI drops a sheet requested
  while the previous one is still dismissing, leaving the model at `.keyEntry` with nothing
  on screen. The new `AIModelsSheetRaceTests` hosts the real `AIModelsView` in a window:
  1. It settles the key sheet on screen by either path: straight to key entry, or consent
     then the `acceptConsent` swap, which is the path the Mac's run took.
  2. It cancels, waits until UIKit reports the sheet `isBeingDismissed`, and asks again at
     that moment, the way the toggle does.
  3. Both times the new sheet settles on screen and the model stays `.keyEntry`.

  The moment comes from UIKit, not from a sleep, so a loaded machine can't shift what is
  tested. The cases run `.serialized`. 3 of 3 runs passed. No app change.
- **The UI test now explains a repeat.** If the sheet doesn't come back, it taps once more
  before failing. The message then says whether a second tap brought the sheet (the first
  tap was lost) or not (the screen is stuck), plus the toggle's hittable state and value.
  - The new hittable wait before the re-tap only states the precondition. The existing 2 s
    absence check already lets the dismissal finish (review F1).
  - The `acceptConsent` comment no longer claims the `.consent` → `.keyEntry` swap "keeps one
    live sheet". SwiftUI swaps the sheet for the new item (review F3).
  - A second tap that brings the sheet means the first tap was lost or its request was
    cleared (review N3).

**Tests:**
- `AIModelsSheetRaceTests` (2 cases) is a pin. It catches a presentation change, or a SwiftUI
  regression, that loses a sheet requested mid-dismissal or clears the model afterwards.
  - No production mutant reproduces the drop. Instead, the test's own re-ask was removed:
    both cases failed on both expectations (4 issues), and the file was restored.
  - The `isBeingDismissed` precondition is what keeps it from passing without the race.
- The hardened UI test passed 10 of 10 locally (before the second-tap diagnostic). The full
  `make test` runs in the pre-commit hook.

## WP-112 — No "0 cm" entries in Apple Health: a still minute writes nothing

The owner's screenshot of Apple Health's walking distance showed a HealthLoom entry for every
minute, most of them "0 cm". The Fitbit sends a point for each minute, including still ones, and
each became a sample.

> Decided (owner): skip the zero entries now. Merging each walk's minutes into one entry is
> deferred: HealthLoom's own activity lines and the coach's workout detail read those minutes
> back from Apple Health, so merging would flatten them too.

- **`MappedDecision.empty` / `MappedObject.empty`:** a running total that recorded nothing over
  its interval. Steps, distance, active energy and floors return it for a zero reading.
  - Negative values stay `.skip` (bad data).
  - The page pipeline counts `.empty` points as nothing: not written, not skipped, not an item,
    like an already-written point (review F1). The sync log's "N skipped" means implausible or
    incomplete data, and every run re-pulls 72 h of still minutes.
  - The conflict resolver and the test doubles pass `.empty` through.
- **WP-106's coverage rule.** With still minutes no longer written, a walk's stops leave gaps.
  `ActivitySeriesBuilder.coverage` now counts any gap shorter than `bridgedStop` (5 minutes) as
  covered: between minutes, before the first, or after the last. A walk with pauses, or still
  minutes at its start or end, keeps its minute line instead of a ramp to its total. A gap of
  5 minutes or more stays uncovered: a stretch another device recorded, or minutes not uploaded
  yet.

  > Decided (owner): bridge stops under 5 minutes.
  > Decided (owner, review F3): at the workout's start and end too. If the last minutes haven't
  > uploaded yet, the line can run a few minutes short until the next sync.
- **The feed's freshness (review F2).** The zero samples were how the app knew the Fitbit feed
  was alive.
  - `SyncState.latestPointEnd` (new, optional, local store) records the end of the newest point
    each incremental sync received, still minutes included, capped at the run's time.
    `PagePipeline.processPages` reports it as `newestPointEnd`.
  - **Today:** the steps, distance and energy rows read 0 when Apple Health has no samples since
    midnight but the row's feed delivered a point after midnight
    (`TodayMetricsProvider.cumulativeReading`). Otherwise they read "No data yet".
  - **Data tab:** "Latest" is the later of HealthLoom's newest sample and the feed's newest
    point (`DataTrendProvider.latest`).

  > Decided (owner, review F2): fix the app's readers; Apple Health stays free of zeros.
- **History is unchanged:** zero samples already in Apple Health stay.

**Review round 1** (changes requested; all taken):
- F1: still minutes counted as items on every re-pull.
- F2: Today and "Latest" relied on zero samples.
- F3: the edge gaps.
- F4: tests now build gaps from `bridgedStop`.
- F5 (plausible, not taken): the 7- and 30-day averages skip a worn day with no movement at
  all, now that it has no samples. That is rare; recorded here.

**Tests:**
- **Mapper:** zero is `.empty` for all four types, and the smallest positive reading still writes.
  `.empty` survives `map(_:)`. The two old "zero is accepted" pins are replaced.
- **Sync engine:**
  - a still minute is neither written, skipped nor counted;
  - a re-pull of the same page counts 0;
  - the feed's newest point is recorded even when it is a still minute, and capped at the run's
    time.
- **Today and Data tab:**
  - each running-total row rests on its own feed;
  - a point ending at midnight isn't today's;
  - an empty sum reads 0 only on a feed that reached today;
  - `feedEnds` reads `latestPointEnd`, not the sync cursor;
  - "Latest" is the later of sample and feed.
- **Coverage:**
  - a stop under `bridgedStop` counts as covered, and exactly `bridgedStop` stays a gap;
  - a short gap at either edge is covered, and a long one isn't.

  The R2-F3 end-clip test now uses a 9.5-minute gap, and the 90% threshold test uses a 60-minute
  workout, so both still test what they did.
- **Mutation-checked:**
  - distance zero written, energy zero written, and steps zero skipped each fail a mapper test;
  - `.empty` also counted as a skip fails the engine test;
  - no bridging, a 5-minute gap bridged, and the leading gap bridged each fail their coverage
    test.

- **Mutation-checked in review round 1:**
  - SyncKit:
    - a still minute counted as an item;
    - the feed's newest point not recorded;
    - recorded uncapped;
    - taken from all but the newest point.
  - App:
    - a point ending at midnight counted as today's;
    - an empty sum always 0;
    - the energy row on the distance feed;
    - "Latest" ignoring the feed;
    - the trailing edge and the leading edge left unbridged;
    - `feedEnds` reading the sync cursor.

  Each fails its test.

**Review round 2** (approve once F6 is fixed):
- **F6:** HealthKit reports a denied read as an empty one. With write allowed and read denied,
  sync still delivers and Today would read 0 all day. The zero now also needs Apple Health to
  return a sample of the type in the availability window. That probe fails closed;
  `recentSamplesExist` is shared with the row-hiding probe, which fails open.
- **F7:** edge bridging lets a very short workout, or one whose last minutes are still
  uploading, count as fully covered by a few minutes.

  > Decided (owner): no coverage guard. Fitbit walks under 10 minutes are dropped altogether
  > (WP-113). A walk still uploading may draw a few minutes short until the next sync.
- **F8:** a test now pins that `latestPointEnd` never moves backwards.

Mutation-checked: an inferred zero without readability, and freshness without `max`, each fail
their test.

SyncKit: 413 tests pass. ActivitySeries, Today running totals and Data tab Latest: 34 pass. The
full `make test` runs in the pre-commit hook.

## WP-113 — Fitbit walks under 10 minutes are dropped altogether

WP-112's review F7 found that bridging a workout's edges lets a very short workout count as
fully covered by a few minutes.

> Decided (owner): no coverage guard. Fitbit walks under 10 minutes are dropped altogether:
> - walks only: a short run, ride or strength session stays;
> - from Apple Health and the app alike;
> - new syncs only: a short walk already in Apple Health stays there, and the app hides it.

Their steps and distance still count in the day's totals: those are separate per-minute
streams.

- **`SyncKit.ShortFitbitWalk`:** the one rule. A walk is a session whose mapped type is
  `.walking` (every Google walking variant) or whose HealthKit type is `.walking`. The limit is
  `minimumDuration` (10 minutes), and a walk exactly that long is kept.
  `TypeMapper.workoutActivityType(forGoogleExerciseType:)` and its table are now `nonisolated`,
  so the rule runs anywhere.
- **Sync:** `TypeMapper.decideExercise` returns `.empty` for a short walk. Nothing is written,
  and it is not a skip (`.empty`'s doc now names both its uses).
- **Activities list and the coach's workout tools:** `ActivityConsolidator.consolidate` drops a
  short walk HealthLoom imported (`WorkoutSummary.isDroppedShortWalk`: an import whose HealthKit
  type is walking) and a short-walk stored session alike. Dropping only the workout would bring
  its session back as a standalone entry. A watch's or another app's short walk is never
  touched.
- **The coach's health context:** `KnowledgeDerivation.workoutsField` applies the same filter.
  To support it, `WorkoutRecord` gains `isWalk` and `ExerciseSupplement` gains `exerciseType`.

**Tests:**
- **The rule:**
  - 1 second under the limit is dropped; exactly the limit is kept;
  - a run and an unknown type are kept;
  - walking variants are classified by the mapper's table.
- **The mapper:** a short walk is `.empty`; a walk at the limit and a short run stay workouts.
- **The engine:** a short walk sync writes no workout and no local row, and reports no skip.
- **The Activities list:**
  - an imported short walk and its session are hidden, as is a standalone short-walk session;
  - a watch short walk, an imported short run and a 10-minute walk are kept.
- **The coach:** an imported short walk and a short-walk session aren't counted; a watch short
  walk is.
- **Mutation-checked:**
  - the mapper keeping short walks;
  - the limit compared inclusively;
  - the Activities list filtering workouts but not sessions;
  - the list dropping a watch's short walk;
  - the coach not filtering sessions;
  - the coach dropping a watch's short walk.

  Each fails its test.

SyncKit: 417 tests pass. CoachKit: 231 + 29 pass. ActivityConsolidator and ActivitySeries: 45
pass. The full `make test` runs in the pre-commit hook.

**Review round 1** (approve; all taken):
- **F1:** readiness summed every workout's energy into yesterday's strain, an imported short walk
  included. `yesterdayWorkoutKcal` now filters with `ShortFitbitWalk.isDroppedImport`. That
  filter is a thin HealthKit adapter, and the rule is tested in SyncKit. A user whose only
  workouts in 30 days were short Fitbit walks now gets no strain signal rather than 0 (rare).
- **F2:** a test pins a short walk inside a watch workout. It is dropped before conflict
  resolution: no deferred session, no link, nothing suppressed or counted.

  > Decided (owner, "dropped altogether"): a watch workout's row loses a short Fitbit walk's
  > figures.
- **F3:** the `.empty` docs in MappedObject, PagePipeline and SyncEngine point to
  `MappedDecision.empty` as the one definition.
- **F4:** `WorkoutSummary.isWalk`, `WorkoutRecord.isWalk` and `ExerciseSupplement.exerciseType`
  have no defaults, so every construction site says what it is.
- **F5:**
  - `isDroppedShortWalk` on the CoachKit records and `isDropped(_: MappedWorkoutActivityType…)`
    are internal.
  - `isDroppedImport` is the one "HealthLoom imported a short walk" question. The Activities
    list, the coach and readiness all ask it.
  - The rule's doc says "Fitbit" means the Google Health feed.

Mutation-checked: `isDroppedImport` without its import check, and the mapper keeping short walks
in the watch-overlap path, each fail their test. SyncKit: 419 pass. CoachKit: 231 + 29 pass.
ActivityConsolidator and ActivitySeries: 45 pass.

## WP-114 — The drift job goes through the route like every other macOS job

The *XcodeGen Drift* job was the only one in CI that asked for GitHub's `macos-26` label
directly. On #132 (2026-12-15), GitHub cancelled it after 15 minutes without a machine: "The job
was not acquired by Runner of type hosted even after multiple attempts", with a macOS arm64
capacity notice. The re-run was cancelled the same way, so the run failed over a 10-second check
and held stack #134 (GitHub's stack number for #132 → #133). The packages, app and CodeQL jobs
already go through `route-macos.yml`.

- `project-drift` now has `needs: route` and `runs-on: ${{ fromJSON(needs.route.outputs.mac) }}`,
  so it runs on the owner's Mac mini when MAC_RUNNER is set and the run is trusted, and on
  `xcode-27` otherwise.
- `timeout-minutes: 10`, because the Mac runs one job at a time and the job takes seconds.
- The cost: on the Mac each trusted run boots one more VM (about 30-60 s) and takes one more VM
  slot from LumiVault, which shares the Mac. That is far less than a hosted-pool wait. Fork PRs
  and an unset MAC_RUNNER still use GitHub's hosted arm64 `xcode-27` pool, as the other macOS
  jobs do.
- Review: approved. Its wording fixes are taken, and README's package stage is no longer called
  a matrix (stale since WP-111).
- It needs only macOS's own tools (git, curl, unzip, shasum, awk), not a particular Xcode, so it
  changes no step.
- The `env` toolchain note in ci.yml and the header of route-macos.yml say the drift job is
  routed too.

No other job names a GitHub macOS label: `route` and the launch gates run on `ubuntu-latest`.

To verify in this PR's own CI run: the drift job is routed to the Mac and passes there.

## WP-115 — Google's data disclosure before every consent, and no ECG or irregular-rhythm scopes

Preparing for Google's OAuth verification of the Health API's restricted scopes. The Health
API Developer and User Data Policy (effective 2026-03-24) requires an in-app disclosure. It
must appear in normal use, describe the data accessed and how it is used or shared, and
immediately precede a consent request that takes an affirmative action. The Connect Google
step said only which account to use.

- **The disclosure** (`HealthLoomApp/Google/GoogleDataDisclosure.swift`) has one copy:
  - Google's recommended lead sentence.
  - What HealthLoom reads, one line per requested scope family.
  - How it's used: copied into Apple Health, shown in the app, the coach (and that data
    goes to Anthropic only after turning on Claude and agreeing), read-only, no servers,
    no ads or sale.
  - The Limited Use statement naming the Google Health API Developer and User Data
    Policy, and links to HealthLoom's privacy policy and Google's policy.
  - The button is "Agree & Connect Google".
- **Every consent is behind it, structurally:**
  - `GoogleConsentCoordinating.beginConsent(_:)` and `.ensure(_:)` take a
    `GoogleDataAgreement`, whose initializer is `fileprivate` to the disclosure's Agree
    button. No path can ask Google for a scope the disclosure didn't list.
  - Onboarding shows the disclosure inline.
  - Dashboard's Connect Google and Settings' connect, refresh access and data-type toggles
    go through `GoogleDisclosurePresenter.requestAccess(to:via:)`. It lists only the
    scopes the account is missing, shows RootView's sheet for them, and asks nothing when
    nothing is missing. "Not now" (or swiping the sheet away) asks Google nothing and
    shows no error.
  - Settings no longer calls `GoogleAuthManager.ensure` directly, so
    `IncrementalConsentPresenter` is gone.
  - `missingHealthScopesAfterLoadingGrants` is public, so the coordinator can say what's
    missing.
- **ECG and irregular rhythm notifications are no longer requested.**
  `SyncPreferences.requestedScopes` holds activity, health metrics, sleep and nutrition.
  `syncableTypes` (and with it every consent, sync, Settings toggle and the Data tab's
  local rows) keeps only types under those scopes.

  > Decided (owner, 2026-12-15): drop both for v1. They are among Google's most sensitive
  > data, HealthLoom could keep them only in the app, and each needs its own justification
  > in the review. They can return later as a separate scope review.

  Readings already synced stay in the store until Disconnect & wipe.
- The Data tab's Google panel is now an accessibility container, so its identifier no
  longer replaces its Connect Google button's.
- `GoogleDataType.Scope.displayName` is the one scope name, used by Settings' sections and
  the disclosure.

**Tests:**
- `GoogleDataDisclosureTests`:
  - every use and the one third party are named;
  - the Limited Use statement names the Health API policy;
  - every requested scope says what it reads;
  - the button is an agreement;
  - nothing missing asks nothing;
  - the disclosure lists only the missing scopes, and a decline asks Google nothing;
  - a second ask declines the first;
  - only a real failure shows an error.
- `RequestedGoogleScopesTests`: ECG and IRN are neither requested nor synced.
- The SyncPreferences pins are updated to the requested scopes.
- UI: `testGoogleDisclosurePrecedesEveryConsent` checks the disclosure on onboarding's step
  and the sheet before the Data tab's connect. Not now leaves the button usable; Agree
  dismisses the sheet.

**Review round 1** (hold; all taken except F7, F9 open):
- **F1 (blocker):** `DashboardUITests` still expected ECG and IRN rows. They are now asserted
  absent, and the dead ECG/IRN seeds are gone.
- **F2 (high, plausible):**
  - Checked on the simulator with the real Google client: after Agree, Google's sign-in
    sheet opens ("Sign in to continue to Healthloom").
  - Hardened anyway. `GoogleDisclosurePresenter` holds the answer until RootView's
    `onDismiss` (`sheetDidClose`), so Google's sheet never starts over a closing sheet.
    A close while a newer request shows is ignored.
  - A refused `ASWebAuthenticationSession.start()` now throws the new
    `GoogleAuthError.consentUnavailable` ("Google's sign-in didn't open. Try again.")
    instead of waiting forever.
- **F3:** `GoogleDisclosure(scopes:)` owns both `text` and `agreeButton`. The button's
  initializer is private to the file, so an agreement's scopes are always a disclosure's.
  The header says what the types can't enforce (showing the text beside the button) and
  which test checks it.
- **F4:** two drift pins:
  - `whatTheDisclosureListsIsWhatIsSynced` pins `syncableTypes` grouped by scope;
  - `theDisclosureNamesEveryLiveOffDeviceTier` pins `AppEnvironment.productionLiveTiers`
    (extracted) to Claude as the only off-device tier.
- **F5:** async tests have a time limit. The redaction test uses a token-shaped failure.
  The UI test asserts Agree reaches the (stubbed) consent: the connect panel goes.
- **F6:** `OnboardingConsentResult.problem` is the one wording, redacted, for the Data tab and
  Settings.
- **F7 (low, not taken):** a second disclosure request still declines an unanswered first.
  Merging them would run two Google sheets at once; it needs two Settings toggles within one
  token refresh on a fresh launch.
- **F8:** the Data tab's Connect Google keeps Google's full consent
  (`requestFullConsent(to:via:)`), as before WP-115, so a refresh token left from an earlier
  install can't connect silently. Settings keeps its incremental path, as before.
- **F9 (owner decision open):** ECG and IRN readings synced before WP-115 still feed the
  coach's knowledge profile. They are clinical, so never sent to an AI.
- **F10:**
  - The stale comments in Settings and the README line are updated.
  - The disclosure now names the `openid email` account check ("Your Google account's email
    address, only to check it's a personal account").

Mutation-checked. Each of these fails its test:
- answering before the sheet closes;
- a stale close answering a newer request;
- an unredacted failure;
- Agree that never reaches Google.

The disclosure, scope and SyncPreferences suites (23 tests) pass, and so do the Onboarding and
Dashboard UI tests. The build has no compiler warnings.

**Review round 2** (ships):
- **R1:** `beginConsent` turned every web-session error into `.consentCancelled`, so
  `.consentUnavailable` never reached the app. It now passes through, and the user sees
  "Google's sign-in didn't open. Try again."
- **R2:** onboarding showed a consent failure unredacted. It uses
  `OnboardingConsentResult.problem`, like the Data tab and Settings.
- **R3 (nit, known gap):** `answer`'s one-answer guard has no unit test, because a test can't
  make an agreement. The UI test covers Agree.
- **F9:**

  > Decided (owner): past saved data is irrelevant while the owner is the only tester; only
  > forward-looking behaviour matters. Readings synced before WP-115 need nothing.

**Vendor-neutral coach line** (owner, 2026-12-15: other AI providers will come):
- The disclosure no longer names Anthropic. It reads: "The data it looks up goes to a cloud
  AI provider only if you choose one in Settings and agree to what it receives."
- Each provider's consent sheet (`TierConsentCopy`) still names its destination before
  anything is sent, and the privacy policy lists the providers.
- The pin is now `everyLiveCloudTierAsksConsentNamingItsDestination`: every off-device tier in
  `productionLiveTiers` must require consent and have a consent sheet with a destination.
  It is mutation-checked: an empty Claude destination fails it.
- Review of this commit (ships):
  - `tier.requiresConsent` (always true for off-device tiers) and the non-empty check are
    dropped. With no live cloud tier, the empty loop is correct.
  - The test now checks the gate behind the promise: `ModelCatalog.live` without consent
    enables no live cloud tier. It is mutation-checked: dropping `hasConsent` from Claude's
    gate fails it.

## WP-116 — A fresh simulator for every local test run

The owner reported PosterBoard crash dialogs on griffin during local tests that couldn't be
dismissed.
- 120 of the 124 PosterBoard crash reports came from "HL Reviewer 3". An independent-review
  subagent created that simulator on 2026-12-14 and left it booted, and its PosterBoard
  crash-looped while loading a saved poster (`PRPosterDescriptor _initWithPath`, ambient
  role).
- The pinned test device logged one crash.
- Cleanup: the three "HL Reviewer" simulators were deleted and the pinned iPhone 18 Pro was
  erased.

  > Decided (owner, 2026-12-15): local builds without a test VM, keeping an eye on the
  > crashes.

**The change.** `scripts/test-simulator.sh` creates a fresh simulator of the pinned model
and runtime for each `make test` and `make stress` run, so snapshots still compare against
the model they were recorded on.
- It is named "HealthLoom test <pid of the run's shell>".
- The recipe's EXIT trap deletes it however the run ends.
- `create` first deletes leftovers whose run is gone (a killed run never reaches its trap)
  and leaves a live run's alone.
- The trap first lists any crash reports that simulator logged during the run, as a note
  that never fails the run. Reports are matched by the `.ips` coalition
  `com.apple.CoreSimulator.SimDevice.<UDID>`.
- No temporary marker file: the run passes its start time to `find -newermt`.
- CI is unchanged, because each CI job already runs in a throwaway VM.

**Checked by hand:**
- `create` with a dead owner, then another `create`: the leftover was deleted and the live
  one kept.
- `crashes` found nothing for a new simulator and listed the reviewer simulator's PosterBoard
  reports.
- `delete` left no test simulators.
- The full `make test` runs on the new path in this commit's pre-commit hook.
- **The first hook run failed before any test ran.** xcodebuild launched the test runner into
  a never-booted device that was still finishing its first boot: "Simulator device failed
  to launch app.healthloom" (SBMainWorkspace: NotFound).
  - `create` now boots the device and waits with `simctl bootstatus -b`, as CI's app job does.
  - That run's trap reported the fresh device's crashes (geoanalyticsd and
    ScreenTimeSettingsAgent, shut down mid-boot) and deleted it.
  - A trial of the recipe's steps then passed `GoogleDataDisclosureTests` and
    `OnboardingUITests`, and left no simulator behind.
  - The trial's note listed one first-boot crash of a system service
    (SettingsSearchReindexService). It's Apple's, not HealthLoom's, so we keep watching.
- The full suite passed in the hook on the fresh simulator (9bf75ea). The run's note listed one
  first-boot SettingsSearchReindexService crash, and PosterBoard reports stayed at 124.

**Review round 1** (ship after F1; all taken):
- **F1 (medium):** an interrupt during `create`'s boot left a booted simulator nobody owned.
  `create` now deletes it on INT, TERM or HUP until it hands the UDID to the run. Checked by
  hand: SIGTERM mid-boot makes `create` exit 1, and no simulator is left.
- **F2:** ci.yml's simulator comment and `pinned-simulator-udid.sh`'s header say local runs use a
  fresh copy of the pinned model and runtime.
- **F3:** the trap's `crashes` and `delete` calls get `DEVELOPER_DIR` like `create`.
- **F4:** the Makefile now says "deleted on exit or interrupt", and that a killed run's
  simulator is deleted by the next run's `create`.
- **F5:** `delete_device` keeps simctl's stdin and stdout out of the captured UDID and the sweep's
  pipe.
- **F6:** `make clean`'s `simctl uninstall booted` is noted as being for the dev simulator.

**Review round 2** (signed off; optional items taken):
- **F7:** a SIGTERM to make alone kills only the recipe shell. `create` never saw a signal and
  would boot a device nobody owned.
  - `create` now traps PIPE as well, so handing the UDID to a dead pipe deletes the device.
  - It also checks that its owner is still alive before handing over.
  - The trap is cleared only after the hand-over.
  - Checked by hand: a dead owner exits 1 and leaves nothing; a live owner gets its UDID.
- The ci.yml comment's sentence order is fixed.
- The full hook run on 2b72d8c passed, and PosterBoard reports stayed at 124.

## WP-117 — The first sync shows progress and can be left at any time

Owner feedback: onboarding's step 4 held the user on a spinner until the first sync ended, with no
idea how long. It ran `SyncEngine.syncAll` for the four P0 types inside the view.
- **The first sync is now the app's Sync Now run** (`ForegroundSync.startManualSync(whileRunning:
  .skip)`).
  - It covers every type Sync Now walks, not just P0.
  - It belongs to `AppEnvironment`, so leaving onboarding doesn't stop it. It keeps its
    background time, and the Data tab shows its progress.
  - A run already under way, such as a Health grant at launch, is the one shown. A gated run
    starts nothing, and the step reads as complete.
- **The step shows the run's progress:** the types in flight with their percentages, over a bar.
  - `SyncRunProgressView`, extracted from the Data tab, is the one view both use.
  - `SyncRunProgressView.text` replaces `DashboardView.syncProgressText`.
- **Continue is offered from the first frame.** It reads "Continue While It Syncs" while the run
  goes, then "Continue to Dashboard".
- **When the run ends on screen:** "First Sync Complete" and "The first sync is done…".
  - The Apple Health access hint shows if any type's last sync needs access
    (`FirstSyncView.anyNeedsPermission`, read from `SyncState`).
  - The per-type outcome rows and `FirstSyncRowState` are gone. The Data tab shows each type's
    status.
- The skipped-Google leg is unchanged: no sync, "You're Set Up", and Continue.

**Tests:**
- `FirstSyncStepTests` pins the hint following a needs-permission type.
- `ForegroundSyncTests` now reads `SyncRunProgressView.text`.
- New UI test `testFirstSyncCanBeLeftWhileItRuns`:
  - with `-UITestStubGoogleVolume`, step 4 shows the progress bar and Continue mid-run;
  - continuing lands in the app;
  - the run's result reaches the Data tab.

  In the test simulator Apple Health access is never granted, so every type ends at once on
  "needs access". An assertion that the progress bar was still showing on the Data tab failed
  for that reason, not because the run stopped, and the test now checks the result instead.
- The owner saw the screens (simulator) before the PR.

**Review round 1** (ships after F1; all taken):
- **F1 (blocker):** onboarding's consent never cleared an earlier skip. After someone tapped
  "Continue without Google", quit, then connected Google on a second onboarding, step 4's run
  was gated as "Google skipped" and the step said "The first sync is done" with nothing synced.
  - The clear now lives in the consent coordinators: `GoogleConnectionSetting.record(_:)`, called
    for every live and stub `beginConsent`/`ensure`.
  - The three per-screen `clearSkipped()` calls are gone.
- **F2:** after the run, "Some types didn't finish. They try again on the next sync; the Data
  tab shows which." appears when any type's last sync ended in error or was stopped
  (`FirstSyncView.anyDidntFinish`).
- **F3:** the UI test now checks that the run is mid-flight at the tap: the "Continue While It
  Syncs" label, with the bar still up.
  - Its last check only shows that the run recorded a result.
  - That the run outlives onboarding rests on `AppEnvironment` owning it (WP-53), not on this
    test.
- **F4:** the stale comments are fixed: the stub client, `OnboardingFlowView`, the
  `DashboardView` header, the skip-test header and the quarantined happy-path wait.
- **F5:** `SyncPreferences.manualSyncTypes()` now puts `AppEnvironment.p0Types` first
  (`firstThe(_:of:)`). The first sync and every Sync Now reach steps, heart rate, weight and
  sleep before the rest of the catalogue.
- **F6 (device only):** the "Syncing Google Health" continued-processing banner can't be seen
  on the simulator. Check it on a device.

Mutation-checked. Each of these fails its test:
- `record` clearing on any result;
- `firstThe` not reordering;
- `anyDidntFinish` ignoring a stopped type;
- the stub coordinator not clearing the skip (WP-115's disclosure UI test catches it, because
  the connect panel no longer goes).

**Review round 2** (ships after R1; all taken):
- **R1 (medium, introduced in round 1):** Settings' Connect Google used the incremental
  `requestAccess`.
  - With a refresh token left from an earlier install, nothing was missing, so it returned
    `.success` without calling the coordinator. The skip stayed set, and Connect silently did
    nothing.
  - It now uses `requestFullConsent`, the Data tab's path. That is a full consent, which also
    keeps WP-115's rule that a leftover token must not connect silently.
  - The type toggles stay incremental, since a toggle isn't a connect.
- **R2:** `SyncPreferencesTests` now checks that the production `manualSyncTypes()` leads with
  P0, not only the helper.
- **R3:** the new skip test uses `EphemeralDefaults`.
- **F3:**

  > Decided: that the run outlives onboarding rests on `AppEnvironment` owning it (WP-53). The
  > UI test proves only that the run is mid-flight at Continue and that it recorded a result.
- **Device check (owner, 2026-12-16, TestFlight build from 5ea2594):** the setup screen shows the
  first sync's progress, Continue reaches the app while it runs, and the sync keeps going in the
  background when the user switches apps. F6 is closed.

## WP-118 — A gap between onboarding's stacked buttons

Owner feedback: on the first setup screen, Get Started and Privacy Policy touched. The scaffold's
outer stack has no spacing, so every step with two actions had the same problem, Connect Google's
Agree / Continue without Google included.
- `OnboardingScaffold` now stacks its actions with `actionSpacing` (12 pt) between them. That is
  one change for every step.
- The Welcome snapshots are re-recorded, and a normal run matches them.
- Also from the WP-117 review: two SettingsView comments now say which consent path each control
  takes. A type toggle asks only for a missing scope, so with every scope already granted it
  asks nothing and leaves the skip set.

**Xcode note (2026-12-16):** the App Store auto-updated griffin's Xcode from 27.2 to 27.3 at
06:22. The first `simctl` call then started 27.3's first-launch component install, which waited
for an admin password nobody saw, and every simulator command hung behind it.

> Decided (owner): back to 27.2 for now. It is reinstalled with `xcodes`, which also takes it out
> of App Store updates, and App Store auto-updates are off. A move to 27.3 will be a planned bump
> across CI, Xcode Cloud and the crane image.

## WP-119 — An Apple Health access check in the Sync Log

Owner report: the Health permission sheet came back after every new build for Flights Climbed and
Respiratory Rate (write), although Settings → Health showed both allowed. The launch catch-up
(`catchUpHealthSharing`) shows the sheet when HealthKit reports the whole request set as
`.shouldRequest`. One status for the set can't say which type HealthKit counts as unasked, or why.
- **`HealthKitAuth.accessReport`** is a thin adapter over the exact sets `requestShareAndRead`
  asks for (`shareAndReadRequest`). For each write type it reads `authorizationStatus(for:)`
  and `statusForAuthorizationRequest` on that type alone. For each read type it reads the
  request status only, since HealthKit hides read answers. It also reports the whole set's answer.
- **`HealthAccessReport` / `HealthAccessEntry`** are pure values in SyncKit:
  - Apple Health-style names ("Flights Climbed").
  - `needsAttention` (would ask, or never answered).
  - `allowedButStillAsked`, the inconsistent case. It lists first.
  - a summary line per type, and a text form.
- **The Sync Log** gets an "Apple Health Access" section (`HealthAccessSection`).
  - The check runs only when tapped, at about one HealthKit call per type.
  - It says whether the launch check would show the sheet, lists the types that would bring it
    back, and counts the rest.
  - `SyncPreferences.healthAccessReport` uses the same sets as the sheet and the launch check.

**Tests:** `HealthAccessReportTests` covers the names, the flagging and order (allowed-but-asked
first, settled types out), and the text. The HealthKit queries are an untestable thin adapter. A
fresh simulator, where nothing has been asked, lists every type and "would show the sheet".

Next: the owner runs the check on the phone where the sheet keeps returning.

**Review round 1** (approve WP-118; WP-119 can't answer the question as built; all taken):
- **F1 (high):** the launch catch-up shows the sheet before the Sync Log can be opened, and
  answering it settles every type, so a later check can't see what raised it.
  - The catch-up now saves the report (`LaunchHealthSheetRecord`, text only) the moment it
    decides to show the sheet.
  - The Sync Log shows it as "Before the last permission sheet at launch, (date)".
- **F2:** a type HealthKit can't answer for, or a write the user didn't allow, now counts as
  needing attention.
  - A `Verdict` is the one conclusion. It includes "only when the types are requested together",
    for when the whole set asks but no single type does, so the screen can't contradict itself.
- **F3:** the report also covers the activity detail's separate read request
  (`ActivityDetailProvider.readTypes`), tagged "activity detail".
  - The lead suspect: Flights Climbed and Respiratory Rate are the only types the launch sheet
    asks to write but only the activity detail asks to read.
  - If the phone confirms it, the fix is to ask both directions in one request (a separate WP).
- **F4:** the names now match Apple Health's settings where they differ: Recovery HRV, Weight,
  Steps, Blood Oxygen, Resting Energy, Cardio Fitness, Water, Sleep, Workouts, Workout Routes.
- **F5:** `HealthAccessReport.text` is what the catch-up saves and the Sync Log shows. The
  initializers are internal.
- **F6:** the order test now fails if writes stop coming before reads (the read sorts first
  by name).
- **F7:** `SyncPreferences.healthSharingRequest` is the one request definition. The sheet, the
  launch check and the report read it. The source-scan pin now checks it.
- **Found while capturing:** asking HealthKit about the workout route type alone raises an
  exception that terminates the app (`_throwIfParentTypeNotRequestedForSharing`). The first run
  with the activity detail's set crashed. `HealthKitAuth.readableAlone` asks about a route
  together with the workout type, and a test pins it.

Mutation-checked:
- dropping writes-before-reads fails the order test;
- not flagging an unknown type fails its test;
- the route rule is pinned by `aWorkoutRouteIsAskedAboutWithItsWorkoutType`.

The SyncKit access tests (6), `LaunchHealthSheetRecordTests` and the SyncPreferences suites pass.
On a simulator the check runs to completion and lists both requests' types.

**For the owner, on the next TestFlight build:**
1. Settings → Sync Log: read "Before the last permission sheet at launch", if the sheet appeared.
2. Tap Check, open an activity, tap Check again.
3. Relaunch.

**Review round 2** (F1–F7 and the route crash confirmed; N1–N4 taken):
- **N1:** the verdict counted entries that can't raise the launch sheet: denied writes, unknowns
  and activity-detail types. That pointed at the wrong cause and hid "no single type explains it".
  - `HealthAccessEntry.couldRaiseLaunchSheet` (the sheet's own request, and it would ask or has no
    answer) now decides the verdict.
  - The others are still listed. Unknowns get their own count ("N types couldn't be checked").
- **N2:** HealthKit refuses some requests with an Objective-C exception that `try?` can't catch,
  and the launch report runs before the sheet that would settle things. One such crash would have
  repeated at every launch.
  - `LaunchHealthSheetRecord.beginAttempt()` marks a report as under way, and `endAttempt()`
    clears it.
  - An attempt that never finished keeps the report off at launch for good on that install,
    saving a "Skipped" note instead. The sheet still shows, and the Sync Log's Check still runs
    the report by hand.
  - Writes now go through `shareableAlone`, the route pairing for writes.
- **N3:** the order test's activity-detail read now sorts first by name, so only the sheet-first
  rule orders it.
- **N4:** singular wording ("1 other type answered"); the `.onlyTogether` copy states no cause
  ("no single type in it would ask on its own"); and the name splitter's digit rule is tested.

Mutation-checked: the verdict reading every flagged entry fails `onlyTheSheetsOwnSuspectsDecideTheVerdict`,
and dropping sheet-first fails the order test. The SyncKit access tests (7) pass, and so do
`LaunchHealthSheetRecordTests` (including the attempt guard) and `ManualSyncTypesTests`.

**Review round 3** (signs off after these; both taken):
- **F6 regressed with N3:** in the reshaped order test the write already sorted before the read,
  so the writes-first rule was untested again. The sheet's read is now Blood Oxygen and the
  activity detail's is Active Energy. Removing either ordering rule fails the test (both
  mutation-checked).
- **The launch guard expires with the build.** The attempt mark is now the `CFBundleVersion` it
  ran on, so a new build tries again.
  - The report right after a new build is the one that matters, since that is when the sheet
    returns.
  - An attempt cut short by the app being swiped away no longer switches the report off for
    good.
  - A real HealthKit exception costs at most one crashed launch per build.
  - `aNewBuildTriesAgain` pins it.

## WP-120 — Every AI Models toggle tap explains itself when its sheet doesn't come

Main's CI failed on 6fe1339 (run 49975867887) after the same tree passed on the PR: one UI test,
`AIModelsUITests.testClaudeEnableBlockedWithoutKeyThenSaved`, line 164. The first tap on the
Claude toggle, about a second after the push to AI Models, raised no consent sheet in 10 s.

What the result bundle shows:
- At the failure the toggle was still off and no sheet was up. The tap point (0.92 across the
  row) sat on the switch, so aiming wasn't the problem: the tap never reached it.
- The screen recording stops partway through the push to AI Models, which suggests the
  simulator stalled with the tap landing mid-transition. Plausible, not confirmed.
- Not CodeQL (dispatched at 04:46, five minutes after the failure) and not the run's other
  jobs (they ran one after another).

It is the same lost tap as WP-111, which guarded only the re-tap after the key sheet. The fix is
test-only:
- `tapToggle(_:expecting:)` replaces the bare tap at every toggle tap in `AIModelsUITests`
  (seven). It waits until the toggle is hittable, taps, and waits for the sheet named.
- If the sheet doesn't come, it fails. After ruling out another sheet, a toggle turned on with no
  sheet, and a slow screen (review rounds 1 and 2), it taps once more and says whether that
  brought the sheet (the first tap was lost) or not (the screen is stuck). It never passes on the
  extra wait or the second tap.
- WP-111's inline version of the same diagnosis folds into it.
- The two Claude tests that tapped Accept without waiting for the consent sheet now wait for it.

**Review round 1** (all taken):
- **F1:** another sheet coming up in place of the expected one read as a lost tap or a stuck
  screen, and the WP-111 "no second consent sheet" check after the re-tap could no longer fail
  (one `.sheet(item:)`, so it only ran with the key sheet up). `tapToggle` now checks for any
  other `.sheet` first and fails "came up instead" without tapping again; the dead check is gone.
- **F2:** a sheet that was only slow read as a lost first tap, and a toggle that turned on with no
  sheet read as a stuck screen. Before the second tap, it now fails "turned on with no sheet" if
  the value is 1, and waits another 10 s without tapping ("the screen was slow").
- **F3:** `waitUntilHittable` takes the call site's `file:`/`line:`, so a toggle that never
  becomes hittable fails at the caller, not in the helper.
- **F4:** the tap-point sentence above now says what it means.

**Review round 2** (approved; both taken):
- **N1:** the other-sheet query matched the expected sheet too, so a sheet arriving just after the
  10 s wait read as "came up instead" of itself. `tapToggle` now takes the sheet's identifier
  and leaves it out of that query, and checks for another sheet again after the extra wait, before
  a second tap could land on it.
- **N2:** the WP-120 bullet above now describes the whole diagnosis.

Main's re-run of run 49975867887 (attempt 2) passed on the same tree, so the failure was a flake.

## WP-121 — CodeQL's Swift scan as a manual build that spawns no sandbox

The owner asked to turn CodeQL CI on. A manual run on main (run 49978342023, on the Mac mini)
failed in Autobuild the same way as the September suspension (PR #53): under CodeQL's tracer,
every spawn of `/usr/bin/sandbox-exec` (to evaluate a package manifest) failed with
`posix_spawn error: Bad CPU type in executable (86)`, so packages never resolved.
- It is not GitHub's image: it fails the same on the Mac mini.
- CodeQL 2.27.3's release notes call autobuild and manual builds for compiled languages
  unsupported on macOS 27 with any Xcode, and on macOS 26 with Xcode 27; there is no fixed
  release (latest checked: 2.27.7).
- Other projects got traced Swift builds working on macOS 27 by spawning no sandbox (SwiftPM
  `--disable-sandbox`; for xcodebuild `-IDEPackageSupportDisableManifestSandbox=YES`,
  `-IDEPackageSupportDisablePluginExecutionSandbox=YES`, `OTHER_SWIFT_FLAGS=-disable-sandbox`).

The change, in `codeql.yml`:
- Actions is its own job on ubuntu-latest (`build-mode: none`, nothing to build).
- Swift is its own job on the routed Mac: packages resolve from the committed
  `Package.resolved` before `init`, then a `manual` build of the HealthLoom scheme for generic
  iOS with those sandboxes off and no signing. Resolving first only keeps the remote fetch out
  of the trace; xcodebuild evaluates every manifest again under it, so the manifest-sandbox flag
  is the one that matters.

Trial run 49987505014 (dispatched on this branch, Mac mini) passed both jobs. Swift built under
the tracer (`** BUILD SUCCEEDED **`, 22 MiB of relations), ran 29 queries, and uploaded
`/language:swift` with 0 results; Actions uploaded `/language:actions` with 0 results.

**Review round 1** (ships; all taken):
- **F1:** the header named only macOS 27. CodeQL also calls macOS 26 with Xcode 27 unsupported,
  so moving back to a macOS 26 image wouldn't make the flags removable. It names both now, and
  `ci.yml`'s "arm64, macOS 26" for the `xcode-27` image is corrected to macOS 27 (the run logs
  show macOS 27.0).
- **F2:** "resolve before init (outside the tracer)" overstated it: every failing spawn in both
  logs was a local package's manifest, which xcodebuild evaluates again under the tracer. The
  comments now say the manifest-sandbox flag is the load-bearing one.
- **F3:** the security reasoning cited a sandboxed build in ci.yml, which vets nothing. It now
  rests on first-party local packages, the revision-pinned remote package with resolution
  disabled, and forks never running this copy. The Swift checkout no longer persists its token.
- **F4:** the destination is generic iOS (arm64 only, autobuild's SDK) rather than the generic
  Simulator, which may have built two architectures.
- **F5** (after the first main run): the old `codeql.yml:analyze` configuration's uploads become
  orphaned once the split jobs upload on main.

The push and pull_request triggers are restored with the suspension note gone. No weekly
`schedule`: route-macos.yml doesn't trust it, so it would run on GitHub's `xcode-27` image, where
this build is untried.

**Review round 2** (ships; taken):
- **N1:** the restored triggers had no `concurrency` group, so superseded analyses would queue on
  the one Mac. Added, as in `ci.yml`.
- **N2:** no weekly `schedule` is a departure from the suspension's restore plan, and the header's
  parity line now says so. Left for the owner: keep it off, prove the build on `xcode-27` and
  restore it, or add `schedule` to route-macos.yml's trusted events.
- **N3:** wording (comment wrap, "22 MiB of relations", manifests only).

## WP-122 — One Apple Health request, so answering one sheet can't undo another

The owner's WP-119 Sync Log screenshots (TestFlight, 2026-12-16) found the cause of the sheet that
came back after every build:
1. Before the launch sheet: Flights Climbed and Respiratory Rate *write* never answered; their
   *reads* (asked only by the activity detail) would ask; 51 other types settled.
2. After answering the launch sheet, the Check showed every type in the sheet settled, and the
   activity detail's two reads still open. Opening an activity raised its sheet.
3. After accepting the activity's sheet, the Check showed both *writes* "not allowed", and the
   launch sheet would show again.

Answering the activity detail's read-only request for those two types changed their write
permission, which the launch sheet had asked for. They were the only types asked for in one
direction by one request and the other direction by another, so the two requests kept undoing
each other.

The fix: the app makes one Apple Health request.
- `SyncPreferences.healthSharingRequest` gains `extraRead: ActivityDetailProvider.readTypes`
  (workout metrics, the route, the workout type). `HealthKitAuth.shareAndReadRequest` unions it
  into the read set, so the sheet, the launch check and the access report all use the same sets.
- The activity detail asks through `requestHealthSharing` too. That's a no-op once the launch
  catch-up has asked, and both directions together whenever it does ask.
- `HealthKitAuth.requestRead(objectTypes:)` is gone (its only caller was the activity detail).
  `requestRead(_:)` and `requestWrite(for:)` stay for the packages, with a warning. The header no
  longer claims a read decision can't change the write status.
- The access report drops its sheet/activity-detail split (`HealthAccessEntry.Request`): there is
  one request to report on.
- `theAppAsksAppleHealthThroughOneRequest` scans the app for `.requestRead(`, `.requestWrite(` and
  `requestAuthorization(toShare`, and expects `requestShareAndRead` in `SyncPreferences.swift`
  only. `theOneRequestCarriesTheActivityDetailsReads` and SyncKit's
  `extraReadTypesJoinTheSameRequest` pin the sets.

Mutation-checked: a `requestRead([.floors])` planted in the activity detail fails the scan, naming
the file; dropping the `extraRead` union fails `extraReadTypesJoinTheSameRequest`. Both restored
and checked with cmp.

To check on the phone after the build:
1. When the launch sheet shows, turn Flights Climbed and Respiratory Rate *write* back on (the bug
   left them "not allowed", and one request won't turn them on by itself).
2. Open an activity: no sheet.
3. Relaunch: no sheet.
4. Install the next build: still no sheet. The Sync Log's "Before the last permission sheet" time
   should not move.

**Review round 1** (ships; all but F5 taken):
- **F1:** `KnowledgeStore.requestReadAuthorization()` was a public read-only request, documented
  as the coach's future hook, and invisible to the scan (`.requestReadAuthorization(`). Deleted;
  its docs and CoachKit's `Package.swift` say the coach's reads ride in the one request.
  `theOneRequestCoversTheCoachsReads` pins `KnowledgeStore.readDataTypes` as a subset of its read
  set.
- **F2:** `extraRead` defaulted to `[]` on all four SyncKit signatures, so dropping it at one of
  the three forwarding sites compiled and passed. The defaults are gone; every caller states it.
- **F3:** stale headers (HealthAccessSection, HealthKitPermissionView, AppEnvironment) no longer
  name the activity detail's request or `requestWrite(for:)`.
- **F4:** `shareAndReadRequest` pairs a route with the workout type itself (`readableAlone`), so a
  later caller can't crash the launch check before RootView's guard.
  `aRouteIsRequestedWithItsWorkoutType` pins it (mutation-checked: removing the pairing fails it).
- **F6/F7:** `requestShareAndRead`'s doc moved onto it; the scan's redundant match and the
  presence check are gone, and the scan's comment names its blind spot.
- **F5** (plausible, not taken): opening an activity during the launch catch-up's report could
  overlap its request. The worst case is a second, no-op request, or a skipped follow-up sync
  until the next wake, not a cycle or a crash.

**Review round 2** (ships):
- **N1:** `includingWorkoutShare` defaulted to `false` on the three public signatures: the same
  silent-drop shape as F2, and a dropped forward would stop the sheet asking to write workouts
  while the launch check kept asking. The defaults are gone.
- **N2** (deferred): `KnowledgeStore.healthKitAuth` has no reader left; removing it touches nine
  construction sites, so it waits for that file's next change.
- **N3:** wording and import order.

## WP-123 — Opening the app syncs the Google types last synced over half an hour ago

The owner asked for it with no setting. Background refresh runs only when iOS allows, and a wake
that runs out of time syncs only some types. Opening the app after a while could show old numbers
until the user tapped Sync Now.

- `SyncOnOpen.dueTypes` is the pure rule. Out of Sync Now's types, it picks each type whose last
  sync is at least `staleAfter` (30 minutes) old, or never happened, most overdue first. It uses
  SyncKit's `dueTypes`, the background planner's own rule. It returns nothing:
  - before onboarding finishes (Google may not be connected, and onboarding runs the first sync);
  - without a stored Google token (every type would only fail, on every open; the background
    path stays quiet the same way);
- `ForegroundSync.syncOnOpen` starts that subset through Sync Now's gates (`gatesOpen`, shared
  with `startManualSync`). It does nothing while a run is under way, so it neither doubles nor
  queues one. It runs under `automaticBackgroundTime`, UIKit's plain assertion: the
  continued-processing task is for work the user started, and shows a system banner.
- `HealthLoomApp` calls it when the scene becomes active, outside UI-test launches, with the cheap
  checks first. It runs *before* `resumeRequestedSync`, so a resumed run of a few lock-held types
  can't keep the rest stale; that run's end resumes them.
- "Last sync" for Today's header and the morning insight's gate is one definition,
  `Sequence<SyncState>.newestSyncedAt` (CoreModel).

**Review round 1** (all taken):
- **F1:** no stored Google token meant a full failing sync on every activation; now gated.
- **F2:** per-type staleness replaces "newest across types", which a partial background wake made
  look fresh.
  > Decided (coder, flagged to the owner): per type -- it is what the owner asked for, fresh
  > numbers on open, and a failing type costs one type's run, not all.
- **F3:** the plain assertion replaces Sync Now's continued-processing task.
- **F4:** on-open runs before the lock resume.
- **F5:** docs, and cheap checks first.

Tests (`SyncOnOpenTests`):
- the stale types are due, most overdue first, including the inclusive boundary and never-synced;
- nothing is due without onboarding or a token; a type waiting on Health access stays due;
- an open with a grant's re-sync owed leaves it to the resume's full pass;
- the newest-across-types read;
- an open syncs only the stale types, under the plain assertion;
- an open neither doubles nor queues a run, and a closed gate blocks it.

Mutation-checked, each restored and checked with cmp:
- dropping the token gate fails `nothingIsDueWithoutOnboardingOrAToken`;
- Sync Now's lease in place of the plain one fails `anOpenSyncsTheStaleTypesUnderThePlainAssertion`;
- earlier, `.runAfter` for `.skip` failed the no-doubling test.

`SyncOnOpenTests`, `ForegroundSyncTests` and `TodayHeaderModelTests` (31) pass with zero warnings.

**Review round 2:**
- **N1** (taken): with a grant's full re-sync owed, an on-open subset run's clean finish cleared
  it, so the granted type kept its needs-permission row. `syncOnOpen` now stands aside while
  `rerunRequested`, and the resume's full pass covers the stale types too.
  `anOpenLeavesAnOwedReSyncToTheResume` pins it (mutation-checked: removing the guard fails it).
- **N2** (taken): `needsPermission` types stay in the due set. A type allowed in Settings or
  Health fires no in-app grant, and a still-refused type stops before any network call.
- **N3** (accepted): the unlock notification's resume can still start a lock-held subset before
  the on-open check returns from the Keychain. With per-type staleness, the next open catches the
  rest.
- **N4** (taken): the call site passes the real onboarding value; F2's decision is recorded as
  the coder's. `init(engine:)`'s `.system` wiring stays unpinned (thin adapter).

**Review round 3:**
- **O1** (taken): a type that never succeeds (declined in Apple Health, or failing) stays due,
  and activations can come seconds apart, so every one started a run. `syncOnOpen` now starts at
  most one per `staleAfter`, tracked in memory (`lastOpenSyncAt`).
  `anOpenStartsAtMostOneRunPerHalfHour` pins it (mutation-checked: removing the throttle fails it).

## WP-124 — The Tip Jar in LumiVault's style and tiers

The owner asked for tips set up like LumiVault's, in style and value.
- **Value:** four consumable tiers, LumiVault's prices. `TipProductID` gains
  `.generous = "app.healthloom.tip.generous"` ($14.99) beside $0.99, $2.99 and $6.99. The
  StoreKit fixture gains the product, and the config contract and canary tests name it.
  **Owner step:** create `app.healthloom.tip.generous` in App Store Connect (Consumable,
  $14.99, "Generous Tip"), along with the other three if they don't exist yet.
- **Style** (`HealthLoomApp/Tips/TipJarViews.swift`), with HealthLoom's theme:
  - `TipJarIntro`: a cup, "Support HealthLoom" and a line on what tips support.
  - `TipTierRow`: per tier, its own SF Symbol (`TipProductID.symbol`: cup, mug, takeout bag,
    star), the App Store name, a line of thanks (`TipProductID.thanks`, the copy's one place),
    and the price in an accent capsule (`accentTint` behind `accentDeep`, the palette's
    verified pair).
  - At accessibility text sizes the row stacks (symbol and name, thanks, then the price), so
    nothing breaks mid-word; the first AXXXL render split words and wrapped "$14.99".
  - The rows take plain values, not a `Product`, so they render in snapshots without a StoreKit
    session.
- **SettingsView** keeps every load state (spinner, failed and retry, pending, thanks count, the
  WP-94 hide-when-empty rule). It adds the intro as the panel's first row and the new rows with
  dividers between tiers.

Tests:
- `tiersAreDistinct`: no two tiers share a symbol or line, and every symbol exists.
- `configContract` (four tiers and prices) and the ASC canary.
- `tipJar` snapshots, light and dark at XS and AXXXL.

TipStoreTests and SettingsSnapshotTests: 29 pass with zero warnings. Preview for the owner:
https://claude.ai/artifact/ThygghznBk68RLrW8PfbMp

**Review round 1** (F1–F4, F6 and F7 taken):
- **F1 (blocker):** the project was regenerated before the snapshots were recorded, so the
  committed project lacked the four PNG resources and the drift job would fail. Regenerated
  after recording and committed (now six PNGs).
- **F2:** the intro asked for a tip even with nothing to buy (a past tipper, empty catalogue).
  It shows only when tiers, a spinner or an error follow.
- **F3:** the intro cup is a `@ScaledMetric`, so it stays the section's largest symbol at
  accessibility sizes. The rows' symbol column is one scaled width, so names line up whatever
  the symbol's shape (seen at XXXL).
- **F4:** `configContract` asserts each fixture description equals the tier's `thanks`: the
  fixture is the App Store copy, so the owner enters `thanks` as each product's description.
- **F6:** the TipStoreTests header names four prices.
- **F7:** an XXXL snapshot covers the tightest side-by-side layout.
- **F5** (not taken, unreachable): the view drops a product whose ID isn't a tier, which
  `Product.products(for:)` never returns. Exposing typed tiers from `TipStore` can wait for
  that file's next change.

**Review round 2** (ships; both taken): the intro's gate is the pure `TipStore.showsIntro(slot:)`
with a table test (N2), and `configContract` requires each product to carry App Store copy (N3).

## WP-125 — The Apple cloud (PCC) tier, ready for its entitlement

The owner asked to use Apple's Private Cloud Compute for a larger model than the on-device one.
The iOS 27.2 SDK offers no size choice:
- PCC is one model (`PrivateCloudComputeLanguageModel`), Apple's largest an app can use.
- On-device, the system already picks the bigger `coreAdvanced3` variant where the phone supports
  it (`SystemLanguageModel.default`'s read-only `variant`).

The AI Models PCC row, its consent sheet, quota line and insight routing existed. Production hid
the tier because Apple must grant the managed `com.apple.developer.private-cloud-compute`
entitlement, and a signed app without it crashes on its first PCC prompt. The owner hasn't
applied yet (decision 2026-12-17).

- **`PCCCoachSession`:** the tier's session, `makeProviderSession` over
  `PrivateCloudComputeLanguageModel()`. It needs no key; the Apple Account carries the daily
  quota. PCC's errors map to `CoachError` at the source, on both the respond and stream paths:
  - a reached quota becomes `.rateLimited(retryAfter: resetDate)`;
  - a network failure or service outage becomes `.tierUnavailable` with one named line each.
- **`PCCEntitlement.isGranted`** (false) is THE switch. It makes PCC a production live tier
  (`productionLiveTiers`) and wires its provider (`AppEnvironment.liveCoachProviders`, which also
  builds `wiredCoachTiers`).
  - `theSwitchFollowsTheEntitlementsFile` holds it equal to the key's presence in
    `HealthLoom.entitlements`, so the two turn on together.
- **Going live** (the "flip"):
  1. Apple grants the entitlement.
  2. Add `com.apple.developer.private-cloud-compute: true` under `entitlements.properties` in
     `project.yml`, run `make xcode`, and set `PCCEntitlement.isGranted`. The test fails until
     both are done. `HealthLoom.entitlements` is generated, so editing it directly is lost.
  3. Name Apple Private Cloud Compute in the privacy policy (chat, and opted-in insights). Do it
     at the flip, not during Google's review.
  4. Size the PCC budget from its real `contextSize` (`PrivateCloudComputeLanguageModel
     .contextSize`) with the on-device half-split (WP-100/102), instead of the 32K design figure.
  5. Add the before/after serving-model test (WP-38): the provider builds a `PCCCoachSession`.
  6. Device check: a chat turn, an Apple cloud insight, and a reached quota.

Tests (`PCCTierTests`):
- the switch follows the entitlements file;
- the tier is live and wired exactly when entitled;
- PCC's three errors map, and other errors pass through;
- both answer paths map, keeping the text before a failure.

Mutation-checked, each restored and checked with cmp:
- the flag turned on without the entitlement fails the file test;
- dropping the stream's mapping fails the answer-paths test.

**Review round 1** (ships as a scaffold that stays off):
- **F1** (taken): morning insights skipped the quota. The runner calls the factory directly, past
  the chat orchestrator's quota route, so an exhausted quota failed every sync's retry and no
  insight came that day. `InsightTierRouter.route` takes `pccQuotaExhausted` and falls back to
  on-device (D14.3). `exhaustedQuotaFallsBack` pins it (mutation-checked).
- **F2** (taken, as a step): the privacy policy names only Anthropic. Naming Apple PCC is
  going-live step 3.
- **F3** (taken): a reached quota read "busy, wait a moment". A `rateLimited` with a future reset
  time now says when ("has reached its limit until 6:00 PM"). `aReachedQuotaSaysWhenItResets`
  pins it (mutation-checked).
- **F4** (step): sizing the budget from the real `contextSize` is going-live step 4.
- **F5** (taken): AI Models read PCC's quota even when the tier wasn't live. It reads it only
  when the tier is live.
- **F6** (taken): the steps name `project.yml`, the source of the generated entitlements file.
- **F7** (taken): the guided-generation arm, used by Apple cloud insights, has a test.
- **F8** (step): the WP-38 serving-model test is going-live step 5.
- **F9** (taken): the outage lines no longer repeat "isn't available right now" inside the
  message that wraps them.
- Owner-facing: nothing changes on the phone until Apple grants the entitlement. The SDK offers
  no model-size choice; PCC's reasoning level (`ContextOptions.ReasoningLevel`) is the one
  remaining "bigger" dial, offered to the owner as an option.

**Review round 2** (ships; both taken):
- **N1:** the F1 fix read PCC's quota on every insight run, in the unentitled build too. The gate
  now lives in the catalog: `ModelCatalog.pccQuota(liveTiers:read:)` asks Apple only for a live
  tier, for every caller. AI Models' own guard is gone. `pccQuotaIsUnreadWhileNotLive` pins it.
  A first version of that test passed with the gate removed (on the Mac host the real read also
  returns `.ok`), so the rule takes its reader as a parameter; mutation-checked.
- **N2:** `aReachedQuotaSaysWhenItResets` checks the time-only form for today and the date for
  another day (mutation-checked). `PCCProbe` is private.

## WP-126 — A Google point with no values no longer stops its type's sync

From a code review of the whole code base (2026-12-17), finding 1. Not seen on the owner's phone.

`decodeDataPoint` threw `decodingFailed("… none of … found")` for any point whose value fields all
failed to resolve. One such point failed the page and the run. The cursor held, every later window
contained the same point, and the type never synced again (a backfill chunk holding it failed
forever too). An exercise session with neither distance nor calories was enough.

- The check is asked of the page (`GoogleHealthClient.noPointCarriesAValue`): a page with points,
  none of which resolved a value, still throws the same named reason. That is a renamed field,
  and holding the cursor is right.
- A single point without values decodes with none. `TypeMapper` already skips it, and the Sync Log
  counts it as skipped (WP-64).
- A type whose values are extras is never judged (`GoogleDataTypeSchema.valuesAreOptional`:
  exercise and ECG). An exercise session with no metrics now imports as a workout without them.
- Left as is: a page whose only point has no values still fails. It can't be told apart from a
  renamed field.

**Review round 1:**
- **F1** (taken): every type that keeps its payload was excused, Active Zone Minutes and active
  minutes included, though their minutes are all they carry. Renamed, they would have synced as
  "ok" and overwritten the stored rows with empty ones. The excuse is its own schema flag, set on
  exercise and ECG only. `renamedActiveZoneMinutesNameTheExpectedKey` pins it.
- **F2** (kept, stated): a point without values alone on its page still holds its type, which
  for a type of a few points a window (weight, a nutrition entry) can last until a point with
  values shares the window.
  > Decided (coder, flagged to the owner): keep it. Telling a gap from a rename needs each
  > type's full field list, which the schema doesn't hold; a wrong guess either way is worse
  > than a held cursor that loses nothing. The doc comment and the PR say so.
- **F3** (taken): the page rule is pinned from both sides by
  `aPageOpeningWithAPointWithoutValuesDecodes` and `aPageOfRenamedPointsNamesTheExpectedKeys`.
- **F4** (taken): the exercise test reads the payload it kept instead of checking it exists.
- **F5, F6** (not taken): repeated "skipped" counts are how every skip already behaves; the
  other per-point throws (missing union object or time) are pinned as intended and out of scope.

Tests (`GoogleDataPointDecodingTests`): `onePointWithoutValuesDecodesBesideTheRest`,
`anExerciseSessionWithoutMetricsDecodes`; `unrecognisedValueFieldsNameTheExpectedKeys` still holds
the renamed-field case.

## WP-127 — A daily summary keeps its ID when the phone changes time zone

From the 2026-12-17 code review, finding 2. Not seen on the owner's phone.

Most Google types carry no point name, so the client derives the ID from type + interval
milliseconds. A daily summary (daily resting heart rate, the one `.date` type) has no interval of
its own: its interval is that civil day in the phone's zone. After a zone change the same day got
different milliseconds, a new ID, and a second sample in Apple Health for each day in the lookback.

- `GoogleHealthClient.pointID` keys a `.date` point on the date the API states:
  `daily_resting_heart_rate/2026-07-01`.
- `GoogleHealthClientConfig.civilTimeZone` defaults to `.autoupdatingCurrent`. `.current` is a
  snapshot, and the client lives as long as the app, so civil filters stayed in the launch zone.
- One-time cost, by the forward-looking rule: resting-heart-rate days written by earlier builds
  carry the old IDs. The first run's lookback (72 h, so four civil days) is written once more,
  and so is any day of that history walked again (a reinstall, or a Backfill of resting heart
  rate still under way at the upgrade).

**Review round 1** (signed off; all taken):
- **F1:** after a flight west the day a window opens in was still written twice, now under one
  ID. The filter takes whole civil days, and the stored copy spans the day in the zone it was
  written in, so it can end before the window starts and the existence query missed it.
  `PagePipeline.existenceWindow` widens that query for a daily summary
  (`GoogleDataType.isDailySummary`) by 50 hours each way, in the engine and in Backfill. The
  fetch is unchanged. `aDailySummaryWrittenInAnotherZoneIsNotWrittenAgain` pins it through the
  engine.
- **F2:** the one-time cost above is stated in full.
- **F3, F4:** the ID test names its two zones instead of indexing; the default-zone test says it
  is a pin.
- **F5:** the `date` object is read in one place (`civilDate(of:)`).

Tests (`GoogleDataPointDecodingTests`): `dailySummaryIDIsItsCivilDateInAnyZone`,
`theDefaultCivilZoneFollowsThePhone`.

## WP-128 — A token refresh that fails offline is a network error, not "unauthorized"

From the 2026-12-17 code review, finding 4.

`GoogleHealthClient.fetchPage` turned every failure to get an access token into `.unauthorized`.
An access token lasts an hour, so any sync after a pause refreshes first. Started offline, that
refresh failed and each type's row read as unauthorized, as if the Google connection were broken.

- `GoogleHealthClient.clientError(forTokenFailure:)` maps each `GoogleAuthError`, exhaustively:
  - no response, or an unreadable Keychain (a Keychain fault): `.transport`;
  - the token endpoint answering 429: `.rateLimited`; 5xx: `.server(status:)`;
  - a token response that can't be read: `.decodingFailed`;
  - a grant that is gone or refused (`invalid_grant`, no stored token, any other 4xx):
    `.unauthorized`, as before.
- Both call sites use it: the token before a request, and the forced refresh after a 401.
- Not added: a retry of the refresh itself. `GoogleAuthManager` reduces the transport error to
  its type name, so a dropped connection can't be told from a dead one there.
- `KeptOutFitbitSamples.failure(for:)` is unchanged. A token endpoint answering 5xx now reads
  as `.server` there (skip the stream) where it read `.unauthorized` (stop), so each remaining
  stream asks once more and fails the same way. A throttling one still stops them all.

**Review round 1** (signed off; all taken):
- **F1:** a caller cancelled while the refresh was out got the refresh's own failure, and a red
  row, where every other cancel is a stop. The refresh runs in a task the caller's cancellation
  doesn't reach. The mapping takes `callerCancelled` and answers `.cancelled` first. Not new
  with this WP (it read `.unauthorized` before), fixed here because the lines are these.
  `cancelledDuringTokenRefreshIsCancelled` pins it.
- **F2:** the forced-refresh call site had no test: `offlineForcedRefreshIsTransport`.
- **F3:** a token endpoint answering 429 is `.rateLimited`, not `.server(status: 429)`, which
  the enum's own doc excludes.
- **F4:** the table pins both ends of the 5xx range and a second 4xx.
- **F5:** an unreadable Keychain is a Keychain fault, not a locked phone (the items are readable
  after the first unlock); `.transport`'s doc names the `"tokenStorageFailure"` payload.

Tests (`ResilienceTests`): `offlineTokenRefreshIsTransport`, `revokedGrantIsUnauthorized`,
`tokenFailureMapping`.

## WP-129 — Backfill rounds that only fail wait longer each time

From the 2026-12-17 code review, finding 3.

Once Historical Backfill had been opened, its loop retried every type every 2 seconds
(`interChunkDelay`) for as long as a failure lasted and the app lived. Each retry of a type ran
its watch-coverage query and a 30-day Apple Health existence query before the request that
failed. Offline, or with the Google grant gone, that never stopped.

- `BackfillConfiguration.delay(afterRoundsWithoutProgress:)` is the pure rule: `interChunkDelay`
  while chunks land, doubling for each round in a row that imported none, up to `maxRetryDelay`
  (2 minutes). Never under `interChunkDelay`.
- `runLoop` counts rounds without progress (`roundsWithoutProgress(after:was:)`) and resets on
  the first one that imports. One type failing beside another that imports doesn't slow the walk.
- Unchanged: the loop still exits on the stable outcomes (done, disabled, needs permission),
  and `stop()` still cancels the wait.
- Not done: asking Google before the existence query. The page walk takes the existence set as
  its input, so reordering means restructuring `PagePipeline`; with the backoff the cost of a
  lasting failure is one round every 2 minutes.

**Review round 1** (all taken):
- **F1:** nothing woke the loop from a long wait. `start()` does nothing while the loop lives,
  so Resume, a horizon change and reopening the screen did nothing for up to 2 minutes.
  `retryNow()` ends a backing-off wait and starts the count afresh; `resume()`, `setHorizon(_:)`
  and `BackfillView`'s `.task` call it. The view's 1.5 s poll doesn't. It leaves the plain
  inter-chunk wait (the quota throttle) and a chunk in flight alone.
  `retryNowEndsABackoffWaitAndStartsCountingAfresh` pins it.
- **F2:** a round where every type left was held by an incremental sync counted as no progress.
  Only a round that tried and got nowhere counts now (a failure, or a stop such as a locked
  phone); a round that only waited leaves the count as it was.
  `onlyRoundsThatTriedAndGotNowhereCount` pins it.
- **F3:** `delay(afterRoundsWithoutProgress:)` is internal; nothing outside SyncKit calls it.
- **F4:** the exponent bound guarded nothing (`pow` saturates and the cap absorbs it); removed.

**Review round 2** (signed off):
- **N1.1** (taken): `stop()` cancelling the wait had no test; with the cancellation handler
  removed the suite stayed green, a minute slower. The two loop tests now expect the parked wait
  to end by cancellation.
- **N1.2, N1.3** (next touch): `retryNow()` leaving the plain wait alone, and the trailing clear
  of the held wait, are right in the code and not yet pinned.

Tests (`BackfillRoundRobinTests`): `roundsThatOnlyFailWaitLongerEachTime`,
`aRoundThatImportsWaitsTheInterChunkDelay`, `theDelayDoublesFromTheInterChunkDelayUpToItsCap`.

## WP-130 — A history restart holds against a backfill chunk in flight

From the 2026-12-17 code review, finding 7.

`BackfillCoordinator.restartHistory(for:)` cleared the cursor through its own context. A chunk of
the same type already in flight had read the old cursor and, on finishing, saved its own advance
over the reset. The walk then went on from the middle of the history, and the newer stretch was
never walked again; the one-time HRV migrations that call it had already marked themselves done.

- `restartHistory` only marks the restart, in `BackfillHorizonRecordStore` (`isRestartPending`),
  beside the completed record and as durable. It no longer writes the cursor.
- The type's next chunk applies the mark first thing, under its claim (`applyPendingRestart`):
  cursor cleared and saved, completed record cleared, then the mark. Nobody else holds the row
  then, so nothing writes the old cursor back.
- Until then the type reads as not begun (`status(for:)`, `completedHorizon(for:)`), so the loop
  doesn't take it for done.
- What a chunk in flight wrote stays. The restarted walk's existence diff skips it.
- `restartHistory` no longer throws: it has nothing left that can fail.

**Review round 1** (F1-F3 taken by redesign; F4 gone with it):
- The first version counted restarts in the actor and had a chunk that found the count moved
  leave the cursor cleared. That held only for a chunk whose pull succeeded.
- **F1** (high): an incremental sync of the type in flight has the row from before and saves the
  whole of it after each span, old cursor included. The sync on open and the HRV migrations
  start from the same handler. A count in the coordinator can't reach the other actor.
- **F2:** the chunk's own failure path saved an error status, and the old cursor with it.
- Both are closed by not writing the cursor from outside a claim at all (above).
- Tests: `aRestartDuringAChunkStartsTheWalkAgainAtThePresent` (was `…KeepsTheCursorCleared`),
  `aRestartDuringTheLastChunkIsNotACompletion`, `aRestartDuringAnIncrementalSyncHolds` (the real
  `SyncEngine` as the claim), `aRestartDuringAChunksFailurePathHolds`,
  `aPendingRestartSurvivesARelaunchAndIsAppliedOnce`.

**Review round 2** (signed off for the packages; N1 and N2 taken):
- **N1:** the failure-path test held the chunk at its request, a shape the first version already
  survived. It now holds the chunk inside the catch (a conflict filter that gates the drain),
  where the old direct write was undone.
- **N2:** the shipped store's mark had no test; `theDefaultsStoreKeepsARestartMarkPerType`
  round-trips it on its own defaults suite.
- **N3** (part): the protocol's doc no longer credits `restartHistory` with clearing the
  completed record. The apply's failed save still returns `.failed` with no error row.

Tests (`BackfillChunkingTests`), both mutation-checked (the comparison made always-false fails
both): `aRestartDuringAChunkKeepsTheCursorCleared`, `aRestartDuringTheLastChunkIsNotACompletion`.

## WP-131 — A later watch workout over one part of a split point re-splits the whole point

From the 2026-12-17 code review, finding 5.

A cumulative point (steps, distance, energy) that straddles Apple Watch coverage is written as
parts, each with a `#split-N` ID. When a second watch workout arrived later over one part, the
retroactive cleanup deleted that part only. The part left behind kept the point "known"
(`PagePipeline.isKnown`'s split-base rule), so the point, pulled again, was skipped, and what the
new coverage left of the deleted part was never written back.

- `WatchConflictResolver.cleanupDeleteIDs` adds the other parts of a point to the delete when one
  of its parts conflicts. With every part gone, the pull resolves the point afresh.
- Only for a point the window returns again and holds whole: one starting at or after the
  window's start and ending by its end. The interval is read from the point's ID:
  `GoogleHealthClient.interval(ofDerivedID:)` reads the `type/startMs-endMs` shape `pointID`
  writes. Parts of an earlier point, or of a point with an API name, are left as before: deleted,
  nothing would write them back.

**Review round 1** (signed off; F1 and F2 taken):
- **F1:** in Backfill, a point running past its chunk's end has later parts outside the chunk's
  records and coverage; re-split there it could be written across them. The cleanup takes
  siblings only when the point also ends by the window's end.
- **F2:** a point starting exactly at the window's start is returned (`>= since`); the unit test
  now holds that boundary, which a `>` survived before.
- **F3** (next touch): the mock client returns its page whatever the window, so "returned
  again" rests on `GoogleDataTypeSchema.filter`, not on an engine test.
- **F4** (not taken): `PagePipeline` still derives split bases with its own first-`#` read. The
  two agree on every ID written today.
- The split role has one home (`MappedMetadata.splitRole`, read back by `splitBase(ofPartUUID:)`).

Tests, the first two mutation-checked (sibling deletion switched off fails both):
- `WatchConflictResolverTests.aLaterWorkoutOverOnePartResplitsTheWholePoint` (through the engine);
- `WatchConflictResolverTests.cleanupTakesSiblingPartsOnlyOfAPointTheWindowHoldsWhole`;
- `GoogleDataPointDecodingTests.aDerivedIDGivesBackItsPointsInterval`.

## WP-132 — A token refresh answered after a revoke is dropped

From the 2026-12-17 code review, finding 6.

`GoogleAuthManager.revokeRefreshToken` clears the Keychain and the cache, then waits on Google's
revocation request. The actor is reentrant, and Disconnect & wipe doesn't wait for a sync's token
refresh. A refresh already waiting on its response resumed afterwards, cached the new access
token and wrote it (and a rotated refresh token, when Google sent one) to the Keychain. Landing
after the wipe's keychain step, that token outlived a wipe that had reported every key deleted.

- Changes of the grant are counted (`grantChanges`): a revoke, first thing in
  `revokeRefreshToken` before any suspension, and a new consent as it takes effect.
- `performRefresh` reads the count before anything else and drops the answer if it moved:
  nothing cached, nothing stored, `.missingRefreshToken` thrown.
- It checks again after storing, for a revoke that ran during the Keychain writes, and then takes
  out what it just cached and wrote.

**Review round 1** (F1-F6 all taken):
- **F1** (blocker): a refresh that started while the revoke was still reading or deleting the
  stored token read that token, took its count after the revoke's bump, and stored its answer
  after the wipe. No refresh starts while a revoke is in flight (`revokesInFlight`), and the
  count is read before the stored token. `refreshDuringARevokeIsRefused` pins it.
- **F2:** the second guard had no test of its own: `revokeDuringARefreshsWritesClearsThem`.
- **F3:** a new consent didn't invalidate a refresh of the old grant, whose answer then
  overwrote the new grant's tokens (and a late `invalid_grant` would have cleared it). The count
  moves on a consent too. `refreshAnsweredAfterANewConsentIsDropped` pins it. Not covered: a
  consent landing during the old refresh's own Keychain writes.
- **F4:** a consent whose code exchange was out when the grant was revoked stores nothing
  (`.consentCancelled`): `consentAnsweredAfterARevokeIsDropped`.
- **F5:** the revoke clears the cache first thing, so a revoke that fails at the Keychain no
  longer leaves the manager serving its cached token.
- **F6:** the tests' wait for the held call is bounded.

Test (`GoogleAuthManagerTests`), mutation-checked (both guards loosened fails it):
`refreshAnsweredAfterRevokeIsDropped`.

## WP-133 — CodeQL runs on pushes to main, not on pull requests

The owner asked (2026-12-17) for CodeQL to run only on pushes to main. WP-121 had restored both
the push and pull_request triggers. Each PR ran a second Swift build on the one Mac, beside CI's
app job.

- `codeql.yml`: the `pull_request` trigger is gone. `push` (main, markdown-only changes ignored)
  and `workflow_dispatch` stay. A PR's code is analyzed once it merges.
- The concurrency group is `codeql-${{ github.ref }}`, since there's no PR number to group by.
- Comments: the header's parity line, the note above `on:` (the reason and the owner's decision),
  and the Swift job's sandbox note, which leaned on how a fork's PR run is controlled. Only pushes
  to main and manual runs reach the job now.
- Nothing else depended on it: the repo's ruleset requires no status checks (checked by the stack
  owner session before it was archived), and README and `route-macos.yml` make no claim that
  CodeQL runs on PRs.

**Review round 1** (approve; all taken): the security note's "never a fork's" dropped the
caveat that still holds (F1). A fork's PR that re-adds a trigger runs its own copy, behind
route-macos.yml's controls, and a dispatch can target any branch here. The note above `on:` now
says PRs no longer queue behind the Swift build, and that merges never waited on it (F2). The
header calls the PR exclusion a difference from default setup, not parity (F3). Expected: this
PR itself runs no CodeQL check.

## WP-134 — The app ships with one icon, Knotted Heart

The owner asked (2026-12-17) to remove every icon but the default: the app will ship with only the
Knotted Heart.
- Removed the Woven and Classic `.icon` bundles, the picker's `IconPreviews.xcassets`, the
  Settings App Icon panel (`AppIconPicker.swift`: `AppIconChoice`, `AppIconSetting`,
  `AppIconPickerModel`, `AppIconPickerPanel`) and `AppIconPickerTests`.
- `project.yml` keeps only `AppIcon.icon`, and `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` is
  gone. The comment says why. `AppIcons/LICENSE` now describes the one icon.
- `AppIconTests.theAppShipsOnlyTheKnottedHeart` reads the built Info.plist: the primary icon is
  `AppIcon` and no `CFBundleAlternateIcons` is declared. On main before this change, the same
  assertion fails: the bundle declared two alternates, which WP-90's own test pinned.
- No migration, by the forward-looking rule. A phone set to Woven or Classic by an earlier build
  falls back to the primary icon once those alternates are gone from the bundle. To be sure,
  choose Knotted Heart in the current build's Settings before installing.
- The App Icon section sat between the Units note and the first data-type section (Activity &
  Fitness). Settings now goes straight from one to the other. A simulator screenshot of that spot
  was sent to the owner before the PR.

**Review round 1** (ships; both taken):
- **F1:** the first version of this note put the section in the wrong place (near iCloud Sync)
  and skipped the screenshot on that basis. Corrected, and the screenshot was taken.
- **F2:** `AppIconTests` no longer claims to catch an alternate `.icon` added back without
  `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`. Without that setting actool doesn't declare
  it, so the test couldn't see it.

AppIconTests, SettingsSnapshotTests and SettingsUITests pass with zero warnings.

## WP-135 — The small tip's product ID is app.healthloom.tip.small2

In App Store Connect the owner created `app.healthloom.tip.small` and then deleted it (2026-12-18).
It was Consumable, the right type; it was deleted while the type was in question. App Store
Connect never reuses a product ID, so that ID can't be created again.
- `TipProductID.small` is now `app.healthloom.tip.small2`. The other three keep their IDs.
- The tier's short name, accessibility identifier `settings.tips.small`, symbol and line of
  thanks are unchanged.
- The StoreKit fixture and the App Store ID canary in `TipStoreTests.configContract` name the new
  ID. The canary exists for this: it is the one place that re-types the App Store IDs.
- Type: the tips stay **Consumable**. The Tip Jar is built for consumables: a tier can be bought
  again, there is no restore path, and it expects no entitlements. LumiVault uses the same type.
  **Owner step:** create `app.healthloom.tip.small2` in App Store Connect as a Consumable ($0.99,
  "Small Tip", description "A small token of appreciation").

TipStoreTests (26) pass with zero warnings. The owner created all four consumables in App Store
Connect, `small2` included (2026-12-18).

**Review round 1** (approve): F1 was taken. The rationale said the deleted product had "the
wrong type", but it was Consumable, the right one; the wording now says only that it was created
and deleted. The review also confirmed that non-consumable tips would break the design: they
appear in `currentEntitlements`, they need a restore path for App Review, a repeat purchase is a
free re-download that would inflate the tip count, and other devices' purchases arrive through
`Transaction.updates`.

## WP-136 — One line width for every activity chart line

The owner asked (2026-12-18) to drop the wider line for the data the app uses: the lines in
Apple Health and the Google Health comparison line should be the same width, the thinner one.
- `ActivitySeriesChart.lineWidth` is a single constant, 1 pt (the comparison line's width), for
  every line in every chart. It replaces WP-99's per-line rule (2.5 pt for used lines beside a
  comparison, 1.5 pt in single-source charts).
- The comparison line still reads as secondary: lighter (`opacity` 0.55) and drawn underneath
  (`drawOrder`). The legend swatches follow the same width.
- Unchanged: the 3 pt route line on the activity map (not a chart line).
- `theLineTheAppUsesIsDrawnWiderAndOnTop` became `theComparisonLineIsLighterAndUnderneath`. There
  is nothing left to compare, since one constant holds the width.
- The activity detail snapshots were re-recorded (three references; the list snapshots came out
  byte-identical). ActivitySeriesTests and ActivitiesSnapshotTests (31) pass with zero warnings.

## WP-137 — The coach's store no longer holds the Health permission object

Follow-up from the WP-122 review (N2): `KnowledgeStore.healthKitAuth` had no reader once the
app asked for Health access in one request. It is gone from the store and its nine
construction sites (the app's `AppEnvironment` and eight in tests). CoachKit's
`Package.swift` comment now names what it still takes from SyncKit -- `isClinicalType` and
the sync's reading rules (Activities folding, night HRV, sleep source, short Fitbit walks,
the import stamp) -- and says the app asks for the reads.

**Review (independent `/code-review`, reviews/wp-137-review.md):** ships. F1 (low): the
comment named `TypeMapper` (comments only) and missed `NightlyHRV`, `SleepSourceSelection`,
`ShortFitbitWalk` and `MappedMetadata`; now listed, so a change to those rules reads as a
coach change too. F2 (nit): reflowed. F3 (nit): `import SyncKit` dropped from
`YouViewModelTests` and `TierSwitcherTests`, whose only SyncKit symbol was `HealthKitAuth()`.
The reviewer's one failure of WP-138's `pccWindowIsReadOnce` came from that WP's
never-retry mutant, planted in the shared tree during the review run.

**Tests:** no behaviour change, so none added; CoachKit's suites (232 + 29) and the app's
pass unchanged with zero warnings.

## WP-138 — The Apple cloud (PCC) tier goes live

Apple granted the managed `com.apple.developer.private-cloud-compute` entitlement on
2026-12-18, and the owner enabled it on the `app.healthloom` App ID (Additional
Capabilities). WP-125's going-live steps:

1. Done: the grant.
2. Done: the key is under `entitlements.properties` in `project.yml` (regenerated), and
   `PCCEntitlement.isGranted` is true. `theSwitchFollowsTheEntitlementsFile` holds them
   together. PCC is now a production live tier and its session is wired.
3. The privacy policy names Apple Private Cloud Compute (chat, and opted-in insights): the
   owner had it written on 2026-12-18 (site repo PR #60); live at healthloom.app/privacy/ the
   same day (checked: effective December 18, 2026, names Private Cloud Compute). Review F1 met.
4. Done (WP-102 review F4; reworked in the review rounds below): `ModelCatalog.pccBudget`
   gives PCC the on-device even split --
   half the window after the reply's reserve -- over the model's real `contextSize` once read,
   else Apple's quoted 32K (`ContextAssembler.privateCloudComputeContextSize`, renamed from
   `...TokenBudget`: it is a window, not a budget). So a turn's context is 15.5K estimated
   tokens until the window is read; the whole 32K would overflow from ~20K estimated at the
   1.4-1.6x undercount measured on-device (a projection, review F7). `contextSize` is async and asks Apple, so
   `PCCContextSizeCache` reads it once (each turn waits up to 3 s for it before its checks; the
   quoted figure stands in only while a read runs over), retries a failed read on the next
   ask, and is asked only while
   the tier is live (`ModelCatalog.pccContextSize(liveTiers:cache:)`, like the quota's N1
   gate). PCC has no tokenizer (`tokenCount` is `SystemLanguageModel`'s), so its turns can't
   be measured before sending; the budget is the only guard.
5. Done: `theAppleCloudProviderBuildsTheAppleCloudSession` -- the provider builds a
   `PCCCoachSession` (WP-38's serving-model check).
   - Settings now shows "Generate via Apple cloud" under Morning Insights (WP-94 hid it while
     the tier wasn't live). `testInsightTogglesEnableWithPermissionGrant` asserted it hidden; it
     now expects the row and flips it on.
6. **Owner, on device:** a chat turn on Apple's cloud, an Apple cloud morning insight, and
   (when it happens) a reached quota's "has reached its limit until …" line.

No Info.plist key: `AppleLLMPrivateCloudCompute`, named by some write-ups, is a third-party
library's own opt-in flag (callstack `ai` PR #278); the iOS 27.2 SDK has no such key.

**Tests:** CoachKit -- the budget is half the window after the reserve (quoted, real, and the
floor) and the catalog uses the read window; the cache reads once with one read in flight,
retries a failure, and a non-live tier never reads. App -- the serving-model check.
Mutation-checked (each restored, cmp): two reads at once, no retry, a read while not live,
the whole window as budget, and the provider building a bare provider session (skipping
PCC's error mapping) -- each fails a test. CoachKit 234 + 29 and the app's tier, insight and
AI Models suites (72) pass with zero warnings.

**Review (independent `/code-review`, reviews/wp-138-review.md):** ships.
- **F1 (high, owner):** Apple PCC now gets health context in production while the privacy
  policy names only Anthropic. Fine while the owner is the only tester. **Before any build
  reaches anyone else** (Google's OAuth reviewer via TestFlight, external testers, the App
  Store): the policy names Apple PCC, or `isGranted` goes false for that build. Raised with
  the owner.
- **F2 (taken):** the window read logs its size (`notice`) or its error (`error`) instead of
  a silent `try?`, so the device check can read the window the budget used.
- **F3 (taken):** the first turn of a launch, and a cold-start overnight insight, were sized
  from the quoted 32K because the first ask only started the read. `pccContextSize` and
  `tokenBudget(for:)` are now async: every Apple cloud turn awaits the window
  (`PCCContextSizeCache.contextSize()` -- the known value, the read in flight, or a new
  read; concurrent asks share one). The insight runner awaits it before its dispatch
  re-check, so the re-check stays the last step before generating.
- **F4 (taken):** the test double answers nil when its script runs out (an extra read fails
  the count instead of crashing the suite) and reads its count under the lock. The cache test
  now holds the read open behind a gate, so two concurrent asks really overlap.
- **F5 (taken, wording):** the serving test's "catches" says it sees the wrapper, not the
  model inside (the SDK has no model accessor); the device check confirms who answers.
- **F6 (taken):** `PrivacyInfo.xcprivacy`'s comment says why PCC isn't "collected" (Apple
  keeps nothing past the request).
- **F7 (taken):** the 32K overflow is called a projection from the on-device ratio; the
  insight runner's comment covers both tiers' halving.
- **F8 (nit, not taken):** `live()`'s wiring of the not-live gate is untested; the gate itself
  is.
- **F9 (partly):** `privateCloudComputeContextSize` is internal; `pccContextSize` stays a
  public init parameter like `onDeviceContextSize`, its sibling.
- Mutation-checked after the rework (each restored, cmp): no sharing of the read in flight, no
  retry, the value never stored, a read while not live, the window ignored -- each fails a
  test. The concurrency test passed 5 of 5 repeats.

**Review round 2 (reviews/wp-138-review.md, round 2):** F2-F7 ✅, F8 not taken, F9 partly; F1
now has the policy PR. New:
- **F10 (medium, taken):** round 1's F3 made the budget await the window, which put a wait
  between the chat path's consent/quota checks (`quotaRoute`) and the request: consent
  withdrawn during the read still sent the turn to Apple (the reviewer's probe confirmed it).
  The read now happens first -- `ModelCatalog.prepareBudget(for:)`, awaited by `respond`,
  `stream` and the insight runner BEFORE their checks, and only for an enabled Apple cloud
  turn -- and `tokenBudget(for:)` is synchronous again, so nothing waits between the checks
  and the request. `consentWithdrawnDuringTheWindowReadStopsTheTurn` (both paths) pins it.
- **F11 (medium, taken):** the read had no time limit; a stalled `contextSize` would hang the
  turn and every later one. `PCCContextSizeCache.prepare()` races the read against
  `readTimeLimit` (3 s, injected `wait` seam) with a once-guarded continuation; on timeout the
  turn uses the quoted 32K and the read keeps going, storing its own answer for a later turn.
  The log line carries how long the read took.
- **F12 (taken):** the shared read is scripted to succeed, and the test checks neither turn
  goes ahead while it is out (a joiner that skips the wait now fails).
- **F13 (taken):** every wait in the window tests is time-bounded and each test has a
  one-minute `.timeLimit` (not enough on its own: round 3, F17).
- **F14, F15 (taken):** the privacy manifest comment and steps 3-4 above match the review.
- Mutation-checked (each restored, cmp): `respond` or `stream` preparing after the route, no
  shared read, a joiner skipping the wait, the read never stored, a failure remembered, a read
  while not live, a read without consent -- each fails a test. The new tests passed 20 of 20
  repeats. CoachKit 238 + 29 pass with zero warnings (the round-3 review's count).

**Review round 3 (reviews/wp-138-review.md, round 3):** ships. F10, F11, F12, F14 ✅; F1 closed
(the live policy names Private Cloud Compute, effective December 18, 2026). New:
- **F16 (low, taken):** a read Apple never answers cost every later Apple cloud turn the full
  3 s again (quota fallbacks too, since the read comes before the quota check). The cache
  now waits once per read: after a wait runs out, later turns don't wait for that read, and
  the timeout is logged once. A failed read is still asked again, with its own wait.
- **F17 (low, taken):** without the time limit `pccWindowReadTimesOut` hung the run instead of
  failing (`.timeLimit` can't end a test parked on a continuation). The timeout tests now
  let their read through after 5 s themselves, so that version fails in finite time.
- **F18 (low, taken):** `consentWithdrawnDuringTheWindowReadSkips` (MorningInsightTests): the
  runner's read withdraws consent; the insight is skipped as `tierChangedMidFlight` and no
  session is built. A runner that read after its re-check fails it.
- **F19 (low, decided):** Stop tapped during the first read of a session (at most 3 s) isn't
  seen until the turn dispatches; the request then starts and is cancelled at once by the
  stopped stream. > Decided: keep. Consent stands for a message the user sent; Stop ends the
  reply, as a Stop just after sending does on every tier. Making the read cancellable would
  need a cancellation outcome for `stream`/`respond`, whose errors are `CoachError`.
- **F20 (nit, taken):** the stuck-read test records the time limit the wait gets and expects
  `readTimeLimit`.
- **F21 (nit, taken):** step 4's "overflowed" and "the quoted figure stands in for that turn",
  and round 2's "no spin can hang the suite" and test count, are corrected above.
- Mutation-checked (each restored, cmp): waiting on every turn, a time limit of 1,000 x, no
  time limit (fails in a minute, no hang), and the runner reading after its re-check -- each
  fails a test. The window tests passed 20 of 20 repeats. CoachKit 239 + 29 pass with zero
  warnings.

**Review round 4 (reviews/wp-138-review.md, round 4):** ships; F16-F21 ✅, the F19 decision
holds (the reviewer adds: a request that reached Apple before the stop may count against the
daily quota).
- **F22 (nit, decided):** the cache's bookkeeping (the flag resets, the read-number guard, the
  log-once guard) is correct on every interleaving the reviewer walked, but removing any one
  passes the tests. > Decided: keep as is, unpinned for now -- the code is right, and each
  guard covers only a read that overruns, then fails, then is joined during the next read's
  wait (a test needs a held wait to stage it); pin it when the cache next changes.
- **F23 (nit, taken):** the timeout log line starts "Apple cloud context window:", as the read's
  lines do, so one log filter finds all three; `pccWindowReadTimesOut`'s comments no longer
  say later turns join the read.

**Screenshot check (before the PR):** the consent sheet's large title cut "Enable Apple cloud
(PCC)?" to "Enable Apple cloud (P..." on the iPhone 18 Pro simulator -- seen only now that the
tier shows. `AIModelsView.consentSheet` uses an inline title, as the Google disclosure sheet
does; the screenshot shows it whole. No test: it is layout, checked by screenshot.
AIModelsUITests (5) pass.

## WP-139 — Activities reads Fitbit sessions and Apple workouts over one window

Follow-up from WP-88: the Activities list read 30 days of HealthKit workouts but every stored
Fitbit exercise session. Past 30 days it listed Fitbit sessions with no Apple workout to fold
into, even where the watch recorded the same activity (deferred sessions shown as if
Fitbit-only).

- `ActivitiesProvider.windowStart(now:calendar:)` is the one window: the start of the day
  `windowDays` (30) back. A day boundary, so the date `ActivitiesView`'s `@Query` (built in
  `init`) and the workouts' `.task(id:)` read stays the same all day.
- `ActivitiesView.exerciseSessions(since:)` filters sessions to the window with HealthKit's
  overlap rule (`end >= since`, review F5), and `recentWorkouts(since:now:)` reads workouts from the
  same date. The view reads `since` once per value and passes it to both.
- The coach's workout lookup (`CoachWorkoutReader`) fetches through the same descriptor over
  the same window (review F6) instead of fetching every session and
  filtering by start in memory. A session running across the window's start now counts, as
  its workout does.

**Tests:** `theActivitiesSessionsShareTheWorkoutsWindow` -- the window starts at the day
boundary 30 days back, a session inside or across its start is listed, one that ended before
it is not (one ending exactly at it is listed since review round 2, F5). Mutation-checked (each restored, cmp): no window, a start-based
window, no day boundary -- each fails it. ActivitySeriesTests, ActivitiesSnapshotTests,
CoachWorkoutTextTests and ActivitiesUITests (51 + 1 UI) pass with zero warnings.

**Review (independent `/code-review`, reviews/wp-139-review.md):** ships.
- **F1 (low, taken):** the workouts' `.task` had no id, so a view value built after midnight
  moved the sessions' window a day while the workouts stayed until a pull to refresh. It is
  `.task(id: since)` now.
- **F2 (low, decided):** the coach's `getWorkouts` tool lists what overlaps its window (the
  HealthKit rule, now for sessions too); the profile's "N workouts in the last 30 days" counts
  what started in it (`LocalKnowledgeReader`, `HealthReadStore`). They can differ by an
  activity running across the window's start -- and, since round 2's F6 moved the list to the
  day boundary, by what started earlier on the window's first day (the count starts at the
  clock time 30 days back). > Decided: keep both -- a list should show an activity it partly
  covers, a count shouldn't count it twice across windows; single-sourcing the session
  descriptor below the app layer would reopen code review 2026-08-28 #7. The first-day gap
  is up to a day wide (round 3, F9): the list matches the tab the user sees, and the count's
  "last 30 days" is a rolling figure.
- **F3 (nit, taken):** at the window's start an activity running across local midnight 30
  days back can show its Fitbit session without the watch workout it links to (listed as a
  standalone session) or the reverse, when only one of the two overlaps the window.
- **F4 (nit, taken):** the day-boundary comment says what it keeps stable (the query's date
  and the task id), not that it saves a descriptor.

**Review round 2 (reviews/wp-139-review.md, round 2):** ships after F5. F1 ✅, F2 ✅ decided,
F3 became F5, F4 left a stale line here (F8).
- **F5 (low, taken):** sessions were filtered `end > since`, but HealthKit's overlap predicate
  is `endDate >= start` (the reviewer printed it). A workout and its Fitbit session both ending
  exactly at the window's start listed the workout without its Fitbit line. The filter is
  `end >= since`; the test's "ends exactly at it" row is now listed.
- **F6 (low, taken):** the coach's `getWorkouts` read a rolling `now - 30 x 86,400 s` while the
  tab starts at the day boundary, so the tab's oldest row could be missing from the coach's
  "in the last 30 days". `CoachWorkoutReader` reads from `ActivitiesProvider.windowStart`, and
  `ActivitiesProvider.windowDays` is `GetWorkoutsTool.windowDays` -- one number, one start.
  The profile's workout count keeps its own window (F2 decision).
- **F7 (nit, taken):** the window test adds 1 April 2027 00:30 in Los Angeles, after the
  clocks went forward: 2 March, where a seconds-based window gives 1 March.
- **F8 (nit, taken):** the day-boundary line above says what stays the same.
- Mutation-checked (each restored, cmp): `end > since` fails the "exactly at" row, a
  seconds-based window fails the daylight-saving case. `CoachWorkoutReader` reading from
  `windowStart` has no test of its own (a HealthKit adapter); the shared constant and the
  shared function are the guard. ActivitySeriesTests, ActivitiesSnapshotTests,
  CoachWorkoutTextTests (51) and ActivitiesUITests pass with zero warnings.

**Review round 3 (reviews/wp-139-review.md, round 3):** ships. F5-F8 ✅.
- **F9 (low, decided):** the coach's workout list (day boundary) and the profile's workout
  count (clock time) start at different times of the window's first day; the F2 decision
  above now covers it.
- **F10 (nit, taken):** the Tests line above says a session ending exactly at the window's
  start is listed.

## WP-140 — The morning insight is measured before it is sent; the assembler takes the tier's budget

Follow-ups from WP-102's review (and F6 there).

- **Measured before sending.** Chat measures the real transcript plus prompt against the
  on-device window before sending (WP-86, `CoachSession.contextFit`); the insight didn't. Its
  budget counts bytes / 4, which undercounts health JSON (~1.4-1.6x on-device), so the even
  split is only a margin. `MorningInsightRunner` now measures the on-device prompt it is about
  to send. Over the window, it assembles once more with the field budget cut by the measured
  overshoot (`refittedBudget(_:after:)`: removing as many estimated tokens as the overshoot
  in real tokens removes at least that many, since the estimate undercounts) and measures
  again; still over skips the run as `.doesNotFit`, logged as an error like `.promptTooLong`,
  instead of failing mid-generation every morning.
- **Only on-device, after the re-check.** Only the system model can count tokens, and an
  on-device insight never leaves the phone, so the wait after the consent re-check can't send
  a withdrawn-consent insight anywhere (WP-138's rule: the re-check is the last wait before
  anything goes to Apple). The `tier == .onDevice` check makes that hold whatever a cloud
  session's `contextFit` returns.
- **No default budget (WP-102 review F6).** `ContextAssembler.assemble` took
  `tokenBudget: Int = onDeviceTokenBudget`; that default is what trimmed an Apple cloud
  insight to the on-device figure before WP-102. It has no default now: both production
  callers already pass `ModelCatalog.tokenBudget(for:)`, and 17 test calls state the
  on-device figure they meant.

**Tests** (MorningInsightTests; the session double measures like the model: fixed overhead
plus model tokens per estimated token, against a window):
- `anOverfullInsightIsRefitted`: a prompt 20% past the window by count (inside half of it by
  estimate) is measured twice and sent with fewer fields than a roomy run, and what is sent
  fits.
- `anInsightThatStillDoesNotFitSkips`: still over after the refit skips as `.doesNotFit`;
  nothing is generated or stored.
- `aCloudInsightIsNotMeasured`: an Apple cloud insight is generated without a measurement.
- `refittedBudget`: the overshoot includes the reply's reserve; a fit leaves the budget; it
  never goes below 0.
- Mutation-checked (each restored, cmp): no measurement, a refit at the same budget, measuring
  a cloud insight, an overshoot without the reply's reserve, and sending a request still over
  -- each fails a test. MorningInsightRunnerTests (19), YouViewModelTests and
  CoachChatViewModelTests pass with zero warnings; CoachKit 239 + 29.

**Review fixes (`reviews/wp-140-review.md`):**
- F1: the refit cut the overshoot from the budget, but field selection stops at the first
  field that doesn't fit, so the first assembly can use well under its budget; an overshoot
  smaller than that gap assembled the same prompt again and skipped a run that dropping a
  field would have saved. `refittedBudget(used:of:after:)` now cuts from what was used
  (capped at the budget, which the keep-one fallback can exceed).
  `aRefitCutsWhatWasUsed`: 20 short fields then one far past the budget, 5% over by count.
- F3: the second assembly's `promptOverBudget` check skipped as `.promptTooLong` on the
  estimate when the overshoot exceeded the field budget; the assembler still keeps one field
  there, so the second measurement decides. Check removed; `aDeepRefitIsMeasured` (3x over,
  sent with one field).
- F2: the measurement counts the instructions and the prompt; the insight's schema is added
  when generating and comes out of the reply's 1,000-token reserve. Comments say so.
- F4: the measuring double is now `ScriptedInsightSession` with an optional `Measure`
  (nil: `contextFit` is nil, as before); the bulky profile is one helper shared with
  `insightUsesTheTiersBudget`.
- F5 (decided): a refit writes a second `ContextSnapshot`; the first is unlinked and ages
  out under the 200-row cap. Kept: it records what was measured, and a refit is rare.
- F6: the re-check comment says "the last wait before anything goes to Apple".
- Mutation-checked (each restored, cmp): the refit cut from the budget again fails
  `aRefitCutsWhatWasUsed` and `refittedBudget`; the refit's `promptOverBudget` check put back
  fails `aDeepRefitIsMeasured` only. MorningInsightRunnerTests and YouViewModelTests (30)
  pass with zero warnings.

## WP-141 — The coach's input is a glass bar with round send and stop buttons

The owner's coach-panel fixes, from the top of the screen.

- **Model label on the title's baseline.** The "On-device" / "Apple cloud" label was centered
  on the large Coach title, so it floated above the title's text. `ThemedHeader` and
  `ThemedScreen` take an `actionsAlignment` (default `.center`, which keeps the WP-54 rule for
  icon buttons and the Sync spinner); the coach passes `.firstTextBaseline`.
- **Glass input aligned with the tab bar.** The message field is one `.glassEffect` rounded
  rectangle, inset like the tab bar (`Theme.Inset.floatingBar`, 12 pt, now named once and
  used by `HomeTabBar` too) rather than the screen gutter (`Theme.Inset.screenGutter`, 22 pt,
  used by `ThemedScreen` and `WipeFlowView`). `ThemedScreen` takes a `bottomPadding` (default
  24), and the coach passes its 8 pt gap, so the bar sits 8 pt above the tab bar.
- **Round buttons inside the field.** Send (accent, arrow up) and Stop (ink, stop.fill) are
  30 pt circles (36 at first; the owner asked for smaller) in a 44 pt tap target, 8 pt in
  from the field's edge so they follow its 23 pt corner. The field stays one line: a
  multi-line (`axis: .vertical`) field's text view is one text line tall whatever its frame,
  and fails the WP-37 hit-region audit in `testUnavailableStateRenders`. Send is gray while
  disabled (no text, or the coach unavailable). The accessibility identifiers (`chat.input`,
  `chat.send`, `chat.stop`) are unchanged.

Checked with simulator screenshots in light and dark mode (empty, typing, answering with
Stop, replied). CoachUITests (4, including the hit-region audit), the six snapshot suites
and CoachChatViewModelTests (21) pass with zero warnings.

**Review fixes (`reviews/wp-141-review.md`):**
- F1: the bar was 50 pt with a 23 pt corner (not a capsule) and the circle 10 pt from the
  top but 8 pt from the end. The field's extra 2 pt padding is gone: a 46 pt capsule, the
  circle 8 pt from every edge (`inputBarCorner`, one constant for the glass and the tap shape).
- F2: comments say one line and 30 pt.
- F3: `TodayView` and `OnboardingScaffold` use `Theme.Inset.screenGutter` too.
- F4: architecture.md D16 lists the coach's input capsule in the glass control layer.
- F5: the glass around the field focuses it (a tap layer behind the field and button).
  `testChatStreamsReplyAndPersistsAcrossRelaunch` taps the bar's leading inset, not the
  field, so the typing that follows only lands if that tap focused it.
- F6: the same test checks send is disabled with an empty field and enabled with text.
- Re-review R1: the tap layer focuses only when the field can take input (`canSend`); R2:
  the corner comment says it is a capsule at the default text size.
- Mutation-checked (restored, cmp): without the tap layer the test fails ("Neither element
  nor any descendant has keyboard focus"). CoachUITests (4) and the snapshot suites,
  CoachChatViewModelTests and ThemedHeaderLayoutTests (22) pass with zero warnings.
- N1: the WP-54 comment says centered *by default*.
- Decided: N2 (the 13 pt glyph and 30 pt circle don't scale with Dynamic Type, as the tab
  bar's icons don't), N3 (system placeholder color, pre-existing) and N5 (the 24 pt bottom
  default repeated) stay as they are.

## WP-142 — Row switches are pressed, not tapped, in the UI tests

`AIModelsUITests.testClaudeEnableBlockedWithoutKeyThenSaved` failed on CI three times
(runs 49432600765, 49975867887, 50503007599) with a lost toggle tap: no sheet and the toggle
still off. In the last run (the only one whose test already had the second-tap diagnosis) a
second tap brought the sheet. The simulator logs in the three result
bundles show the same thing each time. The app's main thread took the touch-down, then
stalled 110-200 ms before its gesture actions ran. XCTest's tap lifts after 50 ms, so the
touch-up had already arrived, the two were handled back to back, and the switch never sent
its value change. On a good tap the gesture actions run 10-40 ms after the touch-down.
The stall came on the first touch after a push or a sheet; what stalls is not known (it has
not shown up locally).

Reproduced locally by stalling the main thread 200 ms on the first touch-down after AI
Models appears (a temporary window gesture recognizer, not committed): the 50 ms tap failed
5 runs out of 5 with CI's exact message; a 0.5 s press passed 5 out of 5. A 700 ms stall
beats the 0.5 s press too, so the hold is a margin (2.5x the worst stall seen), not a cure.

- `HealthLoomUITests/RowControlTaps.swift`: one `tapTrailing` (was two private copies, in
  AIModels and You) and `pressSwitch`, which presses a row's switch at its trailing edge for
  `switchHold` (0.5 s). Its doc comment carries the evidence.
- `AIModelsUITests.pressToggle` (was `tapToggle`) presses, the first time and in its
  diagnostic second try; the diagnosis order and "never passes on a second press" are
  unchanged. `YouTabUITests.testToggleOffSticks` presses its switch too (the same first
  touch after a screen opens).
- `InsightUITests.setToggle` keeps its own taps: it already re-taps until the switch reads
  the state it wants, which is idempotent. `testDeniedStatusShowsGuidance`'s single tap on
  the insights switch is a press now: a lost tap there left the end state it asserts ("0",
  the hint up) and passed without exercising the revert. The press makes that less likely,
  not impossible (re-review R1): the end state can't show whether the switch turned.

**Review fixes (`reviews/wp-142-review.md`):** F1 `pressSwitch`'s doc names
`pressToggle`; F2 only run 50503007599 could show the second tap working; F3 the Insight
denied test presses its switch; F4 good taps run 10-40 ms; F5 "never retried to pass".
Decided: F6 (no committed test fails if `pressSwitch` went back to `tap()`, since the stall
injector is experiment code) stays as is -- a test-only stall hook in the app is not worth
its surface.

AIModelsUITests (6) and YouTabUITests (4) pass with zero warnings.

## WP-143 — Consent sheets on the app's panels; one set of buttons

The owner asked for better consent panels and buttons that match across the app. A call
to action had three looks: onboarding's solid rust bar, copies of it on Wipe and the Data
tab (white label, other paddings), and the system's rust capsule over a bare "Cancel" in
every sheet. The consent sheets were system navigation sheets: caption-and-body pairs on
white, a small accent "Privacy Policy" link, and the buttons left-aligned under a gap.

- `Shared/ThemedButtons.swift` (one definition each): `ThemedPrimaryButton` and
  `ThemedSecondaryButton` (onboarding's, moved and renamed; both square now, as D16's
  panels are, and the same height), `ThemedActionRow` (an action on a panel row,
  `accentDeep` label), `ThemedSheet` (the themed header, which wraps a long title instead of
  cutting it; scrolling content; the buttons kept at the bottom on the canvas),
  `ThemedFactRow` (a tracked uppercase label over its text) and `themedField()`.
- Sheets on `ThemedSheet`: the AI tiers' consent (the facts on one panel, the privacy
  policy a link row) and API key, the Google disclosure, and the You tab's correction.
  The Google disclosure, inline in onboarding too, shows what it reads and how it is used
  as two facts on a panel and both policies as link rows. Its words are unchanged, and so
  is every accessibility identifier. `GoogleDisclosureAgreeButton.Style` is gone: onboarding
  and the sheet both get the primary button.
- Wipe's Delete everything and the Data tab's Connect Google use the primary button
  (Connect Google shows the spinner while connecting). Wipe's white label on the dark
  palette's light rust was not an audited pair; the canvas colour is.
- Panel actions use `ThemedActionRow`: the You tab's Reset and Erase, Settings' tip Retry,
  Update Google Access and Apple Health Sharing, and the Sync Log's Check Health access.
  Export keeps its inline button (its tap note) in the same colour.
- architecture.md D16: buttons belong to the content layer.

- `themedField()` focuses its field from anywhere in the box: the text view is only the
  unpadded inside, so a tap in the padding did nothing. Caught by
  `YouTabUITests.testCorrectionPersists` (it taps the field's trailing edge): without the
  tap layer it fails with "Neither element nor any descendant has keyboard focus".
- The six Welcome snapshots are re-recorded: the primary button lost its 4 pt corners and
  nothing else moved (compared old against new).

Checked with simulator screenshots in light and dark mode (both onboarding screens, the
Data tab, AI tiers' consent and key sheets, the Google sheet, the You tab, Settings,
Wipe); the owner approved the look. The six snapshot suites and the AIModels, Insight,
Onboarding, Settings, Wipe and You UI suites pass with zero warnings.

**Review fixes (`reviews/wp-143-review.md`):**
- F1: `ThemedPrimaryButton` disables itself while loading (every caller added `.disabled`
  by hand; one that forgot had a second request one tap away behind an invisible spinner).
- F2: Settings' Update Google Access and Apple Health Sharing rows are `ThemedActionRow`s.
  D16 names the small trailing text controls (Edit, Sync Now, Withdraw, Delete key, Enter
  key), which stay accent text buttons. Left as they are, on purpose: Backfill's Pause (an
  icon and label row already in `accentDeep`), Share export (a `ShareLink`, same look),
  the prompt editor's footer (a toolbar of text buttons) and Today's Edit chip.
- F3: the loading primary tells VoiceOver "In progress" (Connect Google used to say
  "Connecting…" in its label).
- F4: one gap between stacked bars, `ThemedButtonStack.spacing` (12, WP-118's), in
  onboarding and the sheets.
- F5: at accessibility text sizes a sheet's buttons follow its content in the scroll, as
  onboarding's do, rather than taking a large part of the screen. The Google disclosure
  puts Agree after its text at every size, so the order matches onboarding's step and the
  submitted review (text, Limited Use, both policies, then Agree).
  `ConsentSheetSnapshotTests` pins both sheets in light and dark at XL and AXXXL (8
  references); `TierConsentSheet` is its own view so the test can host it.
- F6: the themed header's title is a VoiceOver heading.
- F7: the header comment says only the bars pin traits; Check Health access is in the
  Sync Log.
- Re-review N1: the project lists the eight new snapshot references (it had been
  regenerated before they were recorded, which CI's project-drift job would have failed).
- Decided: N2 (no test fails if `ThemedPrimaryButton` loses its own `.disabled(isLoading)`)
  stays as is. The snapshot colours follow `isActive` either way, and a unit host can't
  read SwiftUI's disabled state; every caller also disables from outside today. N3 (the
  Google snapshot's viewport ends before the policies) needs nothing: the order is the
  code's.

## WP-144 — The coach's input floats over the transcript

The owner's report: on every tab content scrolls beneath the floating tab bar, but the
Coach transcript stopped at a hard edge above the input field, so the input and the tab
bar sat on a blank band instead of floating over the conversation.

- **The transcript reaches the bottom.** `ThemedScreen` takes `bottomPadding: 0` from the
  coach, so the transcript's scroll view meets the tab bar's safe-area edge
  (`clearsTabBar`) and scrolls on beneath the bar, as every other tab's content does.
- **The input is a bottom safe-area inset on the transcript** (`.safeAreaInset(edge:
  .bottom)`), not a row under it: the transcript scrolls beneath the glass, and its last
  message still comes to rest above the field. The 8 pt gap now sits on both sides of the
  bar (`inputBarGap`), below it to the tab bar and above it to the resting last message.
- **Error and "Start fresh" at the end of the transcript** (`CoachTranscriptFooter`), not
  stacked over the floating bar where they would sit on bare transcript. Its own view, so
  the turn list still never observes them (review #11), and it scrolls to itself when
  either appears, as the bar was always in view. Identifiers unchanged (`chat.error`,
  `chat.startFresh`).
- architecture.md D16.7 says Coach's input is a second floating bar.

Checked with simulator screenshots in light and dark mode: four turns at rest (the last
reply above the field) and scrolled up (messages passing under both bars).

**Review fixes (`reviews/wp-144-review.md`), and the owner's margin ask:**
- F1: an error or "Start fresh" that arrives with a turn (a `conversationFull` offer, an
  overflow after a partial reply) could be left under the bars when the list's scroll to
  that turn ran last. `CoachFooterFollower` scrolls to the footer a main-actor turn later.
  Checked with a temporary overflow in the scripted coach (reverted, cmp): the offer copy
  and Start fresh rest above the input bar.
- F2: the follower is built outside the lazy stack (`.background` on the scroll view), so
  an unbuilt footer can't miss the change, and `initial: true` brings a pending error
  into view when the tab reopens (checked in the same run: Today, back to Coach).
- F3: the `HomeView` header says Coach's input is a second floating bar; the stray
  `floatingControls` reference names the inset.
- F4: the footer is nothing at all while it has nothing to show, so it adds no 12 pt
  spacing at the end of the transcript.
- Owner: "make sure there's enough margin at the bottom so that user can always get the
  last message on top of the floating panels". The last row rests 16 pt above the input
  bar (`transcriptClearance`, part of the inset, so the scroll view's content insets carry
  it), up from 8. `CoachUITests.testLastMessageClearsFloatingBars` sends four long
  messages and checks the last row ends at least 8 pt above the bar's glass where the
  reply leaves it and after dragging to the end by hand.

**Re-review (`reviews/wp-144-review.md`):** F1–F4 verified fixed.
- N1: the clearance tests assert the 16 pt (`transcriptClearance`, less 1 pt for
  rounding), not 8: with the clearance back at 8 the last-row test fails ("ends at 712,
  limit 705").
- N2: `-UITestScriptedCoachOverflow` (with `-UITestScriptedCoach`) ends every scripted reply
  in a context overflow after streaming — the partial-reply-plus-error path — carried as
  `CoachSessionMode.scripted(ScriptedCoachEnding)`, so it can't reach a live session
  (`CoachChatViewModelTests` pins both). `CoachUITests.testStartFreshClearsFloatingBars`
  checks Start fresh rests above the bar after the reply and after Today → Coach.
  Mutation-checked (restored, cmp): without the follower it fails after the reply (827 vs
  705); without `initial: true` it fails back on the tab (1220 vs 705).
- N3: the `transcriptClearance` doc says 16 pt is where a reply leaves the last row; by
  hand there is more.
- CoachUITests (6), CoachSnapshotTests and CoachChatViewModelTests (11) pass with zero
  warnings.

**Third pass:** signed off. Nits taken:
- N4: the scripted overflow carries `offerEscalation: true`, as a real on-device overflow
  does (the longer copy, offering a larger tier).
- N5: each round of `testStartFreshClearsFloatingBars` waits for its own stream to end
  before looking for Start fresh, so the previous round's can't satisfy the wait.
- The F1 hop is load-bearing, not defensive: with `follow()` scrolling synchronously the
  test fails 3 of 3 (827 vs 705) — the list's scroll to the turn wins.

## Today coach panel — placeholder says whether an insight is coming

The owner's report: with Morning insights on, the panel's empty state ("Your daily insight
will appear here once the on-device coach arrives") read as a feature not yet shipped.

- **Three states, one enum** (`CoachPanel.Content`: `.insight(text)`, `.pending`, `.off`),
  replacing optional text, so a placeholder can't carry the chevron or tap-to-Coach.
  `resolve(insightText:insightsEnabled:)` picks the state; today's insight wins whatever
  the toggle says.
- **Copy** lives in `Content.pendingText` ("Today's insight is on its way. It appears here
  after your morning sync.") and `Content.offText` ("Morning insights are off. Turn them on
  in Settings to get a daily insight here.").
- **TodayView reads the toggle** through its own `InsightPreferences` over the same defaults,
  as Settings and the runner do. The shell rebuilds Today on every tab switch, so a toggle
  flipped in Settings shows on return; `.cloudSyncDidApply` reloads it after an iCloud pull.
- **Blocked states.** With the toggle on, the runner also skips every morning when
  HealthLoom may not notify (`.unauthorized`) or no model may serve (`.noTier`), so
  "on its way" would never come true. The panel now says so:
  `.notificationsDenied` (turn them on in the Settings app), `.notificationsNotAllowed`
  (never granted on this device, e.g. the toggle arrived over iCloud, or provisional: turn
  Morning insights off and on to be asked), and `.noModel(CoachAvailability)` (Apple
  Intelligence off, model downloading, device not eligible, or unavailable). Notifications
  come first, as the cause the user can always act on.
- **Same seams as the runner.** The tier route is now one closure,
  `AppEnvironment.morningInsightTier`, which the runner routes with and Today calls;
  `AppEnvironment.coachAvailability` exposes the checker both read. Today reads the gates
  (`Content.Gates`) only while insights are on, when the toggle changes, and on each return
  to the foreground. Until read, the panel says `.pending` rather than flash a blocker.
- **Tests:** `CoachPanelContentTests` (7) pin the mapping, its order and each state's copy.
  The `coachPlaceholder` snapshots render `.pending`; their six references must be
  re-recorded on the pinned simulator (`TEST_RUNNER_SNAPSHOT_RECORD=1`), as the copy changed.

## WP-145 — The insight placeholder says "once it's ready"

The owner's wording for the Today coach panel's `.pending` state (#173): "Today's insight is
on its way. It appears here once it's ready." The earlier "after your morning sync" tied the
insight to a sync the user doesn't see; generation can take a while after it. One constant
(`CoachPanel.Content.pendingText`); `CoachPanelContentTests` already asserts the constant,
not the string. The six `coachPlaceholder` snapshot references are re-recorded.

## WP-146 — Plan: iPhone Duo and an Apple Watch companion

A draft plan in `implementation-plan.md` (WP-147 – WP-160), the Duo first. Track A is
grounded in Apple's Duo guidance (developer doc, HIG, Tech Talk 111461) and the toolchain
as found: Xcode 27.2 lists the Duo, but neither installed iOS runtime runs it, and no
watchOS runtime is installed. Track B carries the owner's spec for running, strength
training and indoor swimming. Plan only: no runtimes installed yet (owner).

**Review fixes (`reviews/wp-146-review.md`):**
- F1: the inner display's orientation behaviour is *to confirm* in the pose audit (the
  Tech Talk says both that it ignores and that it respects supported orientations).
- F2: split views need each tab to own its navigation container; that's part of the
  shell decision (WP-148), and WP-151 depends on it.
- F3: a CoachKit work package (WP-156) owns the coach's run goals, one cadence definition,
  and reading back what the watch saves; running and strength depend on it.
- F4: the watch target carries the full build policy, `.watchOS` on each shared package,
  and the runner's watchOS runtime.
- F5: what the owner didn't ask for is marked *(proposal)* and listed as a question.
- F6: HealthKit has a cycling cadence type but no running one (to confirm).
- F7: the system `TabView` option names its costs: part of D16, and the `tabbar.*` UI
  test identifiers.
- F8: platform claims not in Apple's pages are marked *to confirm*; poses switch in
  Device Hub.
- F9: the plan is WP-146, and the work packages start at WP-147.
- Re-review: F1–F9 verified. N1: the split-view-in-a-stack limit is *to confirm*; N2:
  WatchConnectivity also carries today's readiness if WP-160 is kept; N3: the PR title
  carries the new range; N4: WP-156 is a work package on CoachKit, not a new package.

## WP-155 — Apple Watch app: target, build policy, data path

The first watch build (architecture.md D19). It records a run or a strength session with
time, heart rate and active energy, pauses, resumes, ends, and saves to Apple Health.

- **`Packages/WorkoutCore`:** `WorkoutModel` (phases from choosing to summary), the
  `WorkoutRecorder` seam, `WorkoutClock`, `WorkoutFormat`. 13 tests, all functional.
- **`HealthLoomWatch`:** the screens and `HealthKitWorkoutRecorder`. Bundle ID
  `app.healthloom.watchkitapp`, watchOS 27, embedded in the iPhone app.
- **Shared, not copied:** `Theme.swift`, `SilkscreenText` (now its own file), the fonts and
  the app icon, whose bundle already had the watch's circle.
- **Guards cover the watch app:** the source guards, display name, bundle ID and privacy
  manifest checks. The bundle ID check is now a whole-line match; the watch's ID would
  have satisfied the old one for the iPhone app's.
- **CI needs no watchOS runtime.** With it removed, the scheme built from an empty
  DerivedData for the pinned iPhone simulator and for `generic/platform=iOS`.
- **Checked on a simulator** (Series 12 46 mm, watchOS 27.2, paired with the pinned
  iPhone model) with a throwaway UI test: Health prompt, start, live figures, pause (clock
  held still), resume, end, saved summary. It found the controls page showing beside the
  figures (margin on the `TabView`), fixed.
- **Not checked:** a real watch, and signing the watch app for one.
- **Not here:** pool swimming joins the sport list in WP-159, since a swim needs its pool
  length first. Picking up a running workout after the watch app is killed
  (`recoverActiveWorkoutSession`) is still to do, before the sport screens ship.
- **Review fixes (`reviews/wp-155-review.md`):**
  - F1: a session that stops before it ever ran is discarded and reported as not started,
    not saved as an empty workout.
  - F2: a session failure is only logged. The state change that follows it stops the
    workout, with the date it really ended. Re-review R1: a session refused before it ran
    may never change state, so there the failure itself ends it, and it is discarded.
  - F3: ending while paused checked on the simulator: it saves, and the summary (0:08)
    leaves out the pause it ended in.
  - F4: no read access to workouts; distance stays, and its reason is stated.
  - F5: the display name check requires both apps' entries.
  - F6: tests for leaving a summary, `done()` during a workout, and repeated pause or
    resume taps; a time limit, so a stuck workout fails instead of hanging.
  - F7: README, plan and test-plan name the watch app.

## WP-157 — The run screen: thirteen figures (first step, no goals)

The owner chose the denser of two mock-ups ("the denser 13-figure run screen").

- **On screen:** time (on the clock's line), distance, heart rate with zone, pace, cadence;
  then small: average pace, this split, last split, average heart rate, energy, climb,
  stride, power. Splits are labelled by number ("km 6", "km 5"). All thirteen fit a 49 mm
  Ultra 2; 42 mm and 40 mm watches show the first nine.
- **Differs from the mock-up:** a third small row would have run into the Ultra's corners,
  so time moved to the clock's line and the small figures sit four to a row.
- **`WorkoutCore`:** `LiveWorkout` takes one `WorkoutReading` at a time; `SplitTracker` times
  a split from where it was crossed; `ClimbTracker` averages out barometer noise; and
  `RollingReading` averages ten seconds and goes out of date. 34 tests.
- **`MotionSensors`:** cadence and altitude, which HealthKit doesn't report live.
- **Units** moved from the iPhone app to `CoreModel` (`MeasurementUnits.swift`).
- **The run's summary** adds distance and average pace.
- **Heart rate zones are the wearer's own**, from HealthKit (new in watchOS 27). HealthKit
  counts them from 0; the screen shows them from 1.
- **Checked on an Ultra 2 simulator** with a throwaway UI test: a real run with live
  distance, pace, power, splits and heart rate, and live zones with a temporary zone setup.
  The simulator has no cadence or altitude, and it stores strides of about 73 metres, so
  those three wait for a real watch (test-plan.md §7).
- **Still to do for running:** the coach's goals (WP-156), and the route. A run recorded
  here has no map yet; that needs location access and a route builder.
- **Review fixes (`reviews/wp-157-review.md`):**
  - F1: heart rate and its zone turn to a dash after 30 seconds without a reading.
  - F2, F11: very large text scrolls; a paused run shows the pause symbol, as the word
    pushed the clock off a 40 mm watch after an hour.
  - F3: a test for every reading reaching its own figure, and tests for the other mutants
    the review found uncaught.
  - F4, F5, F10: average pace is taken at the last distance report; a sample that arrives
    after a pause keeps its own time; the summary shares the live screen's pace rule.
  - F6: distance rounds down, so "5.00" means five kilometres are run.
  - F7: altitude is averaged before a rise counts; the threshold still needs a real watch.
  - F9: collection is turned on only for types the system left off.
  - F8, F12, F13: docs, spoken units and "No reading", narrower access, `CoreModel` listed
    as the watch app's dependency.

## WP-161 — A run's route from GPS

Asked for by the owner: "record the route from gps during runs".

- **`RouteRecorder`:** Core Location fixes into a route builder of its own, finished once
  the workout is saved. The iPhone's activity detail already draws a workout's route
  (WP-73), so the iPhone app doesn't change.
- **Not the workout builder's own route builder**, which HealthKit suggests. When that one
  fails, `finishWorkout` fails too ("Unable to transition … from the Error state") and the
  whole workout is lost. Found by discarding the route in the middle of a simulator run;
  with the separate builder the same run is saved, without a route.
- **What counts:** `RoutePoint` (WorkoutCore) drops fixes from before the start and those
  worse than 50 m, Apple's limit; fixes during a pause are left out. A fix is judged by its
  own time against `RunningPeriods`, because a suspended app gets fixes late.
- **Permissions** (location, motion) are asked before the clock starts, each for at most 30
  seconds, so an unanswered question can't hold up a run. A later yes still starts the
  route; refused, the run is recorded without one.
- **Background:** the watch app gains the `location` background mode, which Apple requires
  for fixes to keep coming in the background.
- **Climb (WP-157 re-review R1):** a climb counts to its top. Starting over after every
  counted rise read twenty 5 m hills as 82 m. After a pause a climb starts afresh, so up to
  2 m can be lost at a stop on a hill.
- **R2–R4:** VoiceOver says the energy unit, two clock guards have tests, and the screens'
  header comment allows for large text.
- **Checked on an Ultra 2 simulator** along a simulated path, reading the simulator's Health
  database: a route attached to its run, with the 9-second pause left out; and runs saved
  without a route when location was refused and when the route was broken on purpose. With
  the location question left unanswered, the run started by itself after the limit.
- **Needs a real watch:** fixes with the wrist down, and the map on the iPhone.
- **Review fixes (`reviews/wp-161-review.md`):**
  - F1: carrying a climb on across a pause counted pressure drift after every stop (about
    18 m over 20 stops on the flat), so a pause ends it.
  - F2: the wait for the location answer, which might never come, is limited.
  - F3: fixes are judged by their own time, not the session's state on arrival.
  - F4: the iPhone draws one line, straight across a pause; the test plan says so.
  - F5: the first failed insert stops the GPS. The workout is saved before its route, and
    the summary waits at most 5 seconds for the route.
  - F6–F8: tests for drift, a dip and a lift; the wipe question covers routes; comments.

## WP-156 — The coach's run goals

The owner's spec: "pace and cadence metrics shown against goals set by the coach".

- **Asking is setting.** The new `runGoals` coach tool sets, reads or clears a pace range, a
  cadence range or both. A range it can't read whole, or outside sane limits (a cadence per
  leg), changes nothing, and the coach is told why.
- **On the iPhone:** a "Run goals" panel above the conversation, only while there are goals,
  with Clear. `RunGoalsStore` keeps them on the device; they are not in iCloud.
- **To the watch:** `WatchLink` sends units and goals; `PhoneLink` takes them. The watch now
  uses the units chosen on the iPhone.
- **On the run screen:** the range beside the label and a track under the figure, its light
  middle third the goal, the rust mark now. The tracks replace a hairline, so all thirteen
  figures still fit an Ultra 2.
- **Afterwards:** the goals are metadata on the run. `getWorkoutDetail` names them, and so does
  `getWorkouts` when it lists runs, so the coach can say how it went.
- **Consent version 5:** the cloud-AI sheet lists the run goals, so everyone who allowed a
  cloud model is asked again before the next send.
  The four `tierConsent` snapshot references are re-recorded for the longer text.
- **What the real on-device model taught** (throwaway chats in the simulator; the last three,
  five requests each with three of them in miles, all did as asked):
  - One field per range. With one per end, it set "165" while telling the user "165–175".
  - The unit of a pace isn't the model's to guess (`PaceUnitRule`). It dropped "per mile", and
    later in the same chat called a plain "5:10" miles. So the user's own words decide: what
    they said since ("no, per mile"), the unit with the figures, then their setting. Figures
    of the model's own, perhaps converted, keep the unit it writes. Mixed signals are asked.
  - No field is required. Two replies failed as a whole, probably over a call that left one
    out; none has since.
  - No example figures in the tool's guides: it quoted them as the user's current goals.
  - Figures the user gives are set at once. Told to look at recent runs first, it refused
    without any.
  - Setting one goal keeps the other.
  - Asked for an easy run without runs to look at, it picks a low cadence (140–160), although
    the tool says cadence should stay close to the usual.
- **Checked** on paired simulators: goals and kilometres set on the iPhone, shown on the
  watch during a real run, and saved with it.
- **WP-161 follow-ups (re-review R1–R4):** a test for late fixes in a run under way; a
  locked watch's workout logs that its route is lost; fixes from just before the end are
  kept, and a late permission change can't restart the GPS; a comment.
- **Review fixes (`reviews/wp-156-review.md`):**
  - F1, F2: a pace range is read whole or not at all, in the unit meant. Before, "8:00-8:30
    /mi" was taken as kilometres, and "5:20-5:60" became an exact 5:20.
  - F3: "Disconnect & wipe" clears the goals from memory, and so from the watch, and a reply
    still running can't write them back.
  - F4: a test of the chat's goal wiring, in miles.
  - F5, F8: a finished workout keeps its units; the watch's settings change only by
    `receive(_:)`.
  - F6: saving the goals no longer holds up the start of a run.
  - F7: a stopped reply changes no goals.
  - F9, F10: limits pinned at their edges, settings changed before a run is under way, the
    shared test defaults, and the lookup label.
  - Re-review N1–N5: a pace the model had already converted was converted again; "a mile" and
    "yes" lost the unit; and a refusal names the unit it used.
  - Third look P1–P5: a correction ("I meant miles") was ignored; the setting overruled a unit
    hinted at in other words; and a single matching figure overruled the model's unit. Telling
    the model how to drop one goal made it clear both, so it no longer says.
  - Fourth look S1, S2: a distance in a short message ("10-mile run") was taken for the pace's
    unit, and "5:10-15" read as 5:10 to 15:00.

## WP-162 — Watch buttons shaped as the case is

Asked for by the owner: rounded "so that it matches the rounding on the watch case".

- **The first version was wrong**, as the owner saw: the case's radius less the margin (39 pt
  on an Ultra 2) is more than half a 44 pt button, so corners collapsed into half circles.
- **`CaseShape`** takes the largest radius whose whole continuous curve fits the button. The
  owner chose it ("B") over the case's exact proportions scaled down, which are squarer.
- **Never rounder than the case:** the case's radius (54 pt on an Ultra 2, 50 on 46 mm, 44 on
  42 mm, 28 on a 40 mm SE) comes from the system. It limits only tall buttons on the SE.
- **Checked** on Ultra 2, 42 mm and 40 mm simulators.

## WP-158 — Strength: reps and sets by tapping

The owner's spec: "time, heart rate, and have ability to easily click (increment) current
reps and sets".

- **Two large counters.** A tap on Reps adds one. A tap on Sets finishes the set: its reps
  are logged, the next starts at zero, and the rest timer runs until its first rep. Holding
  either takes one back; taking back a set gives its reps back too. Each tap is felt.
- **Around them:** time, heart rate with zone, rest, total reps, average heart rate, energy.
  42 mm and 40 mm watches leave out the last row and keep the counters large.
- **A set still being counted is saved.** People end after the last rep, not after a tap on
  Sets. Sets can be counted without counting reps.
- **Saved** as metadata on the workout (`StrengthSets`). The iPhone's activity detail shows
  "Sets 3 (8, 8, 6 reps)", and the coach reads the same figure.
- **`WorkoutModel.Phase.saving`** now holds the workout as it ended, so the sets reach the
  recorder however it ended.
- **Checked** with a real strength session on an Ultra 2 simulator: taps and holds counted
  right, and the reps of both sets, the second never closed, were in Health's database.
- **Review fixes** (independent review of the first commit):
  - Rest is counted from the last finished set, so taking back a mistaken second tap on
    Sets goes on resting instead of showing a dash.
  - The cloud consent sheet names sets and reps, because the coach's workout tools send
    them. `TierConsentCopy.version` is 6, so the app asks again.
  - The summary shows sets only if they were saved with the workout.
  - Holding a counter at 0 no longer feels like something was taken back.
  - Tests pin a pause not counting as rest, reps counted before a set is taken back, and
    the metadata key. `ActivitiesProvider`'s one line that reads the metadata has no test:
    HealthKit gives tests no way to make a finished workout that isn't deprecated.
- **Sets and exercises, not reps and sets** (owner, 2026-12-24: they count reps in their
  head, tap after each set, and tap the other counter when moving from bench press to
  squats). The first counter is Sets; the second shows which exercise it is, from 1, and
  starts the sets at zero. The timer runs from the last set and doesn't stop, since the
  watch can't tell when the next one begins. Saved as "4,3" under
  `app.healthloom.strength.sets`; an exercise without sets is left out. This replaces what
  the notes above say about reps. The consent sheet says "exercises and sets"; its version
  stays 6, which hasn't shipped.

## WP-159 — Pool swimming: laps, pace, predicted finish

The owner's spec: "time, laps, average pace over 100m and predicted time to set distance
based on current average".

- **Before the start:** two wheels, pool length and target. Both are remembered; the target
  can be none. Pools and distances are in metres or yards, by the units already chosen.
- **During the swim:** time, laps, average pace per 100, predicted finish, distance to go
  with a bar, distance, last lap, heart rate, strokes per lap, average heart rate, energy.
  A tap on the wrist marks the target reached. Without a target, its row is left out.
- **Predicted finish:** the average pace includes rests, since the finish time does too.
  While the next wall is late the finish moves back every second. It is the time at a
  wall: in a 30 m pool a 100 m target ends at 120 m.
- **Water Lock** goes on at the start.
- **`WorkoutPlan`** replaces the bare sport where a workout starts, so a swim can't start
  without its pool length.
- **Found with real pool swims on an Ultra 2 simulator**, and fixed:
  - Start left the setup screen on top of the running swim. The picker now has a navigation
    stack of its own.
  - "1,000 yd" was cut off in its wheel. The unit moved to the label.
  - HealthKit took 23 s to save, waiting for late swim data. The screen now says why.
  - The summary counted laps finished after End, and its distance came from the
    simulator's made-up samples. Both now come from the laps swum before End.
- **Fixed after an independent review:** the finish between two walls; a target dated by the
  last of several laps reported together; the summary's pace slower than the live one's by
  the time it took to press End; strokes of an unfinished lap counted into the average; no
  pace before the third lap; Water Lock tied to the figures' page, not the swim; heart rate
  and pace read out without their units. A test runs every pool against every target.
  `WorkoutClock` now keeps every stretch between pauses, not only the last, so laps from
  before two pauses keep their times.
- **All rows on the Ultra 2, in every sport.** The watch's own text size is one step larger
  than the one the layouts were checked at, so a run showed 9 of its 13 figures (since
  WP-157) and strength lost its last row. `FittingRows` takes the text down that one step
  before dropping a row, never below the smaller watches' own size.
- **Not covered:** whether a real watch counts laps rightly in a real pool (test-plan §7).

## WP-163 — Rounded boxes and buttons on the iPhone

The owner chose rounded buttons and panels from three options, then asked to "make sure to
also round the bottom of the boxes" where the consent sheet's box ran under its buttons.

- **One shape.** `FittedCorners` (from WP-162's `CaseShape`, now shared with the watch):
  Apple's continuous curve at 16 pt, or on a small box the largest whose whole curve fits.
  `themedBox` draws fill, hairline and corners for panels, callouts, badges and the
  secondary bar, which each drew their own square; the text fields use the same shape.
- **A box that is cut off closes there.** In a sheet with pinned buttons, a panel longer
  than the screen ends at the scroll view's edge with rounded corners, and opens up as it
  scrolls. The buttons now stand below the scroll view instead of over it.
- **The bar beside Heart is gone** (owner asked what it was for). It came with the first
  mockup and was always there, whatever the reading, while the same bar on the Data tab,
  backfill and the sync log marks a failure. Those keep it (`ThemedAttentionBar`), moved in
  from the edge, where the corners would have cut it.
- **Rows start at the left.** `ThemedPanel` centred any row that didn't fill its width: Data
  rows at large text, and the status lines on AI Models at every size. It is also always as
  wide as its screen; the You tab's empty box wasn't.
- **Not changed:** rules, progress and chart bars, and panels under the floating tab bar.
- **After an independent review:** the steps progress is inset when Steps is Today's last
  row, where the corners cut its ends off; tests pin that, and the consent sheet scrolled
  to its end.
- **Checked** in the running app: the consent sheet at rest and scrolled to its end, and a
  route's map, whose Legal link clears the corner.
- **Not checked:** dragging a row on Today to reorder it. A scripted drag doesn't lift a
  row, with this change or without it, so it needs a finger (test-plan §7).
- **WP-159 follow-ups:** "None" shrinks instead of being cut off at large text on a 40 mm
  watch, and the real-pool check covers Water Lock after Pause and strokes per lap.

## WP-164 — Kite and foil surfing

The owner's spec: "a kite-/foil-surfing exercise ... should display time, distance and speed
(from gps track), heart rate and calories".

- **On the watch:** time and distance are the prominent ones (owner), a line each, without
  labels; then speed and heart rate; then energy, top and average speed, average heart rate.
  All of it fits a 40 mm watch. Units are those chosen in the iPhone app's settings (owner:
  no knots). Water Lock goes on at the start.
- **HealthKit** has one type for surfing sports and no distance for it, so `GPSTrack` works
  distance and speed out from the GPS fixes, which now go to the screen as well as to the
  route. They do so even if Health won't take the route.
- **What the tests pin:** the way ridden and not the straight line; floating for half an
  hour adds nothing; slow drifting still counts; one wrong fix or a pause adds nothing; a gap is
  bridged; a top speed lasts three fixes.
- **Saved** as metadata (`GPSFigures`). The Activities tab names the session "Kite / Foil"
  with its distance and top speed, and the coach finds it by "kite", "foil" or "surfing".
  The consent sheet's list of workout details now says speed (version 7).
- **Checked** with sessions on an Ultra 2 simulator moving at 12 m/s across San Francisco
  Bay: distance, speed and average agreed with it, a pause wasn't counted, and Health held
  the workout as surfing with its distance and route.
- **Fixed after an independent review:** the iPhone showed the distance in pool metres
  ("12,400 m"), so surfing has a family of its own; one wrong fix after a float counted
  twice the way to it, and a wandering fix added metres while floating; "kiteboarding" and
  "wingfoiling" found nothing; the Health permission text named only runs.
- **Left as they are, until a real session shows they matter:** slow dragging (under 1 m/s)
  is undercounted if the receiver's speed is noisy; after a while under water, one wrong
  fix can add the way to it once; and in poor reception (50 m) distance reads high.
- **Not checked:** the simulator reports no speed of its own, so the current speed there came
  from positions and top speed stayed empty. Both need a real watch, as does the energy a
  real session burns.

## WP-165 — The coach's facts on one box

The owner, on the TestFlight build with WP-163: the You tab "is incorrectly rounding corners
of a group of boxes". Each fact was a panel of its own with no gap between them, which read
as one box while panels were square. They are rows of one panel now (`ProfileFactsPanel`),
as every other list already was.

- **Why it was missed:** WP-163's look at the You tab had a profile without facts. The new
  picture test has three, and the tab was looked at with the `-UITestYouTab` facts.
- **Along with it** (independent review): a fact's badge goes under its date
  where both don't fit beside the switch, instead of being cut off; the run goals on the
  Coach tab and the temporary-data notice no longer sit against the header's line.
- **Checked for the same thing elsewhere:** no other list puts panels in a loop without a
  header or a gap between them, and Settings was looked at from top to bottom.

## WP-166 — File a bug, request a feature

Settings has a Feedback section with two links (owner), above the export.

- **The type is set by the form, not the link.** `.github/ISSUE_TEMPLATE` has a bug form that
  adds `bug` and a feature form that adds `enhancement`. GitHub's docs say a `labels`
  parameter in the link needs the right to label issues, and gives everyone else a 404.
- **A bug's link fills in the app's and iOS's versions** by the ids of the form's fields. A
  test reads the committed forms, so a renamed field or form fails.
- **Public, and said so:** the note under the links and both forms ask to leave out health
  data. HealthLoom sends nothing itself.
- **Not checked:** the filled-in form itself. The forms work only once they are on main, and
  the simulator isn't signed in to GitHub, so it stopped at the sign-in page. With GitHub's
  app installed iOS may open the link there instead of in Safari.

## WP-167 — Save or discard on the watch

- **After End** the watch shows the workout's figures under two large buttons, Save above
  Discard (owner). Discard asks "Discard this workout?" once more.
- **Nothing is lost by not answering:** after five minutes it is saved, or sooner if the
  session ends (another app starts a workout). A workout the system ends isn't asked about.
- **`WorkoutModel`** has two new phases, `ended` and `discarding`. Reports and answers go
  through one stream, and the phase holds the first answer. Discarding doesn't wait for the
  system to report the stop, so a report that never comes leaves a way out.
- **GPS, pedometer and altimeter** stop at End, not at the answer.
- **Checked** with real workouts on an Ultra 2 simulator: a discarded run left neither a
  workout nor a route in Health, the next workout started and saved, and one whose app was
  killed at the question was saved when the app opened again.
- **What stays:** Apple's own heart rate and energy readings from the time of a discarded
  workout. They are the watch's, not HealthLoom's.

## WP-168 — Delete a workout on the iPhone

- **An activity's screen ends with "Delete workout"**, which asks once. A workout another app
  saved has no button: HealthKit lets only the app that saved a workout delete it. Hiding
  those instead was built and dropped (owner, 2026-12-26: "not necessary").
- **Deleting** takes the workout and its route (or, for a Google import, its distance and
  energy samples) from Apple Health, and the stored Google sessions from HealthLoom. If
  Apple Health refuses, nothing changes and the screen says so.
- **What counts as its copy** is stricter than sync's folding: the workout must cover at least
  half of the session. The review found that deleting a one-minute false start on the watch
  would have taken the Fitbit's 45-minute run with it, for good.
- **It stays gone:** `RemovedActivities` (SyncKit) is the one rule, used by the import, the
  Activities list and the coach.
- **Disconnect & wipe now takes workout routes.** Deleting a workout leaves its route in Apple
  Health (measured), and routes weren't among the types the wipe covers. The privacy policy
  (effective 2026-12-26) promises both this and deleting a single workout.
  The right to write routes joined the one Apple Health request (WP-122); only the watch asked
  for it, so after reinstalling, the iPhone couldn't have deleted them. An install that already
  answered may see that sheet once more.
- **`HealthKitWriter.deleteImportedWorkouts`** is the conflict cleanup's sweep, moved so both
  use it. It deletes the workout last, so a failure on the way can be retried.
- **Checked** on paired simulators: deleting a real workout from the watch app took its route
  with it, and the wipe's own call removed a loose route.
- **What stays:** heart rate and calories the watch measured; they are Apple's. The simulators
  can't show whether a real watch reports the same source for its workouts, so the first
  delete on a device is on the test plan.

## WP-169 — Permissions asked once, at first launch

- **The watch app asks when it first opens**, not when the first workout starts: Apple Health
  (only what has no answer), then location, then motion. A workout asks again only for what
  still has none, such as location after "Allow Once". The questions wait until the app is on
  screen: the iPhone's settings can wake it in the background, where they'd be used up unseen.
- **It can't bring the iPhone's sheet back.** The two apps share one set of Apple Health
  answers, and answering a read-only request for a type turns an allowed write off (WP-122).
  The watch asked to read heart rate, active energy and two distances that the iPhone also
  asks to write. It now asks in the same directions, and a test compares the two requests.
- **Routes** are part of the iPhone's one request since WP-168.
- **Checked** on paired simulators, both apps installed fresh, in either order:
  - iPhone first: one sheet there; the watch then asked only for location.
  - Watch first: its one sheet; the iPhone then asked only for the types the watch doesn't use.
  - Every write stayed allowed, and three more launches of the watch app, two of the iPhone app
    and a run brought no question back.
- **Not measured:** the motion question (the simulator has no such sensor), and installs from
  before this: the iPhone asked only to read routes and the watch only to write them, which is
  the WP-122 split, so route access may be off there. It's on the test plan.
- **The location question** no longer names three sports; it says "workouts that need your
  location, like running or surfing", as the privacy policy does.

## WP-170 — The route in the graphs' line

- **The map draws the route with the graphs' own line** (`ActivitySeriesChart.lineStyle`, 1 pt),
  so the two can't drift apart. At 3 pt the runs of a kite session merged into a blob.
- **Its corners are round.** Pointed ones drew a spike at every sharp turn. The charts' corners
  are round now too; the snapshots' smooth lines don't show it.
- **Checked** on the simulator with a made-up session of 68 crossings; MapKit draws nothing in
  the snapshot tests.

## WP-171 — A privacy manifest Apple can read

- **App Store Connect rejected build 97** for external TestFlight (ITMS-91056, "Invalid privacy
  manifest", 2026-12-27). It came up with the first build submitted for external testers.
- **The likely cause:** the comment in the iPhone app's `PrivacyInfo.xcprivacy` had two hyphens
  in a row, which XML forbids. `plutil -lint`, Xcode and the property list reader accept it;
  `xmllint`, expat and `XMLParser` don't. Apple named only this file, and the watch app's differs
  in having no such comment. An accepted build is the proof.
- **Also changed:** both manifests drop the empty `NSPrivacyTrackingDomains`. Apple's TN3181 says
  to leave the key out when an app doesn't track.
- **Caught from now on:** `scripts/check-privacy-manifest.sh` (CI) parses both manifests strictly
  and refuses tracking domains; `PrivacyManifestTests` parses the one in the built iPhone app.

## WP-172 — A README for newcomers

- **Under a third of its old length:** what HealthLoom does, as a checklist of supported and
  planned, then feedback, building it and where to read more. This log and the plan hold the
  rest.
- **It was out of date:** it still listed Apple's cloud model as not live, and test counts from
  October.
- **Left out:** the Gemini tier, which waits on a product decision and isn't planned work.

## WP-173 — What the bars in Activities mean

- **A small (?) beside the title** opens a short explanation: a bar's length is how long the activity
  lasted beside the longest one listed, its colour the kind of activity. The owner read them as
  progress bars.
- **The colours come from the rule the rows are drawn by** (`ActivityRow.field`), and a test covers
  every kind. The examples beside them are written by hand.
- **Known gap:** a surfing session from Google, if it sends one, isn't mapped and is drawn as
  Training, under "anything else".
- With no activities there is no button.

## WP-174 — Kite jumps

- **Worked out from two sessions the owner recorded** (2026-12-30) with a build of their own that
  kept the raw motion: 38.7 minutes of kiting among 2-3 m waves, about 20 larger jumps by their
  count, and 64 minutes of foiling with no jumps and many crashes. Both are test data, without
  the locations (`Recordings/README.md`).
- **A kite jump is not free fall.** The kite carries the rider: a pull of 1.2 to 2.8 g, then 2.6
  to 4.6 s of sinking at about 0.2 g, then the landing. A test on land, jumping by leg, looked
  nothing like it.
- **Several signs, one score:** the pull, the float, how smooth it is and its length. The 24
  jumps found score 0.78 or more; nothing else over 2 m passed 0.44, and the foiling session's
  best is 0.48 at 1.5 m. The first is 8 minutes in and the highest, 5.6 m, at 24:32, as the
  owner remembers it.
- **Height** is the acceleration added up twice, between the moments before the pull and after
  the landing when the rider moves neither up nor down. That those speeds come out near 0 also
  tells the landing from a tug in mid-air. No reference device was worn, so the heights
  are unproven; a landing lower or higher than the take-off by 2 m is 1 m of error.
- **What didn't help:** the fused altitude stood still on the water, the barometer followed the
  spray, and GPS altitude counts the wave (owner: "gps height is absolute").
- **A jump shows five to six seconds after its landing,** once a later landing is ruled out. One
  that lands in the last seconds before End isn't counted.
- **From the review:** the first version settled a jump a second too early, so a tug in mid-air
  could pass for the landing, depending on when the detector looked; a wrong GPS fix
  could become the distance; and several tests missed the bugs they named. Drop-outs of
  the sensor up to a quarter of a second are bridged now; the recordings have none.
- **50 readings a second,** not the 200 of `CMBatchedSensorManager`, which went quiet for good on
  the owner's Ultra 2. The jumps are the same at 100; at 25 one is missed.
- **On the watch** the last and the highest jump take the place of the average speed and heart
  rate (owner), and the figures moved up into the empty strip under the title.
- **The privacy policy** covers it: motion is used "for some workouts, such as running". Naming
  kiting and jumps there is optional.

## WP-175 — Pause with the watch's buttons

- **Pressing the Digital Crown and the side button together** pauses and resumes any workout.
  The system doesn't do it for an app: it sends the session a request (`pauseOrResumeRequest`),
  which nothing answered until now. The notes and a test comment took it for granted.
- **A press after End does nothing:** the workout is waiting to be saved or discarded.
- **To check on a watch:** the simulator can't press both. Also with Water Lock on.

## WP-176 — AI choices that stay

- **A fact turned off for AI could turn itself back on.** The choice lived on the derived field.
  A refresh that found no data for it, on a locked iPhone or after a week without any, dropped the
  field, and the next one brought it back with its default. Found in the CASA audit.
- **Choices are kept apart now** (`KnowledgeProfile.keptFromAI`), on and off, and beat the
  defaults. The tools' gate stays closed while there is no field. Choices made before are taken
  over from the fields.
- **A locked iPhone no longer refreshes the profile:** it can't read Apple Health, so a refresh
  only dropped facts.
- **Checked:** a store written by the version before opens with this one and keeps its data.
- **A turned-off fact without data has a row in You** ("No recent data"), so it can be turned
  back on. The review found that it couldn't, while the vitals tool kept refusing.
- **A refresh that can't run no longer uses up the hour** until the next one.
- **"Use AI", one switch for all of it** (owner: "the option to completely disable AI features"),
  at the top of AI Models. Off, `ModelCatalog` closes every tier, the insight router serves
  nothing and the profile isn't refreshed. The Coach tab, the coach's panel on Today, morning
  insights and the coach prompt are gone; You stays, to see and erase what the coach knew.
  The watch gets no run goals, an insight being written is dropped, and Apple isn't asked for
  its quota.
  Everything chosen below the switch is kept.

## WP-177 — The coach forgets what you take back

- **A conversation sends everything again.** A cloud model is given the whole conversation with
  every message, so a fact turned off, corrected or cleared went on being sent, and a deleted Claude key went
  on being used after a new one was entered: the conversation kept the key it was built with.
- **Taking something back starts a new conversation** (`CoachSessionFactory.forget`): a fact
  turned off or corrected, an entry of About you changed or cleared, a key deleted or replaced,
  consent withdrawn. It stops a reply in progress first, with the lookups it would still
  send. Turning AI or a tier off stops the reply too. The visible chat stays, and You says so.
- **Erasing the chat drops a reply still arriving,** which was saved after the erasing before.
- **The morning insight's readiness score** leaves out the signals kept from AI. The phone's own
  score and its history don't change.
- **The consent text names what it left out** (version 8, so it is asked again): Google Health,
  the coach's instructions, the names of watches and apps, jumps, the insight's readiness score.
  For Claude it says that Anthropic may not train on it, as its commercial terms do (read
  2026-12-31).

## WP-178 — Signing out of Google, all the way

- **A sign-out Google hasn't confirmed is finished later.** The wipe took the token out of use
  and then told Google; offline, nothing was left to tell it with, and a second wipe reported
  success. The token now waits in a Keychain slot that only the revocation reads
  (`finishPendingRevocation`, at every opening), and the wipe says so, with a link to the Google
  account's connections. Connecting again drops it: revoking one of an account's tokens
  ends them all.
- **A fresh install starts without the last one's keys.** iOS keeps an app's Keychain when it is
  deleted, so a reinstall, perhaps another person's, had the old Google sign-in, and the background sync
  used it even if Google was skipped. `SavedKeys.clearLeftovers` deletes them, told by a mark that
  goes with the app. An update of a set-up install only gets the mark.
- **Background sync and the backfill** need onboarding done, and Google not skipped.
- **Another Google account is refused** while the first one's data is here; its data would be
  mixed in. The account's opaque ID is kept in the Keychain, from the next sign-in on.
- **A grant that isn't kept is given back:** a work account's, or one made during a wipe. Not another
  account's: that would end the connection its owner may have on a phone of their own.
- **No earlier revocation is retried while the user is connecting;** it could end the new grant.
- **The access token is no longer stored.** Nothing read it.

## WP-179 — What stays on the phone, and what a wipe leaves

- **No backups** (the owner's choice). The store's directory is excluded, so iCloud and computer
  backups hold no health data. After moving to a new phone, the app reads it from Apple Health and
  Google again. The coach's chat, the corrections and own words in You, and an edited coach prompt
  don't move: iCloud sync carries only the sync and insight settings.
- **Health values left the app's settings,** which are in every backup and can't be excluded: the
  Data tab's last numbers and the readiness scores are small files beside the store (`KeptFile`),
  deleted by the wipe. The scores are moved over once; the numbers fill in again. Two things stay in
  the settings: the run goals, and the list of deleted activities (IDs and times), without which
  those would come back from Google on a new phone.
- **A phone set up from a backup** has the settings but no store, so what they say was already
  fetched from Google is forgotten. Recent data comes with the next sync, older history once the
  Backfill screen is opened.
- **Nothing cached from the network.** Google's replies could be written to `Cache.db`, with the
  request's sign-in token beside them, when a reply's headers allow it. Requests use a session
  without a cache or cookies (`URLSession.uncached`), and each launch deletes the old cache.
- **The wipe waits for writers:** a sync under way, the app's or a background refresh's
  (`SyncEngine.stopAll`). It stops a coach's reply and clears the app's notifications, and an
  insight being written or a profile being refreshed is dropped.
- **The lock screen** only says that the insight is ready, unless details are on. A headline
  without its numbers still said whether something was up or down.
- **The app switcher shows a plain screen** (`PrivacyCover`), sheets included.
- Three error texts in the system log are private now.

## WP-180 — Nothing in a release that only tests need

- **Launch switches are for Debug builds only.** A release read `-UITest…` and `-HLStressVolume`
  from its launch arguments, which anyone with a cable and the phone's passcode can pass: they
  start the app with stubs, or past onboarding. `LaunchConfiguration.current` ignores arguments now
  outside Debug, and so do the settings (`UserDefaults` takes `-key value` arguments too).
- **The unused Gemini code is gone:** the tier was never on, but its key check put the key in the
  URL, where servers and proxies log it. If Gemini comes, it starts from the Firebase SDK (WP-28c).
- **CI's actions are pinned to commits.** A tag can be moved to other code.
- **A vulnerability check** (`scripts/check-dependencies.sh`) asks OSV about every package the app is
  built with, on each PR. Today that is one, with none known.

## WP-181 — What an independent review found

A reviewer without knowledge of the first audit went over the merged fixes (2026-12-31). No
exploitable hole; these gaps:

- **The deleted activities and the run goals were still in backups.** They are files beside the store
  now, moved there at launch, before the first sync. On a new phone, a workout deleted in HealthLoom
  can therefore come back from Google.
- **An unfinished sign-out was forgotten when another account connected.** Each waits on its own now,
  with its account (`PendingRevocation`); only the same account's new connection drops it.
- **Connections from before WP-178 had no account ID,** so another account was accepted over their data.
  The app asks Google once which account it is (`learnAccountID`), at the latest before a new sign-in.
- **A reinstall deleted the old sign-in without telling Google.** It is set aside to be revoked first
  (`setGrantAside`).
- **An export left behind** when the app was closed on Settings is deleted at the next launch.
- **A chat erased just as its reply was being saved** could keep the reply.

## WP-182 — No ECG in the coach

The owner decided (2026-12-31): the consent text no longer names ECG and irregular rhythm data.
HealthLoom stopped asking Google for them on 2026-12-15, so the profile had none; now it can't: the
profile leaves clinical types out, and the one filter before every model (`includedInAI`) drops a
clinical fact an earlier build stored, even one that was turned on. The consent isn't asked again,
since less is sent than before.

## WP-183 — A second independent review

Another reviewer without knowledge of the earlier ones (2026-12-31): again no exploitable hole. Done
from its list, with the owner's go-ahead:

- **The coach no longer gets blood oxygen and breathing rate** of a workout: neither the consent for
  cloud AI nor the privacy policy names them. Steps and Fitbit's minutes of a workout stay out while
  the user keeps those facts from AI. `ActivityMetric.coachAccess` decides, exhaustively.
- **The coach suggests run goals, the user accepts them.** Its tool set and cleared them itself. Now
  a panel above the chat asks, and nothing changes until "Accept".
- **Names from Google and other apps** reach the coach as one short line, in an answer that says it is
  data, not instructions.
- **The wipe tries every file** before it reports the first failure.
- **"Show details on lock screen" stays on the iPhone it was set on.** It went to the user's other
  iPhones through iCloud. CloudKit's `lockDetails` field stays, unused: Production keeps its fields.
- **Not a gap: watch workouts in the wipe.** The review read the code as leaving them in Apple
  Health. On paired simulators the wipe's own call deleted all 21 of the watch's workouts and all
  4 routes: HealthKit files the watch app's data under the iPhone app. A real watch is still to be
  checked.

## WP-184 — Reading Google's timestamps

A day of heart rate is tens of thousands of timestamps, and `ISO8601DateFormatter` took 216 µs for
each, 437 µs with a fraction. `ISO8601Formatting.utcDate` reads the shapes the API sends in 0.16 µs;
any other string still goes to the formatters.

- **The dates are the same to the last bit,** on purpose: point IDs are made from them. Apple's fast
  replacement (`Date.ISO8601FormatStyle`) is one millisecond off for 1 in 9 timestamps with
  milliseconds, and those points would be written to Apple Health a second time. A test pins the IDs.
- Compared once with the formatters for every day from 1970 to 2100 and every millisecond of a
  second. The suite keeps a short version: 40 s of formatters starved other suites.
- The sleep decoder had its own copy of the two formatters; it uses the shared reader.

## WP-185 — Indexes for the in-app samples

`LocalSample` is the one table that grows with the history, and it had no index but the unique ID.
Measured on a Mac with 520,000 rows (about a year of Active Minutes and Zone Minutes):

| Lookup | Before | After |
|---|---|---|
| Today's newest sample (main thread) | 146 ms | 0.3 ms |
| Activities list, 30 days (main thread) | 136 ms | 0.6 ms |
| One hour for an activity's plot | 154 ms | 1.4 ms |
| The Data tab's 31 days of one type | 1.66 s | 1.59 s (reading 43,000 rows is the cost) |

- **Only a new store gets them.** SwiftData adds no index to a store that exists, unless the model's
  version changes too; that would rebuild the whole store at launch, before the first screen. On a
  Mac: 3 to 5 s for 520,000 rows (one year), 10 s for three years, 27 s for five. iOS ends a launch
  after about 20 s, so a phone with a long history might never get through it. The owner starts over
  with a new store instead (2026-12-31); an old one still opens, as slow as before.
- A new store fills its indexes as the import goes, so a launch doesn't get slower with "All
  available history": with 520,000 rows it opened in 0.02 s.
- The indexes take about 70 bytes a row, 37 MB for that year. Chat turns and snapshots (200 at most)
  stay without one.

## WP-186 — Shorter steps in the history import

The import walked every type in 30-day chunks and saved its place after each. For heart rate that is
about half a million points: closing the app lost the whole chunk, each page copied the IDs of all
pages before it, and a stream more than twice as dense would hit the page cap on every try.

- **Dense types** (`SyncConfiguration.denseTypes`) go in 5-day chunks. Not in the sync's one-day
  steps: each round also waits two seconds, which for a year would add 12 minutes.
- **Where Google has nothing, the chunks double up to 30 days,** because "All available history"
  walks back to 1970. Data, a failure, a restart or a changed range makes the next one short again. Empty means that
  Google returned nothing; points that were already written don't count as empty.
- The tests that count 30-day steps in `.steps` say so now (`thirtyDayChunks`).

## WP-187 — Today and the Data tab refresh with less work

- **Today read its rows one after another,** behind the slowest query (30 nights of HRV), and read
  last night's sleep twice. Everything runs side by side now, and the sleep row and the readiness
  score share one read (`LastNightSleep.fetch`), as they already did for HRV. With Apple Health in a
  simulator (three types allowed, 20,000 heart-rate samples) the values were the same, in 5 ms
  instead of 12. Not measured on a phone.
- **The Data tab read all its rows again after every save of a sync or import,** and each save
  cancelled the read before it: with saves closer together than a read takes, nothing was shown until
  they stopped. `PacedRefresh` runs one read at a time, at most one every ten seconds, and a save
  never cancels it. It doesn't wait when Sync Now starts or ends, or when the tab opens. A read the
  phone's lock refused is tried again. (The first version only spaced the waits; its review found
  that a save still cancelled the read.)
- **`make stress` tests something again.** Since the app asks for Apple Health at its first launch, the
  sheet lay over the tabs and the test failed on any build. It allows access first now. Today appears
  in 1.4 to 1.7 s during a sync, with this change and without it.

## WP-188 — An export that fits in memory, and an honest delete screen

- **The export loaded every in-app sample at once, on the main actor,** then built the whole document
  in memory. With a year of minute data (520,000 rows, a 249 MB file) that peaked at 2.2 GB on a Mac;
  a phone ends an app long before that. `ExportWriter` reads a day at a time in the background and
  writes as it goes: 31 MB, and the same file to the byte.
- It is not a `@ModelActor`: one called from the main actor runs on the main thread.
- Leaving Settings stops the export, and a failed or stopped one leaves no file behind. The file is
  `completeUnlessOpen` (it was `complete`): sealed while the phone is locked, but an export under way
  goes on through a lock.
- **"Disconnect & wipe" said "nothing from your watch",** but it deletes the workouts recorded with
  HealthLoom's own watch app, which can't be imported again. It says so now, and the screen scrolls:
  at the large text sizes the explanation was cut off.

## WP-189 — The coach's read really leaves the main thread

WP-70 moved the knowledge refresh's read of the in-app samples to a `@ModelActor`, and WP-77 the
activity detail's. Both still ran on the main thread: a model actor works on the thread that awaits
it, and both are awaited from the main actor. The week of Active Minutes a refresh reads (10,080 rows)
blocked the main thread for 0.63 s on a Mac.

- The readers are plain `@concurrent` functions with a context of their own. The read takes as long as
  before; the main thread is held for 0.12 s at most.
- `LocalRowSummarizer` (the Data tab) was awaited with `async let` and did run in the background; it
  has the same shape now, so that it doesn't depend on the caller.
- Each reader, and the export, refuses to run on the main thread (`dispatchPrecondition`), so the
  tests that await them from the main actor fail if `@concurrent` is lost. Another test keeps
  `@ModelActor` out of the code that uses SwiftData.

## WP-190 — A wipe that shows its work and can be stopped

"Disconnect & wipe" looked stuck for over 15 minutes on the owner's phone (2027-01-01) and was
killed. It wasn't stuck: it deleted each type with one request, and HealthKit takes time with the
square of the amount. In a simulator: 3 s for 20,000 samples, 40 s for 100,000, 300 s for 300,000.

- **In batches of 2,000 samples** (`HealthKitWriter.deleteAppData`), oldest first: 300,000 in 51 s, no
  request over 0.35 s. Batches by time didn't do: made longer where there is little, they ended after
  a gap of years in one request for all the rest (307 s).
- **The step says what goes:** "Heart rate: 120,000 deleted, up to March 2024". "Stop and keep the
  rest" ends it after the batch under way, and the other steps still run.
- **Two switches, both off,** instead of one that was on: data copied from Google, which another
  import brings back, and workouts recorded with the watch app, which nothing does. Imported samples
  carry an external ID, recordings none (`AppDataScope`). Recordings ask once more.
- The screen stays on meanwhile: a locked phone suspends the app and seals Apple Health. Back, Close
  and the tab bar are gone while it runs, because leaving hid the wipe and didn't end it.
- **From the review:** a failure midway reports what was deleted before it, and a locked phone by
  name. Each choice tries only the types that can hold it, so a type turned off in Health can't fail
  a wipe that wouldn't find anything there. A type without write access gets the one request and no
  query, which might never answer. Of the recordings only workouts and routes are tried: what the
  watch measured is Apple's and stays (WP-168), and the screen says so. With both switches on, only
  stamped samples go from the other types, because a real watch may name HealthLoom as their source.
