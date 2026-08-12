# Changelog

This file records user-visible and operationally significant changes to University-ParkPlace.

## Unreleased

### Security

- Route payment handoff only to the pinned HTTPS AIMS Mobile Pay origin instead of first opening an unauthenticated custom URL scheme that another installed app could claim.
- Add a regression contract that prevents reintroducing the hijackable custom-scheme path.
- Require device authentication before Lock Screen actions can mark parking paid or change the durable reminder schedule.
- Remove the dormant direct client-to-Firestore adapter and implicit SDK/config activation path. Production enforcement reporting now fails closed until a separately reviewed authenticated, attested, server-validated backend is explicitly integrated.
- Track dependency lockfiles when dependencies are introduced and ignore common local signing, environment, and agent-configuration artifacts.
- Add read-only, commit-pinned GitHub verification and monthly dependency-update checks.
- Add a private, data-minimizing vulnerability-reporting policy.
- Correct privacy and verification documentation so persistent pseudonymous identifiers are not described as anonymous and obsolete entitlement expectations cannot be reused as current release guidance.

## [1.0.0] - 2026-07-25

### Highlights

- Rebuilt the parking-arrival path around deterministic UC Davis coverage, fresh-location validation, durable notification scheduling, and privacy-bounded diagnostics.
- Added a 20-second stationary-arrival confirmation gate so Core Location region callbacks act only as background wake hints and cannot directly trigger a parking reminder.
- Preserved the responsive SwiftUI interface and added a maintained Xcode project, shared scheme, app icon set, Swift package, and comprehensive automated test harness.

### Arrival and notification reliability

- Cover all 42 seeded UC Davis parking entries with 16 persistent lot anchors, one campus sentinel, and up to three dynamic search results within iOS's 20-region budget.
- Reject stale or low-quality location samples and reconcile changed, missing, and legacy monitored regions during normal and background recovery.
- Require at least three qualifying observations spanning 20 continuous seconds within 125 m of a seeded parking center. Qualifying observations must remain low-speed, accurate, recent, spatially stable, and no more than 10 seconds apart.
- Reset confirmation when movement, poor location quality, excessive displacement, a sample gap, or a nearest-site change invalidates the stationary window.
- Keep the reminder chain durable across process termination by pre-scheduling follow-ups and journaling scheduling actions transactionally.
- Diagnose notification authorization, visible-delivery settings, monitored-region health, location freshness, reminder state, and aggregate arrival-confirmation state without storing a location history.

### Reminder and enforcement safeguards

- Define stable reminder identities and make scheduling, cancellation, action handling, daily limits, and recovery deterministic across relaunches and clock/day boundaries.
- Keep the core parking reminder flow local and functional without Firebase.
- Keep enforcement reporting disabled unless Firebase is deliberately configured.
- When Firebase is configured, validate report age, location quality, proximity, reporter identity, listener lifecycle, conflict handling, deduplication, and bounded retry state.
- Document that reliable suspended or terminated enforcement alerts require a trusted push backend and are not provided by the client-only listener.

### Build, signing, and privacy

- Remove the restricted Time Sensitive Notifications capability from the checked-in base target so the app can be signed with a free Apple Personal Team; ordinary local notifications remain available.
- Declare UserDefaults reason `CA92.1` and system boot time reason `35F9.1` in the privacy manifest. System uptime is used only for elapsed-time decisions and is not persisted or transmitted.
- Keep the no-Firebase base target's collected-data declaration empty.
- Add reproducible SwiftPM, project-contract, plist, entitlement, privacy-manifest, bundle, build, analyze, and signing checks.

### Verification boundary

- A fresh release pass on 2026-07-25 completed 73 focused tests in 5 suites and the full 313-test SwiftPM suite in 24 suites with zero failures.
- App-hosted tests passed on an iPhone 17 Pro simulator with 307 tests in 24 suites; Debug compilation, Release device-SDK compilation with signing disabled, Xcode Analyze, and bundle/privacy/signing-configuration inspection also passed.
- Automated policy, state-machine, persistence, integration-contract, privacy, and repository-configuration coverage accompanies this release.
- The exact automated and Xcode evidence is recorded in `docs/testing/arrival-notification-device-checklist.md` and `docs/testing/reminder-enforcement-checklist.md`.
- Physical-iPhone highway, adjacent-road, traffic-stop, moving-in-lot, stationary-in-lot, locked-background, and visible banner/sound scenarios remain acceptance gates. An accepted local-notification request is not proof that a banner or sound was observed.
- The 125 m confirmation zones are point-centered approximations, not surveyed parking-lot polygons. A sufficiently long stop on an adjacent road can remain a residual false-positive risk.

[1.0.0]: https://github.com/MixinZh/University-ParkPlace/commit/c9b5d7de2e44f977a87537fd5dd11d468c1c540b
