# Activate Google and Apple sign-in for Bibbles

The app already implements both providers. Their credentials must be registered
with the provider and entered directly into Supabase; do not commit or paste
client secrets, Apple private keys, or generated JWTs into chat.

## Values to use

| Setting | Exact value |
| --- | --- |
| Supabase project | `eoaybgiwtjshmfdoqxqx` |
| Provider callback (Google and Apple) | `https://eoaybgiwtjshmfdoqxqx.supabase.co/auth/v1/callback` |
| App return URI (Supabase allowlist) | `bibbles-auth://callback` |
| Website | `https://bibbles.in` |

The HTTPS provider callback and the app return URI serve different stages of
sign-in. Do not put the app URI into Google or Apple's HTTPS return URL field.

## Google

1. Open [Google Cloud Console](https://console.cloud.google.com/), create/select
   the company-owned Bibbles project, then open **Google Auth Platform**.
2. Complete Branding with Bibbles, a support email you control, and the real
   published homepage/privacy policy URLs. Use an External audience for public
   customers. While Testing, explicitly add your beta testers.
3. Under Data Access, request only `openid`, email and basic profile.
4. Under Clients, create an OAuth client with type **Web application**. Bibbles
   uses Supabase's browser OAuth flow, so a macOS client is not the correct
   credential for this path. Set origin `https://bibbles.in` and the exact HTTPS
   provider callback above as the authorized redirect URI.
5. Copy Client ID and Client Secret directly into
   [Supabase → Google](https://supabase.com/dashboard/project/eoaybgiwtjshmfdoqxqx/auth/providers?provider=Google).
   Enable Google and Save. Leave **Skip nonce checks** off.
6. Before public launch, publish the Google audience and finish any verification
   Google requires. Testing mode alone does not enable public sign-in.
7. Reopen Bibbles Account, sign in, verify return to the app and usage loading,
   then sign out and repeat with a separate tester account.

Reference: [Supabase Google setup](https://supabase.com/docs/guides/auth/social-sign-in/auth-google).

## Apple

1. Open [Apple Developer identifiers](https://developer.apple.com/account/resources/identifiers/list)
   with your active paid team. Select/create the intended production App ID and
   enable **Sign in with Apple**. The development bundle in this checkout is
   `com.bibbles.desktop.dev`; do not mistake it for an approved production ID.
2. Create a **Services ID** for browser sign-in, for example `in.bibbles.auth`
   if that identifier is available. Enable Sign in with Apple, associate the
   primary App ID, and configure Website URLs.
3. Website domain: `eoaybgiwtjshmfdoqxqx.supabase.co` (no scheme). Return URL:
   the exact HTTPS provider callback above.
4. Under Keys, create a **Sign in with Apple** key associated with that App ID.
   Download its `.p8` file once and store it in your team's protected secrets
   vault. Record Key ID and Team ID.
5. Use the client-secret generator in the
   [official Supabase Apple guide](https://supabase.com/docs/guides/auth/social-sign-in/auth-apple)
   in a supported browser. It signs locally using Team ID, Key ID, Services ID
   and the `.p8` key. This produces a JWT, not an Apple account password.
6. In [Supabase → Apple](https://supabase.com/dashboard/project/eoaybgiwtjshmfdoqxqx/auth/providers?provider=Apple),
   place the Services ID first in Client IDs and enter the generated JWT in
   Secret Key. Enable and Save. Keep nonce checks enabled. Native sign-in can
   later add the production bundle ID and matching signed entitlements.
7. Record the actual secret expiry and rotate it before then (Apple OAuth
   client secrets last at most six months). Test sign-in, app return, sign-out,
   and Apple's private-email option before release.

Configure Apple's private email relay for your real mail sender if sending
messages to Hide My Email addresses. Do not enable the native Apple capability
flag in the app until the signed production app has its matching entitlement.

## Finish verification

Check that each provider is shown as enabled in Supabase and that a fresh
Account tab displays the corresponding button. A successful console save alone
does not verify OAuth consent, app callback, token refresh, or email delivery.
