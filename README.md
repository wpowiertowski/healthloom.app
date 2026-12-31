[![Build](https://github.com/wpowiertowski/healthloom.app/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/wpowiertowski/healthloom.app/actions?query=branch%3Amain)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![iOS 27](https://img.shields.io/badge/iOS-27-000000.svg)](https://developer.apple.com/ios/)
[![watchOS 27](https://img.shields.io/badge/watchOS-27-000000.svg)](https://developer.apple.com/watchos/)

# HealthLoom

HealthLoom brings your Fitbit or Pixel Watch data into Apple Health, so all your health data is
in one place. If you also wear an Apple Watch, it combines the two instead of counting things
twice. An optional AI coach can answer questions about your data.

It's an iPhone app with an Apple Watch companion. It has no accounts and no servers of its own:
your data moves only between the services you connect, and your settings sync through your own
iCloud.

**Status:** in beta testing, not on the App Store yet.
[Website](https://healthloom.app) · [Privacy policy](https://healthloom.app/privacy/)

**You need:** iOS 27, and watchOS 27 for the watch app. For Fitbit or Pixel Watch data, a personal
Google account (work and school accounts aren't supported). For the coach on your iPhone, Apple
Intelligence.

## What it does

**Google Health to Apple Health**

- [x] Fitbit, Fitbit Air and Pixel Watch data: steps, distance, heart rate and its variability,
      sleep, workouts, weight, blood oxygen and more
- [x] Syncs in the background, and can bring in your history: 30 days, 90 days, a year or all of it
- [x] No double counting when an Apple Watch or another app recorded the same workout
- [x] Works without a Google account too, with what is already in Apple Health

**iPhone**

- [x] Today: a readiness score, last night's sleep and heart rate variability, and your daily figures
- [x] Activities: every workout with its route and a graph of each measurement
- [x] Your choice of units for distance, weight, energy and more
- [x] Export your data, delete a workout, or disconnect and delete everything HealthLoom saved
- [ ] Layouts for the unfolded iPhone Duo
- [ ] Siri and Spotlight (maybe)

**Apple Watch** (workouts go straight into Apple Health)

- [x] Runs, with your route, pace, splits, heart rate zone and more
- [x] Strength sessions, counting sets and exercises with a tap
- [x] Pool swims, with laps, pace and a predicted finish time
- [x] Kite and foil surfing, with speed, distance and your route
- [x] Kite jumps, with height, time in the air and distance

**AI coach (optional)**

- [x] Runs on your iPhone by default
- [x] One switch turns all of it off
- [x] Larger models, only if you turn one on and agree to what is sent: Apple's Private Cloud
      Compute, or Claude with your own API key
- [x] Sets pace and cadence goals for your runs and shows them on your watch
- [x] A morning insight as a notification, if you turn it on
- [x] Shows what it knows about you and what each answer used, and lets you correct facts or
      switch them off

**Release**

- [ ] Google's verification of the app (in progress)
- [ ] App Store release

HealthLoom is not a medical device, and nothing in it is medical advice.

What was built when is in the [progress log](progress.md), and what comes next is in the
[implementation plan](implementation-plan.md).

## Feedback

Found a bug or missing something? [Open an issue](https://github.com/wpowiertowski/healthloom.app/issues/new/choose).
Issues are public, so please leave out personal health data.

## Building it yourself

You need Xcode 27 or later on a Mac with Apple silicon.

```bash
open HealthLoom.xcodeproj
swift test --package-path Packages/SyncKit   # one package's tests
make test                                    # every test CI runs
```

- `make` needs [XcodeGen](https://github.com/yonaskolb/XcodeGen) at the version pinned in
  [ci.yml](.github/workflows/ci.yml), and `make test` the iOS 27.0 simulator.
- `project.yml` is the source of the Xcode project. After changing it, or adding or moving files,
  run `make xcode` and commit the result.
- To run it on a device, set your own team, bundle IDs and iCloud container in `project.yml` (the
  container also in `CloudSyncEngine.swift`). Private Cloud Compute needs Apple's approval for
  your team; without it, remove that entitlement and set `PCCEntitlement.isGranted` to `false`.
- Signing in with Google needs your own iOS OAuth client: its ID in `AppEnvironment.swift` and its
  URL scheme in `project.yml`.

| To learn about | Read |
| --- | --- |
| How it's built, and why | [architecture.md](architecture.md) |
| How it's tested | [test-plan.md](test-plan.md) |
| Google Health and Apple Health data | [google-health-healthkit-base-knowledge.md](google-health-healthkit-base-knowledge.md) |
| Rules for contributions | [AGENTS.md](AGENTS.md) and [code-review.md](code-review.md) |

## License

[MIT](LICENSE). The HealthLoom name and icon are not covered by it: see the Brand Assets Exception
in the license.
