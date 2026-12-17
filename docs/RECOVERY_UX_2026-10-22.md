# Calm recovery UX — 22 October 2026

## Implemented

- A typed `UserFacingIssue` layer selects bounded, curated public copy. Provider bodies, SDK messages and HTTP/socket codes are not displayed by the migrated chat, floating response, account, billing, transcription and voice error sinks.
- `RecoveryNotice` uses a quiet native surface, system accent, selectable multiline text, restrained typography and context-specific actions. Cancellation is neutral, not a red error.
- Chat retains nonempty streamed answers on failure or cancellation, marks them interrupted/stopped, and saves them to the existing per-account history. Empty placeholders are removed. Incomplete answers are excluded from later model context.
- Retrying is an explicit user action and is bound to the original conversation. Attachment failures and local answers cannot accidentally replay an old request. Error presentation alone cannot grant a stale retry capability.
- Request-generation guards prevent late deltas/results from restoring a cancelled answer or crossing account boundaries. Escape remains silent; it does not reopen the response card.
- Speech failure leaves the written answer available. Existing transcript recovery and “Use transcript anyway” remain available.
- New recovery diagnostics record only allowlisted categories/domain and numeric code, not arbitrary error text or request contents. This is not a claim that every pre-existing diagnostic call has been audited.

## Main files

- `Sources/BibblesApp/Support/UserFacingIssue.swift` — typed public errors and safe diagnostic fields.
- `Sources/BibblesApp/Overlay/RecoveryNotice.swift` — shared UI and Xcode preview.
- `Sources/BibblesApp/Interaction/InteractionState.swift` — stopped state and operation-scoped recovery capabilities.
- `Sources/BibblesApp/Intelligence/ChatConversationStore.swift` — partial-answer retention, explicit retry and injected provider boundary for deterministic tests.
- `Sources/BibblesApp/App/BibblesMain.swift` — recovery actions and mapped live errors.
- `Sources/BibblesApp/Overlay/{FloatingPillView,FloatingPanelController,ChatPanelController,SettingsWindowController,PlansWindowController}.swift` — recovery presentation.
- `Sources/BibblesApp/Configuration/{AccountSession,BetaAuthStorage}.swift` and `Sources/BibblesApp/Speech/{VoiceReplyController,TranscriptionStreaming}.swift` — curated public copy.
- Existing provider/action error descriptions were also hardened so associated server strings do not become public fallback messages.
- `Tests/BibblesAppTests/{UserFacingIssueTests,ChatRecoveryTests,RecoveryNoticeRenderTests,FriendlyErrorTests}.swift` — failure injection, compatibility and visual harness.

## Verification

Run with full Xcode selected:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer sh scripts/check-phase1.sh
git diff --check
```

The full validation covers Swift tests, offline routing, billing Worker contracts and beta packaging checks. The offscreen visual harness renders synthetic recovery examples in both appearances to `/private/tmp/BibblesRecoveryPreview-light.png` and `/private/tmp/BibblesRecoveryPreview-dark.png`; both were visually inspected for clipping and contrast.

## Remaining physical tests

- Exercise a real network interruption during a long answer, then copy the partial answer and explicitly retry.
- Press Escape mid-answer/speech and confirm no window or voice resumes.
- Test denied/revoked permissions, sign-in expiry and quota notices against the deployed backend.
- Check VoiceOver, Increase Contrast, larger system text and window placement on external displays.

No live paid requests, permission changes, account deletion, app launch or Keychain approvals were performed for this upgrade. Provider routing choices are unchanged. The existing beta 5 DMG was not rebuilt and does not contain this source upgrade. macOS security/Gatekeeper alerts cannot be replaced by the app's own notices; signed and notarized distribution remains a separate release requirement.
