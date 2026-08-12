# Security audit — 2026-08-12

## Result

No validated production-reachable security finding remains after remediation.
The review started from `c9b5d7de2e44f977a87537fd5dd11d468c1c540b`
and covered the iOS app, core state machines, persistence, project and signing
configuration, privacy manifest, dependency graph, assets, documentation, and
repository automation.

This was a local, multi-reviewer audit. Three independent reviewers examined
core logic, iOS/platform boundaries, and supply-chain/configuration surfaces;
their findings were reproduced and reconciled against the final worktree.

## Threat model and trust boundaries

The review considered:

- a malicious installed app attempting to intercept an external handoff;
- a person with brief access to a locked device;
- hostile or malformed report data supplied by a future network backend;
- an unauthenticated client attempting report enumeration, replay, spam, or
  resource exhaustion;
- accidental publication of local credentials or unreviewed dependency drift;
- a contributor changing build, entitlement, privacy, or CI configuration.

Protected assets include the payment destination, durable reminder state,
location/report metadata, app availability, signing capabilities, and release
integrity. The material trust boundaries are the iOS URL handoff, Lock Screen
notification actions, any future reporting backend, and the source/CI pipeline.

## Remediated findings

### 1. Unverified custom-scheme payment handoff — medium

The payment path attempted `aimsmobilepay://` before opening the website. An
unrelated installed app could register the same unverified scheme and receive
the handoff. The app now opens only the pinned
`https://aimsmobilepay.com` origin, with a regression contract that rejects the
custom scheme.

### 2. Lock Screen reminder mutation without unlock — low

The `Paid` and `Remind me later` notification actions changed durable reminder
state without requiring authentication. A person with brief physical access
could suppress or alter reminders from a locked phone. Both state-mutating
actions now use `UNNotificationActionOptions.authenticationRequired`, with a
source-level integration contract.

### 3. Implicit direct-client reporting backend — configuration-dependent medium

Adding Firebase packages and a configuration plist previously activated a
direct Firestore adapter. The repository did not version authentication,
attestation, server authorization, rate limiting, or datastore rules alongside
that activation path. Depending on external rules, clients could bypass local
throttles or read linkable location/report metadata.

The adapter and implicit SDK initialization were removed. Production
composition now passes an explicit `nil` backend, so enforcement reporting fails closed
even if a network SDK or configuration file is added. A future integration must
receive a separate threat model and provide authenticated and attested requests,
server-side authorization/validation/rate limiting, bounded reads and state,
retention controls, access-policy tests, and matching privacy disclosures.

### 4. Unbounded replay-key retention in dormant reporting core — low defense in depth

A future hostile backend could churn valid document identifiers faster than the
time-based pruning window and grow the reducer's replay-key dictionary. The
reducer now accepts only valid identifiers, retains at most 4,096 keys, never
evicts a retained key to create a replay window, and suppresses alerts for
overflow keys until capacity expires. Tests cover overflow, replay suppression,
expiry recovery, and malformed identifiers.

### 5. Repository and disclosure hardening — low

The repository no longer ignores dependency lockfiles and now ignores common
local environment, signing, and agent-configuration artifacts. A private,
data-minimizing vulnerability-reporting policy was added. GitHub verification
uses read-only permissions and a full-commit-pinned checkout action; it runs the
complete SwiftPM suite, source/configuration validation, hosted iOS tests,
Debug and Release builds, and static analysis. Dependabot is configured for
GitHub Actions and Swift packages.

## Verification evidence

- Fresh SwiftPM scratch build: **320 tests in 24 suites passed**.
- App-hosted iPhone 17 Pro simulator run: **315 named tests passed**, including
  342 parameterized executions, with zero failures.
- Xcode Debug simulator build, unsigned Release device-SDK build, and Analyze:
  **passed**.
- Every tracked Swift source parsed; PBX project, Info plist, entitlements,
  privacy manifest, shared scheme, and GitHub YAML parsed or linted.
- Ad-hoc simulator bundle passed strict `codesign` verification, carried an
  empty entitlement dictionary, contained exactly one root privacy manifest,
  retained only the `location` background mode, and contained no backend plist.
- Current-tree secret-pattern scan, unsafe build-script/package-reference scan,
  ATS exception scan, and `git diff --check`: **clean**.

## Remaining validation and operational boundaries

- Lock Screen authentication and visible/sound notification delivery still
  require the signed physical-iPhone matrix in the maintained device checklists.
  Simulator/source contracts do not prove what a person observes on hardware.
- The production app intentionally has no enforcement-reporting backend. This
  audit does not approve or validate external datastore rules or a future
  backend implementation.
- GitHub branch protection, hosted secret scanning, release tags, checksums,
  SBOM/provenance, and distributed binaries are repository-host or release
  controls outside this code audit and require separate maintainer configuration
  when applicable. At audit time, `main` had no branch protection and the
  v1.0.0 GitHub release was an unpublished draft without a `v1.0.0` Git tag; the
  changelog now links to the immutable release commit instead of a nonexistent
  public tag.
