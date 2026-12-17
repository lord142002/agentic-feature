# Bibbles launch hardening — 23 October 2026

## Approved choices

- Preserve Alpha's 10 deep tasks.
- Add router caps: Alpha 500, Sigma 5,000, Omega 15,000 per UTC calendar month.
- Leave the Supabase Pro upgrade for later; scheduled database backups remain
  unavailable on the current plan.
- Prepare Google and Apple sign-in; owner must create provider credentials.
- Preserve the previously approved local developer-key routing exception.

## 1. Quotas — live

The existing schema/function was inspected before changes. The replacement was
tested inside a rolled-back transaction with a disposable, unemailed fixture:
exact boundary, overspend denial, duplicate delivery, expired paid access and
privileged-only execution passed. Then the additive schema was committed.
Existing customer usage and allowances were not reset.

The first quota API source was dry-run validated and published with existing
Cloudflare configuration/secrets preserved. Its live SHA-256 matched the local
tested source:
`de3ff0749cddd593329b9b509b3e2ea2ee6a20d6f6fbc7127ae3c2c3d2dfe743`.
Live missing/invalid token checks both returned 401 `unauthorized`. No paid
provider request was sent. Original source is saved under
`cloudflare-backups/2026-10-23/bibbles-api-before-launch.js`.

## 2. Paid-account deletion — code tested, deployment pending

The service-only `account_deletions` table is live; RLS and no anonymous/user
read/write privileges were verified. The billing handler cancels and rechecks
subscriptions before deleting identity, retains the account on failure, and
handles late webhooks. The API forwards to billing through a service binding.
Cancellation, failure, late-webhook and ownership tests pass using a fake Dodo
backend. No real account was deleted or subscription cancelled.

Cloudflare connector authentication failed (`invalid_client`) before the second
Worker deployment. The native CLI is also signed out. The live API therefore
does NOT yet contain the coordinated deletion handler. Restore the connection
and deploy billing first, add the `BILLING` service binding, then publish API.
The official limited CLI authorization was subsequently blocked by automatic
approval review pending explicit owner approval; no new access was granted.

## 3. Authentication — callback corrected, credentials pending

Saved and independently reloaded Supabase settings:
site URL `https://bibbles.in`; exact allowed redirect `bibbles-auth://callback`.
Google and Apple credentials were empty/disabled. No placeholders were saved
or providers falsely enabled. The app shows social buttons only when Supabase
reports the provider enabled. Follow `SOCIAL_SIGN_IN_SETUP.md`, then verify
fresh consent and app callback with both real providers.

## 4. Recovery and operations — partially prepared

Worker configurations enable persistent structured logging. Request bodies,
credentials, billing identifiers and provider error bodies are excluded.
Cloudflare publishing and verification remain pending reconnection. Account
two-factor enforcement also needs confirmation after reconnecting; it was not
changed. Supabase automatic backups are explicitly deferred by the owner.
No external backup was silently created or claimed.

The prepared daily Worker schedule removes replay-ledger entries older than
60 days without modifying usage counters; deployment of that schedule is pending.
Rehearse a database backup/restore before a public paid launch.

## 5. Configuration consistency — database aligned, gate pending deploy

Alpha retains 10 deep tasks. `min_app_version` was set and re-read as `0.1.0`,
matching `Resources/Info.plist`. The API source adds numeric version checking
before paid requests. The app sends `X-Bibbles-Version` and displays a clean
update message. Header-less existing clients are treated as 0.1.0. This version
check is a compatibility aid, not a security or entitlement boundary.
Final live database metadata check: 15 public tables, all 15 with RLS enabled.

## Verification and remaining launch gate

The full app/routing/Worker/packaging check passed during implementation. Final
Worker checks include 24 billing tests and 11 API quota, duplicate, malformed
input, version, forwarding and retention tests. All 15 targeted native Worker
request tests pass after the final app edits. Both final Worker dry-run bundles
passed; the API service binding and logging configuration were accepted.

Pending source SHA-256 fingerprints:

- API: `5d9a9010bf134e4c97739d0a1b77e25011680b2393c805aac728e1da562543b1`
- Billing: `dfc6a8c00755e8069d81925e6ff673e49bec78a1556b75dab5a7ce3c4e227342`

Before public paid launch: deploy the pending Worker source/configuration,
complete Google/Apple setup, test token refresh, real chat/vision/dictation/TTS,
and exercise a controlled payment/renewal/cancellation lifecycle. Live secret
presence alone does not prove validity. Database restore readiness, account
two-factor enforcement, Apple Developer ID signing and notarization still need
their own verification. No GitHub push or DMG rebuild is implied by this task.
