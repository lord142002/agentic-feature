# Private beta build — 18 October 2026

## Build 4 first-launch tutorial correction

The previous launch policy set `didShowGettingStarted.v1` before the tutorial
was actually completed. Closing the tutorial cleared its pending step. A later
install sharing the beta preferences could therefore suppress onboarding.
Finder reopen also opened Settings unconditionally instead of prioritizing setup.
Read-only inspection on this Mac confirmed the legacy shown flag was `true`,
with no pending step and no completion marker. The earlier beta UI smoke test
used the same beta preferences; replacing the app did not reset those preferences.

Build 4 uses an explicit completion marker, written only after the final ready
step's user-selected handoff. Incomplete progress survives Escape/close and
permission restarts. Presentation decisions no longer write completion state.
The legacy "shown" marker cannot suppress incomplete setup. Consequently, older
installations without reliable completion evidence get one recovered setup flow;
finishing it prevents repeated onboarding. Completed users may still replay and
dismiss setup from Help without making future launches repeat it.

Startup/reopen brings unfinished setup to the front instead of opening Settings.
The nonactivating tutorial panel explicitly activates/orders front when shown.
No permissions are granted automatically, and Escape does not reopen the tutorial
by itself. The Keychain isolation fix from build 3 remains in place.

Verification: **336 Swift tests**, **89 routing checks**, **20 billing tests** and
**8 packaging tests** passed. Both optimized architecture builds passed. The new
`~/Desktop/Bibbles-0.1.0-beta4-universal.dmg` contains version 0.1.0 (4). Its mounted
app passed the universal/ad-hoc signature and private-content audit; its tester
instructions matched the source. DMG verification and SHA-256 checks passed.
The verification volume was ejected. The app was not launched, respecting the
user's choice to test installers themselves; live cold-start/permission handoff
checks remain manual. No actual user preferences or credentials were reset.

## Build 3 credential isolation (supersedes the build 2 installer below)

The initial UI smoke test intentionally disabled account loading and therefore
did not exercise the shared Keychain session path. The user subsequently reported
a Keychain authorization prompt. Source review found two shared services: Auth
session storage and the saved developer router key. Build 3 isolates both beta
services from development. No existing credential is read for migration, erased,
or copied into the new scope. Development service names and routing priority are
unchanged.

The beta namespace uses its ad-hoc code-signing hash: moving the same app retains
its session, while changing the executable uses a fresh scope and requires a new
sign-in. If signing metadata is unavailable, the fallback remains beta-only.
Auth reads/writes/removals and router reads use a noninteractive LAContext in
the beta. Missing/blocked session reads result in signed-out state; persistence
errors are propagated to the Auth SDK rather than saving tokens in plaintext or deleting
protected credentials. Ordinary macOS microphone/screen permission prompts are
separate and still expected.

Seven new mock-based regressions cover namespace separation, same-build stability,
fallback isolation, noninteractive operations, denied access, duplicate-item
updates and idempotent removal. The full Swift suite now has **332 passing tests**.
These tests never access the user's real Keychain.

A separate real macOS API probe used one UUID-namespaced synthetic test item,
not an existing session or provider key. Add, read, value comparison, update and
delete all succeeded with interaction disabled. Only statuses were printed; the
temporary item was removed. This validates the underlying Keychain query options,
not a live OAuth flow or every locked-Keychain configuration.

Build 3 artifact: `~/Desktop/Bibbles-0.1.0-beta3-universal.dmg` (about 9.1 MB),
version 0.1.0 (3), universal arm64/x86_64. Both optimized builds passed. The app
copied from the actual DMG passed the bundle/signature audit; DMG verification
and its SHA-256 sidecar passed. All 332 Swift, 89 router, 20 billing and 8 packaging
checks passed. Nonfatal CoreData/XPC diagnostics remain in the macOS test host;
they did not fail any assertion.

Normal-configuration startup was not executed: the safety check required fresh
confirmation, and the user chose to test the fixed installer themselves. No
password was entered, no security prompt was approved, and no AI request was
submitted. No Bibbles process was running before this attempted check. The
temporary app copy was removed and only the build 3 verification volume ejected;
the user's other mounted volume and existing app/credentials were untouched.
Build 2 below is historical and should no longer be shared.

Base: `57b1d5c`, plus the local packaging/cleanup changes from this task.
No commits were discarded. No source or artifacts have been pushed by this task.

## Review and fixes

The first run executed 324 Swift tests and found two outdated assertions:
experimental keywords were still expected to disable the now-fixed-on router,
and the language menu count still included the removed English/Hinglish row.
The tests now reflect the intended behavior and check menu-code uniqueness.
An additional regression checks the new screen prompt's privacy, no-action and
untrusted-screen-instruction boundaries. A prompt test is not proof of model
compliance on arbitrary images.

Removed the unreachable Developer Settings page, its model-quality row/state,
and unused toggle handlers. The distribution build compiles out the router test
corpus/runner, self-test entry points, environment-triggered acoustic/screen tests,
and developer menu. Tests remain available in the repository and internal builds;
they are useful regression protection and are not copied into the app.

## Automated verification

- Swift: **325 tests passed, zero failures and skips** on this Mac with
  WindowServer access, including real panel/canvas lifecycle tests.
- Internal offline router checks: **89/89 passed** (no provider traffic).
- Billing Worker: **20/20 mocked tests passed** (no payments).
- Packaging validator: **8/8 tests passed**.
- Deployed Worker read-only access check: unauthenticated `GET /v1/me` returned
  **401 / unauthorized**, as expected. No access token or AI usage was used.
- Shell syntax and `git diff --check`: passed.

The beta packager repeats validation before building, then checks the actual app
for internal test markers, private-file extensions, likely secrets, external
symlinks, wrong identities, non-portable dependencies and test frameworks. It
also verifies ad-hoc signatures for all requested slices and checks each Mach-O
minimum-OS load command rather than relying only on Info.plist.

## Artifact verification

- Created `Bibbles-0.1.0-beta-universal.dmg` on the Desktop, approximately 9.1 MB,
  with a `.dmg.sha256` sidecar.
- Both optimized architecture builds passed. The mounted DMG's actual app passed
  the bundle audit again: arm64 + x86_64, executable minimum OS compatible with
  macOS 13.0, ad-hoc signatures valid for both slices, no detected packaged tests,
  private data/keys or non-portable/test framework dependencies.
- `hdiutil verify` passed; the SHA-256 sidecar verification passed.
- The DMG contains exactly `Bibbles.app`, an `/Applications` link and `Read Me.txt`.
  The installed instructions match the repository source.
- With user approval, the development app was briefly quit and the actual DMG
  app was copied into an isolated temporary directory for a native UI smoke test.
  The beta was then quit and the original development app restored. The copied
  app passed the bundle audit again, and the original DMG checksum still matched.

## Packaged-app UI smoke test

Tested the optimized arm64 slice on this Mac, not an Xcode/debug build:

- First-run floating introduction and Screen Recording explanation rendered.
- Escape dismissed setup without opening System Settings or granting access.
- All eight Settings pages opened: Account, General, Voice, Microphone,
  Dictation, Shortcuts, Permissions and About. About showed version 0.1.0 (2).
- Control + Command + A opened the empty chat interface; Escape closed chat.
  It did not spontaneously reopen during subsequent Settings navigation.
- No crash or visible UI stall was observed during this limited pass.
- Process inspection caught that automated Command-Q hid windows without
  terminating the accessory apps. Both exact processes were stopped with
  SIGTERM, and chat opening/Escape dismissal were repeated with the beta
  confirmed as the only running Bibbles process. Escape left no beta windows.
  This does not certify Command-Q quitting; use Bibbles' explicit Quit control.
- The beta test process was stopped, and the development app restored to its
  original General page with the same visible preferences.

The beta process used an invalid, process-only Supabase URL override to prevent
loading the development account's shared Keychain session or making startup AI
requests. The Account page therefore deliberately showed service setup; this is
not a test of production sign-in. No questions, audio or voice previews were
submitted, no permissions or preferences were changed, and no real history was
cleared. The override was not written to the app, DMG or saved configuration.

This checks basic local startup/navigation only. UI automation timings include
tool overhead and are not app latency measurements. No invocation-to-highlight
or question-end-to-answer latency is claimed. A downloaded, quarantined copy on
a friend's clean Mac still needs installation and Gatekeeper testing.

## Distribution choices

- Universal release target: `arm64` and `x86_64`, macOS 13.0 minimum.
- Version 0.1.0, beta build 2, bundle ID `com.bibbles.desktop.beta`.
- No Developer ID certificate or notarization. The app uses ad-hoc code-integrity
  signing; the DMG is unsigned. Gatekeeper warnings are expected.
- Native Apple sign-in is disabled; configured web authentication remains.
- No `.env` files, provider keys, development sessions, chat history, screenshots,
  source checkout or signing certificate are copied. Only the existing public
  Supabase project/publishable configuration is retained. Analytics project
  settings are not embedded in this beta.
- Runtime developer-key routing behavior is unchanged, per the prior user
  decision. Existing Keychain contents are not bundled or transferred.
- Development app output is left untouched. Friends should install in
  Applications and run only one Bibbles build at a time.

## Remaining integration checks

This is an invited-friends beta, not a production certification. Automated tests
do not prove clean-machine Google/Apple sign-in, live transcription accuracy,
speech generation, model grounding, music catalog entitlement support, Intel
hardware behavior, or mixed-DPI physical screen accuracy. Those require friend
testing. No end-to-end latency target is claimed here.

Apple Music catalog playback may not be available without signed entitlements.
macOS can require regranting permissions after an ad-hoc build changes. Do not
disable Gatekeeper or SIP to work around installation policy; use the scoped
Open Anyway option only for a copy you trust, or request a notarized build.

Tester installation and feedback instructions are in `BETA_TESTING.md` and are
included inside the DMG as `Read Me.txt`.
