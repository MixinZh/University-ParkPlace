# Reminder and enforcement verification checklist

Verified on 2026-07-12 in the isolated `codex/parking-notification-reliability` worktree.

## Scope and status rules

- Base commit: `900dae7bb44a59c9ab99a2bd34904e542295666e`
- Verified implementation HEAD: `c6a514850470e6d0ab0fe2e9084b30254c1d544f`
- `900dae7` ancestor check: **PASS**
- Implementation commits: 16
- Final evidence-tree commits, including this checklist: 17
- Aggregate implementation diff: 51 files, 17,281 insertions, 1,274 deletions
- Aggregate evidence-tree diff, including this checklist: 52 files, 17,441 insertions, 1,274 deletions
- Evidence commit: the commit containing this checklist, with subject `test: document reminder and enforcement verification`
- `PASS` means the stated evidence was observed in this run.
- `BLOCKED` means the required tool, build, signing context, or hardware was unavailable.
- `NOT RUN` means a manual device scenario has no observation from the repaired build.
- A notification request accepted by iOS is not recorded as visibly delivered unless a person observed it on the target device.

Implementation commit ledger:

- `395a31a` test: add parking core harness
- `9655730` fix: qualify Firestore geopoints
- `eefb858` fix: guarantee seeded parking coverage
- `1725864` fix: reject stale parking location fixes
- `02d82a8` fix: restore persistent regions on background launch
- `495b675` fix: diagnose visible notification delivery
- `80f11c4` feat: add parking notification diagnostics
- `57b785c` build: wire reliable arrival monitoring
- `3eb5b9f` test: document arrival notification verification
- `03f22d5` test: define parking reminder identity
- `aaf94ac` fix: make reminder scheduling transactional
- `f97b560` fix: reject stale parking reminder actions
- `06b4f86` fix: model queued enforcement reports
- `6bef222` fix: filter new enforcement reports by user proximity
- `812d1bc` fix: keep enforcement reporting recoverable
- `c6a5148` build: wire reminder enforcement and privacy

## Environment

- Active developer directory: `/Library/Developer/CommandLineTools`
- Full Xcode: unavailable
- `xcodebuild`: unavailable because the active developer directory contains Command Line Tools only
- Firebase products and `GoogleService-Info.plist`: not wired into the base project
- SwiftPM tests used a new scratch directory under `/tmp`, the macOS 26.5 Command Line Tools SDK, and the documented temporary `Testing.framework` and runtime search paths.

## Automated verification

| Gate | Status | Evidence |
|---|---|---|
| Clean implementation worktree before verification | PASS | `git status --porcelain=v2` was empty at `c6a5148` |
| Test inventory | PASS | `swift test list` exited 0 and listed 301 tests |
| Diagnostics/configuration/privacy focus | PASS | 65 tests in 4 suites |
| Reminder scheduling/action/lifecycle/persistence focus | PASS | 96 tests in 5 suites |
| Enforcement submission/reducer/listener/manager focus | PASS | 61 tests in 5 suites |
| Complete Swift suite | PASS | 301 tests in 24 suites, 0 failures |
| Aggregate diff check | PASS | `git diff 900dae7..HEAD --check` |
| Current and staged diff checks | PASS | both empty and clean |
| Swift syntax | PASS | all 45 tracked Swift files parsed |
| Project plist | PASS | `plutil -lint AggieParkPlace.xcodeproj/project.pbxproj` |
| App Info plist | PASS | `plutil -lint AggieParkPlace/Info.plist` |
| Entitlements plist | PASS | `plutil -lint AggieParkPlace/AggieParkPlace.entitlements` |
| Privacy manifest plist | PASS | `plutil -lint AggieParkPlace/PrivacyInfo.xcprivacy` |
| Shared scheme XML | PASS | `xmllint --noout` |
| Exact PBX graph | PASS | app/test source inventories, target and phase IDs, hosted-test dependency, settings, capabilities, and one app-only privacy resource are asserted by tests |
| Base privacy declaration | PASS | four exact keys, CFBoolean tracking false, no tracking domains or collected data, and only UserDefaults reason `CA92.1` |
| No-Firebase base gate | PASS | no Firebase package/product/framework/config artifact, no `GoogleService-Info.plist`, no push capability or entitlement, and only `location` background mode |
| Production required-reason scan | PASS | only app-private UserDefaults use; suite/domain, timestamp, disk, uptime, and active-keyboard surfaces are rejected |
| Privacy-safe enforcement logging scan | PASS | no production print/debug/NSLog call containing reporter, document, latitude, or longitude fields |
| Machine-specific path scan | PASS | no `/Users`, `/tmp`, `/Volumes`, or `.worktrees` path in compiled/configured Swift, plist, entitlement, project, or scheme files |

## Automated behavior acceptance

These are deterministic core/contract results. They do not substitute for observing iOS delivery on a phone.

| Behavior | Status | Evidence |
|---|---|---|
| Paid, Snooze, and Open route only valid current identities | PASS | reminder action and metadata suites |
| Yesterday's delivered notification cannot mark today paid | PASS | day and identity action tests |
| A 23:50 T0 cannot create a 00:20 follow-up | PASS | Pacific boundary and scheduling tests |
| A 23:59:59 entry cannot move T0 into the next day | PASS | strict midnight eligibility tests |
| Paired enter/inside callbacks while T0 is in flight create one chain | PASS | concurrent ingress lifecycle test |
| Scheduling or persistence failure cancels untracked requests and permits retry | PASS | transactional scheduling, rollback, journal, and lifecycle tests |
| Offline enforcement submission publishes queued immediately and unlocks after exactly 60 seconds | PASS | submission machine/coordinator tests; live Firestore offline behavior remains NOT RUN |
| Cache and first server snapshots prime without alerts; a later nearby report alerts once | PASS | enforcement snapshot/listener tests |
| Campus-near but user-far reports never produce nearby wording | PASS | user-proximity reducer and presentation tests |
| No-Firebase source/configuration keeps the arrival core available | PASS | pure core and no-Firebase configuration tests; iOS build remains BLOCKED |

## Full Xcode, bundle, and signing gates

| Gate | Status | Reason / required evidence |
|---|---|---|
| App-hosted XCTest on an available simulator UUID | BLOCKED | full Xcode and Simulator are unavailable |
| Fresh no-Firebase Debug simulator build | BLOCKED | `xcodebuild` is unavailable |
| Fresh no-Firebase Release device-SDK build | BLOCKED | `xcodebuild` is unavailable |
| Xcode analyze | BLOCKED | `xcodebuild` is unavailable |
| Explicit Firebase-enabled compile | BLOCKED | full Xcode and Firebase packages are unavailable; the guarded Firebase branch is not claimed compiled |
| Built app contains one root `PrivacyInfo.xcprivacy` | BLOCKED | no app bundle was produced |
| Generated privacy report/archive validation | BLOCKED | full Xcode/archive tooling is unavailable |
| Built Info retains only the location background mode | BLOCKED | no app bundle was produced |
| Strict codesign verification | BLOCKED | no signed app was produced |
| Signed Time Sensitive entitlement is true | BLOCKED | source/project wiring passes, but unsigned/static evidence is insufficient |
| Signed app has no `aps-environment` | BLOCKED | source entitlement is clean, but no signed app was produced |

## Disposable combined-UI verification

The original checkout was never written, staged, stashed, reset, or cleaned.

Original checkout fingerprint before QA:

- HEAD: `900dae7bb44a59c9ab99a2bd34904e542295666e`
- NUL-delimited porcelain-v2 hash: `57a9c3647e9e4c277dde837eb5b357ec987444c7326fa601e209f4c0af5d9552`
- NUL-delimited porcelain-v1 hash: `1ee1a5084336c0ecfeb0443bf8f6b923eb1460a17d1fddde1e7501125cab8c1a`
- Staged full-index binary diff hash: `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`
- Unstaged full-index binary diff hash: `6e9dc7f7357eaefb29353acff4a09e0532f74f26577e9c08b1d8f484a5a933e6`
- File-content/symlink hash excluding only `.git` and `.worktrees`: `cb098e33f9a9110b968787ab2d5ae2831db55939db4b2521a1869c372fb6593f`
- Expected status: modified `AggieParkPlaceApp.swift`; untracked `.claude/`

QA procedure and result:

1. Created a detached `/tmp` worktree at `c6a5148`.
2. Piped only the original checkout's full-index binary `AggieParkPlaceApp.swift` diff into `git apply --3way --index`.
3. Resolved conflicts only in the disposable worktree, then unstaged the file.
4. Required QA status was observed: exactly one unstaged `AggieParkPlaceApp.swift` edit and no staged files.
5. Preserved `GeometryReader`, `ScrollView`, adaptive top/bottom padding, and the user's compact responsive layout.
6. Preserved final neutral enforcement copy, notification delivery warnings, diagnostics disclosure, and foreground enforcement-state refresh.
7. Fresh QA scratch run: 301 tests in 24 suites passed; all 45 Swift files parsed; plist, PBX, scheme XML, and diff checks passed.
8. Full Xcode visual/build QA remained **BLOCKED**.
9. Removed only the disposable QA worktree.
10. Recomputed the original fingerprint during QA and after removal; every value above matched byte for byte both times.

The responsive overlay was deliberately not committed because it belongs to the user's dirty checkout. This result proves the layout edit and repaired notification UI can be reconciled without discarding either side.

## Physical-device acceptance matrix

Common missing context: no repaired signed build was installed in this run; iPhone model and iOS version were not recorded. The user reports that the prior failing test granted all access and the app was not force-quit. Precise Location, Background App Refresh, Focus, Scheduled Summary, and signed entitlement state were not independently observed.

| Scenario | Status | Commit | Device / iOS | Permissions / Precise / BAR | Focus / Summary | App state | Expected | Actual / privacy-safe evidence |
|---|---|---|---|---|---|---|---|---|
| Five-second test notification, app foreground | NOT RUN | `c6a5148` | Not recorded | Notifications allowed / unknown / n-a | Unknown | Foreground | One visible test notification; reminder chain unchanged | No repaired-build device observation |
| Five-second test notification, phone locked | NOT RUN | `c6a5148` | Not recorded | Notifications allowed / unknown / n-a | Unknown | Locked | One visible test notification | No repaired-build device observation |
| Real lot entry in background without force-quit | NOT RUN | `c6a5148` | Not recorded | User reports all access / unknown / unknown | Unknown | Background; user reports not force-quit | One arrival alert and Ready pay flow after accepted scheduling | Prior build produced no notification; repaired build not installed |
| Already inside a monitored lot | NOT RUN | `c6a5148` | Not recorded | Always / on / on required | Unknown | Background or foreground recovery | One validated chain, not duplicate alerts | No repaired-build device observation |
| Central-campus clean daily chain | NOT RUN | `c6a5148` | Not recorded | Always / on / on required | Record actual | Background entry | T0; durable second; Paid or second Snooze semantics | No repaired-build device observation |
| East-campus clean daily chain | NOT RUN | `c6a5148` | Not recorded | Always / on / on required | Record actual | Background entry | Same deterministic chain | No repaired-build device observation |
| West-campus clean daily chain | NOT RUN | `c6a5148` | Not recorded | Always / on / on required | Record actual | Background entry | Same deterministic chain | No repaired-build device observation |
| Location-event relaunch | NOT RUN | `c6a5148` | Not recorded | Always / on / on required | Record actual | Terminated by system, not user force-quit | Prompt-free sentinel/persistent restoration | OS relaunch not claimed |
| Upgrade and legacy-region migration | NOT RUN | `c6a5148` | Not recorded | Always / record / record | Record actual | Upgrade from prior build | Legacy IDs replaced; coverage remains | No repaired-build device observation |
| Alert banners disabled but Notification Center enabled | NOT RUN | `c6a5148` | Not recorded | Notifications authorized / record / n-a | Record actual | Foreground/background | Diagnostic warns visible but not interruptive | No repaired-build device observation |
| Sound disabled | NOT RUN | `c6a5148` | Not recorded | Notifications authorized / record / n-a | Record actual | Background | Visible notification plus sound limitation | No repaired-build device observation |
| Scheduled Summary enabled | NOT RUN | `c6a5148` | Not recorded | Notifications authorized / record / n-a | Record Summary | Background | Diagnostic reports possible delay | No repaired-build device observation |
| Time Sensitive unavailable or disabled | NOT RUN | `c6a5148` | Not recorded | Notifications authorized / record / n-a | Record actual | Background | Ordinary active notification fallback | Signed entitlement and delivery not observed |
| Permission denied or no visible destination | NOT RUN | `c6a5148` | Not recorded | Intentionally denied / record / record | Record actual | Foreground | Settings repair offered; reminder opportunity not consumed | No repaired-build device observation |
| Location authorization downgrade then recovery | NOT RUN | `c6a5148` | Not recorded | Change Always to denied/restricted then restore | Record actual | Foreground/background | Services stop safely, then reconcile after recovery | No repaired-build device observation |
| Test-notification tap neutrality/privacy | NOT RUN | `c6a5148` | Not recorded | Notifications allowed / record / n-a | Record actual | Tap test banner | No payment handoff or reminder mutation; no sensitive metadata | No repaired-build device observation |
| Signed entitlement and bundle inspection | BLOCKED | `c6a5148` | Not recorded | n-a | n-a | Signed build | Strict codesign; Time Sensitive true; no push entitlement; one root privacy manifest | No signed bundle available |

## Final on-device acceptance rule

Do not mark the original iPhone symptom fixed until a fresh signed repaired build completes at least the foreground and locked five-second tests, a real background lot entry without force-quit, and one clean daily reminder chain while recording the exact device/iOS and settings context above. A `Scheduled` diagnostic proves only that iOS accepted the request; the tester must separately record whether a banner, lock-screen item, Notification Center item, and sound were actually observed.
