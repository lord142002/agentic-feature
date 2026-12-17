Bibbles — private beta 0.1.0
==========================

For invited friends testing Bibbles, not a notarized public release.
Build 5 removes a developer-only Xcode runtime search path from both CPU slices
and adds a packaging gate to reject external or dangling runtime search paths.
This does not replace Developer ID signing or notarization, and does not prove
that every Mac will launch this unnotarized beta.
Requires macOS 13 or later. The universal DMG supports Apple silicon and Intel.
Apple Music catalog playback requires macOS 14+ and appropriate Music access.
Catalog playback may be unavailable in an unsigned build; local library
playback and basic player controls can still be tested.

Install
-------
1. Open the DMG. Drag Bibbles into Applications.
2. Eject the DMG, then open Bibbles from Applications. Do not run it from the DMG.
3. This beta has no Developer ID signature or notarization. Only if you trust
   the copy your friend sent, review its macOS warning, then use System Settings
   → Privacy & Security → Open Anyway if that option is offered.
   Never disable Gatekeeper or SIP. If your Mac or administrator will not allow
   it, stop and ask for a signed, notarized build.
   Apple's instructions: https://support.apple.com/en-ie/102445
4. Sign in using your own Bibbles account. Email/Google and web Apple sign-in
   depend on the methods enabled on the service. Native Apple sign-in is off
   in this unsigned beta. You do not need an AI provider API key.
5. Follow the setup tutorial. Allow Microphone for voice, Accessibility for
   dictation/control, and Screen Recording for screen help. macOS may require
   you to quit and reopen after a permission change.
   Build 4 fixes tutorial startup: unfinished setup resumes when you reopen
   Bibbles. Finish the final handoff to mark setup complete. Escape still closes
   the tutorial immediately; it does not mark unfinished setup as complete.

Try these
---------
- Click a text field in Notes. Hold Function + Control, speak, then release.
- Hold Control + Option and ask about an on-screen item near the pointer.
- Select text, then ask "explain this" or "rewrite this."
- Press Control + Command + A to open chat. Escape dismisses Bibbles.
- With Control + Option held, drag a circle around an area for focused help.
- Try a long question, cancelling mid-answer, and switching between apps.

Privacy and limitations
-----------------------
No developer credentials, saved sessions, conversations or screenshots are in
this installer. Your account session and local history are created on your Mac.
Build 3 isolates beta sign-in and router credentials from development builds.
Changed ad-hoc beta builds use separate Keychain storage, so you may need to
sign in again after updating. Bibbles will not ask you to authorize access to
another build's saved credentials. Never approve an unrelated Keychain item.
AI operations require internet and a signed-in account. Voice and relevant
screen/selection content may be sent to Bibbles' cloud services when you invoke
those features; screen questions are not entirely on-device. Plan limits apply.

This beta is not certified bug-free or approved for sensitive/confidential work.
Read and verify generated instructions and Mac actions. AI targeting can be
wrong; cancelling is safer than following a misplaced mark. Permissions can be
revoked in System Settings → Privacy & Security. Ad-hoc identity can change
between builds, which can require granting permissions again. Do not run a
development build and this beta simultaneously.

Feedback
--------
Send your friend the macOS version, Apple silicon/Intel model, exact reproduction
steps, expected/actual behavior, and a redacted screenshot if useful. Never send
passwords, API keys, access tokens, one-time codes or confidential screen content.
Include "Bibbles 0.1.0 beta, build 5" in the report.
