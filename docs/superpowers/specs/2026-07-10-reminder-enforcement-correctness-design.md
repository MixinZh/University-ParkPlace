# Reminder and Enforcement Correctness Design

**Status:** Approved for implementation on 2026-07-10 after the arrival-reliability work.

**Goal:** Make reminder actions, day boundaries, and optional Firebase enforcement reporting behave consistently without stale actions, indefinite UI states, misleading proximity claims, or unsupported background-delivery promises.

## Scope and sequencing

This is a separate implementation unit from arrival detection. Arrival reliability is implemented and verified first. This unit then hardens the state machine and the optional enforcement-report feature without changing the parking-lot coverage algorithm.

## Confirmed defects

1. A “Paid” action from a stale notification is accepted without validating its request ID. Because the router rolls context to the current day before marking `.completed`, tapping yesterday's stale banner can mark the new day paid.
2. Thirty-minute and final interval notifications can cross midnight Pacific. Old-day cancellation occurs only when router code next runs, so a 23:50 chain can deliver an old-day reminder after midnight.
3. Firestore's write completion waits for server acknowledgement. When offline, `isReporting` can remain true indefinitely and the reporting button stays disabled even though Firestore queued the write locally.
4. The listener can prime itself from an empty or cache-only snapshot, then classify existing server documents as new when the first server snapshot arrives.
5. “Nearby” enforcement alerts are measured from campus center, not the user's current position.
6. Enforcement notifications are generated only by a process-local Firestore listener. They cannot reliably arrive after iOS suspends or terminates the app; the current documentation overstates that capability.
7. The app uses `UserDefaults` extensively but has no bundled privacy manifest declaring the required-reason API category.

## Reminder-chain identity

Every chain receives:

- a UUID `chainID`;
- a fixed Pacific `flowDay`;
- a creation timestamp;
- an expiration timestamp at the next Pacific day boundary.

Every notification includes `chainID`, `flowDay`, and a role (`initial`, `second`, or `final`) in `content.userInfo`. The persisted pending record stores the same metadata alongside the request identifier.

All actions—Paid, Remind Later, and default open—validate the notification metadata against the current chain before changing state. Unknown, malformed, stale-day, and replaced-chain actions are ignored and recorded in diagnostics. In-app actions use the current chain directly and do not need notification metadata.

The router depends on injected protocols for clock, Pacific calendar/day calculation, persistence, and notification scheduling. Production adapters use `Date`, `UserDefaults`, and `UNUserNotificationCenter`; tests use deterministic in-memory implementations.

## Day-boundary behavior

The parking day remains fixed to `America/Los_Angeles`.

- T0 may start at any time before midnight.
- A 30-minute or final reminder is scheduled only when its intended delivery date is earlier than the next Pacific day boundary.
- If a follow-up would cross the boundary, it is omitted and the chain expires at midnight.
- Pending old-day requests are cancelled during launch, foreground entry, background location relaunch, and before every router mutation.
- Notification triggers use absolute dates derived from the injected clock so tests can prove daylight-saving and midnight behavior.

This preserves the documented one-chain-per-day rule and prevents yesterday's reminder from appearing in a new parking day.

## Scheduling transactions

Chain state and notification scheduling become a small transaction:

1. Preflight notification delivery readiness.
2. Create candidate chain metadata.
3. Schedule T0.
4. Persist the chain only after T0 scheduling succeeds.
5. Schedule an eligible follow-up and persist its identifier.
6. If T0 fails, remove any follow-up created by the same attempt and leave the router eligible for another region event.
7. If only a follow-up fails, retain the delivered T0 chain, record the error, and keep the in-app Paid control available.

This prevents a malformed or failed notification request from silently consuming the user's entry for the day.

## Enforcement submission state

Replace the single `isReporting` flag with:

- `idle`;
- `queued(documentID, queuedAt)`;
- `acknowledged(documentID, acknowledgedAt)`;
- `failed(message)`.

`addDocument` returns a document reference immediately. The UI transitions from the short in-flight state to `queued` as soon as Firestore accepts the local write and re-enables the button after the submission cooldown. Server completion later changes the status to acknowledged or failed. The cooldown begins when the local write is queued, preventing repeated offline taps without waiting indefinitely for a network acknowledgement.

The UI uses honest copy: “Report queued—will send when online” or “Report sent.” A failed server acknowledgement does not permanently disable the button.

## Enforcement snapshot priming

The listener tracks whether it has received its first server-backed snapshot:

- Cache-only snapshots update visible recent reports but never generate alerts and do not complete priming.
- The first non-cache snapshot populates the seen-key map and completes priming without generating alerts.
- Only later `.added` changes can count as new.
- Seen keys continue to expire with the recent-report window.

This avoids backlog notifications while keeping the existing bounded query.

## User-relative proximity

Display and local-alert decisions are separated:

- A report within the campus reporting radius can appear in the in-app campus feed.
- A local “nearby” alert requires a fresh valid user coordinate and a report within 2 km of that coordinate.
- If no fresh user coordinate exists, the feed can update but no “nearby” notification is scheduled.
- The user's own reports remain excluded from social-proof counts and alerts.

`TicketManager` receives a location-provider abstraction rather than reaching through global mutable state. Tests supply deterministic coordinates.

## Background-delivery contract

The client-only Firestore listener is explicitly foreground/best-effort:

- Documentation and UI no longer promise enforcement-report alerts while the app is suspended or terminated.
- The listener can update and alert while the process is active.
- True background enforcement alerts require a trusted backend or Cloud Function that sends APNs/FCM notifications. That external service, credentials, server deployment, and Firestore security-rule work are outside this local repair.

The parking-arrival notification remains fully local and is not affected by this limitation.

## Privacy manifest

Add `AggieParkPlace/PrivacyInfo.xcprivacy` to the app target's resources with:

- `NSPrivacyTracking = false`;
- an empty tracking-domain list;
- an empty collected-data list for the base app configuration;
- `NSPrivacyAccessedAPICategoryUserDefaults` reason `CA92.1`, because the app stores only app-private operational and reminder state.

If Firebase is added for a distributed build, its SDK-provided manifests remain responsible for Firebase's own required-reason API usage, and the app's App Store privacy disclosures must match the enabled enforcement-report data collection.

## Testing

Automated reminder tests must prove:

- a current-chain Paid action completes the chain;
- a stale request ID, stale day, malformed payload, or replaced chain cannot mark Paid or schedule reminders;
- a 23:50 T0 does not create a next-day 00:20 reminder;
- normal daytime T0, 30-minute, and final scheduling uses the intended absolute dates;
- daylight-saving transitions use Pacific calendar boundaries correctly;
- T0 scheduling failure rolls back the attempted chain;
- follow-up failure retains a valid active T0 chain and records the error;
- old-day pending requests are cancelled at every lifecycle entry point.

Automated enforcement tests must prove:

- offline/local acceptance leaves the button recoverable and shows queued state;
- acknowledgement and failure update state correctly;
- a cache-only and first server snapshot never generate backlog alerts;
- a later new nearby report generates one alert;
- a report near campus but farther than 2 km from the user does not alert;
- no fresh user location means no proximity alert;
- cooldown and seen-key pruning remain bounded.

Manifest verification must lint the plist and confirm the built app bundle contains `PrivacyInfo.xcprivacy`.

## Failure handling

- Malformed notification metadata is ignored safely and recorded.
- Persistence corruption resets only the invalid chain and cancels its known pending IDs.
- Firestore unavailability leaves enforcement reporting disabled without affecting arrival reminders.
- Listener errors preserve the last valid feed and expose a recoverable status.
- A missing fresh location suppresses only the proximity alert, not the campus feed.

## Out of scope

- Deploying Cloud Functions, APNs, FCM, or Firestore security rules.
- Guaranteeing enforcement alerts while the app process is suspended or terminated.
- Changing campus coordinates, payment provider, or the visual design system.

## Acceptance criteria

The implementation is accepted when:

1. No stale notification can mutate a current-day chain.
2. No reminder created for one Pacific day is delivered during the next day.
3. Notification scheduling failures cannot silently consume the day's arrival.
4. Offline reporting never leaves its button indefinitely disabled.
5. Existing server reports never produce false “new report” alerts during listener priming.
6. “Nearby” alerts are relative to a fresh user location.
7. User-facing documentation accurately states the client-only enforcement background limitation.
8. The privacy manifest is valid and included in the built product.
9. Automated tests and Debug/Release builds pass.

## Apple references

- [Scheduling local notifications](https://developer.apple.com/documentation/usernotifications/scheduling-a-notification-locally-from-your-app)
- [Notification settings](https://developer.apple.com/documentation/usernotifications/unnotificationsettings)
- [Privacy manifest files](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files)
- [Required-reason API declarations](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
