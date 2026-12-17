# Bibbles AI API Worker

This folder targets **bibbles-api**, not **bibbles-billing**. Never paste this source into the billing Worker: it has no checkout, portal or Dodo webhook handlers.

## 22 October 2026 repair

Source was imported from Cloudflare's current uploaded module, retaining its existing chat, vision, speech and Deepgram-first transcription implementations. Changes are limited to routing protection:

- `ROUTE_LIMITER` must exist and return a valid boolean result. Missing, failing or malformed bindings block paid routing with 503 `mode_disabled`.
- Genuine denials return 429 `rate_limited` with `Retry-After: 60`.
- Maintenance and `disabled_modes: ["route"]` are checked before calling the routing model. Unavailable/malformed app configuration blocks requests with 503 rather than silently allowing paid work.
- Route JSON is read with a 40,000-byte bound, including requests without Content-Length. Invalid JSON/schema returns 400; oversize returns 413.
- No new automatic provider retries were added. Existing non-router provider/fallback behavior is unchanged.

The existing rate-limit binding is namespace `1001`, limit 30 per 60 seconds. It is an approximate per-location burst limit, **not a global monthly spending cap**.

## Secrets

Provider and Supabase service-role secrets remain in Cloudflare. The repair uploaded versions with strict inherited bindings; secret values were neither read nor replaced. Local config contains only public Supabase configuration and the non-secret limiter settings. Preserve dashboard variables and existing bindings during future releases.

## Launch quota hardening (23 October 2026)

`schema.sql` now enforces the requested amount atomically and rejects overspending.
The approved monthly router caps are Alpha 500, Sigma 5,000 and Omega 15,000.
Alpha retains its existing 10 deep tasks. Expired paid profiles use Alpha limits.
`consume_usage_once` serializes identical request IDs, so a duplicate is refused
before provider work and is never charged twice. A duplicate returns 409
`request_in_progress`; the app displays a friendly wait/retry message. Prompt,
screenshot, transcript and audio contents are not stored in the ledger.

Dictation reserves the validated PCM/float WAV duration before transcription.
The app already sends WAV; unsupported/invalid recordings are refused before
charging. Maximum recording duration is ten minutes and body size is 25 MB.
Charges remain attempt-based, including upstream failure, as in the existing
contract. The app does not automatically repeat a failed paid request.

Apply the additive schema before deploying this source. The database and first
quota Worker deployment were verified on 23 October; the later billing-binding,
logging and version-gate deployment is pending connector reconnection. See
`../docs/LAUNCH_HARDENING_2026-10-23.md` for precise status.

The current source also requires `BILLING` as a service binding to
`bibbles-billing` for safe account deletion. Missing coordination fails closed.
Do not deploy the API update before the new billing handler and schema.

`release-config.sql` aligns the minimum supported app version with 0.1.0.
Future minimum versions reject older paid requests before quota/provider work,
while account management and deletion remain available.

## Manual verification

The following manual checks complete the automated contract tests. No purchase
or real user deletion was performed during launch hardening.

1. Sign in to Bibbles. Ask a normal question, ask about the screen, then dictate a short sentence. Confirm the response/transcript and corresponding Cloudflare invocation logs.
2. Open Account → plans/status and the billing portal or checkout page. Merely opening a page does not require making a payment; do not submit payment details unless intentionally purchasing.
3. Verify Dodo's webhook URL still points to `/v1/webhooks/dodo` on **bibbles-billing**. Check delivery records for events that failed during the accidental API deployment; replay affected events deliberately from Dodo, not by making another purchase.
4. Check permissions/auth/quota behavior manually. Test maintenance toggles and deliberate limiter failures in a separate staging environment, not by disrupting production. Do not spam paid production routing just to force a 429; the limiter is approximate anyway.

Deployment IDs, version IDs and source fingerprints are recorded in `../docs/cloudflare-backups/2026-10-22/deployments.json`.

## Request settings and error hardening (22 October 2026)

- `/v1/chat` accepts only `ask`, `nemotron`, `search`, or `deep`; `/v1/vision` accepts only `light` or `deep` (omission defaults to `light`). Unknown values return 400 before usage is charged.
- `max_tokens` must be a positive integer. The server caps light chat, search, and screen help at 4,096 output tokens and deep tasks at 8,192. A missing value defaults to 4,096. The Mac app can request more, but the server applies the cap.
- The Worker checks message presence, system format, and chat streaming type before charging usage.
- Provider failures return a stable `upstream_error` code without the upstream HTTP status. Unhandled failures return `server_error`. Streaming Anthropic error events are replaced with a safe message.
- `bibbles-billing` keeps its existing public error codes, but 5xx responses no longer include internal messages. Its checkout and webhook logic is unchanged.

Both updated sources were published to Cloudflare with strict binding inheritance and checked against the deployed source fingerprints. This was a control-plane check, not an endpoint test. The user will verify live behavior manually. See `../docs/cloudflare-backups/2026-10-22/deployments.json` for the new deployment IDs.

## Coding demo model route

The local `POST /v1/chat` implementation accepts `mode: "coding"` for a single
non-streaming edit proposal. It uses the existing server-side
`OPENROUTER_API_KEY` with the pinned model `anthropic/claude-sonnet-5.5`, low
reasoning effort, and a 600-output-token ceiling. It reserves one existing
`deep_tasks` unit before inference. Add `coding` to `disabled_modes` to stop
the route before metering. Compare verified task results, review effort, cost,
and latency before adding a higher-cost model tier. Validate the route against
a staging Worker before enabling the demo for users.
