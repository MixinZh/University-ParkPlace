# University-ParkPlace
Please read the disclaimer and licensing information before use.
License: Non-Commercial (UPP-NC-1.0). 
Commercial use requires a separate license – contact: <mixinzh@outlook.com>.

This is a Swift-based iOS app that sends arrival alerts using geofencing, so students do not forget to pay for parking. The core parking reminder flow runs on device. Optional enforcement reporting uses Firebase Firestore only when Firebase packages and `GoogleService-Info.plist` are added; otherwise that feature is disabled. No analytics are included.
Compared to Shortcuts on iPhone and other reminder apps, deterministic campus coverage and location validation reduce false positives, and the app updates monitored regions without requiring users to select a lot manually.
It ships with UC Davis as the example campus. You can adjust it to make it suitable for any other campus by changing a few constants. 

Latest update: deterministic seeded-lot coverage, prompt-free background geofence recovery, notification-delivery diagnostics, and optional Firebase-backed enforcement reporting.

## Goal & Flow
The goal of this app is to remind users to pay when they arrive in a campus lot, then request follow-up reminders if they ignore the first one. The current region budget is deterministic: 1 campus sentinel, 16 persistent seeded-lot anchors, and up to 3 dynamic search results (20 regions total). The 16 anchors cover all 42 seeded UC Davis parking entries in the built-in catalog.

When validated arrival conditions are met, the app asks iOS to deliver the first alert and pre-schedules the second reminder for 30 minutes later so it survives process death. Paid cancels that pending reminder. Remind me later on the first alert keeps it scheduled; tapping Remind me later on the second notification schedules a final reminder 30 minutes after that action. Merely ignoring the second notification does not create a final reminder. There is only one chain per day, assuming that all users use a day pass that allows parking in all lots.

The parking reminder flow is local. If users tap the alert, the app hands users off to the AIMS Mobile Pay website; if users' campus uses another provider, change accordingly.
Optional enforcement reporting lets users report nearby parking enforcement. Firebase reporting sends location, server timestamp, and pseudonymous app-generated reporter ID. “Nearby” means within 2 km using a user-location fix no older than 30 seconds and no worse than 100 m horizontal accuracy. Enforcement alerts use a client-only, process-active listener and are best effort while the app process is active. Reliable delivery while the app is suspended or terminated requires a trusted server that sends APNs or FCM pushes; that backend is out of scope.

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

**Optional enforcement reporting:**
- TicketManager: sends and listens for recent enforcement reports through Firestore when Firebase is configured. It filters reports by age and distance, ignores the current user's own reports for alerts, and throttles local warning notifications while the process-active listener is running.

## Constants you will change for another campus
- campusCenter: latitude and longitude of your campus center.  
- campusLatRange and campusLonRange: bounding box that keeps search results on campus.  
- campusSearchSpan: MKLocalSearch span; smaller span means fewer off-campus results.  
- Region radii: the sentinel prefers 2,500 m and lot regions prefer 250 m; both are clamped to the device's reported maximum.
- excludedCoordinates: list of coordinates to exclude (for example, nearby grocery store or mall lots that are free).

## How the app discovers and monitors lots
On a normal foreground start, `GeoManager.refreshLotsAndRegions()` restores the deterministic seeded catalog and may run an MKLocalSearch for "parking" centered on `campusCenter` and constrained by `campusSearchSpan`.

Search results are limited to `campusLatRange` and `campusLonRange`; exclusions and locations already covered by the persistent anchors are removed. At most 3 deterministic dynamic results supplement the 16 persistent anchors. A location-triggered background relaunch restores the sentinel and persistent anchors without searching, prompting, or depending on a fresh network response.

For the campus sentinel, iOS can activate the app for region events. The large sentinel region around campus is kept armed when authorization and the system region budget permit. Subject to iOS lifecycle policy, a region event may wake or relaunch the app. Background recovery is prompt-free and persistent-only.
When users enter the sentinel, the app refreshes lots and briefly turns on precision mode.  
- Most of the time, we let Core Location run in a light mode. When users are near campus or near a monitored lot, the app will enable background updates, raise accuracy, set an automotive activity type, and run for ~90–120 seconds.  
If during that window a fresh, accurate location fix shows users are already inside a lot region, the app requests the “you are in a UC Davis parking lot” alert, flips the pay flow to active after scheduling succeeds, and ends precision mode early.

## The alert chain
We use GeofenceEventRouter as a gatekeeper, so it stores minimal state in UserDefaults.  
After T0 and its 30-minute second reminder are accepted by iOS, we provide two options: Paid ends the chain and cancels the pending reminder, while Remind me later keeps that durable reminder scheduled. If the second reminder is delivered and the user snoozes again, the app schedules the final reminder for 30 minutes after that action. Merely dismissing or ignoring the second reminder does not schedule a final one. Any “Paid” action ends the flow and cancels pending follow-ups. Tapping the banner opens AIMS Mobile Pay but keeps follow-up reminders scheduled because the user may not have paid yet.
In the app, `payFlowActive` flips the payment controls panel from “Locked” to “Ready.” Users can also mark “I paid” in the app, which ends the chain.  
There is one chain per day. If users leave and re-enter multiple lots, it will not spam users.

The app opens the AIMS Mobile Pay website in the browser as I couldn’t find the universal link for opening the AMP app; replace this if users' campus uses another provider.

## Permissions, background, notifications, and diagnostics
On first launch, the app asks for When In Use location. From the foreground it can request Always Location so region events can wake the app in the background. Reliable new region-triggered arrival detection requires Always Location, Precise Location, notifications, Background App Refresh, and that the app was not force-quit. If permission is denied or no visible notification destination is enabled, the UI links to Settings and does not consume the reminder opportunity.

If the system launches the app because of a location event, AppDelegate wires the CLLocationManager to the shared GeoManager, restores the sentinel plus persistent anchors, and queries their state without displaying permission prompts. iOS does not relaunch an app for new region events after the user explicitly force-quits it; reopen the app once to resume monitoring. A force-quit does not cancel local notifications that were already scheduled with the system.

The collapsed **Diagnostics** panel shows the last observed authorization, precision, notification destinations, region counts, failures, fix freshness, reminder stage, and typed scheduling results. **Send test notification** creates an isolated five-second local notification and does not change the parking reminder chain. “Scheduled” means the notification request was accepted by iOS; it does not prove that a banner was visibly observed.

The app uses Time Sensitive content only when the signed Time Sensitive entitlement is present and the current setting is enabled. Otherwise it falls back to an ordinary active notification. Disabled banners, sound, or Scheduled Summary can change when and how a notification is seen, and the diagnostics panel reports those available settings. Focus can also affect visibility, but the app cannot diagnose the active Focus state.

## Required setup to build and run
Open `AggieParkPlace.xcodeproj` in Xcode.

To run on your iPhone:
- Connect the iPhone to your Mac and trust the computer on the phone.
- In Xcode, open the `AggieParkPlace` target, then go to `Signing & Capabilities`.
- Select your Apple ID team and keep `Automatically manage signing` enabled.
- If Xcode asks, change the bundle identifier to something unique under your account.
- Select your iPhone as the run destination and press `Cmd + R`.
- If prompted, enable Developer Mode on the iPhone in `Settings > Privacy & Security > Developer Mode`, restart the phone, then run again.
- On first launch, allow notifications and location. For new background region-triggered arrival detection, grant `Always` location access with Precise Location and Background App Refresh enabled. Background the app for testing; do not force-quit it.

Choose something modern (iOS 15 or later is typical). The code uses SwiftUI and modern Core Location.  
**Info.plist:**  
- `NSLocationWhenInUseUsageDescription`  
- `NSLocationAlwaysAndWhenInUseUsageDescription`

**Optional Firebase enforcement reporting:**
- Add the current Firebase Apple SDK products `FirebaseCore` and `FirebaseFirestore`.
- Add `GoogleService-Info.plist` to the app target.
- Configure Firestore rules for the `ticket_reports` collection before shipping a shared build.
- Before distributing a Firebase-enabled build, update `PrivacyInfo.xcprivacy` and the App Store Connect privacy disclosures for report location, server timestamp, and the persistent pseudonymous app-generated reporter ID.

The checked-in `PrivacyInfo.xcprivacy` and its empty collected-data declaration describe only the no-Firebase base target. If Firebase is not present or `GoogleService-Info.plist` is missing, the app still builds and the parking reminder flow still works. Enforcement reporting is skipped.

## Exclusions and false positives
One exclusion is baked in the example to avoid a Trader Joe’s lot that is not part of UC Davis parking:  
latitude: 38.547401850985445  
longitude: -121.76088731557454  
You can add more if your campus is surrounded by free retail lots. This is just an example.
