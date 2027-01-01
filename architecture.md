# Architecture — HealthLoom

iOS app that syncs Fitbit / Fitbit Air / Pixel Watch data from the **Google Health API**
into **Apple HealthKit**, and layers a user-controlled **AI coach** on top, built
entirely on the iOS 27 Foundation Models framework: the on-device Apple model by
default, Apple's **Private Cloud Compute** server model as the free bigger-model tier,
and Claude as an opt-in bring-your-own-key provider — every tier behind the
framework's `LanguageModel` protocol (D9, D14).

**Target user & wear pattern:** the core user wears a **Fitbit (Air) 24/7** for baseline
data (sleep, overnight HRV/SpO₂, resting HR, all-day steps) and puts on an **Apple Watch
for dedicated activities** (running, swimming, cycling, …). Apple Watch records natively
into HealthKit with higher fidelity — explicit start/stop, GPS, dense HR. HealthLoom's job
is therefore twofold: import the Fitbit 24/7 baseline into Apple Health, and **consolidate
overlapping activity data with Apple Watch as the priority source** (see D13).

Companion docs:
- [google-health-healthkit-base-knowledge.md](google-health-healthkit-base-knowledge.md) — API facts and the type-mapping table (source of truth for data types).
- [implementation-plan.md](implementation-plan.md) — phased work packages implementing this architecture.
- [test-plan.md](test-plan.md) — unit/integration/UI/manual testing strategy.
- [Design/healthloom-final-yachtclub.html](Design/healthloom-final-yachtclub.html), [Design/HealthLoomTodayView-YachtClub.swift](Design/HealthLoomTodayView-YachtClub.swift) — final "Today" screen design (Yacht club palette).

**Naming:** the product, app target, and module prefix are all **HealthLoom**
(`HealthLoom` target, `healthloom.*` metadata keys, `com.healthloom.*` legacy identifiers; bundle ID itself is `app.healthloom`).

---

## 1. System context

```
┌─────────────┐  BLE   ┌───────────────────┐  ~15 min   ┌───────────────────────┐
│ Fitbit Air  │ ─────▶ │ Google Health app │ ─────────▶ │ Google Health API     │
│ Pixel Watch │        │ (user's phone)    │    sync    │ health.googleapis…/v4 │
└─────────────┘        └───────────────────┘            └───────────┬───────────┘
                                                                    │ OAuth 2.0 + PKCE, reconcile reads
                                                                    ▼
                                                    ┌───────────────────────────────┐
                                                    │ HealthLoom (this app)         │
                                                    │ SyncEngine → TypeMapper       │
                                                    │ → ConflictResolver            │
                                                    │ → HealthKitWriter             │
                                                    └──┬──────────────────┬─────────┘
                                                       ▼                  ▼
                   Apple Watch ── native recording ──▶ Apple HealthKit    AI Coach
                   (workouts: GPS, dense HR)           (writable types)   (profile-only context)
```

Consequences of the upstream design:
- **Data is not real-time.** Devices sync through the Google Health app roughly every
  15 minutes while that app is open. The UI must show *data freshness* ("synced 9m ago"),
  never imply live streaming.
- **Late-arriving data is normal.** A watch can sync hours-old samples at any time, so a
  pure high-water-mark cursor loses data (see D3).
- **We never own the data.** Google is the source of truth for device data; HealthKit is
  the user-facing destination; the app keeps almost nothing itself (see D2).
- **HealthKit already contains a second recorder.** Apple Watch writes workouts and
  samples into HealthKit independently of us. Because the user wears the Fitbit during
  watch-recorded activities too, naive import double-counts; conflict resolution (D13)
  is a first-class pipeline stage, not an afterthought.

## 2. Module map

Local Swift packages, dependency-ordered (each depends only on packages above it):

| Package | Responsibility | Key types |
|---|---|---|
| `CoreModel` | SwiftData models + shared value types. No I/O. | `SyncState`, `LocalSample`, `KnowledgeProfile`, `DerivedInsight`, `PromptVersion`, `ChatTurn`, `ContextSnapshot`, `GoogleDataType`, `HealthContext` |
| `Secrets` | Keychain wrapper. | `actor KeychainStore` |
| `GoogleHealthClient` | OAuth (PKCE) + typed REST client for `health.googleapis.com/v4/`. | `actor GoogleAuthManager`, `GoogleHealthClient`, `GoogleDataPoint` |
| `SyncKit` | Pull → map → resolve conflicts → write pipeline + scheduling. | `TypeMapper`, `WatchCoverageIndex`, `ConflictResolver`, `HealthKitWriter`, `actor SyncEngine`, `BackfillCoordinator`, `SyncScheduler` |
| `CoachKit` | Model catalog over the `LanguageModel` protocol, prompt/knowledge/context layers, readiness. | `ModelCatalog`, `CoachSessionFactory`, `PromptManager`, `KnowledgeStore`, `ContextAssembler`, `ReadinessEngine`, `CoachOrchestrator` |
| `WorkoutCore` | The watch app's workout logic: sports, phases, clock, splits, climb, goals against live figures, sets and exercises, pool swims, distance and speed from GPS, formatting (D19). No HealthKit; depends on `CoreModel` for units. | `WorkoutModel`, `WorkoutRecorder`, `WorkoutClock` |
| Watch app target `HealthLoomWatch` | The Apple Watch companion's screens, its HealthKit recorder, route recorder and motion sensors (D19). Embedded in `HealthLoom`. | `WorkoutRootView`, `HealthKitWorkoutRecorder`, `RouteRecorder`, `MotionSensors`, `JumpSensor`, `PhoneLink` |
| App target `HealthLoom` | SwiftUI screens, app lifecycle, DI wiring, BGTask registration. | `TodayView`, `ActivitiesView`, `CoachView`, `YouView`, `SettingsView`, onboarding |

Rules:
- Packages never import each other sideways (`SyncKit` doesn't know `CoachKit` exists).
- Only the app target imports SwiftUI screens together; packages expose plain APIs.
- `CoachKit` reads health data **only** through `KnowledgeStore` (HealthKit queries +
  `LocalSample`), never through `GoogleHealthClient`.

## 3. Concurrency model (Swift 6.4)

- App target: Approachable Concurrency + default `@MainActor` isolation (unchanged
  defaults in Xcode 27). Views and view models are main-actor by default.
- Packages opt in via `Package.swift` (`.defaultIsolation(MainActor.self)` etc. — packages
  don't inherit app settings).
- Off-main work is explicit: `actor SyncEngine`, `actor GoogleAuthManager`,
  `actor KeychainStore`; networking and HealthKit batch writes are `@concurrent` /
  actor-isolated.
- `SyncEngine` serializes per-data-type sync so foreground + background triggers can't
  interleave; a `Set<GoogleDataType>` of in-flight types drops duplicate requests.
- Strict Concurrency = Complete everywhere; warnings are fixed, not suppressed.
- Swift 6.4 adoptions (targeted, not decorative): `async` calls in `defer` (SE-0493) for
  actor cleanup paths that previously needed detached tasks;
  `withTaskCancellationShield` around `SyncState`/`backfillCursor` checkpoint persistence
  in BGTask expiration paths (a cancelled budget must never tear a checkpoint);
  `@available(anyAppleOS 27, *)` instead of five-platform availability lists; `@diagnose`
  to scope deliberate deprecated-API call sites during SDK migrations instead of blanket
  warning suppression (warnings-as-errors stays on).

## 4. Key design decisions

**D1 — Google `reconcile` is the only read path for device data.**
It merges/de-dupes across sources (Pixel Watch + Fitbit Air) server-side. Using `list`
would force client-side cross-device dedupe. `dailyRollup` is used additionally for
daily-summary types because it stitches days correctly across DST/time-zone travel.

**D2 — No local mirror of HealthKit-writable data.**
Writable types flow Google → HealthKit directly; the app persists only bookkeeping
(`SyncState`) — not sample values. `LocalSample` exists **only** for types HealthKit can't
accept (ECG, Active Zone Minutes, Irregular Rhythm Notifications). HRV was an exception until
WP-62: Fitbit measures RMSSD and Apple Health's one HRV type was SDNN, so it stayed in-app.
WP-62 then wrote it to the SDNN type, tagged; WP-95 moved it to iOS 27's RMSSD type (RMSSD
only), so Apple Health never files one statistic under the other's name. Readers take both
types and keep each night to one device and one statistic (`NightlyHRV`). This keeps the app's
attack/privacy surface minimal and avoids a three-way consistency problem. The
`KnowledgeStore` reads back from HealthKit (+ `LocalSample`) as the single local source.

**D3 — Sync cursor = high-water mark + fixed lookback window.**
Each type keeps `lastSyncedAt`, but every sync pulls `since: lastSyncedAt − lookback`
(default 72 h; sleep 7 d, since sleep sessions finalize late; heart rate 24 h, WP-82).
Late-arriving device data falls inside the window; the idempotency key (D4) makes
re-pulling overlap free of duplicates. A pure high-water mark would silently drop any
sample synced late by the device. Re-pulling isn't free of cost, though: heart rate runs
to tens of thousands of points a day, nearly all already written, so its overlap is one
day. Readings a watch uploads more than a day late fall outside it; a Historical Backfill
(D5) recovers them.
The window is walked one day at a time, oldest first, and `lastSyncedAt` commits after
each day (WP-52): a dense type (heart rate is hundreds of thousands of points on a first
sync) keeps every finished day when a run is cut short, and resumes from there. Only the
dense streams walk day by day (`SyncConfiguration.denseTypes`, WP-63); sparse types fetch
their window in one request. A sync runs up to three types at once (`SyncSchedule`) —
Sync Now, first sync and background alike; per-type run state keeps them independent.

**D4 — Idempotency via external ID metadata.**
Every HealthKit sample is stamped with `HKMetadataKeyExternalUUID` = Google data-point ID
plus `healthloom.sourceDevice`. Re-sync skips existing IDs; "update" = delete-by-external-ID +
re-insert (HK samples are immutable); "disconnect & wipe" = delete-by-source, in batches. The user
chooses imported data (stamped) and watch recordings (not stamped; their routes included, since
deleting a workout doesn't delete its route) separately, both off (WP-190).
**One activity can be deleted (WP-168).** A workout HealthLoom saved goes from Apple Health
with its route or its distance and energy samples. Apple Health lets no app delete another's
workout, so one another app saved has no such action. `RemovedActivities` remembers what was
deleted: its Google sessions are not imported again and not listed or counted, whether they
were folded into it, are linked to it, or arrive later for the same time.
Only a session the workout covered at least half of counts as its copy, so deleting a watch
workout stopped by mistake after a minute leaves the full Fitbit run, and one that also belongs
to another recording stays with that. The right to write routes, which deleting them needs,
is part of the app's one Apple Health request.
The list is a file beside the store on the iPhone; Disconnect & wipe deletes it, and it isn't
synced or backed up, so after reinstalling the app a Google session deleted before can come back.
Existence checks are **batched**: one HK query per (type, time window) collects present
external IDs into a `Set`, then the page is diffed in memory — never one query per sample.
The set grows with every write and carries across the run's day spans (WP-58): day-keyed
summaries come back to two consecutive spans, and a per-span snapshot wrote them twice.

**D5 — Historical backfill is a separate, chunked flow.**
First connect offers a backfill range (90 days default; 30 d / 90 d / 1 y / all).
`BackfillCoordinator` walks backward in chunks per type -- 30 days, or 5 for the dense streams,
growing to 30 while Google has nothing (WP-186) -- checkpointing progress in
`SyncState.backfillCursor`, resumable across app kills, throttled to respect API quotas.
Regular incremental sync (D3) starts immediately and is independent of backfill progress.
The two never write one type at once (WP-58): a chunk claims its type on `SyncEngine` for
its whole run, a claim is refused while an incremental run of the type is in flight, and
an incremental run waits out a held claim. Their windows overlap by the lookback, and
each diffs against its own existence snapshot, so concurrent runs would both write it.

**D6 — Readiness is computed deterministically, never by the LLM.**
The Today hero ("82/100") comes from `ReadinessEngine`: a documented, unit-testable
formula over HRV vs 30-day baseline, resting HR vs baseline, last-night sleep
duration/efficiency, and prior-day strain — with graceful degradation when inputs are
missing (score renders with a "based on N of 4 signals" note). The coach may *explain*
the score (it's in the `KnowledgeProfile`), never invent it. Rationale: trust, testability,
and identical behavior across AI providers. (Apple's own AI health coach slipped past
WWDC 26 while Apple hardened the underlying biometrics — the same data-first sequencing
this decision encodes.) iOS 27's HealthKit newly exposes the user's heart-rate zone
configuration to third-party apps; zones become a `KnowledgeProfile` field and a
candidate prior-day-strain input — behind the same deterministic formula, never the LLM.
HRV is a nightly number (WP-65, `NightlyHRV`): the average of the readings between 8 pm
and 6 am on the clock each was recorded by (`HKMetadataKeyTimeZone`, stamped from Google's
UTC offset; the phone's zone otherwise), the preferred sleep source's only. The Today tile,
readiness (last night vs the mean of the 30 nights before it) and the coach all use it.
Last night is one window for the score and the Today sleep row (`LastNightSleep`, WP-59):
6 pm yesterday to noon, samples clipped to it, overlaps counted once. A day without
workouts is strain 0 (full rest) for anyone who logged a workout in the past 30 days; with
none in 30 days strain is missing, since HealthKit returns a denied read as empty.

**D7 — AI context = `KnowledgeProfile` only, plus tools; never raw dumps.**
`ContextAssembler` builds `HealthContext` exclusively from the human-readable,
source-tagged, timestamped `KnowledgeProfile`, honoring the user's per-field exclusions.
The model pulls specifics on demand through typed tools (`getRecentSleep`, `getSteps`, …)
that also route through `KnowledgeStore`. Workouts go deeper (WP-77): `getWorkouts` lists
each one, numbered, and `getWorkoutDetail` answers everything recorded during one: every
measurement per device, splits, and any single measurement by distance and by minute. The
app reads both from what the Activities tab shows (`CoachWorkoutReader`) and CoachKit gates
them on the workouts exclusion. Answers are plain text sized for the on-device context, so
a larger model asks again rather than getting more at once, and routes never reach the
model. Every AI turn stores a `ContextSnapshot` of the
exact context sent, powering the "What did the coach see?" trace UI.
The user can add what the data can't say (WP-61): goals, injuries and limits, activity
preferences, typed on the You tab and stored as correction-sourced profile fields under
fixed keys (`AboutYouField`, capped at 300 characters each). They survive every
re-derivation, are the last fields trimmed from the context, and reach the model inside
the health-context block framed as data, not instructions. Device-local, like the profile.

**D8 — Clinical signals are excluded from AI context by default.**
ECG, AFib / Irregular Rhythm Notifications are stored (`LocalSample`) and shown in-app
with a "not in Apple Health" badge, but are **off by default** in the AI context and the
immutable `SafetyLayer` prompt suffix instructs the coach to decline interpreting them and
point to a clinician. Users can opt clinical fields in, but the safety suffix still applies.

**D9 — The Foundation Models `LanguageModel` protocol is the provider abstraction.**
iOS 27 shipped the seam this architecture previously had to own: any model conforming to
the public `LanguageModel` protocol backs a `LanguageModelSession`, and streaming,
`@Generable` guided generation, tool calling, and transcripts work identically across
providers. HealthLoom therefore defines **no** custom provider protocol, no REST
clients, and no SSE parsing. The coach runs on three tiers (a fourth, Gemini, isn't built):

| Tier | Model | Gate / cost |
|---|---|---|
| On-device (default) | `SystemLanguageModel.default` | free, offline, fully private; small context (~4K tokens) |
| Apple cloud | `PrivateCloudComputeLanguageModel` | free via Small Business Program (<2M first-time downloads) + PCC entitlement; 32K context, reasoning levels, per-user daily quota (D14) |
| Claude | `ClaudeLanguageModel` from Anthropic's official `ClaudeForFoundationModels` package | user's API key (Keychain), billed to the user's Anthropic account; requests go app → `api.anthropic.com` directly |
| Gemini (not built) | Firebase Apple SDK's `LanguageModel` conformance | user's key/config, same consent posture as Claude; the unused key and model code was removed in WP-180 |

What stays app-owned: the `ModelCatalog` (which tiers exist; enablement = consent
recorded ∧ (no key needed ∨ key in Keychain)), `CoachOrchestrator` (prompt assembly,
context snapshotting, error normalization over `LanguageModelError` +
provider-specific errors), and the consent screens. The chat UI, prompt layer, tools,
and safety layer remain tier-agnostic — now guaranteed by the framework rather than by
app discipline. OpenAI ships only if an official/vetted `LanguageModel` conformance
appears (WWDC26 session 339 documents the provider recipe); hand-rolling a REST client
is no longer justified. Off-device tiers stay disabled until the user passes a
per-tier consent screen naming exactly what leaves the device and where it goes.

**D10 — Effective system prompt = user-editable base + immutable safety suffix.**
Users can rewrite the coach's persona/instructions; the `SafetyLayer` (non-medical
disclaimer, scope limits, clinical-refusal rules) is appended after user content and is
not editable. The Prompt Editor shows the exact final string — nothing hidden.

**D11 — Privacy posture.**
- Tokens and API keys: Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- SwiftData store: `NSFileProtectionCompleteUntilFirstUserAuthentication` (it holds
  `LocalSample` clinical events and chat history). Third-party r9: `.complete`
  evicts file keys on lock and fails every locked-background save (BG tasks run
  locked), so the overnight sync/insight never landed; `...UntilFirstUserAuthentication`
  keeps passcode-derived at-rest protection while allowing background access.
- Logs / analytics / crash reports carry counts, types, and timestamps — never health
  values, never tokens.
- Network egress allowlist: `health.googleapis.com`, `oauth2.googleapis.com`, plus —
  only for tiers the user enabled — Apple's Private Cloud Compute endpoints or
  `api.anthropic.com` (Claude, via the official package, no intermediary) (verified in testing,
  see test plan).
- Claude's server-side tools (`.webSearch`, `.webFetch`, `.codeExecution`) are **never
  configured** — health-derived text must not reach search infrastructure.
- On-device AI is the default; every off-device hop — including Apple's own PCC — is
  explicit opt-in.

**D12 — UI is design-locked to the Yacht club system.** *(superseded by D16 —
the palette below still stands; the typography and instrument do not.)*
The HTML/Swift mockups are the spec: `Theme` tokens, tick-scale instrument, hairline
panels, single rust accent. Two deviations are mandated for production: (a) typography
moves from fixed-size Helvetica Neue to Dynamic-Type-scaling fonts (`ScaledMetric` /
text styles with a Helvetica-like face) for accessibility; (b) a dark-mode variant of the
palette is added (the mockup is light-only). Metric rows are user-reorderable via
SwiftUI's native reorderable-content API (new in iOS 27 — replaces custom Edit-mode drag
plumbing); order persists in `UserDefaults`.

**D13 — Apple Watch data wins during recorded activities; Fitbit is the 24/7 baseline.**
The target wear pattern (§ intro) means both devices record the same workout
simultaneously. Apple Watch data is more precise (deliberate start/stop, GPS routes,
dense HR), so it is the priority source wherever it exists; Fitbit fills everything else
(sleep, overnight vitals, all-day steps, watch-off periods). Mechanics:

1. **`WatchCoverageIndex`** queries HealthKit for coverage windows: workouts whose source
   device is an Apple Watch (any app, not just Apple's Workout app), padded ± 5 min.
   Source detection sits behind a protocol seam so tests can inject windows.
   **WP-55:** every other workout in HealthKit that HealthLoom didn't write (e.g. a Hydrow
   rower saving straight to Apple Health) is a coverage window too, tagged `.otherApp`.
   It wins the session (rule 2) but never the streams (rule 3), because such apps may
   not record continuous heart rate. Apple Watch windows win both.
2. **Session-level:** an incoming Google Exercise session that overlaps a watch workout
   (≥ 50 % of the shorter duration, or start *and* end within 10 min) is **not** written
   as an `HKWorkout`. It is kept in `LocalSample`, linked to the watch workout's UUID,
   and surfaces in the in-app **Activities view** as one consolidated activity: watch
   workout primary, Fitbit fields shown only where they add something (e.g. Active Zone
   Minutes, recovery metrics) — supplement, never duplicate. Several sessions can link to
   one workout, because Google Health can hold two copies of one activity. They fold into
   that workout's single entry, which shows the most complete one: more figures, then the
   longer session (WP-75). Sources are named one way throughout (`ActivitySource`, WP-76):
   Google Health for anything from the Google feed, including what HealthLoom wrote to Apple
   Health; Apple Watch for the watch; Apple Health for any other app. Each entry opens a detail
   screen (WP-73): its summary figures, the workout's route on a map when Apple Health
   has one, and a time plot of every measurement recorded during it, one line per device
   (`ActivitySeries`, read by `ActivityDetailProvider`). The extra read types (running
   and cycling metrics, workout routes) are asked for incrementally, the first time a
   detail opens.
3. **Stream-level:** Fitbit samples of watch-covered quantity types (heart rate, active
   energy, steps, distance) whose interval falls inside a coverage window are suppressed
   (not written) — the watch already recorded them at higher fidelity. Outside coverage
   windows they import normally; since suppressed and imported intervals never overlap,
   Apple Health day totals compose correctly (watch during workout + Fitbit rest of day).
4. **Ordering hazard:** usually the watch workout lands in HealthKit (minutes) before the
   Fitbit data reaches the Google API (~15 min+), but not always (watch away from phone).
   Every sync therefore re-evaluates its lookback window (D3) against the *current*
   coverage index and retroactively deletes app-written samples/workouts that now conflict
   — the same delete-by-external-ID machinery as D4.
5. **User control:** Settings → Workout source: Apple Health | Keep both, default Apple
   Health (WP-66; a toggle named "Prefer workouts already in Apple Health" until then, and
   "Prefer Apple Watch during workouts" before WP-55). Keep both ⇒ everything imports and
   Apple Health's own source-priority ordering governs.
6. **Coach:** no special casing needed — `KnowledgeStore` reads HealthKit, so watch
   workouts are first-class inputs; Fitbit-only supplements come via `LocalSample`.
   The profile describes activities from the consolidated view, never both copies.
7. **Sleep (WP-60):** read-side source priority, one source per night. Every Fitbit night
   is still written to Apple Health; what HealthLoom reads back (Today, readiness, the Data
   tab, the coach) is the preferred device's night when it recorded one, else the other
   device's, else another app's (`SleepSourceSelection`). Settings → Sleep source, default
   Fitbit (the Fitbit is the night-time wear). A merged union counted one device's awake
   stretch as sleep whenever the other called it asleep. Device-local, not in iCloud's
   settings record.

**D14 — Coach model ladder: on-device → Private Cloud Compute → BYO-key cloud.**
The default is the on-device model (private, offline, free) — unchanged posture. New in
iOS 27, Apple's server model on Private Cloud Compute is the *first* escalation tier:
a larger model, 32K context, reasoning levels, still inside Apple's verifiable-privacy
boundary, and free for this app under the Small Business Program. Mechanics:

1. PCC requires its own **consent screen** — lighter than third-party cloud (data goes
   to Apple's PCC, is not stored and not used for training, and Apple publishes
   verifiable guarantees) but it *does* leave the device, so it is opt-in like every
   other off-device hop (D11). It also requires a developer entitlement, applied for in
   P-1 — a launch gate on par with Google OAuth verification.
2. Escalation is explicit, never silent: the user picks a default tier in Settings; the
   orchestrator may *offer* PCC when the assembled context exceeds the on-device budget
   or the user asks for deeper analysis, but switching is always a user action.
3. PCC is metered per user per day (iCloud-account quota, higher for iCloud+). The
   orchestrator checks `quotaUsage` before dispatch; at/near the limit the UI says so
   and the turn falls back to on-device.
4. Offline ⇒ PCC and cloud tiers are unavailable while on-device keeps working; this is
   surfaced through the same availability gate as Apple Intelligence state (WP-22).

**D15 — Mid-conversation tier switching via Dynamic Profiles.**
Foundation Models' Dynamic Profiles let a session swap model, tools, and instructions
without discarding the transcript; the chat tier switcher is built on this instead of
session-rebuild plumbing. Two invariants ride every swap: (a) the effective prompt
(user base + immutable SafetyLayer suffix, D10) is re-applied — the suffix survives all
switches; (b) switching to any off-device tier re-checks consent, and each `ChatTurn`
records which tier served it, so the "What did the coach see?" trace also answers
"…and where did it run?".

**D16 — UI is design-locked to the Concrete Glass system (supersedes D12).**
Max Bill's concrete geometry and Apple's Liquid Glass want opposite things — matte,
orthogonal, printed versus fluid, translucent, lensing. They are not blended. They are
assigned to **different layers**, which is also Apple's own content/control model:

- **Content layer is Bill.** Everything holding a number stays opaque and matte: hairline
  rules, flat unmixed colour fields, no gradients, no translucency.
- **Control layer is Glass.** Only the chrome — the detached tab-bar capsule, the
  round header buttons and the coach's input capsule (WP-141) — uses `.glassEffect`,
  lifting off the matte content rather than sitting in it. Nothing that holds a number is ever translucent.
- **Buttons are content.** A screen's or sheet's call to action is a full-width
  bar: solid rust for the primary, the panel's surface and hairline for the secondary
  beside it; an action that is a whole panel row has an `accentDeep` label. A small text
  control at the end of a row that shows something else (Edit, Sync Now, Withdraw, Delete
  key, Enter key) stays an accent text button. One definition each, with the sheets'
  frame, in `Shared/ThemedButtons.swift` (WP-143).
- **Boxes and bars have Apple's corners (WP-163, owner; square until then).** Panels,
  callouts, badges, fields and bars share one shape, `FittedCorners`: the continuous curve
  at 16 pt, or on a small box the largest whose whole curve fits. A panel cut off by a
  sheet's pinned buttons closes there with its corners, as it scrolls (`ThemedPanelBox`);
  one that runs under the floating tab bar doesn't. Rules and bars of data stay
  square-ended. The watch uses the same shape with its case's radius (D19).

The split is load-bearing, not stylistic: refraction only reads as refraction when there
is precise geometry behind it to bend, and a blurred soft surface shows nothing.

**The bar floats (D16.7).** The capsule floats over every screen, so content scrolls
beneath it and the glass refracts real geometry — see D16.7 for how content is kept
reachable.

`Design/healthloom-bill-glass.html` is the locked mockup. Three sub-decisions:

**D16.1 — The palette is inherited, and nothing is added to it.** Every WP-33/WP-37
colour keeps its shipped value. Those carry a documented WCAG audit, and re-tinting them
for a cosmetic warmth nudge would discard it for nothing; the design change comes from
geometry, type and material, not from moving proven colours.

No new colour shipped with WP-40 either. The mockup's four-colour signal row needs to
know *which* signals contributed, and `Readiness` then published only `signalsUsed` — a
count. Colouring four cells per signal would have asserted a mapping the data could not
back, so the four concrete fields waited for the engine change that would make them true.
WP-43 made it (`signalScores(inputs:)`), and **D16.8** ships them.

**D16.2 — No pictograms where a row names something.** A row identifies itself with the
word, sets context in mono beneath it, and puts the value on the right rail. An abstract
mark that needs a legend is slower to read than the label it replaced, so the label stays
and the mark goes (this removed `ActivityRow`'s per-activity symbol, which was already
`accessibilityHidden` because the title carried the meaning — the argument against it).
Conventional wayfinding survives: tab icons, chevrons and status dots stay, because they
are labelled and carry no semantics of their own.

**D16.3 — Two faces, one ladder.** **Archivo** (display: the Akzidenz/Helvetica lineage
the Ulm school actually set in) for language; **IBM Plex Mono** for anything read off an
instrument — units, timestamps, counts, uppercase section labels. Nav labels are language,
not silkscreen. Sizes follow one geometric ladder, ratio 1.25 anchored at 9.5 pt
(9.5 / 12 / 15 / 18.5 / 23 / 29 / 46). The first six are rungs 0–5 rounded to the nearest
half point; 46 is rung 7 (45.3) rounded up, as the locked mockup sets it, and rung 6 (≈36)
is unused. The Yacht club build had drifted to 17 ad-hoc sizes against no stated system.
D12's two production deviations still bind: Dynamic Type scaling via `relativeTo:`, and a
dark-palette variant. Uppercase silkscreen is display-only: it goes through
`SilkscreenText`, which shows the string uppercase and keeps the accessibility label as
written, because `.textCase(.uppercase)` rewrites the label too and VoiceOver would read
it shouted (WP-46, WP-48). A CI source guard rejects the other spellings.

**D16.4 — A control label repeated on every row is noise, not a label.** When the same
control appears once per item, its visible label says nothing about *that* item while
reading as loud as the item's own content — the You tab printed "Use for AI replies" six
times, once per fact, at body weight. State it once under the section header (where it
can also say what the control *does*, which a control label never does), drop it from the
rows, and keep it as the control's `accessibilityLabel` so VoiceOver still names every
switch. Per-row controls then sit inline on the item's metadata line instead of claiming
a divider and a full-width row of their own. The 44 pt target is unaffected: it comes
from `.frame(minHeight: 44)`, not from the label's width — the You screen's `.hitRegion`
audit (test-plan §6) covers exactly this.

**D16.5 — A count of inputs must name the inputs, and a bar must mean magnitude.**
"Based on 3 of 4 signals" tells a
user a number and leaves them to guess the nouns — and gives them nothing to act on when
one is missing. The Today hero names all four (HRV, resting HR, sleep, prior load), one
row each, filled when that signal reported and hollow when it did not, so a short day
says *which* reading is absent.

Naming them requires knowing which contributed, not how many, and that knowledge belongs
to the engine: `ReadinessEngine.contributingSignals(inputs:)` is the single definition of
"usable reading", and `score(inputs:recentScores:)` consumes it rather than re-testing
the same fields. Deriving the set in the view layer would duplicate the validity
predicates and drift from the weighting that produced the score — the repo's "literal
drift" bug shape, here with a UI that lights a row for a signal the score never counted.
`Readiness.signalsUsed` is that set's count, so the two can never disagree.

The caption beneath stops repeating the count (the rows carry it) and does the one job
they cannot: explaining an absent comparison — "No 30-day average yet" before history
exists, "Comparison needs all four signals" when a partial score would be measured
against a full-signal average (H1's rule, now stated rather than implied).

Naming them was not enough. The first cut filled each bar by *presence* — lit if that
signal reported — which put four full bars beside a total of 82 and read as broken
arithmetic, because **a bar is a magnitude encoding and a full one claims 100**. The
engine now publishes `signalScores(inputs:)`: each contributing signal's own 0...100
subscore, on the same scale as the total, which is exactly their weighted mean. Bars are
drawn at those values, so the rows are arithmetic the reader can follow. `score` consumes
the same table, so a bar can never disagree with the number it explains, and a test pins
that identity.

Two consequences to keep in mind. The weights differ (HRV .30, resting HR .25, sleep .30,
prior load .15), so the total is *not* the plain average of the bars — it sits inside
their range, pulled toward the heavier ones. And a reporting signal always draws a
minimum sliver: a genuine near-zero subscore must not be indistinguishable from the empty
track of a signal that never arrived, which are different facts.

**D16.6 — A row that can never fill is furniture; hide it.** Every Today metric renders
"No data yet" when a reading is missing, which is right for metrics anyone *could*
record: a phone counts steps, a scale reports weight, and the empty state is a genuine
*yet*. HRV is not like that — plenty of devices never produce it, so the empty row would
be permanent, and a row that can never fill costs scan cost forever while earning none
back.

So `TodayMetricKind.hidesWhenUnavailable` names the kinds that vanish instead, on
evidence: no sample at all in a 30-day window. That window is deliberately much longer
than `latestSampleRecency` (7 days), because the two answer different questions — "is
this number current?" versus "does this person record this at all?". A quiet week shows
the empty state; a silent month removes the row.

The probe **fails open**: a query error, or authorization never granted (reads never
reveal denial, WP-06), reports the kind as available, so the row appears with its empty
state rather than vanishing. Hiding is for absence positively established, never for
absence we could not check — the failure mode of the opposite choice is a metric that
silently disappears for the user whose permissions are merely unsettled.

**D16.7 — The bar floats over everything; content can always clear it.** The tab-bar
capsule floats above every screen — tab roots and pushed screens alike — so scrolling
content passes beneath it and the glass has geometry to bend. Floating must never trap
content: every screen reserves the bar's height as bottom safe area, so a scroll view can
always bring its last row above the bar. Coach's input is a second floating bar
(WP-144): the transcript scrolls beneath both, and the input sits above the tab bar as a
bottom safe-area inset on the transcript, so the last message still clears it. With the
keyboard up the bar rides on the keyboard and the focused field stays above
the bar.

Mechanism (`HomeView`): the shell owns the one `NavigationStack` (keyed on the selected
tab, so a tab switch pops pushed screens as the old per-tab stacks did), draws the bar
as an overlay, measures it, and publishes its height as the `tabBarClearance`
environment value on the stack. `ThemedScreen` applies it (`.clearsTabBar()`), so every
themed screen is covered by construction; `TodayView` and `WipeFlowView`, the two
screens under the bar that aren't `ThemedScreen`s, apply it directly. Measured, not a
constant, because the labels scale with Dynamic Type.

Why not `.safeAreaInset`: an inset applied outside a `NavigationStack` never reaches the
content inside it — measured with five per-tab stacks (WP-40's reverted attempt, where
Coach's input sat under the capsule and taps hit the tab beneath) and again with one.
Applied inside, on the root screen, it works but makes the bar part of that screen, so
it disappears on every push. The environment value crosses the stack boundary where the
inset cannot.


**D16.8 — The four concrete fields, once the data can back them.** Rust, ochre, slate
and sky — the locked mockup's flat, unmixed Konkrete Kunst fields — only ever tell one
thing from another, and always beside a label that names it, so colour is never the only
carrier (WCAG 1.4.1). Two uses: each readiness signal's bar (Sleep slate, HRV rust,
Resting HR ochre, Prior load sky — the mockup's assignment), and each activity family's
duration field on Activities (on foot rust, swimming and surfing slate, endurance ochre, training sky).

Values keep the mockup's hues but not all of its lightness: a filled bar's length is
information, so each field clears 3:1 against the `border` track it fills (WCAG 1.4.11)
in both modes. As drawn, light ochre (2.43) and sky (1.54 light / 1.92 dark) failed, and
the mockup's dark sky was darker than its dark slate. Slate and sky share a hue, so they
are also held ≥ 2.2:1 apart. The table lives on `Theme.Field`, the one definition.

The same pass (WP-46) brings the rest of the mockup's detailing: uppercase, tracked
metric-row captions at the micro step; a `border` track under the steps progress fill;
mono badges (`ThemedBadge`, also on Data); and on Activities a summary line
(sessions, total time, days covered), date rules with a count, and badges for what each
workout actually recorded — distance, average heart rate, pool or open water — read
from the workout's own statistics and metadata, never shown as zero when absent. The
mockup's Activities filter button is not built: there is no filter behind it.

**D17 — iCloud sync: private database, app-owned data only, schema as code.** Settings
and insight preferences sync through CloudKit's **private** database in
container `iCloud.app.healthloom` — the user's own iCloud, no app server. HealthKit-sourced
values never cross: builders accept app-owned snapshots only, and every record type has a
field allowlist the encoder and decoder both enforce (`CloudRecordFields`). Both SwiftData
stores set `cloudKitDatabase: .none`, so all CloudKit traffic goes through
`CloudSyncEngine`.

Records live in the default zone: `SyncSettings` and `InsightPrefs` are singletons
resolved against a seen-watermark (server `modificationDate` ordering). When the server
changed since this device last saw it, a three-way merge against the last agreed content
keeps the fields only this device changed and takes the server's for the rest; disabled
types merge per type, and only a field both devices changed goes to the server (WP-59).
**Coach chats do not sync (WP-91):** assistant replies quote Apple Health values, and App
Store Guideline 5.1.3(ii) forbids storing health information in iCloud. The `CoachTurn`
type stays in the schema (deployed types can't be removed; its queryable `recordName`
index serves the purge), and every sync and the wipe delete any `CoachTurn` records
earlier builds uploaded, fetching record IDs only. Chat history stays on the device that
wrote it. No account →
silent local-only; transient failures set a retry flag; local state is always the source
of truth, so a failed sync loses nothing.

**When it syncs (WP-49).** A local change syncs about 5 seconds after the last edit:
`CloudSyncChangeMonitor` watches where the synced data lives (`UserDefaults` for settings
and insight preferences), the engine compares a
fingerprint of the synced fields with what the last sync saw, and only a real change
requests a debounced sync. A change during a sync queues one more; a change still waiting
when the app backgrounds syncs at once under a background-task assertion. Foreground
activation syncs at most once a minute (`CloudSyncEngine.foregroundMinInterval`), plus
Settings → Sync Now. There are no push subscriptions, so an app already open on another
device sees the change at its next foreground; real-time delivery needs a custom zone
(`CKSyncEngine`) and is a separate decision. None of this runs under `-UITest*`.

**The server schema is code** (WP-47): `CloudKit/schema.ckdb` is its one definition,
imported into Development with `cktool` and deployed to Production by a person in
CloudKit Console (runbook: `CloudKit/README.md`). Production never creates types on its
own — before the first deploy every TestFlight save failed — and a deployed schema is
additive-only, so the file changes like a one-way door. `CloudKitSchemaTests` builds real
records with the app's builders and requires every field's name and type to match the
file, the file to match the allowlists, and `CoachTurn.recordName` to be Queryable (the
WP-91 purge queries every turn).

**User-facing errors never carry CloudKit's own text**, which names record IDs and zones.
`CloudSyncCopy` is the one definition of what Settings says — cause, CloudKit error code,
and that local data is safe — and the raw description goes to the unified log
(`app.healthloom` / `cloudsync`, description `.private`).

**D19 — The watch app records into Apple Health and keeps nothing itself.** *(WP-155; D18
is reserved for the iPhone Duo shell, WP-148.)* `HealthLoomWatch` runs one
`HKWorkoutSession` with its live builder and saves the workout to Apple Health. The iPhone
app reads it from there like any Apple Watch workout: it carries no import ID, so D13
already gives it priority and import clean-up never touches it. There is no second store
and no sync of our own. What HealthKit can't carry (units, and the coach's goals for
a run) goes over WatchConnectivity (WP-156).

- **Pure core, thin adapter.** `WorkoutCore` holds the logic and is tested on macOS with
  the other packages. The watch target is screens plus `HealthKitWorkoutRecorder`, `RouteRecorder`, `MotionSensors` and `JumpSensor`, so it
  has no test bundle, and CI needs no watch simulator: the watchOS SDK in Xcode is enough
  to build it (checked with the runtime removed).
- **The system's report is the truth.** A tap only asks. The clock pauses, resumes and
  stops on the session's own report and date, because the system can
  end a workout. The watch's two buttons, pressed together, only ask as well: the system passes
  the press on, and the app pauses or resumes (WP-175). No way of ending loses a workout: one
  the system ends is saved.
- **Permissions are asked once, when the app first opens (WP-169):** Apple Health, then location,
  then motion. The system keeps the answers. The two apps share their Apple Health answers, so
  the watch asks about each of its types in exactly the directions the iPhone's one request
  does (`WatchHealthRequest`); asking for less could undo an answer (WP-122).
- **The wearer's own End asks: save or discard (WP-167).** Discarding asks once more. With
  no answer for five minutes the workout is saved, as it is when the session ends first (another
  app starts a workout). If the app itself is gone by then, the system saves the workout when the
  app next opens (seen on the simulator), without its route, sets, GPS distance, top speed or jumps.
- **One build, one policy.** The iPhone app embeds the watch app, so each build of the
  `HealthLoom` scheme builds both under the same flags and the same log check.
- **One design system (D16).** The watch compiles the iPhone app's `Theme` and
  `SilkscreenText`. It has no light appearance, so tokens take their dark value, on black.
  Screens are dense (owner): a run shows thirteen figures (WP-157), its time on the
  clock's line (kiting has its time among the figures, large). Where a large watch's own
  text size is a little too tall for all the rows, the text goes down that one step first,
  to the smaller watches' own size and never below it; a watch too small for that drops
  the last row (kiting's time and distance shrink instead), and text too large for either
  scrolls.
- **Buttons are shaped as the case is (WP-162, owner).** `FittedCorners` gives a button the
  largest corner whose whole continuous curve fits it, so sides ease into corners as the
  case's do instead of ending in half circles. It is never rounder than the case's own
  radius less the screen margin, which the system gives (`containerCornerInsets`): on a
  squarer case the tall buttons are squarer too.
- **A figure is a reading or a dash.** Pace, cadence, stride and power are ten-second
  averages that go out of date, so standing still never leaves the last pace on screen;
  heart rate and its zone go after 30 seconds without a reading (a lost wrist). A
  sensor that hasn't reported, or isn't there, shows a dash, never a zero.
- **Units have one definition**, `CoreModel`'s `MeasurementUnits.swift`. The watch uses the
  ones chosen on the iPhone, and the region's until it has heard from it.
- **The iPhone sends one message, whole (WP-156).** `WatchSettings` (units and run goals)
  travels as WatchConnectivity's application context: the system keeps only the latest and
  delivers it when the watch wakes, so there is nothing to queue, merge or store. A run
  keeps the settings it started with.
- **Run goals (`RunGoals`, WP-156).** The coach suggests a pace range, a cadence range or
  both, only when asked, through the `runGoals` tool; the user accepts them above the chat, and
  only that changes them (WP-183). A
  pace's unit is read from the user's own words where the figures are theirs
  (`RunGoalsRequest`), not left to the model. It
  changes no health data, and the Coach tab shows the goals above the conversation, with a
  Clear button. The watch draws each as a track under its figure. The goals are saved as
  metadata on the run, where the coach's workout tools read them back.
- **A route is an extra (WP-161).** A run's GPS fixes go into a route builder of
  their own, attached once the workout is saved, and the iPhone's activity detail draws
  the map. HealthKit suggests the workout builder's own route builder, but a failure there
  loses the workout too.
  Fixes from before the start, during a pause, or worse than 50 m are left out, judged by
  each fix's own time: a suspended app gets them late, in a batch. Nothing about the route
  holds up the run: with no permission, no signal or a failure, the run is recorded
  without one. The watch app declares the
  `location` background mode, so fixes keep coming with the wrist down.
- **Sets and exercises (WP-158)** are counted by tapping (`SetLog`); the wearer counts reps
  in their head. They are saved as metadata on the
  workout (`StrengthSets`), because HealthKit has no field for them. The Activities detail
  and the coach read them; Apple's Fitness app doesn't show them.
- **A pool swim is counted in lengths (WP-159).** The wearer gives the pool's length, which
  can't be guessed, and an optional target before the start; the watch remembers both. A
  lap is one length, from HealthKit's lap events. Distance, average pace per 100 m or yd
  (rests included) and the predicted finish all follow from laps (`SwimProgress`), so they
  never disagree, live or in the summary. A swim ends at a wall, so the finish is the first
  one at or past the target; it moves back while the next wall is late. Water Lock goes on at
  the start; the Digital Crown unlocks it.
- **Kiting and foiling are measured by GPS (WP-164).** HealthKit records them as surfing
  sports, a type without a distance, so `GPSTrack` works it out from the fixes that also
  make the route. A step counts once it is longer than the fix is uncertain. While the
  receiver's speed says the rider floats nothing counts, since a position wanders by more
  than its accuracy says. A pause and an impossible fix are left out. Speed is the receiver's own,
  over three seconds; without one it comes from the positions. A top speed has to last
  three fixes and is only ever the receiver's. Distance and top speed are saved as metadata
  on the workout (`GPSFigures`), where the Activities tab and the coach read them; Apple's
  Fitness app doesn't show them.
- **Kite jumps come from motion alone (WP-174).** `JumpDetector` finds them in the wrist's
  upward acceleration: a sharp pull, a float under the kite, a landing. Each adds to a score,
  and it takes 0.6 and 2 m to count. `JumpLog` asks GPS only whether the rider was riding and how
  far they flew. GPS altitude has no say: it is measured from sea level, so waves are in it. The
  barometer is useless in spray, and the fused altitude stood still on the water. Heights assume
  the water is as high at the landing as at the take-off; 2 m between them is 1 m of error. The jumps are saved as
  metadata (`KiteJumps`). Two recorded sessions are the tests.
- **The sport picker has its own navigation stack.** A setup screen pushed on a shared one
  would stay on top of the workout it started.
- **Least access.** It writes workouts and their routes (the live builder attaches the
  watch's own readings) and reads what it shows. A run also asks for motion access, for
  cadence and climb, and for location while in use, for the route; kiting and foiling ask
  for both too, for the route, distance and speed, and for jumps. HealthLoom sends the
  route nowhere, and the coach never reads routes.
- **To confirm on a device:** whether Settings → delete (`HKSource.default()`, the iPhone
  app's source) also removes workouts the watch app saved.

## 5. Data flow summaries

**Sync (incremental):** trigger (foreground / BGAppRefresh / manual) → `SyncEngine.sync(type)`
→ `GoogleHealthClient.reconcile(type, since: cursor − lookback)` (paged) → normalize units
(mm→m, etc.) → `TypeMapper.toHealthKit` (nil ⇒ `LocalSample` for ⚠ types, skip for ❌) →
`ConflictResolver` (drop samples/sessions inside watch coverage windows, D13; retroactively
delete now-conflicting app-written samples in the lookback window) → batched existence
diff → `HealthKitWriter.save(batch)` → advance `SyncState` → refresh UI.

**Coach turn:** user message → `CoachOrchestrator` → `PromptManager.effectivePrompt`
(+ SafetyLayer) + `ContextAssembler.context()` (exclusions applied, snapshot stored) →
`LanguageModelSession` backed by the selected tier's `any LanguageModel` (streaming;
Dynamic Profile swap if the user changed tier mid-conversation, D15) → tool calls routed
to `KnowledgeStore` → reply persisted as `ChatTurn` linked to its `ContextSnapshot` and
stamped with the serving tier.

**Morning insight:** overnight BG sync completes → `ReadinessEngine.score()` →
`CoachOrchestrator.dailyInsight()` with `@Generable DailyInsight` (structured output) →
local notification → Today view coach panel.

## 6. Error & edge-case posture

| Situation | Behavior |
|---|---|
| Google 401 | Single-flight token refresh (actor-serialized); hard failure ⇒ re-consent UI state |
| Google 429 / 5xx | Exponential backoff + jitter; per-type; sync marked `error` with retry time |
| No response (connection lost, offline, can't reach host, DNS) | One retry per page after a ~1 s backoff wait (WP-71); a second failure marks the type `error` as a transport failure. Timeouts (they already waited the full request timeout, WP-74), TLS and URL failures aren't retried |
| User leaves the app during Sync Now | The run holds a background-task assertion (`BackgroundTime`, WP-71). When iOS's time runs out, the run is cancelled (types record `cancelled`) and no further type starts |
| Workspace Google account | Detected post-consent; clear "personal accounts only" screen; sign-out |
| HealthKit write denied | Detectable for writes (`sharingDenied`): per-type badge + Settings deep-link; reads: code defensively, HK never reveals denial |
| Apple Intelligence unavailable | Availability-gated coach; explain state (`deviceNotEligible` / `notEnabled` / `modelNotReady`); offer PCC / cloud tiers as fallback |
| PCC daily quota reached | `quotaUsage` checked before dispatch; near-limit warned; at-limit the turn falls back to on-device with an explicit "Apple cloud limit reached today" notice (D14.3) |
| watchOS 27 rebuilt heart-rate engine | Watch-sourced HR baselines (HRV/RHR vs 30-day) may shift after a user's watch updates; `ReadinessEngine` baselines are rolling so this self-corrects — validate during beta, no code change expected |
| Meal logged in Fitbit *and* scanned with iOS 27 Health's nutrition-label camera | Two user-initiated records with no external-ID linkage — out of scope for auto-dedupe; nutrition UI labels entries by source |
| Google-side deletions | Not tombstoned by the API; weekly reconciliation pass re-pulls a trailing 30-day window and removes app-written HK samples whose external ID no longer exists upstream |
| App killed mid-backfill | `backfillCursor` checkpoint per chunk ⇒ resume |
| Watch workout appears *after* Fitbit data was imported | Retroactive cleanup in the next sync's lookback window deletes the conflicting app-written samples/workout (D13.4) |
| User records a workout with Fitbit only (no watch) | No coverage window ⇒ full Fitbit session imports as `HKWorkout`, streams import normally |
| Time-zone travel / DST | Daily aggregates come from `dailyRollup` (server-stitched); samples carry absolute timestamps |

## 7. Open questions (decide before the affected phase)

1. **Webhook backend** (P4, optional): serverless receiver + APNs silent push vs polling
   only. Ship v1 polling-only; revisit with real usage data.
2. **Readiness formula weights** — start with the documented default in `ReadinessEngine`,
   tune during beta; weights are a constant table, not code changes.
3. **D13 overlap thresholds** (50 % / 10 min / ±5 min padding) — defaults chosen for
   auto-detected Fitbit sessions vs deliberate watch workouts; validate against real
   dual-wear data during beta and tune the constants.
4. **PCC offer thresholds** (D14.2) — when the orchestrator should *offer* escalation
   (context-over-budget always; which "deeper analysis" phrasings) — tune during beta.
5. **Multimodal meal-photo logging** — iOS 27 Foundation Models accepts image input and
   can call Vision tools (OCR) on-device, so a coach-driven food-photo flow is now
   feasible; but iOS 27's Health app ships its own nutrition-label camera. Decide post-
   launch whether the coach adds anything beyond the system feature. Coach stays
   text-only for v1.
6. **OpenAI tier** — blocked on an official/vetted `LanguageModel` conformance (D9);
   revisit each SDK release, do not hand-roll.
