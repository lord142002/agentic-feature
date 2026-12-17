# Gemini 3.8 Live preview

The Gemini Developer API preview uses an authenticated Bibbles Worker WebSocket and one Google Live socket per signed-in account. A second concurrent connection for the same account is rejected. The relay uses the documented BidiGenerateContent frames and Cloudflare's outbound WebSocket upgrade, without a second SDK-managed transport. The existing typed Sonnet/OpenRouter routes and voice providers keep their current settings.

The native Swift/AppKit app already converts microphone input to 16 kHz PCM in `MicrophoneCapture` and captures protected windows through ScreenCaptureKit in `LiveWindowFeed`. Its older Live session uses the existing WebRTC and Python helper and can use Apple's Speech framework for on-device recognition. The separate assistant voice path uses Worker transcription providers and `VoiceReplyController` for synthesized playback. The new adapter reuses the microphone, window feed, and highlight controller, with a dedicated AVAudioEngine player for native Gemini audio. The Worker verifies the existing Supabase account token before handing a connection to the relay.

## Local setup

1. Use the existing Wrangler development environment for `api-worker`, including its Supabase settings. Add `GEMINI_LIVE_ENABLED=true` and `GEMINI_API_KEY` to the Worker's ignored `api-worker/.dev.vars`. Optionally set `GEMINI_LIVE_MODEL=gemini-3.8-live`. Keep the Google credential out of the desktop, command lines, and logs. A Google key stored in the existing Bibbles desktop settings belongs to the legacy direct path.
2. From `api-worker`, start `wrangler dev --local` with the project's Wrangler installation. Use the configured development Supabase environment. The relay honors the existing Worker authentication and maintenance checks.
3. Launch the developer WebRTC build with `BIBBLES_GEMINI_LIVE_WORKER_URL=http://127.0.0.1:8787` in its process environment. For a signed preview, start the bundle executable directly with that environment variable. Only override this address with a trusted development Worker because Bibbles sends its account bearer token.
4. Sign in to Bibbles. In the agent Live settings, turn on **Gemini Live via Bibbles (beta)**. The **Go Live** starts the microphone session. Press Escape or choose **Stop** in the notch to end it. To send images too, enable **Share active window with Gemini** before starting. Screen consent resets after the session. An enabled Desktop opt-in still needs the backend flag.

## Media and tool boundaries

The desktop waits for Google setup to complete and then streams 16 kHz mono PCM16. Returned 24 kHz PCM is played directly. Output audio transcription supplies captions. Google interruption events clear buffered playback. The relay forwards a maximum of one changed protected JPEG per second. Changing the focused window or revoking window access ends screen sharing and leaves the microphone session active. Mic-only starts without screen permission.

Tool context uses named accessibility controls from the protected, focused window. Version and target IDs expire when the protected image changes. Duplicate or ambiguous controls are refused. GEMINI cannot issue raw coordinates or commands. The narrow click allowlist covers basic navigation labels. For an allowlisted navigation control, Gemini Live matches the input audio transcription to a literal command such as “Click Next”. It revalidates the screen version, focused window, and AX element before issuing AXPress. Each spoken click is consumed once. Sending, purchases, deletions, and other writes are unavailable through this adapter. Connections expire after five minutes. Starting again creates a fresh session with empty queues and tool IDs.

## Tests and rollback

- Run `npm --prefix api-worker test`.
- Run `BIBBLES_WEBRTC=1 swift test -Xswiftc -DBIBBLES_DEVELOPER --filter 'GeminiLiveAdapterTests|RealtimePeerTests|LiveWindowFeedTests|LiveCapturePrivacyTests|ModelCatalogTests'`.
- With an authorized relay key, ask a Hinglish question, enable sharing in a disposable window, request a highlight, and say **Click Next** to press a unique **Next** button. For the stale-target case switch windows before the click and verify that screen sharing ends, voice continues, and the button was never pressed.
- Turn off the preview toggle to select the previous voice path. To block all relay connections, set `GEMINI_LIVE_ENABLED=false` on the development backend. Typed chat keeps its existing routing. No production change is needed.
- `gemini-live-1` is blocked pending protocol and tool verification.

[Google model documentation](https://aistudio.google.com/docs/models/gemini-3.8-live) · [BidiGenerateContent reference](https://aistudio.google.com/api-reference/live) · [Cloudflare WebSockets](https://developers.cloudflare.com/durable-objects/best-practices/websockets/)

## Live app commands

Enable Local mode and the Apps & windows agent in the developer build. Ordinary hands-free Live checks for a complete app command before routing to a planner. Try “Open Safari and Notes side by side”, “Arrange Xcode on the left and Notes on the right”, or “Open Notes then maximize Safari”. The English grammar accepts up to four distinct apps. It resolves names locally, checks the whole plan, and uses the existing executor, window checks, stop controls and undo history. Unsupported ordinary Live requests retain the existing agent routing. The localPlanMs diagnostic measures compilation and inventory lookup only.

Managed Gemini needs active window sharing for this tool. The model calls get_screen_context then run_app_plan with just the returned version. The Mac uses the input audio transcript, never model-supplied step text. It waits for a final transcript or 600 ms of voice and transcript silence, checks the shared window and image again, and consumes the request once. Missing, ambiguous, stale, busy and unsupported requests fail without a second provider. A dispatched result means the Mac accepted the task. Check the notch and task history for its outcome. Changing focus ends window sharing, including when opening another app. Escape and Notch Stop cancel the session and remaining work.

Use the matching Worker and desktop builds together. To roll back the beta path, disable Gemini Live via Bibbles. Disable Apps & windows to exclude local app plans. Typed chat is unaffected.
