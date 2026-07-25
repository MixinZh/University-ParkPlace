# Highway False-Positive Arrival Prevention Design

**Date:** 2026-07-13

**Status:** Approved behavior; awaiting written-spec review

**Supersedes:** The statement in `2026-07-10-arrival-notification-reliability-design.md` that direct lot-region entry and inside callbacks are authoritative enough to start a reminder chain.

## Goal

Prevent Aggie ParkPlace from sending a parking-arrival notification while a user is driving past campus on a highway or nearby road. A Core Location region callback becomes a wake-up hint only. The app may start a reminder chain only after fresh device locations show that the phone has remained nearly stationary near a known UC Davis parking site for 20 continuous seconds.

The change must preserve background arrival reminders for users who grant Always Location, Precise Location, Notifications, and Background App Refresh and who do not force-quit the app.

## Observed failure and root cause

The physical-iPhone report was that an arrival notification fired while the user was traveling on a highway without entering a parking lot.

The current implementation permits three paths to call the reminder router without parking confirmation:

1. `locationManager(_:didEnterRegion:)` treats a non-sentinel region crossing as an arrival.
2. `locationManager(_:didDetermineState:for:)` treats `.inside` for a non-sentinel region as an arrival.
3. A fresh location inside one of the monitored 250 m coverage circles is treated as an arrival.

Those 250 m circles are coverage anchors. They deliberately cover multiple catalog sites and are not parking-lot boundaries. The current entry paths do not require low speed, a stationary interval, repeated samples, or containment near one of all 42 catalog site centers. The reminder router correctly deduplicates and persists notifications after it is called, but it cannot distinguish a real arrival from an invalid ingress signal.

Apple documents geographic regions as approximate boundary-monitoring conditions. Region delivery includes system-defined distance and time thresholds and should not be interpreted as proof that a user stopped at the represented place.

## Product decision

The user selected the conservative behavior:

- Do not notify on the initial geofence callback.
- Require 20 continuous seconds of near-zero movement inside a conservative confirmation zone around a known parking site.
- Prefer a missed or delayed reminder over a notification delivered while the user is driving past.

The first arrival notification should normally appear about 20–30 seconds after the vehicle stops, depending on location-update delivery. The existing second and final reminder behavior remains unchanged after a chain has been confirmed and started.

## Reference and reuse decisions

### Reused

- Keep `CLCircularRegion` monitoring as the low-power background wake mechanism.
- Keep the deterministic 1 sentinel / 16 persistent / up to 3 dynamic region budget.
- Keep `UCDavisParkingCatalog` as the single source of the 42 seeded parking-site centers.
- Keep `LocationSamplePolicy` for general cache eligibility, but introduce a stricter arrival-confirmation policy rather than weakening or overloading enforcement-report location requirements.
- Keep `GeofenceEventRouter` unchanged as the durable notification-chain owner. It receives an event only after arrival confirmation succeeds.
- Keep the existing precision-mode lifecycle, adapting it into a bounded confirmation session instead of adding a new location manager.

### Rejected

- **Immediate speed filter only:** It would reject normal highway travel but could still fire at traffic lights or in congestion beside a lot.
- **Existing 250 m region containment:** The circles are coverage infrastructure, not actual lot footprints.
- **Core Motion activity classification:** It would add another permission-sensitive subsystem and still require spatial and dwell validation.
- **`CLVisit` as the primary trigger:** Visit delivery can be too delayed for a parking-payment reminder.
- **Network-fetched parking geometry:** Arrival must work offline and during background recovery.
- **Claiming exact lot polygons:** The official UC Davis GIS and campus-map sources reviewed on 2026-07-13 expose public GIS resources and parking points, but the bounded search did not surface a public passenger-vehicle parking-polygon layer suitable for bundling. The initial repair therefore uses conservative point-centered confirmation zones and documents the remaining approximation.

## Architecture

### 1. `ArrivalConfirmationPolicy`

Add a pure shared-core policy responsible for classifying one observation. It has no Core Location or UIKit dependency.

An `ArrivalLocationObservation` contains:

- coordinate;
- wall-clock timestamp;
- horizontal accuracy;
- speed;
- speed accuracy;
- monotonic observation time supplied by the adapter.

An observation is eligible to advance confirmation only when all of the following are true:

- the coordinate is finite and valid;
- age is between 0 and 10 seconds;
- horizontal accuracy is positive and no worse than 35 m;
- speed and speed accuracy are valid;
- speed is no greater than 1.5 m/s;
- speed accuracy is no worse than 2.0 m/s;
- the measured coordinate is within 125 m of a seeded parking-site center.

The 125 m confirmation radius is independent of the 250 m wake-region radius. The nearest eligible seeded site supplies a stable site ID for the stationary window. Site names, coordinates, and IDs must not be copied into notification metadata or operational diagnostics.

A negative or otherwise invalid speed does not advance the stationary window. The app waits for a valid observation instead of guessing that an invalid speed means stationary. A valid speed above 1.5 m/s resets the current stationary window but keeps the bounded confirmation session alive so a driver can enter a lot, slow down, park, and then qualify.

### 2. `ArrivalConfirmationGate`

Add a small state machine with three externally visible states:

- `idle`;
- `observing`, with session start, candidate site, low-motion start, last accepted observation, and accepted-sample count;
- `confirmed`, emitted once and immediately returned to `idle` after routing.

Rules:

- The first non-sentinel entry or inside callback begins one observation session. Later callbacks while it is active are coalesced: they do not create parallel sessions, extend the 90-second deadline, or reset valid low-motion evidence.
- A session lasts at most 90 seconds from the monotonic start time.
- The low-motion window must remain attached to the same nearest site.
- At least three eligible observations must span 20 continuous seconds.
- No gap between eligible observations may exceed 10 seconds.
- Every eligible observation must remain within 25 m of the first observation in the low-motion window. This bounds GPS drift while rejecting continued travel through a confirmation zone.
- Moving, switching sites, leaving the confirmation zone, receiving an inaccurate/stale sample, or exceeding the sample-gap limit resets the low-motion window but does not create a reminder.
- Session timeout, authorization loss, or explicit service stop cancels the session. A coarse region-exit callback requests revalidation and cancels only when the latest fresh observation is outside every confirmation zone.
- Confirmation is a one-shot output. Duplicate timers, samples, and callbacks after confirmation cannot route a second ingress.

All duration comparisons use an injected monotonic clock backed by `ProcessInfo.processInfo.systemUptime` in production. Wall-clock `Date` remains only for sample-freshness evaluation and notification-chain timestamps. This prevents a manual clock change from manufacturing or shortening the 20-second dwell.

Because Apple classifies `systemUptime` as a required-reason API, the base app privacy manifest declares `NSPrivacyAccessedAPICategorySystemBootTime` with reason `35F9.1` (elapsed-time measurement and timers). The boot-time value is not persisted, included in diagnostics, or sent off-device; the collected-data declaration remains empty.

The pending observation session remains process-local and is not persisted. If iOS terminates the process before confirmation, the app sends no speculative notification. A later foreground appearance or region-state recovery may begin a new session.

### 3. `GeoManager` integration

Change the location adapter as follows:

1. A lot `didEnterRegion` or `.inside` callback records diagnostics and starts an arrival-confirmation session.
2. The callback starts bounded precision mode when authorization permits, with `distanceFilter = kCLDistanceFilterNone` during confirmation so stationary samples can continue arriving.
3. `didUpdateLocations` continues to reject invalid general samples, then passes the complete `CLLocation` motion and accuracy fields into the confirmation gate.
4. Only the gate's one-shot `confirmed` result calls `preflightParkingRegionEvent` and the existing router.
5. The app stops precision mode early after confirmation. Timeout or cancellation also restores the prior low-power configuration.
6. The manual “opened while already parked” path begins the same confirmation session; it no longer bypasses the 20-second rule.
7. A region exit requests a fresh fix. It cancels only when the latest accepted fix is outside every confirmation zone; an unrelated exit or an exit received while a fresh fix remains in a confirmation zone does not override the location evidence. A manual already-parked session has no initiating region and follows the same location-evidence rule.

The notification-settings preflight stays immediately before the router call. A failed settings preflight cannot consume the daily reminder opportunity.

### 4. Diagnostics and privacy

Extend diagnostics with aggregate arrival-confirmation events:

- candidate started;
- waiting for accurate motion data;
- stationary window started;
- stationary window reset for movement;
- stationary window reset for location quality;
- session cancelled by exit or authorization;
- session timed out;
- arrival confirmed.

Diagnostics may contain age, accuracy, speed class, elapsed seconds, and rejection category. They must not persist raw coordinates, exact speed, site name, site ID, region ID, or a location history. Existing bounded latest-event storage remains the persistence mechanism.

The UI should describe a pending state as “Confirming that you parked…” only while the app is visible. It must not imply that the notification is guaranteed or that an exact parking-lot polygon was detected.

## Failure handling

- If high-accuracy updates cannot start, keep the reminder unconfirmed and record the typed reason.
- If speed is invalid, wait for another sample; do not treat it as zero.
- If samples remain inaccurate, time out without notifying.
- If authorization is downgraded during confirmation, cancel immediately and restore low-power state.
- If notification delivery becomes unavailable after spatial confirmation, the existing notification preflight suppresses the chain and preserves retry eligibility.
- If the 90-second session ends before 20 seconds of valid stationary evidence accumulates, do not notify.

## Automated testing

Use test-driven development. Each production behavior starts with a failing test.

### Pure policy tests

- normal highway speed inside the 250 m wake region is ineligible;
- a location inside a wake region but more than 125 m from every seeded site is ineligible;
- stale, future-dated, inaccurate, invalid-coordinate, invalid-speed, and invalid-speed-accuracy observations are ineligible;
- the exact 10-second age, 35 m accuracy, 1.5 m/s speed, 2.0 m/s speed-accuracy, and 125 m distance boundaries are accepted;
- values just outside each boundary are rejected;
- nearest-site selection is deterministic across catalog ordering.

### Gate tests

- a single entry callback never confirms;
- three eligible observations spanning 19.999 seconds do not confirm;
- three or more eligible observations spanning exactly 20 seconds confirm once;
- a valid moving sample resets the stationary window;
- highway travel through a confirmation zone never confirms;
- stop-and-go traffic that does not remain low-motion for 20 continuous seconds never confirms;
- an observation gap over 10 seconds resets the window;
- movement over 25 m resets the window;
- switching nearest sites resets the window;
- duplicate entry and inside callbacks share one session;
- exit, authorization loss, explicit stop, and 90-second timeout cancel;
- wall-clock rollback or jump cannot shorten the dwell;
- late samples and timer callbacks from an old session cannot confirm a replacement session.

### Adapter and integration tests

- direct `didEnterRegion` and `.inside` paths cannot call the router;
- precision mode uses unfiltered updates only during bounded confirmation;
- confirmation calls notification preflight and router exactly once;
- manual already-parked recovery uses the same gate;
- cancellation and confirmation restore low-power location settings;
- diagnostics remain aggregate and contain no region or site identity;
- existing reminder scheduling, action, day-boundary, and persistence behavior remains unchanged after confirmed ingress.

## Verification

Before calling the implementation ready:

1. Run new focused red/green policy, gate, diagnostics, and integration tests.
2. Run the complete SwiftPM suite from a fresh scratch path.
3. Parse every tracked Swift file and lint the PBX project, plist, entitlements, privacy manifest, and shared scheme.
4. Run app-hosted tests, Debug, Release, analyze, bundle/privacy, and signing checks with full Xcode.
5. On a signed physical iPhone, verify:
   - a representative highway pass near campus at normal speed produces no parking reminder;
   - stop-and-go or a traffic-light stop shorter than 20 continuous seconds produces no reminder;
   - parking in representative central, eastern, and western lots produces one initial reminder after at least 20 seconds of qualifying stationary evidence;
   - entering slowly but continuing to drive around a lot does not notify until the vehicle stops;
   - opening the app while already parked follows the same delay;
   - background and locked-phone behavior works without force-quitting;
   - diagnostics show the expected aggregate confirmation transitions.

An accepted local-notification request is not proof of visible delivery. The highway scenario and real-lot scenarios remain physical-device acceptance gates.

## Documentation changes during implementation

- Update `README.md` to describe geofences as wake hints and the 20-second confirmation rule.
- Update `docs/testing/arrival-notification-device-checklist.md` with highway, traffic-stop, moving-inside-lot, and stationary-confirmation rows.
- Add a supersession note to the 2026-07-10 arrival-reliability design without rewriting its historical evidence.
- Record the exact implemented thresholds and physical-device results; do not claim exact lot-polygon detection.

## Remaining risk

Point-centered confirmation zones approximate parking areas. A vehicle stopped for at least 20 seconds on a road that lies within 125 m of a seeded center could still qualify if all motion and accuracy checks pass. The smaller site zone, repeated samples, displacement cap, and motion thresholds materially reduce the reported highway failure, but only verified parking polygons or an additional trustworthy parking-context signal could eliminate that residual class entirely.

The first implementation should not add motion permissions or third-party map data. If the physical-device matrix still finds stopped-road false positives, treat that evidence as the trigger for a separately reviewed geometry or motion-classification design.

## Sources reviewed

- Apple, “Region Monitoring and iBeacon”: https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/LocationAwarenessPG/RegionMonitoring/RegionMonitoring.html
- Apple, `CLLocation`: https://developer.apple.com/documentation/corelocation/cllocation
- Apple, `CLLocation.speed`: https://developer.apple.com/documentation/corelocation/cllocation/speed
- Apple, `CLLocation.speedAccuracy`: https://developer.apple.com/documentation/corelocation/cllocation/speedaccuracy
- UC Davis Office of Campus Planning, GIS: https://campusplanning.ucdavis.edu/gis
- UC Davis Campus Map: https://m.campusmap.ucdavis.edu/
