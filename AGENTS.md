# University-ParkPlace project guide

## Canonical project

- This repository root is the single canonical checkout.
- Open `AggieParkPlace.xcodeproj` in this directory to build and install the app.
- Do not look for or install from a copy under `.worktrees/`; completed repair worktrees should be removed.
- The app scheme and target are both named `AggieParkPlace`.

## Current status

- `main` contains the parking-arrival notification repair, durable reminder flow, enforcement-report safeguards, diagnostics, privacy manifest, and the responsive `GeometryReader`/`ScrollView` layout.
- SwiftPM verification covers 320 tests in 24 suites. Keep the full suite green after code or project-file changes.
- Physical iPhone notification delivery is still an acceptance gate, not an automated PASS. Use `docs/testing/reminder-enforcement-checklist.md` and `docs/testing/arrival-notification-device-checklist.md`.
- The project intentionally ships no production enforcement backend. `ProductionEnforcementConfiguration.backend` is explicitly `nil`; adding a client SDK or configuration file must not activate reporting. Any future backend requires a separate threat model, authenticated and attested requests, server-side authorization, validation, rate limiting, bounded reads/state, versioned access-policy tests, and matching privacy disclosures.

## Files that belong to the maintained project

- `AggieParkPlace.xcodeproj` — Xcode project to open.
- `AggieParkPlaceApp.swift` and `TicketManager.swift` — app composition/UI and the fail-closed enforcement boundary.
- `AggieParkPlace/` — Info, assets, entitlements, privacy manifest, diagnostics, notification, and reminder adapters.
- `Sources/AggieParkPlaceCore/` — testable parking, location, reminder, and enforcement core.
- `Tests/AggieParkPlaceCoreTests/` and `Package.swift` — automated verification harness.
- `docs/`, `README.md`, `LICENSE`, and `DISCLAIMERS` — design, verification, setup, and legal records.
- `docs/security/2026-08-12-security-audit.md` and `SECURITY.md` — current security evidence, trust boundaries, and private reporting guidance.

Do not commit `.claude/`, `.DS_Store`, `.Rhistory`, Xcode `xcuserdata`, build output, or local worktree contents.

## Verification expectations

Before declaring a change ready:

1. Run the focused and full SwiftPM suites from a fresh scratch directory.
2. Parse all tracked Swift files and lint the PBX project, Info plist, entitlements, privacy manifest, and shared scheme.
3. With full Xcode configured, run hosted tests plus Debug, Release, analyze, bundle/privacy, and signing checks.
4. For notification changes, complete the signed-device matrix. An accepted notification request is not proof that a banner or sound was observed.

## User-interaction gates

- If macOS, Xcode, Keychain, or the connected iPhone displays a prompt that only the user can approve—such as a codesign Keychain-password request, Developer Mode, developer-profile trust, device trust, or license acceptance—stop automated retries and polling immediately.
- Tell the user exactly what to approve and wait for their confirmation before continuing. Do not consume time or tokens repeatedly checking a task that cannot progress until the user completes the prompt.

## Installing on an iPhone

1. Open `AggieParkPlace.xcodeproj` from this directory.
2. Accept the Xcode license if Xcode requests it.
3. Select the `AggieParkPlace` scheme, choose the connected iPhone, and select a signing team.
4. Run the app, then enable Notifications, Always Location, Precise Location, and Background App Refresh.
5. Background the app for real lot-entry testing; do not force-quit it.
