# Arrival Notification Reliability Design

**Status:** Approved for implementation on 2026-07-10.

> **Superseded arrival-authority decision (2026-07-13):** Physical-device evidence showed a parking notification firing during a highway pass without a real lot entry. That invalidates the statement below that direct region entry is authoritative. Region entry and inside-state callbacks are now wake hints only; the replacement behavior is specified in [Highway False-Positive Arrival Prevention Design](2026-07-13-highway-false-positive-arrival-design.md). The coverage, lifecycle, reconciliation, and diagnostics evidence in this document remains historical context.

**Goal:** Reliably notify a user who leaves Aggie ParkPlace installed and eligible for background execution, grants notification permission and Always location access, and then enters any seeded UC Davis parking lot.

**Supported systems:** iPhone, iOS 15 and later. The design keeps `CLCircularRegion` compatibility for the existing deployment target and does not require iOS 17's `CLMonitor`.

## Evidence and root causes

The current implementation has several independent failure paths:

1. The app monitors only 19 lot regions at a time. When it decides the phone is far from campus, it removes every lot region except P 56A and relies on a single campus sentinel. The sentinel radius is clamped to the device's `maximumRegionMonitoringDistance`, so a device with a smaller maximum can approach an uncovered edge of campus without waking the app.
2. The 42 seeded lot centers cannot all be covered by the current 175 m strategy within the 19 available lot slots. A deterministic coverage calculation shows that 19 circles at 175 m still leave four seeded centers uncovered, while 16 circles at 250 m cover all 42 seeded centers.
3. A location-only background relaunch calls `ensureSentinelArmed()` and `requestSentinelState()`, but it does not restart the significant-change service or reconcile the complete persistent region set. Those operations currently depend on SwiftUI `onAppear`, which a background-only launch need not execute.
4. `didUpdateLocations` accepts cached or inaccurate samples without checking timestamp or `horizontalAccuracy`. Apple documents that Core Location may immediately deliver a cached value and instructs apps to check its timestamp.
5. Existing monitored regions are treated as current when their identifier matches, even if radius, center, notification flags, or configuration version changed in a newer build.
6. Notification health is reduced to `authorizationStatus`. The app can therefore say notifications are enabled while banners, Lock Screen delivery, sounds, Time Sensitive delivery, or immediate delivery are disabled.
7. Region and notification failures are written only to transient UI text or `DEBUG` logs, leaving an installed Release build with no durable explanation of where delivery stopped.

The user confirmed that the app was not removed from the app switcher during the failed test. Force-quit suppression is therefore not the explanation for the reported failure.

## Architecture

The repair keeps the existing two-layer idea but changes the lower layer from an opportunistic set into a deterministic persistent coverage set:

```text
App launch / background location relaunch
                |
                v
      LocationServiceCoordinator
                |
        +-------+--------+
        |                |
        v                v
Persistent coverage   Campus sentinel
16 lot regions        1 wake region
        |
        +---- up to 3 supplemental dynamic search regions
                |
                v
       GeofenceEventRouter
                |
                v
     Local notification scheduler
```

The system limit remains 20 simultaneous regions:

- 1 campus sentinel.
- 16 persistent coverage regions.
- Up to 3 supplemental `MKLocalSearch` regions.

The persistent regions remain armed even when the phone is far from campus. Dynamic regions may be replaced or removed as the phone moves.

## Deterministic campus coverage

Introduce a pure `ParkingCoveragePlanner` that consumes seeded coordinates, a radius, and a budget. It uses deterministic greedy set cover:

1. Start with every seeded lot uncovered.
2. Select the seeded center covering the largest number of currently uncovered centers.
3. Break ties by stable lot identifier, then latitude and longitude.
4. Mark all centers within the effective radius covered.
5. Repeat until all centers are covered or the budget is exhausted.

The desired radius becomes 250 m, clamped to the device's positive `maximumRegionMonitoringDistance`. With the current 42 coordinates, the planner must produce no more than 16 persistent regions and cover every seeded center.

If a future coordinate change or unusually small device maximum cannot cover all centers within 16 regions, the planner must not silently claim success. It will:

- use the best 16-region result;
- expose the uncovered seeded lot names in diagnostics;
- keep the sentinel and dynamic slots available;
- show a degraded-coverage status instead of “Monitoring 19 lots.”

Persistent identifiers use a versioned namespace, for example `parking.v2.<coordinate-key>`. At every service start, a region reconciler compares the desired and system-maintained sets by identifier, center, radius, `notifyOnEntry`, and `notifyOnExit`. Any stale or mismatched region is stopped and recreated. Old unversioned regions are removed during this migration.

## Lifecycle and authorization

`GeoManager` gains two explicit entry paths:

- `bootstrapForForeground()` may request permissions, refresh UI, request a fresh location, reconcile regions, and start foreground recovery.
- `resumeForBackgroundLocationLaunch()` must not display permission prompts. It assigns the delegate, configures the manager, restarts significant-change monitoring when available and authorized, reconciles the sentinel and persistent coverage set, and requests relevant region state.

`AppDelegate` calls the background entry path whenever `launchOptions[.location]` is present. Correct background operation must not depend on a SwiftUI view appearing.

Authorization transitions are handled distinctly:

- `.authorizedAlways`: enable the complete background service.
- `.authorizedWhenInUse`: operate in the foreground and present a persistent, accurate upgrade explanation.
- `.denied`: stop all location work and offer Settings.
- `.restricted`: stop all location work, explain that a device policy or parental control is responsible, and do not present Settings as a guaranteed repair.
- Any downgrade from Always stops precision mode, cancels its work item, stops continuous updates, resets `allowsBackgroundLocationUpdates`, and returns the manager to a consistent low-power state.

## Location-sample policy

Introduce a pure `LocationSamplePolicy`. A sample is eligible for anchor selection and manual “already inside a lot” recovery only when:

- its age is between 0 and 30 seconds;
- `horizontalAccuracy` is positive and no greater than 100 m;
- its coordinate is valid.

Rejected samples are recorded in diagnostics but cannot start a reminder chain or replace the last valid anchor. Direct `didEnterRegion` events remain authoritative system events and can start the chain immediately. Manual containment checks and `didDetermineState(.inside)` recovery use the validated sample/state paths.

After a region begins monitoring, `didStartMonitoringFor` requests its state. This covers a fresh install opened while already parked, where no boundary crossing occurs after registration. The router's chain gate absorbs multiple simultaneous “inside” results.

## Notification delivery

Introduce a `NotificationDeliveryState` classifier based on the complete `UNNotificationSettings` object:

- authorization status;
- alert setting;
- Lock Screen setting;
- Notification Center setting;
- sound setting;
- Scheduled Summary setting;
- Time Sensitive setting where available.

The UI distinguishes “permission granted” from “visible immediate alerts enabled.” If authorization exists but visible delivery is disabled or scheduled, it shows the exact limitation and a Settings action.

Arrival and follow-up content use the Time Sensitive interruption level on iOS 15 and later. The target adds the Time Sensitive Notifications capability and requests that authorization. If the user disables Time Sensitive delivery, requests fall back to ordinary notifications and diagnostics explain the limitation.

All scheduling completions feed a durable diagnostic event store. A failed `UNUserNotificationCenter.add` call cannot remain a debug-only print. The UI includes a “Send test notification” action that schedules a clearly labeled test in five seconds without changing parking-flow state.

## Diagnostics

Add a compact, expandable diagnostics section rather than redesigning the existing screen. It reports:

- location authorization and precise/reduced accuracy;
- notification authorization and each visible-delivery setting;
- effective maximum region radius;
- desired, active, and failed region counts;
- uncovered seeded lots, if any;
- last valid location age and accuracy;
- last region start, enter, inside, exit, and failure event;
- last notification schedule result;
- current reminder stage and suppression reason;
- whether the current launch was a background location launch.

Diagnostics persist only operational values needed to troubleshoot this app. They do not contain location history and are capped to the latest event of each type.

## Failure handling

- A monitoring failure names the affected region and Core Location error in diagnostics.
- A coverage-planning failure degrades visibly and preserves the best available regions.
- A failed dynamic search keeps the persistent coverage set; cached search results can supplement it but never replace it.
- A stale search completion cannot re-arm dynamic regions after a far-away stop or a newer refresh. Each search and apply operation carries the same generation token from request creation through application.
- A denied notification request does not consume the parking reminder chain. The router starts a chain only after delivery preflight succeeds; scheduling errors roll back the attempted start.

## Testing

Automated tests must cover:

- all 42 current seeded centers are covered at 250 m using at most 16 persistent regions;
- planner output is deterministic across input ordering;
- a too-small radius returns explicit uncovered lots;
- stale, future-dated, invalid, and inaccurate location samples are rejected;
- a fresh accurate sample is accepted;
- region reconciliation replaces old namespaces and mismatched radius/flags;
- the 20-region budget is never exceeded;
- background relaunch invokes service restart and region reconciliation without requesting permission;
- notification settings classify denied, alert-disabled, summary-scheduled, Time-Sensitive-disabled, and fully ready states;
- a scheduling error rolls back chain start;
- a test notification does not alter parking-flow state.

Physical-device acceptance tests must cover a fresh install, an upgrade from the current build, foreground use, background/suspended use, opening while already parked, and entry into representative central, eastern, and western seeded lots. The app must remain in the app switcher for the background acceptance case because iOS can suppress relaunch after a user force-quits an app.

## Out of scope

- Guaranteeing execution after the user explicitly force-quits the app; iOS controls that behavior.
- Requiring iOS 17's `CLMonitor`; the app continues to support iOS 15.
- A visual redesign of the main screen.
- Server-driven enforcement-report notifications; that separate limitation is covered by the reminder/enforcement correctness design.

## Acceptance criteria

The implementation is accepted when:

1. All seeded lot centers have persistent geofence coverage within the 20-region system limit.
2. A location background launch restores the complete monitoring service without SwiftUI lifecycle dependence.
3. Cached/inaccurate locations cannot start a parking chain.
4. Region configuration upgrades replace stale system-persisted regions.
5. The app accurately reports whether an immediate visible notification can appear.
6. Scheduling and region failures remain visible after returning to the app.
7. Automated tests, Debug and Release builds, and the physical-device scenarios above pass.

## Apple references

- [Monitoring geographic regions](https://developer.apple.com/documentation/corelocation/monitoring-the-user-s-proximity-to-geographic-regions)
- [Core Location delegate guidance](https://developer.apple.com/documentation/corelocation/cllocationmanagerdelegate)
- [Choosing location authorization](https://developer.apple.com/documentation/bundleresources/choosing-the-location-services-authorization-to-request)
- [Asking permission for notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
- [Scheduling local notifications](https://developer.apple.com/documentation/usernotifications/scheduling-a-notification-locally-from-your-app)
