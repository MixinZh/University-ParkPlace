# Arrival Notification Verification Checklist

## 2026-07-13 highway false-positive repair

The 250 m Core Location regions are wake hints only. They must not schedule an arrival reminder. One wake starts a maximum 90-second confirmation session; duplicates do not extend it. Confirmation requires at least three qualifying observations spanning 20 continuous seconds, with no sample gap over 10 seconds and no displacement over 25 m. Every qualifying observation must be 0–10 seconds old, have positive horizontal accuracy no worse than 35 m, have valid speed no greater than 1.5 m/s with speed accuracy no worse than 2 m/s, and be within 125 m of one of the 42 seeded centers.

The catalog uses point-centered circles rather than surveyed parking polygons. Automated tests prove the gate and routing boundary, but the highway/adjacent-road and real-lot rows below remain physical-device acceptance gates.

### Current automated and Xcode verification

Reverified on 2026-08-12 from `codex/security-hardening-2026-08-12` after the security remediation:

| Check | Status | Evidence |
|---|---|---|
| Fresh complete SwiftPM suite | PASS | 320 tests in 24 suites, zero failures |
| App-hosted tests | PASS | iPhone 17 Pro simulator on iOS 26.5; 315 named tests / 342 parameterized executions, zero failures |
| Debug simulator compilation | PASS | Fresh generic-simulator build and hosted-test build succeeded |
| Release generic-device compilation | PASS | `Release-iphoneos` build succeeded with signing disabled |
| Xcode analyze | PASS | Debug generic iOS Simulator analyze succeeded |
| Static repository validation | PASS | All 45 tracked Swift files parsed; PBX project, Info plist, entitlement, privacy manifest, and shared scheme linted; `git diff --check` passed |
| Built bundle/privacy/signing | PASS | Strict ad-hoc simulator codesign; empty entitlements; `UIBackgroundModes = [location]`; exactly one root privacy manifest declaring UserDefaults `CA92.1` plus system boot time `35F9.1`; no backend configuration |
| Physical notification behavior | BLOCKED | Requires the signed-iPhone highway and real-lot matrix below |

## Historical 2026-07-11 reliability evidence

The historical snapshot below was verified at implementation commit `57b785c388ca27eda8379b48e5cc70603901a7f9`. Its old test counts and Xcode availability describe that run, not the 2026-07-13 stationary-confirmation repair.

> The Time Sensitive capability expectations in this historical snapshot are
> superseded. The current checked-in target must omit both the Time Sensitive
> and push entitlements.

### Evidence boundary

The repaired policies, persistence, project wiring, and combined responsive-layout source were verified locally. This Mac uses Command Line Tools (`/Library/Developer/CommandLineTools`) with Swift 6.3.3; `xcodebuild` exits 1 because full Xcode is unavailable. Simulator builds, app-hosted tests, signed bundle inspection, and physical-iPhone behavior are therefore **BLOCKED**, not passed.

The user's pre-repair report is a baseline only: permissions were granted, the app remained in the app switcher (it was not force-quit), and no parking-entry notification appeared. That report does not validate the repaired build.

### Automated and static results

| Check | Status | Evidence |
|---|---|---|
| Fresh focused diagnostics/configuration suites | PASS | 41 tests passed in new scratch path `/tmp/aggie-arrival-swiftpm.y4NtpF` |
| Fresh complete Swift package suite | PASS | 103 tests in 8 suites passed |
| Test inventory | PASS | 103 tests listed from the same scratch build |
| Swift package platforms | PASS | macOS 13 and iOS 15 |
| All Swift syntax | PASS | Every repository Swift file parsed |
| Project, Info, entitlement plists | PASS | `plutil -lint` reported OK |
| Shared scheme XML | PASS | `xmllint --noout` exited 0 |
| Aggregate/current/staged diff checks | PASS | All exited 0; no machine-specific path entered tracked changes |
| Entitlement/project graph | PASS | App Debug/Release only, one group-only entitlement, Time Sensitive capability enabled, no Push/APNs expansion |
| Responsive-layout overlay | PASS | User patch combined with warnings/diagnostics in a detached `/tmp` worktree; all 103 tests and static gates passed |
| Original checkout preservation | PASS | `git status --porcelain=v2 -z \| shasum -a 256` = `475b15777c6af10329be4828907577c40c94d28f5f4460857682fbd4f73443eb`; unstaged full-index binary diff = `6e9dc7f7357eaefb29353acff4a09e0532f74f26577e9c08b1d8f484a5a933e6`; staged diff = `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`. The same commands matched before overlay, before removal, after removal, and during final review. |

The Swift package linker emits a known environment warning because the Command Line Tools Testing framework targets macOS 14 while the package declares macOS 13. Tests execute successfully on this macOS host; this is not evidence of a warning-free iOS app build.

### Full Xcode and signing gates

| Check | Status | Required evidence |
|---|---|---|
| App-hosted `AggieParkPlaceTests` | BLOCKED | Full Xcode 16+, actual simulator UUID, fresh DerivedData |
| Debug simulator build | BLOCKED | Successful `xcodebuild` with signing disabled |
| Release device compilation | BLOCKED | Successful generic iOS build with signing disabled |
| Analyze | BLOCKED | Successful Xcode analyze action |
| Firebase-free conditional build | BLOCKED | Full Xcode build without Firebase products |
| Historical signed entitlement (superseded) | BLOCKED | At that commit only, evidence expected Time Sensitive true and no `aps-environment`; current builds must show both capabilities absent |
| Built Info.plist | BLOCKED | App bundle retains `UIBackgroundModes = [location]` |

## Physical iPhone matrix

For each future run, record the exact commit, iPhone model/iOS, Always/Precise permissions, Background App Refresh, notification destinations, Focus/Scheduled Summary, app state, expected result, visibly observed result, and privacy-safe diagnostics. “Request scheduled” and “notification visibly observed” are separate outcomes.

| Scenario | Status | Expected repaired behavior |
|---|---|---|
| Fresh install; grant Notifications, Precise, and Always Location | BLOCKED | Permissions/settings become ready without consuming a reminder |
| Five-second test while app is foregrounded | BLOCKED | Direct test request accepted and a visible foreground notification appears |
| Five-second test while phone is locked | BLOCKED | Lock Screen notification appears according to current settings |
| Normal-speed highway pass beside monitored regions | BLOCKED | Region diagnostics may record a wake; movement resets confirmation and no arrival request is scheduled |
| Stop-and-go traffic or traffic-light stop under 20 seconds | BLOCKED | No arrival request is scheduled; resumed movement resets the low-motion window |
| Moving through a parking lot | BLOCKED | No arrival request is scheduled until stationary evidence independently reaches the threshold |
| Stationary in a real lot for less than 20 seconds | BLOCKED | No arrival request is scheduled |
| Stationary in a real lot at exactly/over 20 seconds | BLOCKED | With at least 3 qualifying samples and no gap over 10 seconds, exactly one arrival request is scheduled and visibly delivered |
| Background locked-device lot entry without force-quit | BLOCKED | One bounded confirmation session runs, then one arrival request is scheduled and visibly delivered after confirmation |
| App opened while already inside a lot | BLOCKED | A fresh near-site fix starts the same 20-second confirmation gate; no direct containment bypass exists |
| Aggregate confirmation diagnostics | BLOCKED | Candidate, quality wait, stationary start, reset, timeout/cancel, and confirm states are visible without coordinates, exact speed, site IDs/names, or region IDs |
| Central seeded lot | BLOCKED | Arrival works on an isolated clean chain/day |
| Eastern seeded lot | BLOCKED | Arrival works on a different isolated clean chain/day |
| Western seeded lot | BLOCKED | Arrival works on a different isolated clean chain/day |
| Genuine Core Location relaunch | BLOCKED | Prompt-free persistent recovery and state probes execute |
| Upgrade from legacy regions | BLOCKED | Diagnostics: sentinel 1, persistent 16, total <=20, obsolete 0, failures 0 |
| Banners disabled/no visible destination | BLOCKED | No chain consumed; repair guidance shown; retry remains eligible |
| Sound disabled | BLOCKED | Visible silent fallback and matching diagnostic limitation |
| Scheduled Summary / Time Sensitive disabled | BLOCKED | Ordinary/summary fallback and matching diagnostic limitation |
| Location authorization downgrade and recovery | BLOCKED | Services stop on downgrade and reconcile after recovery |
| Diagnostic notification tap | BLOCKED | No parking stage, pending ID, paid state, or cancellation mutation |
| Force-quit control case | BLOCKED | New region relaunch is not expected until the app is reopened; already-scheduled local notifications remain OS-owned |

No row above may be promoted to PASS from unit/static evidence alone.
