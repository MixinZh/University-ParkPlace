# Security Policy

## Supported code

Security fixes are developed against the latest commit on `main`. Older tags,
forks, locally modified builds, and unreviewed backend integrations are not
independently supported.

## Report a vulnerability privately

Do not open a public issue for a suspected vulnerability. Email
`mixinzh@outlook.com` with “University-ParkPlace security” in the subject.
Include the affected commit or version, preconditions, impact, and the smallest
reproduction that demonstrates the issue.

Do not include real user location data, credentials, signing material, or other
personal data. Use synthetic values and redact logs or screenshots. If a
minimal report cannot avoid sensitive material, describe the issue first and
wait for a safer transfer method.

Reports are handled on a best-effort basis with no service-level guarantee. The
maintainer will validate the affected code, keep confirmed details private
while a fix is prepared, and follow coordinated disclosure with the reporter.
Please allow a reasonable remediation window before publishing technical details.

## Current trust boundary

The production app has no shared enforcement-reporting backend and fails closed
when none is explicitly injected. Adding a client SDK or configuration file is
not a supported way to enable that feature. Any future network backend requires
a separate threat model and review of authentication, attestation,
authorization, server-side validation and rate limiting, query and state
bounds, retention, privacy disclosures, and access-policy tests.
