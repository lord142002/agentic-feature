# Private beta 5 — packaging correction, 21 October 2026

## Scope and evidence

The friend's screenshot showed macOS 26.5 / arm64, a signature that verified on
disk, and an executable with execute permission. These facts do not prove
Gatekeeper acceptance or identify the friend's precise launch failure.

Inspection of the actual beta 4 DMG found an Xcode-only `LC_RPATH` in **both**
CPU slices. The old auditor checked linked libraries but missed runtime search
paths. The strengthened auditor now rejects the actual beta 4 app for that path
in both slices. This is an intentional negative regression result, not a new
application test failure. No security settings or downloaded-file attributes
were changed to make the old app run.

## Build correction

- Request `-no-toolchain-stdlib-rpath` from the compiler.
- Remove only SwiftPM's known fallback under the selected Xcode toolchain from
  the **staged thin copies**, before strip, lipo and final signing. Never mutate
  the installed app or the SwiftPM build products. Unknown external paths are
  not silently removed: the final audit rejects them.
- Audit every packaged Mach-O and CPU slice for external/escaping/missing runtime
  search paths, correct architectures, macOS platform, minimum OS, linked test
  frameworks and non-portable dependencies.
- Normalize staging read/traverse permissions for installer users and verify
  executable permissions, rather than inheriting the builder's umask.
- Keep tests, provider keys, saved sessions, history and internal developer tools
  out of the installer. No application routing, permissions or onboarding code
  was changed in this correction.

## Distribution limitation

Only an Apple Development identity was available during the read-only identity
check. No Developer ID identity was available; no private key was exported and
no certificate was created. Beta 5 remains ad-hoc signed and unnotarized. This is
not equivalent to an Apple-approved distribution build. A missing notarization
ticket is an expected **failing distribution check**, not a passing gate.

Even after correcting runtime paths, do not promise that every recipient can
open this private beta. Developer ID signing, notarization, and a clean-machine
download/installation test remain necessary for dependable public distribution.
Do not disable Gatekeeper/SIP, strip quarantine, or re-sign a friend's copy as a
substitute for diagnosing launch failures.

## Verification

- **336 Swift tests** passed, zero failures; **89/89** offline routing checks,
  **20/20** mocked billing tests and **21/21** Python packaging tests passed.
  Nonfatal CoreData/XPC host diagnostics are present in the XCTest log; no Swift
  compiler warning or assertion failure was introduced by this packaging change.
- Both optimized builds completed. SwiftPM still supplied one toolchain fallback
  per thin binary despite the compiler flag; targeted staging normalization
  removed it from each before signing.
- Artifact: `~/Desktop/Bibbles-0.1.0-beta5-universal.dmg`, about 9.1 MB, version
  0.1.0 (5), bundle ID `com.bibbles.desktop.beta`, arm64 + x86_64, macOS 13 target.
- The **actual app inside the final DMG** passed the strengthened bundle audit;
  the temporary copy passed again. Both slices' `LC_RPATH` lists contain exactly
  `/usr/lib/swift` and `@loader_path`, with no developer-toolchain path. The
  packaged Read Me matched its source. DMG verification and SHA-256 checks passed.
- `syspolicy_check distribution` was run read-only against the mounted app. It
  exited **70**: an ad-hoc warning and a fatal missing notary ticket. This is
  recorded as a failed distribution assessment, not hidden or called a pass.
- The inspection volume was ejected. No security setting, saved credential,
  installed app or user preference was changed. No AI request was submitted.
- The user approved local startup testing. Results are below. A local launch
  cannot replace a clean-machine downloaded-app test or Intel hardware testing.
  The friend's exact launch failure remains unconfirmed; removing the confirmed
  packaging defect is not proof of its sole root cause.

Build/verification log: `/private/tmp/bibbles-beta5-build.log`.
Apple policy output: `/private/tmp/bibbles-beta5-policy.txt`.

DMG SHA-256: `258b684a2955cbbf7991946ddea1a4259e78e87b3f934193541160db3cbae896`.

## Approved local startup/UI smoke test

The app copied from the audited DMG was launched from a temporary directory with
its **normal packaged configuration**, without account/environment overrides.
No other Bibbles process was running before or during the test. This was an
Apple silicon local-builder test, not a downloaded/quarantined or fresh-profile
installation test.

- Startup succeeded; About and the Settings footer confirmed **0.1.0 (5)**.
- General, About and Account rendered and responded to navigation. Account
  showed the configured sign-in form rather than service setup, with no observed
  Keychain password/authorization prompt. No password or sign-in was entered.
- Control + Command + A opened chat; Escape dismissed it. Existing local history
  was not edited, deleted, submitted, or copied into this report.
- No crash was observed. Initial UI-automation window discovery timed out; the
  process was confirmed alive and subsequent discovery/navigation succeeded.
  This is not an app-latency measurement or proof of zero startup stalls.
- The existing profile had setup completion set and no pending step, so startup
  correctly did not replay onboarding. Tutorial-replay testing was attempted,
  but the automation interface disallowed the Terminal launch method needed for
  supplying the existing replay argument. No indirect workaround or preferences
  reset was used. Tutorial replay/fresh-profile onboarding are **not verified by
  this smoke test**; the regression suite covers the launch policy separately.
- The exact beta test process was stopped. No Bibbles process remained afterward;
  there was no preexisting app to restore. Completion remained true and the
  pending step absent. Only the disposable test app copy was removed.

No AI request was submitted and no permissions/security prompts were approved or
settings toggled. Live login, transcription, spoken replies, screen grounding,
fresh-machine onboarding and the friend's downloaded-app launch remain untested.
The failed notarization/distribution assessment above remains unchanged.
