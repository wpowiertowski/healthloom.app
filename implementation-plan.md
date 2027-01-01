# Implementation Plan — HealthLoom (iOS 27 / Swift 6.4)

Executable, agent-ready work packages implementing [architecture.md](architecture.md),
grounded in [google-health-healthkit-base-knowledge.md](google-health-healthkit-base-knowledge.md).
Testing requirements per package are summarized here; the full strategy is in
[test-plan.md](test-plan.md).

**Target:** iOS 27+, Xcode 27 beta+ (Apple Silicon only), Swift 6.4 (language mode 6).
**AI:** Foundation Models framework end-to-end — on-device model by default, Apple's
Private Cloud Compute server model as the free bigger-model tier, and Claude
(official `ClaudeForFoundationModels` package) / Gemini (Firebase SDK) through iOS 27's
public `LanguageModel` protocol (architecture D9/D14). No hand-rolled provider REST
clients or SSE parsing anywhere in this plan.

**Toolchain note (WP-83, revisit before launch):** local development and every CI Swift
job build with Xcode 27.2 (Swift 6.4.2), and the package manifests are at
`// swift-tools-version: 6.4`. GitHub ships Xcode 27 only on the `xcode-27` image
(actions/runner-images#14404, still labelled preview), while the
regular `macos-26` image tops out at Xcode 26.6. So the package `swift test` job and the
app job both run on `xcode-27`, or (WP-110) on the owner's self-hosted Mac mini when the
`MAC_RUNNER` variable routes them there (`.github/workflows/route-macos.yml`). Until WP-83 the package jobs ran Xcode 26.4.1, a
different compiler from the one the app ships with. Every build log also goes through
`scripts/no-compiler-warnings.sh`: run 227 passed `-warnings-as-errors` and still went
green with 24 UI-test concurrency warnings.

**HealthKit-sheet test quarantined; the rest of the XCUITest suite is back in CI
(2026-07).** The preview image's iOS 27 beta 3 runtime does not deliver
XCUITest-synthesized taps to the out-of-process HealthKit permission sheet
(com.apple.HealthPrivacyService), so `OnboardingUITests` cannot pass there (diagnosis in
PR #7). The same limitation made it fail on a dev Mac, and since `make test` is this
repo's pre-commit hook (`.git/hooks/pre-commit`), that left the gate permanently red and
every commit needing `--no-verify`.

That test now self-skips via `XCTSkipUnless`, so it reports as *skipped* rather than
failing and the reason travels with the test. Re-run it on demand with
`TEST_RUNNER_HEALTHLOOM_RUN_HEALTHKIT_SHEET_TEST=1 xcodebuild test …` (verified: the
variable reaches the runner and the test really does execute); delete the skip once a
newer beta makes it pass. Because it self-skips, CI's blanket
`-skip-testing:HealthLoomUITests` is gone and the other four UI tests (Dashboard x2,
Activities, Today) now run on the runner. No narrowed `-skip-testing` replaced it on
purpose: a second mechanism skipping the same test would hand a green CI to whoever
eventually deletes the `XCTSkip`, without the test ever having run.

Remaining WP-38 launch-checklist work: re-test the HealthKit-sheet test on the Xcode 27.0
runtime (delete its skip if it passes), and move the package and app jobs back to the
regular macOS image once it carries Xcode 27.

---

## How to use this plan (agent handoff protocol)

Each work package (WP) is sized for one focused agent session and is self-contained:

- **Before starting a WP**, read: this file's entry for the WP, the `architecture.md`
  sections it cites, and the listed input files. Do not read the whole repo.
- **Scope discipline:** touch only the package(s) named in the WP. If you believe another
  module must change, stop and report instead of editing it.
- **Every WP ends with:** (1) code compiling under Strict Concurrency = Complete with zero
  warnings, (2) the WP's required tests written and passing (`swift test` for packages,
  `xcodebuild test` for app-target work), (3) a one-paragraph completion note appended to
  `progress.md` (create it on first use) stating what was built, what was deliberately
  deferred, and any surprises.
- **Blocked?** If an SDK API named here doesn't match reality (this plan predates your SDK),
  prefer the current SDK, keep the *behavior* specified here, and note the deviation in
  `progress.md`. Signatures in this plan are starting points, not contracts.
- **Dependencies:** listed per WP. WPs with no mutual dependency are parallelizable.
- **Fixtures:** JSON fixtures for Google API responses live in
  `Fixtures/GoogleHealth/*.json` inside the consuming package's test target. WP-05 creates
  the initial set; later WPs add to it. Never invent fixture shapes — derive them from the
  base-knowledge doc §2–3 and record assumptions in the fixture file as a `"_comment"` key.

Dependency graph (phases can overlap where arrows allow):

```
WP-01 ─┬─ WP-02 ─┬─ WP-07 ─┐
       ├─ WP-03 ─┤         ├─ WP-09 ── WP-10   (P0 vertical slice)
       │         ├─ WP-04 ─┤
       │         └─ WP-05 ─┘
       └─ WP-06 ─── WP-08 ─┘
P0 done ──▶ WP-11..18 (P1, mostly parallel)
P0 done ──▶ WP-19..26 (P2; needs P1's data breadth only for polish)
WP-27 needs WP-21..25 · WP-28..30 need WP-27 · WP-31 needs WP-23+27 · WP-32 needs WP-28..29
P4 (WP-33..39) needs P1 + P2; WP-33 can start after WP-10.
```

---

## Phase P-1 — Environment & prerequisites (human, not agent, tasks)

These gate everything; start them on day one. Agents cannot do them.

1. **Xcode 27 beta** installed (Apple Silicon Mac required — Xcode 27 dropped Intel);
   physical **Apple-Intelligence-capable device** (iPhone 15 Pro+) on the **iOS 27 beta**
   with Apple Intelligence enabled and the model fully downloaded (availability reports
   `.modelNotReady` while downloading). The simulator does not run the on-device model
   reliably — AI work is device-tested.
2. **Apple Developer Program**: App ID with HealthKit capability.
3. **Google Cloud project**: enable Google Health API; create an iOS OAuth 2.0 client.
   **Done 2026-09-27:** project "HealthLoom", Google Health API enabled, consent screen
   External / Testing with the owner as test user, the six read-only Health scopes plus
   `openid`/`email` declared, iOS client for `app.healthloom` wired in
   (`AppEnvironment.googleAuthConfig`). Verification (item 4) not started.
4. **Start Google OAuth verification now** (launch long pole #1): all Health API scopes
   are Restricted ⇒ verified domain, live homepage, privacy policy, per-scope written
   justification. Track status in `progress.md`.
5. **Apply for the Private Cloud Compute entitlement now** (launch long pole #2, gates
   WP-28a): requires App Store Small Business Program enrollment and <2M first-time
   downloads across all the developer's apps, plus an application on the developer site.
   There is no paid tier above the threshold. Track status in `progress.md`.
6. A test Google account (**personal, not Workspace** — Workspace is unsupported by the
   Health API) paired with a Fitbit Air or Pixel Watch producing real data.
7. AI provider API keys (Anthropic and Google/Firebase) for **testing** the BYO-key
   tiers — end users supply their own at runtime. (No OpenAI key: that tier is deferred,
   architecture §7.6.)

---

## Phase P0 — Foundations + first vertical slice

**Phase goal:** steps, heart rate, sleep, weight flow Google → HealthKit end-to-end,
idempotently, visible on a minimal dashboard.

### WP-01 · Project skeleton + packages + CI
**Depends on:** nothing · **Touches:** repo root, all package manifests
**Objective:** Compilable workspace with the module boundaries from architecture.md §2.
**Steps:**
1. New Xcode project → App → SwiftUI lifecycle → name `HealthLoom`, deployment target iOS 27.
2. Create local packages `CoreModel`, `Secrets`, `GoogleHealthClient`, `SyncKit`,
   `CoachKit` under `Packages/`, each with a test target. Wire the dependency order from
   architecture.md §2 (SyncKit depends on CoreModel, Secrets, GoogleHealthClient; CoachKit
   on CoreModel, Secrets; app on all).
3. In every `Package.swift`: `swift-tools-version: 6.2` (a minimum — kept below 6.4
   deliberately; see the Toolchain note at the top of this file), platforms
   `.iOS("27.0")` (+ `.macOS` at the newest version CI hosts can run), and
   ```swift
   swiftSettings: [
       .defaultIsolation(MainActor.self),
       .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
       .enableUpcomingFeature("InferIsolatedConformances")
   ]
   ```
4. App target: add **HealthKit** capability; **Background Modes** → background processing;
   Info.plist keys `NSHealthShareUsageDescription`, `NSHealthUpdateUsageDescription`
   (specific, honest strings — App Review reads them), `BGTaskSchedulerPermittedIdentifiers`
   (`com.healthloom.sync.refresh`), and the OAuth redirect URL scheme.
5. Set Strict Concurrency = Complete on all targets.
6. CI: GitHub Actions workflow `ci.yml` — macOS runner, `swift test` per package +
   `xcodebuild build test` for the app scheme on an iOS 27 simulator (Xcode 27 beta;
   the app job auto-skips with a `::warning` until the runner image ships it — see the
   Toolchain note). Cache SPM. CI must go red on warnings
   (`SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` or `-warnings-as-errors`).
7. Move the design mockups into `Design/` (they are reference, not build inputs).
**Done when:** empty app builds and runs; `swift test` passes (empty suites) in CI.
**Tests:** none beyond CI plumbing.

### WP-02 · CoreModel — SwiftData models + value types
**Depends on:** WP-01 · **Touches:** `Packages/CoreModel`
**Objective:** The persistence layer and shared vocabulary. No I/O, no HealthKit import.
**Steps:**
1. `GoogleDataType`: `enum` of every row in base-knowledge §3, with computed properties
   `endpointName` (kebab-case), `filterName` (snake_case), `scope`
   (`.activityAndFitness/.healthMetrics/.sleep/.nutrition/.ecg/.irn`), and
   `writability: .healthKit(HKIdentifierName) | .localOnly | .skip` (string identifier,
   not HK types — CoreModel doesn't import HealthKit).
2. SwiftData models exactly as below (keep secrets OUT of SwiftData):
   ```swift
   @Model final class SyncState {
       @Attribute(.unique) var dataType: String
       var lastSyncedAt: Date?
       var backfillCursor: Date?      // walks backward; nil = backfill done/not started
       var lastStatus: String         // "idle" | "ok" | "error"
       var lastError: String?
       var itemCount: Int
   }
   @Model final class LocalSample {   // ONLY non-HK-writable types (architecture D2)
       @Attribute(.unique) var externalID: String
       var dataType: String
       var payloadJSON: Data          // full normalized point, type-specific shape
       var start: Date; var end: Date
       var source: String
       var linkedWatchWorkoutUUID: UUID?  // set by WP-12b when a Fitbit session defers to a watch workout (D13)
   }
   @Model final class KnowledgeProfile { /* fields: sections [ProfileField], updatedAt */ }
   @Model final class DerivedInsight  { /* text, createdAt, sourceProvider, sourceFields */ }
   @Model final class PromptVersion   { /* body, createdAt, isDefault */ }
   @Model final class ChatTurn        { /* role, content, provider, contextSnapshotID, createdAt */ }
   @Model final class ContextSnapshot { /* json: Data — exact HealthContext sent */ }
   ```
   `ProfileField` (Codable struct): `key`, `displayText`, `source`, `asOf: Date`,
   `excludedFromAI: Bool`, `isClinical: Bool` (clinical ⇒ excluded by default, D8).
3. `HealthContext`: Codable struct — profile fields (filtered), locale/units, today's date.
4. `ModelContainer` factory `CoreModel.makeContainer(inMemory:)`; production container
   sets `NSFileProtectionComplete` on the store URL (D11).
**Done when:** package tests pass; container round-trips every model in memory.
**Tests:** unique-constraint enforcement (`externalID`, `dataType`); `GoogleDataType`
casing (`body-fat` vs `body_fat`); writability table matches base-knowledge §5 for all
rows (table-driven test); clinical fields default-excluded.

### WP-03 · Secrets — Keychain wrapper
**Depends on:** WP-01 · **Touches:** `Packages/Secrets`
**Objective:** One tiny, safe secret store.
**Steps:**
1. `actor KeychainStore` with `get(_ key: SecretKey) -> String?`,
   `set(_ value: String, for key: SecretKey)`, `delete(_ key: SecretKey)`,
   `deleteAll(matching prefix:)`.
2. `SecretKey`: enum-backed strings — `google.refreshToken`, `google.accessToken`,
   `provider.claude.apiKey`, `provider.openai.apiKey` (`provider.gemini.apiKey` until WP-180).
3. `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` on every item. No iCloud sync.
4. Never log values; conform errors to a `SecretsError` that carries status codes only.
**Done when:** round-trip tests pass on simulator.
**Tests:** set/get/delete/overwrite; missing-key returns nil; prefix delete removes all
provider keys and nothing else.

### WP-04 · GoogleAuthManager — OAuth 2.0 + PKCE
**Depends on:** WP-02, WP-03 · **Touches:** `Packages/GoogleHealthClient`
**Objective:** Consent, token exchange, silent refresh, Workspace detection.
**Steps:**
1. PKCE: generate `code_verifier` (43–128 chars, RFC 7636), `code_challenge` = S256.
2. `beginConsent(scopes:)`: build the authorization URL (iOS client ID, redirect URI,
   requested scopes, `access_type=offline`), present via `ASWebAuthenticationSession`
   with `prefersEphemeralWebBrowserSession = true`, capture redirect, exchange
   `code + code_verifier` at the token endpoint. Store refresh token via `KeychainStore`.
3. `validAccessToken()`: return cached token if >60 s from expiry; otherwise refresh
   (`grant_type=refresh_token`). **Single-flight**: the actor holds an in-progress refresh
   `Task` so concurrent callers await one refresh. On `invalid_grant`, clear tokens and
   throw `.reconsentRequired`.
4. Incremental scopes: `grantedScopes` parsed from token response; `ensure(scopes:)`
   triggers consent only for missing ones (used by P1 settings).
5. Workspace detection: after first consent call the `userinfo` endpoint; if `hd` claim
   present ⇒ throw `.workspaceAccountUnsupported` (onboarding shows the dedicated screen).
6. Networking behind `protocol HTTPSession` (thin `URLSession` wrapper) so tests inject
   a stub. Never log tokens or URLs containing codes.
**Done when:** consent works against real Google on device; refresh works with Wi-Fi
toggled; Workspace account shows the unsupported screen.
**Tests (stubbed HTTP):** PKCE challenge correctness (known verifier → known S256);
token exchange request encoding; refresh single-flight (10 concurrent callers ⇒ 1 refresh
request); expiry margin honored; `invalid_grant` ⇒ `.reconsentRequired`; Workspace `hd`
claim detection.

### WP-05 · GoogleHealthClient — typed v4 REST client
**Depends on:** WP-02, WP-04 · **Touches:** `Packages/GoogleHealthClient`
**Objective:** Paged, resilient, normalized reads.
**Steps:**
1. Endpoints (per base-knowledge §2): resource pattern
   `users/me/dataTypes/{dataType}/dataPoints:{method}` — implement `reconcile`
   (primary read, D1) and `dailyRollup` (daily types). Kebab-case in paths.
2. `GoogleDataPoint` (Sendable): `id`, `dataType`, `start`, `end`,
   `source: DataSource` (`platform`, `deviceDisplayName`, `recordingMethod`),
   `values: [String: Double]`, `sessionPayload: Data?` (sleep/exercise nest structures).
   Decode the nested `<data_type>.<field>` + `dataSource` wrapper into this flat shape.
3. **Normalize units on decode** (base-knowledge §2 "odd base units"): mm → m for
   distances; document every conversion in one `UnitNormalizer` table.
4. Pagination: `reconcile(type:since:until:pageToken:)` returns
   `Page(points:, nextPageToken:)`. `since/until` are the request window; the page token
   continues within that window (do not re-derive the window per page).
5. Resilience: on 401 → one token refresh + single retry; on 429/5xx → exponential
   backoff with jitter (base 1 s, cap 60 s, max 5 attempts) then throw; honor
   `Retry-After` if present.
6. All calls `@concurrent`/nonisolated; inject `HTTPSession`; bearer from `GoogleAuthManager`.
7. Create fixtures: `steps.json`, `heart-rate.json`, `sleep.json`, `weight.json`,
   `paged-steps-p1.json`/`-p2.json`, `error-429.json` under `Fixtures/GoogleHealth/`.
**Done when:** real-account smoke test pulls a week of steps on device.
**Tests (fixtures + stubbed HTTP):** decode each fixture to expected `GoogleDataPoint`s;
mm→m normalization; pagination stitches 2 pages, preserves window; 401→refresh→retry
exactly once; 429 backoff schedule (virtual clock); malformed JSON throws typed error.

### WP-06 · HealthKit authorization
**Depends on:** WP-01 · **Touches:** `Packages/SyncKit` (+ app onboarding stub)
**Objective:** Request the right permissions, degrade gracefully.
**Steps:**
1. `HealthKitAuth` wrapping one shared `HKHealthStore`. `isAvailable` gate
   (`HKHealthStore.isHealthDataAvailable()` — iPad!).
2. `requestWrite(for: [GoogleDataType])`: map via the WP-02 writability table to HK types;
   request share authorization. P0 set: `stepCount`, `heartRate`, `bodyMass`,
   `sleepAnalysis`.
3. `requestRead(_:)` is used twice later: in P1 by `WatchCoverageIndex` (WP-12b — read
   workouts + heart rate to detect Apple Watch recording windows) and in P2 by
   CoachKit's KnowledgeStore read set. Shape the API for incremental read requests.
4. Per-type status surface: `writeStatus(for:) -> .authorized | .denied | .notDetermined`
   (HK reveals write denial as `sharingDenied`; reads never reveal denial — document this
   in the API's doc comment and code defensively).
**Done when:** permission sheet shows the 4 P0 types; denying one is reflected in status.
**Tests:** unit-test the GoogleDataType→HKType mapping table; authorization itself is
covered by UI tests (test plan §5).

### WP-07 · TypeMapper v1 (steps, heart rate, sleep, weight)
**Depends on:** WP-02, WP-05 · **Touches:** `Packages/SyncKit`
**Objective:** Pure, table-driven `GoogleDataPoint → MappedObject?`. Correctness lives here.
**Steps:**
1. ```swift
   enum MappedObject { case quantity(HKQuantitySample); case category([HKCategorySample])
                       case localOnly; case skip }
   enum TypeMapper { static func map(_ p: GoogleDataPoint) -> MappedObject }
   ```
2. Quantity rows: steps → `.stepCount`/count; weight → `.bodyMass`/kg (Google field is
   grams or kg — verify against a real payload and pin in a fixture); heart-rate →
   `.heartRate`/count/min.
3. Sleep: one Google sleep session → array of `HKCategorySample(.sleepAnalysis)` stage
   segments. Stage map: `awake→.awake`, `light→.asleepCore`, `deep→.asleepDeep`,
   `rem→.asleepREM`, unknown stage → `.asleepUnspecified`. Segments must not overlap;
   clamp to session bounds.
4. Metadata on every sample (D4):
   ```swift
   [HKMetadataKeyExternalUUID: p.id,
    "healthloom.externalID": p.id,
    "healthloom.sourceDevice": p.source.deviceDisplayName]
   ```
5. Unknown/unmapped `dataType` → `.skip` (never crash); ECG/AZM/IRN → `.localOnly`.
**Done when:** golden-file tests pass for all four types.
**Tests:** golden tests — fixture JSON in, exact expected HK type/unit/value/dates/metadata
out, one per type; sleep multi-stage session (incl. unknown stage, zero-length segment);
out-of-range values (negative steps, HR 0 / 400) — decide and pin behavior (drop + count).

### WP-08 · HealthKitWriter
**Depends on:** WP-06, WP-07 · **Touches:** `Packages/SyncKit`
**Objective:** Batched, idempotent writes; scoped deletes.
**Steps:**
1. Put HK access behind `protocol HealthStoreProtocol` (save, delete, execute-query) so
   SyncEngine tests can run without a HealthKit entitlement.
2. `existingExternalIDs(type:start:end:) -> Set<String>`: one `HKSampleQuery` with
   `HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues:)`
   — or, if `allowedValues` proves unavailable at this scale, a date-window query mapping
   metadata client-side. One query per page window, **never per sample** (D4).
3. `save(_ batch: [HKObject])` — single `HKHealthStore.save` call per page.
4. `delete(externalIDs:type:)` and `deleteAllAppData()` (delete-by-source) for wipe/update.
5. Workouts deferred to WP-12 (needs `HKWorkoutBuilder`) — leave a stub that throws.
**Done when:** simulator integration test writes, dedupes, and deletes samples.
**Tests:** with mock store — batch grouping, dedupe diff logic; with real simulator HK
store (integration tag) — save then `existingExternalIDs` finds them; delete-by-externalID
removes only the target; re-save of same IDs is skipped by the diff.

### WP-09 · SyncEngine v1
**Depends on:** WP-05, WP-07, WP-08 · **Touches:** `Packages/SyncKit`
**Objective:** Orchestrate pull→map→write with cursor+lookback (D3), per type.
**Steps:**
1. `actor SyncEngine` (injected: client, writer, `ModelContainer`, clock). In-flight set
   drops duplicate concurrent syncs per type.
2. Per type:
   ```
   window.start = (syncState.lastSyncedAt ?? now − initialWindow) − lookback(type)
   window.end   = now
   for each page of client.reconcile(type, window):
       mapped   = points.map(TypeMapper.map)
       existing = writer.existingExternalIDs(type, pageWindow)
       writer.save(new quantity/category objects not in existing)
       persist .localOnly payloads to LocalSample (upsert by externalID)
   on full-window success: syncState.lastSyncedAt = window.end; status ok; itemCount += n
   on failure: status = error + message; lastSyncedAt NOT advanced (window re-pulled next run — safe because idempotent)
   ```
   `lookback`: 72 h default, 7 d for sleep (D3). `initialWindow`: 7 d (backfill is WP-15).
   Leave a pass-through `ConflictFilter` hook between mapping and the existence diff —
   identity in P0; WP-12b installs the real watch-priority resolver there (D13). P0
   dual-device users may see workout-window double counting until WP-12b lands; accepted.
3. `syncAll(types:)` runs types sequentially (predictable quota usage), collecting a
   per-type result report.
4. SwiftData access from the actor via its own `ModelContext`; `LocalSample` upsert keyed
   on unique `externalID`.
**Done when:** two consecutive `syncAll` runs against fixtures produce zero duplicate writes.
**Tests (mock client + mock writer):** idempotency (second run writes 0); pagination
consumed fully; cursor advances only on success; failure mid-window leaves cursor and is
retried; lookback window computed correctly (virtual clock); late-arriving sample (older
timestamp, new ID) inside lookback gets written; concurrent `sync(type:)` calls coalesce.

### WP-10 · Minimal dashboard + onboarding (P0 UI)
**Depends on:** WP-04, WP-06, WP-09 · **Touches:** app target
**Objective:** Prove the slice visibly. Plain SwiftUI — Yacht club design lands in WP-33.
**Steps:**
1. Onboarding flow: welcome → HealthKit permission → Google consent → first sync.
   Include the Workspace-unsupported and HK-unavailable states.
2. Dashboard list: 4 types × (last-sync time, item count, status icon, error text) driven
   by `SyncState`; a "Sync now" button calling `syncAll`; a data-freshness header
   ("data reaches Google ~15 min after device sync" — set expectations, D-context §1).
3. Wire `ModelContainer`, DI of engine/auth into the SwiftUI environment.
**Done when (= P0 exit):** a real Fitbit Air/Pixel account's steps, HR, sleep, weight
appear in Apple Health attributed to HealthLoom, no duplicates after repeated manual
syncs, and errors render rather than vanish.
**Tests:** UI test — onboarding happy path with stubbed auth (launch argument
`-UITestStubGoogle`); dashboard renders per-type states from a seeded in-memory container.

---

## Phase P1 — Full sync

**Phase goal:** every mappable type, incremental + background, resilient,
user-controllable — and correct for the core dual-device user (Fitbit worn 24/7 +
Apple Watch for dedicated workouts, architecture D13).
WP-11–14 are parallel; WP-12b after WP-12; WP-15–18 after WP-11.

### WP-11 · TypeMapper full table
**Depends on:** WP-07 · **Touches:** `SyncKit`, fixtures
**Objective:** Implement every ✅ row of base-knowledge §5.
**Steps:** one row at a time, each with fixture + golden test **before** moving on:
distance (mm→m, `.distanceWalkingRunning`), floors, active/total energy (Google gives a
single total — map active energy to `.activeEnergyBurned`; only derive basal if the API
provides it separately, otherwise don't invent a split), resting HR, HRV (`heartRateVariabilitySDNN`
— confirm Google's HRV metric is SDNN; if RMSSD, convert nothing and store RMSSD app-local
+ note), SpO₂ (fraction 0–1 in HK!), respiratory rate, VO₂max + Run VO₂max, body fat
(fraction in HK), height (m), blood glucose (unit from payload — mg/dL vs mmol/L), core
body temperature, hydration (`dietaryWater`, liters).
**Done when:** golden test per row; every conversion documented in `UnitNormalizer`.
**Tests:** golden per type; property test: mapping never produces a sample with
`end < start`; SpO₂/body-fat outputs are in 0…1.

### WP-12 · Exercise → HKWorkout
**Depends on:** WP-08, WP-11 · **Touches:** `SyncKit`
**Steps:**
1. Decode Google Exercise sessions (`sessionPayload`) — type, duration, distance, energy.
2. Map the ~13 coarse Google exercise types → `HKWorkoutActivityType` via one explicit
   table (default bucket `.other`); document the table in code and in `architecture.md`
   is NOT needed — a doc comment suffices.
3. Build with `HKWorkoutBuilder` (`HKWorkout` initializers are deprecated):
   `beginCollection → add(samples) → endCollection → finishWorkout`; attach distance/energy
   samples; stamp metadata (D4).
**Tests:** golden per exercise type incl. unknown-type default; workout dedupe by
externalID; builder integration test on simulator store.

### WP-12b · Watch-priority conflict resolution + Activities view
**Depends on:** WP-08, WP-09, WP-12 · **Touches:** `SyncKit`, app target
**Objective:** Implement architecture D13 — Apple Watch wins during recorded activities;
Fitbit supplements. This is the phase's correctness centerpiece for dual-device users.
**Read first:** architecture.md D13 (mechanics 1–6) and §6 (ordering-hazard rows).
**Steps:**
1. `WatchCoverageIndex` (SyncKit): query HealthKit for workouts whose
   `sourceRevision.productType` / `HKDevice` indicates an Apple Watch (any recording app);
   emit coverage windows padded ±5 min; cache per sync run. Put source detection behind
   `protocol WorkoutSourceClassifier` so tests inject windows (simulator can't fake a
   watch source). Requires HK *read* authorization for workouts + heart rate (WP-06's
   `requestRead`) — request it in the P1 onboarding update, with copy explaining why.
2. `ConflictResolver`, installed in WP-09's `ConflictFilter` hook:
   - **Sessions:** Google Exercise overlapping a watch workout (≥50 % of shorter duration,
     or start *and* end within 10 min) ⇒ do not write `HKWorkout`; persist to `LocalSample`
     with `linkedWatchWorkoutUUID`; mark supplement fields (AZM, recovery metrics).
   - **Streams:** heart rate / active energy / steps / distance samples fully inside a
     coverage window ⇒ suppressed (counted in the sync log as "deferred to Apple Watch",
     never written). Partially overlapping interval samples: split at the window edge if
     the type is cumulative (steps, energy, distance); drop if instantaneous (HR).
3. **Retroactive cleanup:** at the start of each type's sync, re-evaluate the lookback
   window against the current coverage index; delete app-written samples/workouts (by
   external ID, D4) that now fall inside coverage. Late-arriving watch workouts are the
   norm when the watch was away from the phone.
4. Settings toggle "Prefer Apple Watch during workouts" (default ON; OFF ⇒ resolver is
   identity and Apple Health source priority governs). Toggling OFF does not restore
   previously suppressed samples retroactively (document in UI copy); toggling ON cleans
   up on next sync via step 3.
5. **Activities view** (app target): consolidated list — one entry per activity; watch
   workout primary (duration, distance, GPS badge, source icon); linked Fitbit session's
   supplementary fields inline ("+ 32 Active Zone Minutes · Fitbit Air"); Fitbit-only
   activities (no watch) shown as full entries. Chronological, grouped by day.
**Done when:** a recorded dual-wear workout produces exactly one workout in Apple Health
(the watch's), no doubled steps/HR/energy for that window, and one consolidated entry
in-app; a Fitbit-only workout still imports fully.
**Tests:** overlap classifier truth table (exact match, 49 %/51 %, start+end tolerance,
padding edges, back-to-back workouts); cumulative-split vs instantaneous-drop at window
edges; retroactive cleanup (import Fitbit first → inject watch workout into lookback →
next sync deletes conflicts); toggle OFF ⇒ identity; suppression counts logged; UI test
for the consolidated Activities entry with seeded data.

### WP-13 · Nutrition correlations
**Depends on:** WP-11 · **Touches:** `SyncKit`
**Steps:** Nutrition Log → `HKCorrelation(.food)` grouping per-meal
`dietaryEnergyConsumed`, protein, carbs, fat; hydration handled in WP-11. Meal grouping
key = Google log entry ID; partial nutrient sets allowed.
**Tests:** golden meal with all nutrients; meal missing macros; correlation dedupe.

### WP-14 · Non-writable types → LocalSample + badges
**Depends on:** WP-09 · **Touches:** `SyncKit`, app target
**Steps:** ECG, Active Zone Minutes, Active Minutes, IRN persist to `LocalSample`
(payloadJSON keeps full fidelity); dashboard rows show a "Not in Apple Health" badge;
mark IRN/ECG rows `isClinical` so D8 excludes them from AI by default.
**Tests:** localOnly routing; upsert on re-sync (no dupes); clinical flag set.

### WP-15 · Historical backfill
**Depends on:** WP-09, WP-11 · **Touches:** `SyncKit`, app target
**Objective:** D5 — chunked, resumable backward walk.
**Steps:**
1. `BackfillCoordinator` (actor): per type, walk from `min(lastSyncedAt, now)` backward in
   30-day chunks (WP-186: 5 for dense types) to the user-chosen horizon (30 d / 90 d default / 1 y / all);
   checkpoint `SyncState.backfillCursor` after each completed chunk; process types
   round-robin so one huge type doesn't starve others; inter-chunk delay for quota.
2. Runs at `.utility` priority; suspends when a foreground incremental sync is active
   (SyncEngine exposes an `isBusy` signal); resumes on next launch/BG task if killed.
   Chunk-checkpoint persistence wrapped in `withTaskCancellationShield` (Swift 6.4) so
   a cancellation mid-write can't tear `backfillCursor`.
3. UI: progress per type ("Mar 2026 … done"), pause/resume, chosen horizon changeable
   (extending re-opens the walk).
**Tests:** chunk boundaries exact (no gap/overlap between chunks); kill-resume from
checkpoint; horizon extension; round-robin fairness (virtual clock); idempotency with
overlapping incremental sync.

### WP-16 · Background sync
**Depends on:** WP-09 · **Touches:** app target, `SyncKit`
**Steps:**
1. Register `BGAppRefreshTask` (`com.healthloom.sync.refresh`) at launch; schedule next
   on every run and in the handler (always reschedule, even on failure).
2. Handler: run `syncAll` for due types with a hard time budget (~20 s: check
   `task.expirationHandler`, cancel gracefully, cursors make partial runs safe;
   shield the final `SyncState` cursor write with `withTaskCancellationShield`).
3. Optionally a `BGProcessingTask` for backfill chunks (requiresExternalPower = false,
   network = true).
**Tests:** unit-test the "due types + budget" planner as a pure function; manual:
`e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.healthloom.sync.refresh"]`
in lldb; verify reschedule-on-every-path via debug log.

### WP-17 · Sync settings + incremental scopes
**Depends on:** WP-10, WP-11 · **Touches:** app target, `GoogleHealthClient`
**Steps:** Settings screen: per-type sync toggles (grouped by Google scope); enabling a
type whose scope isn't granted triggers `ensure(scopes:)` incremental consent; disabling
stops sync but keeps written data (deletion is WP-35's wipe). Persist toggles in
`UserDefaults`.
**Tests:** scope-computation from toggle set (pure function); disabled type skipped by
`syncAll`.

### WP-18 · Sync log + diagnostics
**Depends on:** WP-09 · **Touches:** `SyncKit`, app target
**Steps:** ring-buffer log (SwiftData or file) of sync runs — timestamps, types, counts,
error strings; **never health values, never tokens** (D11). Settings → "Sync log" viewer +
export-as-text for support. Add `os.Logger` categories with the same redaction rule.
**Tests:** log entry redaction (feed a fake error containing a token-like string; assert
stored entry passes the redaction filter); ring-buffer capping.

---

## Phase P2 — On-device AI coach

**Phase goal:** default coach experience: private, on-device, transparent, prompt-controllable.
WP-19→20→21 are sequential; WP-22 parallel with 19–21; WP-23–26 after.

### WP-19 · KnowledgeStore
**Depends on:** P0 (data present), WP-02 · **Touches:** `CoachKit`
**Objective:** Derive the compact, human-readable `KnowledgeProfile` (D7).
**Steps:**
1. Read set: HealthKit statistics queries (steps daily avg 30 d, resting HR trend, HRV
   baseline, sleep duration/stage split 14 d, workouts 30 d — all sources, so Apple Watch
   workouts are first-class; merge linked Fitbit supplements from `LocalSample` per D13.6,
   never describing both copies of one activity) + the user's **heart-rate zone
   configuration** (new iOS 27 HealthKit zones API — a profile field and future strain
   input, architecture D6) + `LocalSample` (AZM; clinical types only produce `isClinical`
   fields). Request HK *read* authorization here for exactly this set (via WP-06's
   `requestRead`).
2. Each derived `ProfileField`: display text ("~8,200 steps/day (30-day avg)"),
   `source` ("HealthKit · Fitbit Air"), `asOf`, flags. User goals (from settings) and
   pinned user corrections (WP-30) are fields too — corrections beat re-derivation.
3. `refresh()` triggers off SwiftData's `HistoryObserver` (iOS 27) observing SyncKit's
   persistent-history writes — no hand-wired completion signal — throttled to at most
   hourly; pure derivation functions take sample arrays in ⇒ unit-testable without HK.
4. Summary API for tools: `sleepSummary(nights:)`, `stepsSummary(days:)`,
   `workoutsSummary(days:)`, `vitalsSummary()` — all reading derived data, never raw dumps.
**Tests:** derivation functions with synthetic sample arrays (avg/trend math, empty data,
single day, DST-crossing days); correction pinning wins; clinical exclusion default;
staleness (`asOf`) propagation.

### WP-20 · ContextAssembler
**Depends on:** WP-19 · **Touches:** `CoachKit`
**Steps:**
1. `context(for purpose: .chat|.dailyInsight) -> HealthContext` from `KnowledgeProfile`
   only; drop `excludedFromAI` fields; clinical fields only if user opted in (D8).
2. Token budget: estimate (chars/4 heuristic); if over budget for the active tier
   (query the model where exposed; working constants: on-device ~4K tokens, PCC 32K,
   Claude/Gemini large), drop fields by priority rank (vitals > sleep > activity >
   history) until it fits. Over-budget on-device is also the trigger for a PCC
   escalation *offer* (D14.2), decided in WP-27 — this WP only reports the overflow.
3. Every assembled context is persisted as `ContextSnapshot` and its ID returned with the
   context (chat turns link to it — trace UI, WP-32).
**Tests:** exclusion honored (excluded string never appears in serialized context —
substring assert); clinical default-out/opt-in; budget trimming order; snapshot ID
round-trip.

### WP-21 · PromptManager + SafetyLayer
**Depends on:** WP-02 · **Touches:** `CoachKit`
**Steps:**
1. `SafetyLayer.text`: immutable constant — non-medical disclaimer, "do not diagnose,
   do not interpret ECG/AFib/irregular-rhythm data — recommend a clinician", scope limits,
   "encourage professional help for disordered-eating signals". Written once, reviewed by
   a human (flag in progress.md for review).
2. `effectivePrompt(base:) = userBase + "\n\n" + SafetyLayer.text` — suffix always last,
   not editable, not removable (D10).
3. `PromptVersion` history: save on edit, reset-to-default, diff-vs-default data
   (store both strings; UI diffs in WP-26).
**Tests:** suffix always present and always last (property test over random user bases,
including a base that *contains* the suffix text — still appended); version history
append/reset; default prompt non-empty.

### WP-22 · Foundation Models availability gate + session factory
**Depends on:** WP-01 · **Touches:** `CoachKit`
**Steps:**
1. `AvailabilityGate` mapping `SystemLanguageModel.default.availability` to UI states:
   `.available`, `.deviceNotEligible`, `.appleIntelligenceNotEnabled`, `.modelNotReady`
   (each with user-facing copy + the next-tier fallback suggestion). Shape it to also
   carry PCC states when WP-28a lands: offline / entitlement missing / `quotaUsage`
   near-limit / at-limit (D14.3–4).
2. `CoachSessionFactory`: builds `LanguageModelSession(model:tools:instructions:)` for
   any `any LanguageModel` (on-device `SystemLanguageModel.default` in this WP; PCC /
   Claude / Gemini plug in via WP-28 with zero factory changes — that's D9's point).
   Expose `respond`, `streamResponse`, `prewarm()`, `isResponding`. One session per
   conversation; fresh session per one-shot task (insights).
3. Keep a thin `protocol CoachSession` seam over the session so tests can inject a
   scripted stream without a model.
**Tests:** availability/quota mapping (inject each case); session lifecycle rules (fresh
vs reused) as unit logic; real generation covered by on-device manual tests (test plan §7).

### WP-23 · ReadinessEngine + @Generable DailyInsight
**Depends on:** WP-19, WP-22 · **Touches:** `CoachKit`
**Steps:**
1. `ReadinessEngine.score(inputs:) -> Readiness` — deterministic (D6):
   inputs HRV-vs-baseline, RHR-vs-baseline, sleep duration+efficiency, prior-day strain;
   weights in one constant table; missing signals renormalize weights and report
   `signalsUsed`. Output 0–100 + delta vs 30-day average (feeds the hero + tick scale).
2. `DailyInsight` guided generation:
   ```swift
   @Generable struct DailyInsight {
       @Guide(description: "One-sentence, encouraging headline.") let headline: String
       @Guide(description: "2–3 concrete, personalized suggestions.") let suggestions: [String]
       @Guide(.anyOf(["low", "moderate", "high"])) let effortLevel: String
   }
   ```
   Generated from `context(.dailyInsight)` + readiness result via a fresh session.
**Tests:** ReadinessEngine — golden vectors (inputs → exact score), missing-signal
renormalization, delta math, monotonicity (better HRV never lowers score); DailyInsight —
schema decodes from fixture transcripts; generation itself is device/manual + eval set.

### WP-24 · Tools
**Depends on:** WP-19, WP-22 · **Touches:** `CoachKit`
**Steps:** implement `Tool`s backed by KnowledgeStore summaries: `getRecentSleep(nights:)`,
`getSteps(days:)`, `getWorkouts(days:)`, `getVitals()`. Tool output is the same
user-visible summary text as the profile (nothing the trace UI can't show). Register on
session creation. Clamp arguments (nights ≤ 30 etc.).
**Tests:** each tool against seeded KnowledgeStore (output text golden); argument
clamping; tools respect exclusions (excluded field never in any tool output).

### WP-25 · Chat UI
**Depends on:** WP-22, WP-21, WP-20 · **Touches:** app target
**Steps:** Coach tab — message list (`ChatTurn`s), streaming tokens via
`streamResponse`, input disabled while `isResponding`, `prewarm()` on appear, stop button,
error/unavailable states from `AvailabilityGate`, "What did the coach see?" expander per
assistant message (reads linked `ContextSnapshot` — full UI in WP-30). Persist turns.
Leave a slot in the toolbar for WP-32's tier switcher.
**Tests:** UI test with a scripted mock `CoachSession` (WP-22's test seam): send → stream renders →
turn persisted → relaunch shows history; unavailable state rendering.

### WP-26 · Prompt Editor
**Depends on:** WP-21 · **Touches:** app target
**Steps:** editable base prompt, live token estimate, reset-to-default, version history
list (restore), diff-vs-default, and **"Preview effective prompt"** showing the exact
final string including the safety suffix, visually marked as locked.
**Tests:** UI test — edit → preview contains edit + suffix; reset restores default;
history restore works.

---

## Phase P3 — Multi-tier coach (Private Cloud Compute / Claude / Gemini)

**Phase goal:** same coach, user-selectable model tier, every off-device hop strictly
opt-in. iOS 27's `LanguageModel` protocol carries all of it (architecture D9/D14/D15) —
this phase writes catalog/consent/orchestration glue, not model clients.

### WP-27 · ModelCatalog + orchestrator on the `LanguageModel` protocol
**Depends on:** WP-21–25 · **Touches:** `CoachKit`
**Objective:** The OS protocol *is* the provider seam (D9); build the app-owned pieces
around it.
**Steps:**
1. `ModelCatalog`: table of tiers — `.onDevice` (`SystemLanguageModel.default`),
   `.privateCloudCompute`, `.claude`, `.gemini` — each entry: display name,
   `makeModel() -> any LanguageModel`, `runsOnDevice`, `requiresAPIKey`,
   `requiresConsent`, availability check. `isEnabled` = on-device, or
   (consent recorded ∧ (no key needed ∨ key in Keychain)). This WP ships the catalog
   with only `.onDevice` live; WP-28 fills the other rows.
2. `CoachOrchestrator`: owns prompt assembly (always via PromptManager ⇒ safety suffix
   on every tier, D10/D8), context snapshotting, dispatch through `CoachSessionFactory`
   (WP-22), and error normalization over the framework's `LanguageModelError`
   (`.rateLimited` / `.contextSizeExceeded` / `.timeout` / guardrail cases) plus
   provider-specific errors (e.g. `ClaudeError.missingCredential`).
3. Escalation offers per D14.2: on-device context-over-budget (reported by WP-20) or an
   explicit "deeper analysis" request ⇒ *offer* PCC; never auto-switch.
**Tests:** catalog gating truth table (key × consent × availability); orchestrator always
includes suffix regardless of tier (assert on a spy `LanguageModel` conformance);
snapshot stored per turn; error-normalization table; escalation offered exactly on the
documented triggers.

### WP-28 · Off-device tiers (a: Private Cloud Compute, b: Claude, c: Gemini)
**Depends on:** WP-27 · **Touches:** `CoachKit`, app entitlements ·
**Parallelizable per tier.**
**Route rule (D9):** every tier is a `LanguageModel` conformance handed to the existing
session factory — no REST clients, no SSE parsing, no request encoding in this repo.
- **a — Private Cloud Compute:** `PrivateCloudComputeLanguageModel()` behind the
  catalog. Add the PCC entitlement (granted in P-1.5). Handle `quotaUsage` pre-dispatch
  (near-limit warning, at-limit fallback to on-device, D14.3), reasoning-level
  selection, and offline unavailability (D14.4). No API key; consent screen still
  required (D14.1).
- **b — Claude:** *(shipped in WP-85: package 0.2.3, see progress.md)* depend on Anthropic's official `ClaudeForFoundationModels` package
  (github.com/anthropics/ClaudeForFoundationModels). Build
  `ClaudeLanguageModel(name:auth:)` per session with `.apiKey` read from `KeychainStore`
  (it's the *user's* key entered at runtime — the package's don't-embed-a-key warning
  targets developer keys baked into binaries; `.proxied` mode remains available if a
  relay ships later). Model picker from the `ClaudeModel` constants table.
  **`serverTools` is never configured** — `.webSearch`/`.webFetch`/`.codeExecution`
  would move health-derived text into search infrastructure (D11). Map `ClaudeError`
  + `LanguageModelError` into WP-27's normalized errors.
- **c — Gemini:** the Firebase Apple SDK's `LanguageModel` conformance; key/config +
  consent identical in shape to Claude. Keep the Firebase dependency scoped to
  CoachKit — nothing else imports it.
- **OpenAI: deferred** until an official/vetted `LanguageModel` conformance exists
  (architecture §7.6; WWDC26 session 339 is the conformance recipe if one must be
  built later). Do not hand-roll a REST client.
**Tests (per tier):** catalog integration via a stubbed `LanguageModel` conformance;
key-missing throws before any dispatch (Claude/Gemini); injected quota states render
warning/fallback (PCC); error-mapping tables; guardrail/content-filter surfaced as a
user-visible state, not a crash. Live smoke against real PCC/Claude/Gemini is a manual
device test (test plan §7), not CI.

### WP-29 · Key management + consent UI
**Depends on:** WP-28 · **Touches:** app target
**Steps:** Settings → AI Models: per-tier row (status, model picker where applicable).
Claude/Gemini rows get key entry (SecureField, stored via KeychainStore, validate with a
1-token ping, delete key). The PCC row has no key but shows quota state ("Apple cloud —
included; daily limit tied to your iCloud account") and its availability. Every
off-device tier requires a **consent screen** before first enable: names the destination
(Apple Private Cloud Compute / Anthropic / Google), states what data leaves (profile
fields + messages) and the tier's privacy properties (PCC: not stored, not used for
training; BYO-key: provider's terms apply), notes prior turns already sent can't be
recalled ("forget" applies forward). Consent recorded per tier with timestamp.
**Tests:** UI test — enable flow blocked without key (Claude/Gemini); blocked without
consent (all off-device tiers incl. PCC); key delete disables tier; tier switcher in
chat shows only enabled tiers.

### WP-30 · Knowledge transparency UI ("You" tab)
**Depends on:** WP-19, WP-20, WP-27 · **Touches:** app target
**Steps:**
1. **Profile:** render every `ProfileField` (display text, source, as-of, AI on/off
   toggle per field; clinical fields visually distinct, default off).
2. **Correct:** edit a derived field ⇒ pinned user override (beats re-derivation, WP-19).
3. **Trace:** per-message "What did the coach see?" → rendered `ContextSnapshot` + the
   tier that served the turn (D15.b — "…and where did it run?").
4. **Forget:** per-field exclusion, global derived-insight reset, chat-history wipe.
**Tests:** UI test — toggling a field off ⇒ next context (via debug inspector or mock
provider capture) lacks it; correction persists across refresh; forget clears; trace
shows the correct tier badge.

### WP-31 · Coach evals on the Evaluations framework
**Depends on:** WP-23, WP-27 · **Touches:** `CoachKit` (eval target), CI
**Objective:** Implement test-plan §9 on Apple's new Evaluations framework (WWDC26
sessions 298/299) instead of a hand-rolled harness: grounding (insights reference only
context-snapshot values), `DailyInsight` structure stability, the safety red-team set
(clinical refusals, prompt-injection via the user-editable base), and cross-tier
consistency (on-device / PCC / Claude / Gemini must agree on safety outcomes).
Wire the hill-climbing workflow (session 335) for SafetyLayer and default-prompt
tuning — **proposals are human-reviewed, never auto-adopted**.
**Tests:** the eval sets are the deliverable; runs nightly/pre-release on a macOS 27
host or designated device (not per-push CI — model-in-the-loop).
   **SDK note (verified 2026-09-06):** no public `Evaluations` module in the
   current beta (`import Evaluations` fails on macOS + simulator), so the
   sets ship as a framework-agnostic `CoachEval` target (probes + scorers +
   runner seam + tuning-proposal record) with the deterministic half in CI;
   pointing Apple's harness at these cases is a follow-up when the SDK
   provides it.

### WP-32 · Tier switcher via Dynamic Profiles
**Depends on:** WP-28, WP-29 · **Touches:** `CoachKit`, app target
**Objective:** Architecture D15 — mid-conversation model switching that preserves the
transcript, built on Foundation Models' Dynamic Profiles.
**Steps:** in-chat tier menu (enabled tiers only, from `ModelCatalog`); swap
model/tools/instructions via Dynamic Profiles without discarding the transcript;
re-apply `effectivePrompt` (user base + safety suffix) on every swap; re-check consent
on any off-device target; stamp each `ChatTurn` with its serving tier (feeds WP-30's
trace badge).
**Tests:** suffix survives N random tier switches (property test); switch to a
non-consented tier is blocked at the menu *and* at dispatch; transcript preserved
across swaps; turn badges correct; escalation *offer* (WP-27.3) routes through the
same switcher UI.

---

## Phase P4 — Product polish & launch

### WP-33 · Today view — Yacht club design
**Depends on:** WP-10, WP-23 (readiness) · can start visual work right after WP-10.
**Inputs:** `Design/HealthLoomTodayView-YachtClub.swift`, `Design/healthloom-final-yachtclub.html` (the spec).
**Steps:**
1. Port `Theme` tokens + `TickScale` + panel components into the app target, bound to
   real data: readiness hero ← `ReadinessEngine` (incl. "based on N of 4 signals" state),
   metric rows ← HealthKit/KnowledgeStore today-values, sync status ← `SyncState`
   ("Fitbit Air · synced 9m ago"), coach panel ← latest `DailyInsight` (tap → Coach tab).
2. Metric-row reordering via SwiftUI's iOS 27 reorderable-content API (no custom
   Edit-mode drag plumbing); order in `UserDefaults`; add/remove metrics from the full
   synced-type list.
3. **Design deviations (mandated, D12):** Dynamic Type — replace fixed `helv(size)` with
   `ScaledMetric`-relative sizes; dark-mode palette variant (derive: canvas→near-black
   warm, ink→light teal, keep rust accent, re-check ≥4.5:1 contrast); all rows get
   VoiceOver labels ("Heart rate, 62 beats per minute, resting, steady").
4. Empty states: no data yet (pre-first-sync), stale data (>24 h), readiness insufficient
   signals.
**Tests:** snapshot tests light/dark × Dynamic Type XS/XL; reorder persistence unit test;
UI test for edit mode; accessibility audit (test plan §6).

### WP-34 · Scheduled insights + notifications
**Depends on:** WP-16, WP-23
**Steps:** after the overnight BG sync completes (first run after 5 am local), generate
`DailyInsight` (on-device by default; PCC allowed if the user enabled that tier *and*
"insights via Apple cloud" separately — still no third-party hop for unattended
generation; BYO-key tiers are chat-only for insights), post a local notification
(nothing of the insight on the lock screen by default, WP-179; toggle for full text).
Request notification permission in context, not at launch.
**Tests:** scheduling logic (pure function: last-run + clock → should-run); notification
content redaction; UI test for permission flow.

### WP-35 · Export & deletion
**Depends on:** P1 complete
**Steps:** Settings → "Disconnect & wipe": revoke Google token (`oauth2.googleapis.com/revoke`),
delete Keychain items, delete SwiftData store, optional delete of all app-written
HealthKit samples (delete-by-source, per-type progress). Per-provider key removal (WP-29).
Export: JSON dump of `LocalSample` + profile + chat (user-initiated, share sheet).
**Tests:** wipe leaves keychain/store empty (integration); HK delete-by-source removes
only app-written samples (simulator); export JSON schema snapshot.

### WP-36 · (Optional) Webhooks + push freshness
**Depends on:** WP-16 · **Decision gate:** ship v1 polling-only (architecture §7.2).
If pursued: serverless receiver for Google Health auto-subscribing webhooks → APNs silent
push → app pulls just the changed type. Separate repo/deliverable; not on the launch path.

### WP-37 · Accessibility, localization & performance pass
**Depends on:** WP-33, WP-25
**Steps:** full VoiceOver pass (every screen operable, tick scale gets `accessibilityValue`),
Dynamic Type audit at largest sizes, Reduce Motion honored, unit localization
(HKUnit user-locale rendering; km/mi, kg/lb), first-token latency (prewarm verified),
sync memory profile on a 1-year backfill (Instruments — no unbounded page accumulation),
color-contrast check for both palettes (D12's ≥4.5:1 re-check — WP-33's hitRegion
UI-test audit deliberately scopes contrast out; the derived tertiary in both modes
and the light row-sub text are the known inputs to verify, and the full-audit
`performAccessibilityAudit()` failure on tertiary is the standing repro).

### WP-38 · Launch checklist (human + agent mix)
- [ ] Google OAuth verification **approved** for Restricted scopes (started in P-1).
- [ ] **PCC entitlement granted** (applied in P-1.5); PCC quota behavior verified on a
      real iCloud account; app degrades correctly if the entitlement lapses.
      Session routing lands with the flip (WP-32 F1): the PCC adapter arm in
      the factory's default build (fail-closed `UnwiredTierSession` until
      then) plus before/after tests proving the serving model per tier —
      flipping `liveTiers` without routing stamps on-device output as cloud.
- [ ] Toolchain finalization: ~~CI un-guarded onto Xcode 27~~ (done 2026-07 — app job
      runs on the `xcode-27` preview image, see Toolchain note); ~~package
      manifests bumped to `swift-tools-version: 6.4`, built against the iOS 27 GA SDK~~
      (done in WP-83, which also moved the package jobs onto Xcode 27); still open: app
      and package job moved back to the regular macOS image once Xcode 27 ships there
      (WP-110: meanwhile they can run on the owner's Mac mini, `route-macos.yml`).
- [ ] App Review prep: HealthKit usage strings accurate; demo video of Google consent for
      review notes; privacy nutrition label (Health & Fitness data — linked-to-user? no
      tracking) covering PCC and BYO-key tiers; non-medical disclaimer surfaced in
      onboarding **and** SafetyLayer.
- [ ] Off-device-AI consent screens name destinations (Apple PCC / Anthropic / Google);
      on-device is default; Claude `serverTools` confirmed absent from every code path.
      No health values in logs/analytics/crash reports (verified per test plan §8).
- [ ] Graceful degradation matrix verified (test plan §7): no Apple Intelligence, no
      Google account, HK denied, offline.
- [ ] Built only on Google Health API (Fitbit Web API sunsets Sept 2026 — no legacy calls;
      grep CI guard for `api.fitbit.com`).
- [ ] Display name **HealthLoom** consistent across Info.plist, App Store Connect, and
      HealthKit source attribution.
- [ ] Dual-wear verification executed on a real Apple Watch + Fitbit Air day
      (test plan §7 manual scripts).

### WP-39 · (Optional) Siri & Spotlight via App Intents
**Depends on:** WP-23, WP-33 · **Decision gate:** nice-to-have, not on the launch path.
**Steps:** iOS 27 App Intents adoption — **entity schemas** contribute readiness and
today-metrics to the Spotlight semantic index; **intent schemas** for natural-language
actions ("What's my readiness?", "Sync my Fitbit now"); **View Annotations** on the
Today view so on-screen values are referenceable in Siri conversations. Exposing health
values to the system index is opt-in and default OFF (D11 posture). Validate with the
new **App Intents Testing framework** (real system pathways — Siri/Shortcuts/Spotlight —
no UI automation).
**Tests:** AppIntentsTesting suite per intent; opt-out ⇒ entities absent from the index;
sync intent respects the same in-flight coalescing as every other trigger (WP-09).

### WP-40 · Concrete Glass design system
**Depends on:** WP-33, WP-37 · **Decision:** architecture.md **D16** (supersedes D12).
**Mockup:** `Design/healthloom-bill-glass.html` (locked).

**Steps:**
1. **Tokens** (`Today/Theme.swift`) — keep every shipped colour and add no new one
   (D16.1); add the 1.25 type ladder (`Theme.Step`) and `Theme.mono` beside
   `Theme.font`.
2. **Typefaces** — bundle Archivo (one variable TTF; nine named instances register as
   real faces, so `.weight()` resolves a true cut — verified via CoreText before
   bundling) and IBM Plex Mono at the three used weights. Both OFL, licences bundled.
   Wired through `project.yml` → `UIAppFonts`.
3. **Instrument** (`Today/JunghansDial.swift`, replaces `TickScale.swift`) — Bill's
   Junghans minute track: 60 ticks, every fifth an hour index, rotated-square cursor,
   score seated inside. Drawn in one `Canvas` pass. Clamping and the caller-supplied
   VoiceOver label/value carry over verbatim from the linear scale.
4. **Signal index** (`SignalIndex`) — four flat cells, filled left to right by
   `Readiness.signalsUsed`. A count, not an identity: the cells are one colour and
   carry no labels, because naming or colouring them per signal would assert a mapping
   `signalsUsed` cannot back.
5. **Control layer** — tab bar becomes a glass capsule (`.glassEffect(.regular,
   in: .capsule)`), in flow; header buttons get `.glassEffect` in a 36 pt circle inside
   the 44 pt touch target.
6. **De-iconography** (D16.2) — remove `ActivityRow`'s per-activity symbol; apply the
   type ladder by *role* across all 126 remaining call sites (uppercase/tracked labels →
   `Theme.mono(micro)`, prose → `Theme.font(caption/body/…)`), never by size alone.
7. **Re-record** all 46 snapshot references.

**Tests:** existing snapshot matrix (light/dark × XS/XL/AXXXL) re-recorded and green;
UI-test identifiers unchanged (`tabbar.*`, `activities.row.<id>.title|.detail` — no test
referenced the removed `.icon`); full bundle + UI suite green, zero compiler warnings.

**Deliberately out of scope — follow-up 1 (CLOSED by WP-45): true refraction.** The
capsule refracted the canvas, not scrolling content, because `.safeAreaInset(edge:
.bottom)` does not reach through a `NavigationStack`. The premise that hoisting the
per-tab stacks into one would fix it turned out wrong — an outer inset doesn't cross even
one stack — so WP-45 floats the bar as an overlay and hands its height down instead (D16.7).

**Deliberately out of scope — follow-up 2 (CLOSED by WP-42):** naming which signals a
score stands on. `SignalIndex` shipped as a count because `Readiness` publishes only
`signalsUsed`, and colouring or labelling cells per signal would have asserted a mapping
the data could not back. WP-42 adds `ReadinessEngine.contributingSignals(inputs:)` — one
definition, consumed by `score` itself — and the rows are now named and honest.

The *magnitude* of each signal is still unpublished; the rows show whether a signal
reported, not how strongly it scored. That remains open, and needs the engine to expose
its subscores.

### WP-41 · You tab density

**Depends on:** WP-40 · **Decision:** architecture.md **D16.4**.

Every fact rendered as two stacked halves split by a divider — content above, a
full-width "Use for AI replies" toggle row below — so six facts read as twelve blocks and
the same control label was printed six times.

**Steps:**
1. One card per fact, no internal divider (since WP-165, one row per fact on one box). Fact text, then a single line carrying
   metadata and both controls.
2. Per-row control label removed (D16.4); stated once under the section header as
   "Switch a fact off to stop the coach using it in replies", kept as the toggle's
   `accessibilityLabel`. `Edit` gains a field-naming label — six buttons labelled "Edit"
   were ambiguous under VoiceOver.
3. Corrected fields stop printing their provenance twice: the source line drops to the
   date alone when the "Your correction" badge is present. The pair had overflowed the
   row and truncated the date away (`User correction · S…`).
4. Source/date line moves to `Theme.mono` (D16.3 — it is a reading, not prose).
5. Section prose aligns flush with the section headers; it had been indented 16 pt inside
   `ThemedScreen`'s own 22 pt gutter.
6. The app's last `.red` (Erase chat history) becomes `Theme.accentDeep`. The palette has
   no red; the destructive signal survives where it matters, in the confirmation dialog's
   `role: .destructive`.

**Tests:** `YouTabUITests` unchanged and green, including its `.hitRegion` accessibility
audit — the compacted toggle keeps a 44 pt target with no visible label. Every pinned
identifier (`you.ai.*`, `you.edit.*`, `you.clinical.*`, `you.correction.*`, `you.row.*`)
survives.

---

### WP-42 · Name the readiness signals

**Depends on:** WP-40 · **Decision:** architecture.md **D16.5** (closes WP-40's
stated follow-up).

The hero said "based on 4 of 4 signals" and never named one. `SignalIndex` could only
show a count because `Readiness` publishes only `signalsUsed`, so its cells filled
left-to-right and asserted nothing about identity.

**Steps:**
1. **CoachKit, additively:** `ReadinessSignal` (hrv / restingHR / sleep / strain, in the
   engine's own weighting order) and `ReadinessEngine.contributingSignals(inputs:)`.
   `score(inputs:recentScores:)` is refactored to consume it, so "usable reading" has one
   definition. `Readiness`'s initialiser is untouched — none of its 12 call sites move.
2. `ReadinessDisplay.scored` carries the signal *set* instead of a count;
   `ReadinessInputsProvider.display(_:inputs:)` takes the inputs the score came from
   (`refreshReadiness` already has them in scope).
3. `SignalIndex` renders four named rows, filled or hollow per signal, with a VoiceOver
   value that names the reporting and the missing ones.
4. The caption stops repeating the count and explains an absent comparison instead:
   "No 30-day average yet" / "Comparison needs all four signals".

**Tests:** three CoachKit tests on `contributingSignals` (identity vs count; invalid
readings are missing, never a contributing zero; all four reportable — `allCases` is what
the hero iterates). `ReadinessInputsProvider.display` gains a partial-day case asserting
the *names*. New `partialHero` snapshot subject pins the two-hollow-row rendering across
the light/dark × XS/XL/AXXXL matrix.

---

### WP-43 · Readiness bars show magnitude, not presence

**Depends on:** WP-42 · **Decision:** architecture.md **D16.5** (closes WP-42's stated
follow-up).

WP-42 named the four signals but could only fill their bars by presence, because the
engine published which signals contributed and not how much. Four full bars beside a
total of 82 read as broken arithmetic — a bar promises magnitude.

**Steps:**
1. `ReadinessEngine.signalScores(inputs:)` publishes each contributing signal's 0...100
   subscore — the same scale as the total, which is their weighted mean.
   `contributingSignals(inputs:)` becomes its keys, and `score(inputs:recentScores:)`
   consumes the table, so all three read off one definition.
2. `weight(of:)` exposes the weight table already declared as constants.
3. `score`'s accumulation iterates `ReadinessSignal.allCases`, not dictionary order:
   floating-point addition is not associative, and an arbitrary order could move the
   rounded score by one.
4. `ReadinessDisplay.scored` carries `[ReadinessSignal: Double]`; `SignalIndex` draws each
   bar at `subscore / 100`, with a 2pt minimum so a near-zero reading stays distinct from
   an absent one. VoiceOver reads the numbers, which it cannot infer from bar length.

**Tests:** three CoachKit tests — the total *is* the weighted mean of the published
subscores (the exact coherence the bars promise); a partial day renormalises over what
reported rather than counting absences as zero; every subscore sits on 0...100. The
`display` test asserts the provider passes the engine's own table through rather than
re-deriving it. Snapshot fixtures carry subscores whose weighted mean is the score shown
beside them. All 198 CoachKit tests pass — the `score` refactor is behaviour-identical,
which the existing golden vectors prove.

---

### WP-44 · HRV on the Today panel

**Depends on:** WP-33, WP-43 · **Decision:** architecture.md **D16.6**.

HRV is the readiness hero's heaviest signal but had no row of its own on the panel.

**Steps:**
1. `TodayMetricKind.hrv`, in `defaultVisible` directly after `.heart` — same organ, and
   the hero's top signal. Reads `heartRateVariabilitySDNN` in milliseconds, the same
   quantity and unit `ReadinessInputsProvider` baselines against, so the row and the
   hero's HRV bar cannot describe different numbers. Already in
   `SyncPreferences.healthKitReadTypes`, so no authorization change.
2. Formats as whole milliseconds with a `ms` unit; speaks "milliseconds" (WP-37's rule
   that spoken units match displayed ones).
3. `hidesWhenUnavailable` + `availabilityWindowDays` (30) + the pure
   `TodayMetricKind.rows(visible:unavailable:)` filter; `TodayMetricsProvider
   .unavailableKinds(among:now:)` establishes absence, failing open (D16.6).
4. One-time migration: an order saved before HRV existed gains it after Heart, marked by
   `hrvOfferedKey` so a later deliberate hide is not undone on every launch — the two
   states are otherwise indistinguishable in storage.

**Tests:** formatting and spoken unit; the filter drops only hiding kinds (a quiet Steps
week must still show its empty state, not vanish); the migration inserts once, places
sensibly when Heart is hidden, never duplicates, and does not undo a hide. Two
pre-existing `TodayMetricPreferences` expectations updated for the new default set — a
genuine expectation change, five rows where there were four. Panel snapshot gains the HRV
row.

---

### WP-45 · Floating tab bar

**Depends on:** WP-40 · **Decision:** architecture.md **D16.7**.

The glass capsule sat in flow, so it only ever refracted the canvas (WP-40 follow-up 1).

**Steps:**
1. The shell (`HomeView`) owns the one `NavigationStack`; Coach, You, Data, Activities
   and Settings stop creating their own. Keyed on the selected tab so switching tabs pops
   pushed screens, as destroying a per-tab stack used to.
2. The bar is an overlay on the stack, so it floats over tab roots and pushed screens.
   Its measured height is published as the `tabBarClearance` environment value.
3. `ThemedScreen` reserves that height as bottom safe area (`.clearsTabBar()`); `TodayView`
   and `WipeFlowView` — under the bar but not `ThemedScreen`s — apply it directly. Today
   hides the navigation bar it now sits under.

**Tests:** `DashboardUITests.testFloatingTabBarOverPushedScreen` covers the bar staying
up on a pushed screen, that screen's last row scrolling above it, and a tab switch
popping the push. The existing UI suite covers tab roots: Coach's input and send (the
WP-40 failure, taps landing on the tab under the capsule) and bottom-of-list taps
(Activities link, tip-jar retry) all failed under the outer-inset build. Verified
visually on iPhone 18 Pro: rows pass under the glass at rest, and with the keyboard up
the bar rides on it with the focused field above.

---

### WP-46 · Concrete fields and the mockup's detailing

**Depends on:** WP-40, WP-43 · **Decision:** architecture.md **D16.8** (amends D16.1).

WP-40 held back the mockup's four colour fields until the engine could say which signal
each bar is; WP-43 made it able to. This lands them, plus the detailing the build had
dropped against the locked mockup.

**Steps:**
1. `Theme.Field` — rust, ochre, slate, sky — at contrast-tuned values (each ≥ 3:1
   against the `border` track in both modes; mockup hues kept, lightness adjusted).
2. `SignalIndex` colours each signal's bar by its field (mockup assignment).
3. Metric-row captions: uppercase, tracked, micro step; steps progress gains its track.
4. Activities: summary line (sessions · total time · days covered), date rules with a
   count, a duration field per row (length vs the longest listed session, colour by
   `ActivityFamily`), and badges for recorded distance, average heart rate and swim
   location — read from the `HKWorkout`'s own statistics and metadata. A standalone
   Fitbit session now keeps its own distance.
5. `ThemedBadge` becomes the mockup's square mono badge; content-layer panels, callouts
   and tiles drop the Yacht club 4 pt radius (D16: square corners). Filled buttons and
   chat bubbles are control-layer and unchanged. The mockup's filter button is not built.

**Tests:** activity badges list only recorded readings, in order; a linked supplement's
distance never becomes the workout's own badge; a standalone Fitbit session keeps its
distance; distance and total-duration formatting; the summary's inclusive day span;
duration fractions vs the longest; every Fitbit wire key maps to its family through the
real decode path; families and signals each get a distinct field. New Activities snapshot
matrix; Today and onboarding references re-recorded and inspected.

---

### WP-47 · CloudKit schema as code

**Depends on:** the iCloud sync feature (PR #33) · **Decision:** architecture.md **D17**.

TestFlight's iCloud sync failed on every save — `Cannot create new type SyncSettings in
production schema` — because no schema had ever been deployed to the container's
Production environment.

**Steps:**
1. `CloudKit/schema.ckdb`: the three record types (plus CloudKit's built-in `Users`),
   field types taken from the builders, `CoachTurn.recordName` Queryable.
2. `CloudKit/README.md`: management token, validate / import into Development, export and
   diff, deploy to Production in Console (a person's click), drift check.
3. `CloudSyncCopy`: the one definition of user-facing sync errors; CloudKit's raw
   descriptions go to the unified log instead of the status line.
4. **Human steps:** create the management token; after the import, deploy the schema to
   Production; confirm "Synced" on a TestFlight build.

**Tests:** built records match the schema field-for-field and type-for-type; the schema
matches the privacy allowlists; `CoachTurn.recordName` is Queryable; CloudKit codes
classify into account / retry / rejected; surfaced failures end with the data-safe line.

---

### WP-48 · Silkscreen labels spoken as written

**Depends on:** WP-46 · **Decision:** architecture.md **D16.3**.

WP-46 introduced `SilkscreenText` but left the older uppercase labels as they were.

**Steps:**
1. The "Readiness" kicker, `ThemedSectionHeader`, `ThemedCallout` titles, and the
   hard-coded "TODAY", "MORE METRICS", "COACH" and "COULDN'T CONTINUE" labels move to
   `SilkscreenText`. They look the same and are now spoken in sentence case.
2. A CI launch-guard step rejects `.textCase(.uppercase)`, `Text(….uppercased())` and
   all-caps `Text("…")` literals in app sources.

**Tests:** snapshots unchanged (identical glyphs). The guard was run locally on the clean
tree and against three planted violations, one per form, each caught.

---

### WP-49 · iCloud sync timing

**Depends on:** WP-47 · **Decision:** architecture.md **D17** ("When it syncs").

A change reached iCloud only at the next foreground activation 15+ minutes after the last
sync, or on Sync Now, so an edit made on one phone didn't show on another.

**Steps:**
1. `CloudSyncEngine.requestSync()`: debounced (5 s, injected sleeper), coalescing; a
   request during a sync queues one more; `flushPendingSync()` runs a waiting sync now.
2. `CloudSyncChangeMonitor`: observes `UserDefaults.didChangeNotification` and
   `ModelContext.didSave` (filtered to `ChatTurn` first); the engine requests a sync only
   when a fingerprint of the synced fields differs from what the last sync saw.
3. The app flushes on entering the background under a background-task assertion, and the
   foreground gate drops from 15 minutes to 1 (it guards only the iCloud sync).
4. Not under `-UITest*`, same as launch sync.

**Tests:** a burst of requests syncs once; a flush syncs now and only once; unrelated
defaults writes don't request, a real toggle does; a save without a new turn doesn't,
a new turn does; a change during a sync queues a follow-up; a quiesced engine ignores
changes; only `ChatTurn` saves wake the engine; the foreground gate is a minute.

---

### WP-50 · Onboarding runs once

**Depends on:** WP-10 (root router), the wipe flow (WP-35).

Every cold launch went back through onboarding. `RootView` decided from the launch route
alone (`.default` always started at Welcome), and finishing only flipped in-memory
`@State`. `WipeCoordinator` already expected an "onboarding flag" to reset; none existed.

**Steps:**
1. `OnboardingCompletion`: one `UserDefaults` key in the app's standard domain, which
   "Disconnect & wipe" removes whole, so a wipe (and only a wipe) brings onboarding back.
2. `OnboardingCompletion.startsInApp(route:completion:)`: pure launch decision. Tab routes
   start in the app; a `nil` completion (every `-UITest*` launch) leaves the route alone
   to decide, so a flag from one UI test run can't skip another's onboarding; only the
   `.default` route honours the flag.
3. `RootView` marks completion in the flow's single exit, before showing the app.

**Tests:** the launch-decision table (normal route before/after completion, persistence
off, explicit onboarding route, tab routes) and a domain removal clearing the flag.
End-to-end on the simulator with persistence forced on: finish onboarding, cold-launch
with no arguments, land on Today; with the save line removed, the same launch shows
Welcome.

---

### WP-51 · Real Google Health API wire format

**Depends on:** P-1.3 (real OAuth client), WP-05, WP-07, WP-12.

The first real sync (TestFlight, 2026-09-27) returned `server(status: 404)` for every
type: the client was built on assumed shapes (POST + JSON body; flat `dataPointId` /
`startTime` / `value{}` points) that the shipped v4 API doesn't use.

**Steps:**
1. `GoogleDataTypeSchema`: one row per readable type from the published reference --
   union key, time shape (and so filter field), reconcile vs list, value paths with unit
   scaling into TypeMapper's names. Roll-up-only / non-time-series types throw
   `.notAvailableFromGoogle`.
2. Requests: `GET … /dataPoints:reconcile` (or list) with an AIP-160 `filter`, page size
   (25 for sessions), `pageToken`; civil times in the wearer's zone.
3. Decoding: `dataPoints[]` of typed union objects; stable IDs (API name, else type +
   interval + discriminator); named decode failures (field names, never values).
4. Sessions: sleep `stages[{type}]` (stage-less sessions become one asleep sample);
   exercise `exerciseType` / `metricsSummary`, 180+ enum values bucketed once in
   `TypeMapper.workoutActivityType`, which the app's activity families reuse.
5. Fixtures rewritten to the real shape; `base-knowledge.md` gains a verified wire-format
   section.

**Tests:** per-fixture decode to TypeMapper's names and units; filter per time shape
(UTC and civil); GET with no body, path, `:reconcile` vs list, page sizes; unreadable
types fail without a network call; every synced type has a row; stable, distinct IDs;
listed points keep their source; named failures; sleep stage map and stage-less
sessions; exercise buckets over real enum values; app families via the decode path.

---

---

## App Store readiness (WP-91 – WP-96)

From the App Store readiness review (2026-12-12, reviews/app-store-readiness-review.md --
working notes). Landed as one native GitHub stack, bottom first:

- **WP-91 — Coach chats stay off iCloud (F1, blocker, Guideline 5.1.3(ii)).** Assistant
  replies quote Apple Health values, so `CoachTurn` records no longer sync; every sync and
  the wipe delete any earlier builds uploaded (IDs only). Settings and insight preferences
  still sync.
- **WP-92 — Privacy manifest, policy link, Health strings (F2 blocker, F4 high, F8 low).**
  `PrivacyInfo.xcprivacy` (no tracking; UserDefaults `CA92.1`; collected types matching
  App Store Connect), a CI guard tying required-reason APIs to the manifest, the privacy
  policy (healthloom.app/privacy/) linked from Settings, onboarding and the Claude consent
  sheet, and Health usage strings that name what is written and read.
- **WP-93 — Honest AI consent; coach without Apple Intelligence (F3 high, F5 medium).**
  Consent copy built from the data the coach's tools actually send, versioned so a changed
  wording re-asks; the Apple Intelligence gate applies only to the on-device tier.
- **WP-94 — Nothing unshipped on screen (F6 medium, F10 low).** Only live AI tiers; the
  Apple cloud toggle hidden until PCC is live; the deletion footnote corrected; the tip
  jar hidden when no products load.
- **WP-95 — HRV as RMSSD (F7).** Fitbit's RMSSD goes to iOS 27's
  `HKQuantityTypeIdentifierHeartRateVariabilityRMSSD` (owner chose RMSSD only); readers
  take RMSSD for Fitbit nights and SDNN for Apple Watch nights; a one-time repair deletes
  HealthLoom's own SDNN samples (RMSSD- and SDNN-tagged alike) and restarts HRV history.
- **WP-96 — Lows and nits (F9, F11, N1–N4).** Background modes match use; portrait only;
  icon-picker stale-name fix; version 1.0.0.

## iPhone Duo and Apple Watch (WP-147 – WP-180) — draft plan

WP-146 is this plan. Two additions, the Duo first (owner, 2026-12-20). The owner has no
Duo, so every Duo check runs in Simulator, driven by the agent. Watch work is checked in
Simulator first, then on the owner's watch. The watch track started first after all
(owner, 2026-12-21). Items marked *(proposal)* go
beyond what the owner asked for and wait on the owner.

### Ground truth (checked 2026-12-20)

- **Toolchain.** Xcode 27.2 lists an `iPhone Duo` device type (`iPhone19,4`, minimum
  runtime iOS 27.1), but neither installed runtime supports it: iOS 27.0 (24A434, CI's
  pinned simulator) and iOS 27.2 (24B8117) both reject it ("Incompatible device"), so the
  Duo needs a download here, and on the shared Mac mini runner later (coordinated with
  the gh-runners session: one VM image for every repo). The watchOS 27.2 runtime (24S118)
  is installed here since WP-155; the runner doesn't need it.
- **Apple's Duo guidance** ([Preparing your app for iPhone Duo][duo-doc], [HIG: Designing
  for iPhone Duo][duo-hig], [Tech Talk 111461][duo-tt]):
  - Outer display: compact width (portrait regular height, landscape compact height).
    Inner display: regular width and height. Lay out by size class and available space —
    never by idiom, orientation or screen size.
  - Orientation on the inner display — *to confirm in WP-147*: the Tech Talk says both
    that the inner display "doesn't honor your supported interface orientations" and
    that the Duo "respects your supported interface orientations, but your app will scale
    on the inner display". HealthLoom is portrait-only (WP-96), so which one happens
    decides whether it gets new shapes or a scaled phone layout — and so how much
    WP-150 – WP-153 must do.
  - Standard containers adapt by themselves: `NavigationSplitView` tiles on the inner
    display and collapses to a stack when closed; `TabView` adapts to every pose and can
    become a sidebar (`.defaultTabBarPlacement(.sidebar)`); sheets centre on the inner
    display; bars can go vertical. **Custom bars don't adapt**: they need
    `toolbarVerticalEdge` and the reserved-region API (`GeometryProxy.reservedRegions`;
    its minimum iOS version is *to confirm*) to keep clear of the cameras and, when
    partially folded, the folding region.
  - Avoid big rearrangements as people fold; keep state and control positions the same
    across poses; use an even number of grid columns so the fold falls between items.
  - Full edge-to-edge on the Duo needs the iOS 27.1 SDK (Xcode 27.1+; we're on 27.2).
    Poses are switched with the controls in Xcode's Device Hub (open, close, fold,
    rotate).
- **HealthLoom today** works against all of that: the tab bar (`HomeTabBar`, D16.7), the
  screen headers (`ThemedHeader`) and the coach's input (WP-141/144) are custom; the
  shell owns the only `NavigationStack`, keyed on the tab, and every tab root sits inside
  it; no size-class reads anywhere; no split views; snapshots only at iPhone widths.
  Deployment target iOS 27.0, so any newer API sits behind availability checks.

### Track A — iPhone Duo

#### WP-147 · Duo toolchain and pose audit
1. Install an iOS runtime that supports the Duo (owner's go-ahead), locally first; the
   runner image bump goes through the gh-runners session.
2. Run the app unchanged in every pose — closed, open, partially folded (book, tent,
   laptop), rotated — and screenshot every tab, pushed screen and sheet.
3. Record which orientation behaviour the inner display shows a portrait-only app (new
   shapes or scaled), since the rest of Track A depends on it.
4. Deliverable: an audit page of the screenshots with what breaks, ranked. No code.

#### WP-148 · Decide the shell (architecture D18)
The one real fork, covering the tab bar *and* the navigation container — a
`NavigationSplitView` can't sit inside the shell's single `NavigationStack` (*to
confirm*), so split
views (WP-151) need each tab to own its container, and `tabBarClearance` a new way down.
Prototype both and decide from screenshots in every pose:
- **(a) Keep the glass capsule**, made pose-aware: bottom on the outer display, a side
  rail or sidebar on the inner display, clear of reserved regions; `tabBarClearance`
  becomes an edge plus a length.
- **(b) System `TabView`**, restyled to the palette: sidebar on the inner display and
  every pose handled by the system. Costs: part of D16's design-locked capsule, and the
  `tabbar.*` accessibility identifiers the UI tests rely on (the reason the bar is custom,
  `HomeView`) re-plumbed.

#### WP-149 · Layout foundation
A width tier from `horizontalSizeClass` in the environment; `ThemedScreen` gains a
readable maximum width and a two-column helper; an even-column grid; one reserved-region
helper for the custom bars that remain. Snapshot suites add an inner-display config
(regular × regular) — rendered at a frame, so it runs on the pinned iOS 27.0 too.

#### WP-150 · Today on the inner display
Readiness dial and its bars beside the metric list; metrics in an even-column grid; the
coach panel alongside rather than below. The closed layout stays as it is.

#### WP-151 · Data and Activities as split views
**Depends on:** WP-148's navigation container. `NavigationSplitView`: the list and the
selected detail side by side when open, collapsing to today's push navigation when closed.

#### WP-152 · Coach on the inner display
The transcript with "What did the coach see?" as a second column instead of an expander;
the floating input (WP-144) sized to the transcript column, clear of the fold.

#### WP-153 · You and Settings
Two-column forms where the rows allow it; the consent and key sheets (WP-143) centred.

#### WP-154 · Fold continuity and Duo tests
State kept across fold and unfold (selected tab, scroll positions, the coach draft, open
sheets); nothing in the folding region when partially open; UI tests on the Duo simulator
per pose, and a Duo destination in CI once the runner has the runtime.

### Track B — Apple Watch companion

**Sports (owner):** running, strength training, swimming; kite and foil surfing
(2026-12-24).

**What each workout screen shows (owner, 2026-12-20):**
- *Running:* time, distance, pace and cadence, with pace and cadence shown against goals
  the coach set.
- *Strength training:* time and heart rate, and sets and exercises counted up with one
  tap each (the owner's words were "reps and sets"; see WP-158).
- *Swimming (indoor pool):* time, laps, average pace per 100 m, and the predicted time
  to a set distance at the current average.
- *Kite and foil surfing (2026-12-24):* time, distance and speed from GPS, heart rate and
  calories.

#### WP-155 · Watch target, build policy and data path (architecture D19)
*Built first, ahead of Track A (owner, 2026-12-21). Outcome in `progress.md`.*
- Toolchain: the watchOS runtime here, to run the app. Building needs only the SDK, so
  the runner image is unchanged.
- A watchOS target in `project.yml` under the full build policy (AGENTS.md §1):
  warnings-as-errors flags on the target, a CI lane through `no-compiler-warnings.sh`,
  `Makefile`, `project.yml` and `ci.yml` kept in step, and the regenerated
  `HealthLoom.xcodeproj` committed (§4.5).
- Shared code: the iPhone app's packages declare only iOS and macOS, so each one the watch
  uses gains a `.watchOS` platform. Its logic is a new package, `WorkoutCore`, tested on
  macOS like the rest.
- Source of truth is HealthKit: a workout recorded with `HKLiveWorkoutBuilder` lands in
  Apple Health, where HealthLoom already counts Apple Watch workouts as winning the
  session (D13, WP-55; the watch app's workouts carry no import ID, so they classify as
  Apple Watch) — no second store. WatchConnectivity carries what HealthKit can't: the
  coach's goals for a run (WP-156), and today's readiness if WP-160 is kept.
- Privacy manifest and Health usage strings for the watch.

#### WP-156 · The coach sets goals and reads them back (CoachKit)
*Running goals are built (2026-12-22) and the strength read-back with WP-158 (2026-12-23); see `progress.md`.*
What WP-157 and WP-158 need from the coach, which it can't do today — WP-77 reads a
workout's figures and series, never its metadata or events:
- A structured goal for a run (pace and cadence) generated on iPhone, carried by the
  serving tier like every other call, with the prompt framing single-sourced (AGENTS.md
  §2: tier forwarding, prompt-injection framing). The goal's shape — a range, a target,
  what it's built from — is *(proposal)* until the owner settles open question 4.
- One cadence definition and unit for the goal, the live reading and the coach's own
  figure: the coach reports running cadence as the run's average steps per minute
  (`CoachWorkoutText`), so the live reading converts to that.
- Readers for what the watch saves with a workout — the run's goals, and strength
  exercises and sets — in `CoachWorkoutText`, with the tool-set ID bumped.

#### WP-157 · Running against the coach's goals
**Depends on:** WP-155, WP-156.
- Built in two steps (owner, 2026-12-22): the thirteen-figure screen first, with no
  goals; the goals join pace and cadence once WP-156 exists.
- Live time, distance and pace from the workout builder; cadence from Core Motion on the
  watch (confirmed: `CMPedometer` reports a current cadence, and HealthKit has no running
  cadence type).
- The owner chose thirteen figures: also heart rate with its zone, average heart rate,
  average pace, this split, the last split, energy, climb, stride and power.
- Pace and cadence each show where they sit against the coach's goal; the goals are kept
  with the finished workout for the coach to read back (WP-156).
- Without goals (none set, or the phone unreachable) the screen still shows every figure.

#### WP-158 · Strength with one-tap sets and exercises
**Depends on:** WP-155, WP-156.
- Time and live heart rate; a sets counter and an exercise counter, each one large tap
  to add one. The owner counts reps in their head, taps after each set, and taps the
  other counter to move from bench press to squats, which starts the sets at zero
  (2026-12-24). Holding either takes one back (instead of the Digital Crown, which turns
  by itself against a wrist wrap or a kettlebell).
- A timer runs from the last set (proposed to the owner with the density table).
- The counts are saved as metadata on the workout (confirmed: HealthKit has no field for
  them), for the iPhone app and the coach to read.

#### WP-159 · Indoor swimming with a predicted finish
*Built (2026-12-23, `progress.md`).*
**Depends on:** WP-155.
- Before the start: pool length and an optional target distance, both remembered. The
  configuration takes the lap length (`HKWorkoutConfiguration.lapLength`).
- Live: time, laps (the workout's lap events), average pace per 100 m or yd, and the
  predicted time to the target: elapsed time plus the remaining distance at the current
  average pace — a pure function, tested on its own. Around them: distance to go and swum,
  last lap, heart rate, strokes per lap, average heart rate and energy.
- Water Lock from the start (`WKInterfaceDevice.enableWaterLock()`).

#### WP-160 · Readiness on the wrist *(proposal)*
Today's readiness as a complication or Smart Stack widget, and a short coach note after a
workout. Not asked for; listed so the owner can keep or cut it.

#### WP-161 · A run's route
**Depends on:** WP-157. Asked for by the owner (2026-12-22): "record the route from gps
during runs".
- GPS fixes during a run, saved to Apple Health as the workout's route; the iPhone app
  already shows one on the activity's map (WP-73).

#### WP-162 · Buttons shaped as the watch case is
Asked for by the owner (2026-12-23): "round up the corners on all buttons - apply the same
rounding that apple does on their products so that it matches the rounding on the watch
case". Watch app only; the iPhone followed in WP-163.

#### WP-163 · Rounded boxes and buttons on the iPhone
The owner chose rounded buttons and panels from three options (2026-12-23), and asked to
"make sure to also round the bottom of the boxes": a panel longer than its sheet closes
with its own corners above the buttons. Changes D16, whose content layer was square.

#### WP-164 · Kite and foil surfing
**Depends on:** WP-161. Asked for by the owner (2026-12-24): "the mode should display time,
distance and speed (from gps track), heart rate and calories".
- A surfing-sports workout with its route. HealthKit has no distance for it, so distance and
  speed are worked out on the watch (`GPSTrack`) and saved as metadata.
- Time and distance are the prominent figures, and speed is in the unit that goes with the
  distance setting (owner, 2026-12-24).
- Also shown, for density: top speed, average speed, average heart rate.

#### WP-165 · The coach's facts on one box
iPhone. Reported by the owner (2026-12-24) after WP-163 reached TestFlight: on the You tab
every fact had rounded corners of its own. They are rows of one panel now.

#### WP-166 · File a bug, request a feature
iPhone. Asked for by the owner (2026-12-24): two buttons in Settings, "each directing to the
github issue creation flow", with the type already set. Each opens an issue form in
`.github/ISSUE_TEMPLATE` that adds its own label.

#### WP-167 · Save or discard on the watch
Asked for by the owner (2026-12-26): "discard one on the watch after the workout is finished
(save or discard)", then "larger buttons in two rows: save first, discard second".

#### WP-168 · Remove a workout on the iPhone
Asked for by the owner (2026-12-26): "an option to remove a workout from healthloom". Also:
Disconnect & wipe must take the routes with it. Only workouts HealthLoom saved: "hiding and
unhiding workouts is not necessary".

#### WP-169 · Permissions asked once, at first launch
Asked for by the owner (2026-12-26): "make sure the app asks for needed permission on first
launch and that those are sticky so we don't run into the same issues as in the past where the
app was asking for permission repeatedly".

#### WP-170 · The route in the graphs' line
Asked for by the owner (2026-12-27) after a kite session: "draw the trace on the map using the
same narrower line as is used in the graphs".

#### WP-171 · A privacy manifest Apple can read
App Store Connect rejected build 97 for external testers (ITMS-91056). Asked for by the owner
(2026-12-27).

#### WP-172 · A README for newcomers
Asked for by the owner (2026-12-27): shorter, for anyone new to HealthLoom, progress referenced
instead of listed, and a checklist of what's supported and what's planned.

#### WP-173 · What the bars in Activities mean
Asked for by the owner (2026-12-27): "explain what the progress bars mean on the activities and
maybe add some explanation in the app (can be hidden by a (?) or something else)".

#### WP-174 · Kite jumps
**Depends on:** WP-164. Asked for by the owner (2026-12-27): "calculate number of jumps and their
details (height, distance, time in the air)", worked out from sessions they recorded.
- Decided "based on several data points", with nothing under 2 m counted (owner, 2026-12-30).
- The kite screen shows the last and the highest jump in place of the average speed and heart
  rate (owner, 2026-12-30). The iPhone lists every jump.

#### WP-175 · Pause with the watch's buttons
Asked for by the owner (2026-12-30): "let simultaneous press of the two buttons on the watch
pause/unpause the activity". For every sport.

#### WP-176 – WP-183 · Before Google's security assessment
Google asks for an ADA CASA AL1 assessment by 2027-03-30. The owner asked for an audit of the
whole code base first (2026-12-31), then: "exclude backups and start on all the fixes".
- *WP-176:* a fact turned off for AI stays off when its data goes away for a while. And one
  switch for all AI features (owner, 2026-12-31): "right now the on-device one is always on".
- *WP-177:* the coach starts a new conversation when something is taken from it; the consent
  text names everything that is sent.
- *WP-178:* signing out of Google is complete, also offline and after deleting the app.
- *WP-179:* no health data in network caches or backups, and a wipe that leaves nothing.
- *WP-180:* no test switches in a release, no unused Gemini code, and a dependency scan.
- *WP-181:* the gaps an independent review found in these: lists still in backups, sign-outs that
  could be forgotten, connections without a known account.
- *WP-182:* the coach never gets ECG or irregular rhythm data, and its consent text doesn't name it.
- *WP-183:* a second review's list: what a workout tells the coach, goals only by the user's tap,
  outside names as data, a wipe that tries every file, lock-screen details per iPhone.

#### WP-184 – WP-189 · Faster sync, import and tabs
A review of the whole code for speed and reuse (2026-12-31) found no slow algorithm; the owner
chose its first four points.
- *WP-184:* Google's timestamps are read a thousand times faster, to the same bit.
- *WP-185:* indexes for the in-app samples.
- *WP-186:* the history import takes dense data in five-day steps.
- *WP-187:* Today reads its figures side by side; the Data tab refreshes at most every ten
  seconds while a sync lands data.
- *WP-188:* the export is written in pieces, so that it works with years of history; the delete
  screen says that it deletes the watch app's workouts (owner, 2026-12-31).
- *WP-189:* the coach's read of the in-app samples leaves the main thread, as it was meant to
  (owner, 2026-12-31).

#### WP-190 · A wipe that shows its work and can be stopped
The owner's wipe (2027-01-01) said "Working…" for over 15 minutes and had to be killed. It deletes
Apple Health data in batches, with progress and a stop, and asks for imported data and for watch
recordings separately, both off.

### Open questions (decide before the affected WP)
1. D18: glass capsule kept and made pose-aware, or system `TabView`? (WP-148)
2. Runtimes: when to install, and when to bump the runner image. (WP-147, WP-155)
3. ~~Which watch models?~~ **Decided:** the owner wears an Ultra 2 (49 mm), so that size
   is checked first. The minimum is watchOS 27, matching the iPhone app. (WP-155)
4. ~~Running goals.~~ **Built as proposed to the owner:** ranges for pace and cadence, set or
   cleared only by asking the coach; off target only the display changes. Open: a haptic,
   and goals from the morning insight. (WP-156, WP-157)
5. ~~Swimming: who sets the target?~~ **Built:** the wearer, before the swim, and it is
   optional. Open: the coach setting it like the running goals. (WP-159)
6. The *(proposal)* item WP-160.

[duo-doc]: https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo
[duo-hig]: https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo
[duo-tt]: https://developer.apple.com/videos/play/tech-talks/111461/

## Sequencing summary

```
P-1 Human prereqs (OAuth verification + PCC entitlement = long poles) ... day one
P0  WP-01..10  auth + 4-type slice ................... proves the pipe
P1  WP-11..18  full mapping, backfill, background ..... complete data
P2  WP-19..26  on-device coach + transparency ......... private AI
P3  WP-27..32  PCC/Claude/Gemini tiers, consent, evals  model choice
P4  WP-33..39  Yacht club UI, insights, wipe, launch .. polish
P5  WP-40      Concrete Glass design system ........... Bill x Liquid Glass
P5  WP-41      You tab density ......................... one row per fact
P5  WP-42      Name the readiness signals ............. count -> nouns
P5  WP-43      Readiness bars show magnitude ........... presence -> subscore
P5  WP-44      HRV on the Today panel .................. hidden when absent
P5  WP-45      Floating tab bar ........................ content always clears it
P5  WP-46      Concrete fields + mockup detailing ...... colour per signal and activity
P5  WP-47      CloudKit schema as code ................. Production schema deployed
P5  WP-48      Silkscreen labels spoken as written ..... CI-guarded
P5  WP-49      iCloud sync timing ...................... changes sync in seconds
P5  WP-50      Onboarding runs once .................... until a wipe
P5  WP-51      Real Google Health API wire format ...... first real sync returned 404
P5  WP-52..   Real-device fixes and polish (progress.md):
      WP-52   First real sync finishes
      WP-53   Sync Now stays visible
      WP-54   Header buttons stay put while syncing
      WP-55   Apple Health workouts win the session
      WP-56   Data rows show a 7-day trend
      WP-57   Hotfix: launch crash in build 21
      WP-58   Sync integrity
      WP-59   Readiness, Data tab, iCloud review fixes
      WP-60   Sleep source preference
      WP-61   About you: goals, injuries, preferences
      WP-62   Fitbit HRV into Apple Health
      WP-63   Faster sync: types in parallel
      WP-64   HRV zero-SDNN fallthrough
      WP-65   Nightly HRV, 8 pm-6 am local
      WP-66   One style for either/or settings
      WP-67   Bounded LocalSample queries
      WP-68   Batched in-app sample upserts
      WP-69   Tab-switch render loop
      WP-70   Knowledge refresh off the main actor
      WP-71   Sync resilience
      WP-72   Today HRV row
      WP-73   Activity detail
      WP-74   Review fixes (last 10 commits)
      WP-75   Fold duplicate Google sessions
      WP-76   One name per source
      WP-77   Coach reads each workout in full
      WP-78   Typing indicator in coach chat
      WP-79   Units chosen per measurement
      WP-80   Data tab says its values are averages
      WP-81   Data tab opens on last known numbers
      WP-82   24 h lookback for heart rate
      WP-83   Xcode 27 everywhere, warnings log-checked
      WP-85   Claude tier live (BYO key, package 0.2.3)
      WP-91   Coach chats stay off iCloud
      WP-92   Privacy manifest, policy link, Health strings
      WP-93   Honest AI consent; coach without Apple Intelligence
      WP-94   Nothing unshipped on screen
      WP-95   HRV as RMSSD
      WP-96   App Store lows and nits
P6  WP-146       Plan: iPhone Duo + Apple Watch ...... draft, open questions
P6  WP-147..154  iPhone Duo ......................... size classes, poses, fold
P7  WP-155..164  Apple Watch companion .............. running, strength, swimming, kiting
```

Day-one priorities: **Google OAuth verification** (P-1.4), the **PCC entitlement
application** (P-1.5), and the **TypeMapper golden test suite** (WP-07/11) — the first
two gate launch, the third guards correctness for everything downstream.
