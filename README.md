# University-ParkPlace
Please read the disclaimer and licensing information before use.
License: Non-Commercial (UPP-NC-1.0 with an Anthropic exclusion). 
Commercial use requires a separate license – contact: <mixinzh@outlook.com>.

This is a Swift-based iOS app that sends arrival alerts using geofencing, so students do not forget to pay for parking. The core parking reminder flow runs on device. Shared enforcement reporting fails closed: no production network backend ships, and adding a client SDK or configuration file does not enable it. No analytics are included.
Compared to Shortcuts on iPhone and other reminder apps, deterministic campus coverage and location validation reduce false positives, and the app updates monitored regions without requiring users to select a lot manually.
It ships with UC Davis as the example campus. You can adjust it to make it suitable for any other campus by changing a few constants. 

Latest update: highway false-positive prevention with 20-second stationary-arrival confirmation, deterministic seeded-lot coverage, prompt-free background geofence recovery, notification-delivery diagnostics, and hardened external-action and backend boundaries.

See [CHANGELOG.md](CHANGELOG.md) for the versioned release history and remaining validation boundaries. The current review evidence is in [docs/security/2026-08-12-security-audit.md](docs/security/2026-08-12-security-audit.md). Report suspected vulnerabilities privately using [SECURITY.md](SECURITY.md).

## Goal & Flow
The goal of this app is to remind users to pay when they arrive in a campus lot, then request follow-up reminders if they ignore the first one. The current region budget is deterministic: 1 campus sentinel, 16 persistent seeded-lot anchors, and up to 3 dynamic search results (20 regions total). The 16 anchors cover all 42 seeded UC Davis parking entries in the built-in catalog.

The 250 m monitored lot regions are background wake hints, not proof that the user parked. A reminder becomes eligible only after at least three qualifying observations span 20 continuous seconds within 125 m of a seeded parking center. Each observation must be no more than 10 seconds old, have horizontal accuracy no worse than 35 m, speed no greater than 1.5 m/s with speed accuracy no worse than 2 m/s, no sample gap over 10 seconds, and no displacement over 25 m from the first low-motion point. A highway-speed pass therefore cannot directly fire the parking notification.

When those validated arrival conditions are met, the app asks iOS to deliver the first alert and pre-schedules the second reminder for 30 minutes later so it survives process death. Paid cancels that pending reminder. Remind me later on the first alert keeps it scheduled; tapping Remind me later on the second notification schedules a final reminder 30 minutes after that action. Merely ignoring the second notification does not create a final reminder. There is only one chain per day, assuming that all users use a day pass that allows parking in all lots.

The parking reminder flow is local. If users tap the alert, the app hands users off to the AIMS Mobile Pay website; if users' campus uses another provider, change accordingly.
Shared enforcement reporting is intentionally unavailable in the production app. `TicketManager` retains the local policy interface, but it fails closed without a trusted backend and never sends or listens for reports in the checked-in target. A future implementation must use authenticated and attested requests, server-side validation, server-enforced rate limiting and retention, read minimization, and bounded client state. If a future design processes location, server timestamp, and pseudonymous app-generated reporter ID, treat the persistent identifier as linkable data and update `PrivacyInfo.xcprivacy` plus the App Store Connect privacy disclosures before distribution.

## Files and main pieces
- AppCoordinator: wires up the shared GeoManager instance.  
**UI:**  
- ContentView: title, permission hints, a “Refresh lots now” button, status text, and the payment control panel.  
- PayControlsView: “Open AIMS Mobile Pay,” “I paid,” “Remind me later.”  
- LoadingButton, StatusBar, StatusPill, and a small pressable button style.  
**Location and geofencing:**  
- GeoManager: the singleton that owns CLLocationManager, discovers lot coordinates, starts/stops geofences, and manages permissions, precision mode, and UI state.  
**Notifications and flow control:**  
- GeofenceEventRouter: decides when an alert chain can start, schedules follow-ups, enforces a daily cap and a small global throttle.  
- NotificationHandler: registers categories, posts notifications, responds to button taps and banner taps.

**Enforcement reporting boundary:**
- TicketManager: keeps enforcement controls unavailable unless an explicitly reviewed backend is injected. Production composition passes an explicit `nil` backend, and the repository ships no direct client-to-datastore adapter.

## Constants you will change for another campus
- campusCenter: latitude and longitude of your campus center.  
- campusLatRange and campusLonRange: bounding box that keeps search results on campus.  
- campusSearchSpan: MKLocalSearch span; smaller span means fewer off-campus results.  
- Region radii: the sentinel prefers 2,500 m and lot regions prefer 250 m; both are clamped to the device's reported maximum.
- Arrival confirmation: 20 seconds, at least 3 qualifying observations, 125 m seeded-center radius, 35 m maximum horizontal uncertainty, 1.5 m/s maximum speed, 2 m/s maximum speed uncertainty, 10-second maximum sample gap, and 25 m maximum displacement.
- excludedCoordinates: list of coordinates to exclude (for example, nearby grocery store or mall lots that are free).

## How the app discovers and monitors lots
On a normal foreground start, `GeoManager.refreshLotsAndRegions()` restores the deterministic seeded catalog and may run an MKLocalSearch for "parking" centered on `campusCenter` and constrained by `campusSearchSpan`.

Search results are limited to `campusLatRange` and `campusLonRange`; exclusions and locations already covered by the persistent anchors are removed. At most 3 deterministic dynamic results supplement the 16 persistent anchors. A location-triggered background relaunch restores the sentinel and persistent anchors without searching, prompting, or depending on a fresh network response.

For the campus sentinel, iOS can activate the app for region events. The large sentinel region around campus is kept armed when authorization and the system region budget permit. Subject to iOS lifecycle policy, a region event may wake or relaunch the app. Background recovery is prompt-free and persistent-only.
When users enter the sentinel, the app refreshes lots and briefly turns on precision mode.  
- Most of the time, Core Location runs in a light mode. A non-sentinel region entry or inside-state callback starts one bounded 90-second confirmation session and unfiltered high-accuracy updates; duplicate callbacks do not extend that session.
- Region callbacks never route a reminder directly. Movement, poor spatial evidence, a sample gap, excessive displacement, or a nearest-site change resets the low-motion window. Only a confirmed 20-second stationary window reaches notification preflight and the durable reminder router.
- Opening the app while already parked uses the same confirmation gate. A fresh foreground fix near a seeded center can start confirmation, but it cannot bypass the 20-second requirement.

## The alert chain
We use GeofenceEventRouter as a gatekeeper, so it stores minimal state in UserDefaults.  
After T0 and its 30-minute second reminder are accepted by iOS, we provide two options: Paid ends the chain and cancels the pending reminder, while Remind me later keeps that durable reminder scheduled. Because both actions change durable reminder state, iOS requires device authentication before accepting them from the Lock Screen. If the second reminder is delivered and the user snoozes again, the app schedules the final reminder for 30 minutes after that action. Merely dismissing or ignoring the second reminder does not schedule a final one. Any “Paid” action ends the flow and cancels pending follow-ups. Tapping the banner opens AIMS Mobile Pay but keeps follow-up reminders scheduled because the user may not have paid yet.
In the app, `payFlowActive` flips the payment controls panel from “Locked” to “Ready.” Users can also mark “I paid” in the app, which ends the chain.  
There is one chain per day. If users leave and re-enter multiple lots, it will not spam users.

The app opens the pinned HTTPS AIMS Mobile Pay website in the browser. It deliberately avoids the unverified custom URL scheme because another installed app could claim that scheme and impersonate the payment destination. Replace the pinned HTTPS origin if users' campus uses another provider.

## Permissions, background, notifications, and diagnostics
On first launch, the app asks for When In Use location. From the foreground it can request Always Location so region events can wake the app in the background. Reliable new region-triggered arrival detection requires Always Location, Precise Location, notifications, Background App Refresh, and that the app was not force-quit. If permission is denied or no visible notification destination is enabled, the UI links to Settings and does not consume the reminder opportunity.

If the system launches the app because of a location event, AppDelegate wires the CLLocationManager to the shared GeoManager, restores the sentinel plus persistent anchors, and queries their state without displaying permission prompts. iOS does not relaunch an app for new region events after the user explicitly force-quits it; reopen the app once to resume monitoring. A force-quit does not cancel local notifications that were already scheduled with the system.

The collapsed **Diagnostics** panel shows the last observed authorization, precision, notification destinations, region counts, failures, fix freshness, aggregate arrival-confirmation state, reminder stage, and typed scheduling results. Arrival diagnostics contain state labels only; they do not persist coordinates, exact speed, site identity, region identity, or location history. **Send test notification** creates an isolated five-second local notification and does not change the parking reminder chain. “Scheduled” means the notification request was accepted by iOS; it does not prove that a banner was visibly observed.

The checked-in base target omits the restricted Time Sensitive Notifications capability so it can be signed and installed with a free Apple Personal Team. It uses ordinary active local notifications instead. A paid Developer Program team can deliberately add the Time Sensitive entitlement and Xcode capability; the notification adapter already falls back to ordinary active delivery whenever Time Sensitive delivery is unavailable. Disabled banners, sound, or Scheduled Summary can change when and how a notification is seen, and the diagnostics panel reports those available settings. Focus can also affect visibility, but the app cannot diagnose the active Focus state.

## Required setup to build and run
Open `AggieParkPlace.xcodeproj` in Xcode.

To run on your iPhone:
- Connect the iPhone to your Mac and trust the computer on the phone.
- In Xcode, open the `AggieParkPlace` target, then go to `Signing & Capabilities`.
- Select your Apple ID team and keep `Automatically manage signing` enabled.
- A free Personal Team works with the checked-in base target; do not add the Time Sensitive Notifications capability because Apple does not provision it for Personal Teams.
- If Xcode asks, change the bundle identifier to something unique under your account.
- Select your iPhone as the run destination and press `Cmd + R`.
- If prompted, enable Developer Mode on the iPhone in `Settings > Privacy & Security > Developer Mode`, restart the phone, then run again.
- On first launch, allow notifications and location. For new background region-triggered arrival detection, grant `Always` location access with Precise Location and Background App Refresh enabled. Background the app for testing; do not force-quit it.

Choose something modern (iOS 15 or later is typical). The code uses SwiftUI and modern Core Location.  
**Info.plist:**  
- `NSLocationWhenInUseUsageDescription`  
- `NSLocationAlwaysAndWhenInUseUsageDescription`

**Future enforcement backend security gate:**
- Do not connect the app directly to a shared client-readable datastore or rely on in-memory throttles as an abuse control.
- Require authenticated users, attested app or device requests, least-privilege authorization, server-authoritative timestamps, schema and campus checks, fresh-location and proximity checks, server-side validation and rate limiting, bounded queries and client state, retention limits, and emulator-backed access-policy tests.
- Threat-model the backend, version its access policy with the app, minimize report reads, and independently test abuse, replay, relaunch, enumeration, and denial-of-service paths.
- Before processing location, server timestamp, or a persistent pseudonymous app-generated reporter ID, update `PrivacyInfo.xcprivacy`, the App Store Connect privacy disclosures, retention documentation, and user-facing consent.

The checked-in `PrivacyInfo.xcprivacy` keeps an empty collected-data declaration because the target has no production reporting backend. It declares UserDefaults for app state and Apple's `35F9.1` system-boot-time reason because the arrival gate uses `systemUptime` only to measure elapsed time inside the app; the raw boot time is not persisted or sent off-device. Adding a network SDK or configuration file does not activate enforcement reporting; production composition still passes an explicit `nil` backend, while the local parking reminder flow continues to work.

## Exclusions and false positives
Arrival zones are point-centered circles around the 42 seeded catalog points, not surveyed parking-lot polygons. The 125 m confirmation radius plus low-motion checks greatly reduces pass-by notifications, but it cannot mathematically distinguish every adjacent road, traffic queue, or non-parking stop. The physical-device highway and real-lot matrix in `docs/testing/arrival-notification-device-checklist.md` remains the acceptance gate.

One exclusion is baked in the example to avoid a Trader Joe’s lot that is not part of UC Davis parking:  
latitude: 38.547401850985445  
longitude: -121.76088731557454  
You can add more if your campus is surrounded by free retail lots. This is just an example.

## Anthropic exclusion

The [license notice](LICENSE) reserves rights against Anthropic and its
affiliates, including for scraping, model training and evaluation.
Third-party materials retain their own terms.
