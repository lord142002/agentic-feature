# Bibbles Realtime · macOS developer preview

Open the Agent card to type a task, preview where it would land or speak with **Go live**. The separate **Screen Agent · Live** setting controls how often the planner looks again during a submitted task. For background, see the [Freefall source review](FREEFALL_REVIEW.md) and [collaborator integration review](BIBBLES_COLLABORATOR_REVIEW.md).

[Agent and Live in light and dark mode](assets/bibbles-agent-live.png) · [Cursor and crosshair states](assets/bibbles-companion-states.png)

The lavender action button starts or stops Live. Drag the title area to move the card. Selecting text in the editor leaves the card in place. The Notch Island keeps decisions amber and problems rose. With Reduce Motion enabled the voice ribbon holds its shape and its opacity follows the microphone. To regenerate both visual checks from native views with sample text and levels, run `scripts/render-agent-panels.sh` and `scripts/render-live-companion.sh`.

## Desktop voice and drawing shortcuts

In **Act**, press **Go live**, speak a task and pause briefly. The task starts automatically and Bibbles keeps listening. Say “Continue” when Bibbles asks for approval, or press Escape or Stop in the notch to end Live and stop the task. Live starts ordinary actions on spoken instruction. Confirmations still apply to sensitive actions and changes that need review. Dry Run keeps its preview and editable transcript.

Without a focused window, Live uses on-device speech. This needs microphone and Speech Recognition access. Voice stays on the Mac in this mode. A requested task can still use a model to analyze its target window. When the original shared window changes, Bibbles ends that video feed and keeps listening on the Mac when local recognition is available. Start a new Live session to share video from another window.

In **Act**, ask “Draw immediate support and resistance” with the price scale visible. This goes through one window capture, local OCR and chart vision. It bypasses the desktop planner. The Mac maps the returned prices against the visible axis and checks the window again before showing the overlay. A missing axis can leave only an estimated position. These temporary marks do not edit the trading app or submit orders. Dry Run and Teach retain their separate controls.

Simple shapes stay local. In developer Local mode with OpenRouter configured, creative sketches send the description and chart requests send the image and OCR to Sonnet 5.5 via OpenRouter. The general screen planner selection is unchanged. A malformed sketch can trigger one shorter request. The Live planner also checks for the same proposed step three times, or a two-step cycle, against repeated control and page observations. A changing page can evade that check, and a legitimate repeated operation can be stopped.

### Signed regression checks

Launch with `--test-live-act --test-go-live-button --test-live-cloud` to drive an isolated Chrome form from recorded speech while OpenRouter connects. The `liveActFixture` log verifies one click on Next, the expected field value, one click on Finish from a second utterance and the notch stop handler. In the signed run, the first verified click arrived 6.10 seconds after the test pressed Go Live. The executor dispatched the press 829 ms after it received the complete request. The test feeds recorded PCM into speech recognition and checks the result through Accessibility.

Launch the developer preview with `--drawing-smoke --agent-chart-fixture` to open an isolated Chrome profile and submit a synthetic chart through Act. This makes a paid model request. Check the `chartProbe` entries in the diagnostics log for two marks, the detected axis, both expected prices, an unchanged window, a visible overlay and no planner. One run took 5.21 seconds from submission to overlay and marked 98 and 102 correctly. This fixture does not measure accuracy on live markets.

Use `--drawing-smoke --desktop-voice-fixture` with the recorded speech fixture to simulate no focused window and check local transcription through Finish. This does not test physical microphone quality. Running `--drawing-smoke` alone makes model requests for a sailboat sketch and a synthetic chart.

## First run

1. Quit other Bibbles developer instances. Open `.build/bibbles-realtime/Bibbles Realtime.app` in place. It shares the Agentic Dev bundle identifier, shortcuts, Keychain and preferences. Keep `.build/rtc-python` beside the preview build directory unless the app includes the optional media helper.
2. In **Settings → Developer**, enable Local mode, Screen Agent and the agent robot. **Local mode can still call cloud models.** For cloud Live, save an OpenRouter key with credit and realtime access under Provider keys. Choose the screen planner under **Models**. You can also open the Agent card by typing `/agent` in Chat.
3. Grant Accessibility and Microphone for Live. Cloud Live also needs Screen Recording. Allow Speech Recognition for local dictation on a Mac with an available on-device recognizer for the current language. A permission prompt can change focus. Return to the intended window before retrying.
4. Focus a non-sensitive practice window with a visible **Next** control. Open the robot and select **Dry Run**. Type “Click Next” and submit. Look for the crosshair and the read-only plan in the Notch Island. **Show target** can display the target again while the selected window and hit remain eligible.
5. For a voice preview, return to **Dry Run**, open the sliders beside **Go live** and enable **On-device voice**. Choose the system or built-in microphone. Press **Go live** and say “Find Next.” **Finish** appends the words to the editable draft. Check the wording and the current window before submitting.

## Choose the level of control

| Control | What happens |
|---|---|
| **Act** | Submit a task to the enabled Screen, Apps & Windows or Files agent. Turn on **Ask before starting agent tasks** to inspect a plan first. Screen tasks use the Notch Island. |
| **Dry Run** | Preview the current screen plan. The first step gets a crosshair if it has a valid point. Keyboard-only steps have text. The preview cannot issue input, open an app or submit a write. It discards executable actions and rejects Start and Continue. To act, submit a fresh task in Act. |
| **Teach** | Name a control to highlight in the selected window. You handle the click. |
| **Review** | With the task field empty, choose one of the three reviews below. The configured screen model receives a single protected window image and a fixed question. Bibbles accepts only an observation, interpretation and suggested next step. |

**Debug an error** looks for the first useful diagnostic, its location and a way to test the proposed explanation. **Review a chart** describes readable symbols, units, times and changes in the visible snapshot. It flags missing context and has no market feed or order tools. **Edit a story** proposes a stronger opening and a specific cut without editing or publishing the draft. Check all three against the actual window. The structured format constrains the available actions, but the content can still be wrong.

**Read-only** describes authority over the target app. A submitted Dry Run can send the request, screen image and Accessibility context to a planner. It skips saved form details, remembered plans, optional browser extraction and the Files and Apps executors. Research-note requests get a description without a search or write. Bibbles can still record the request and result in its own history. Keep confidential text and account data out of practice windows.

![Lavender companion showing idle, listening, thinking, working, paused, error, done and dry-run states](assets/bibbles-companion-states.png)

The click-through companion follows the pointer when idle, responds to microphone levels while listening, shimmers during planning and travels to a target while working. Amber signals a pause. An error shakes once and shows a reason. Read the label on the checkmark to distinguish a draft, review or preview from an executed task. Enable macOS **Reduce Motion** to skip flights and other motion effects.

## Speak while the connection opens

The small microphone inside the task field uses cloud dictation and submits the recognized task when you stop. Closing the panel cancels dictation. Choosing on-device voice for Live hides this separate cloud microphone. **Go live** opens a separate session. Act starts a spoken task automatically. Dry Run produces a draft you can edit. Use the **Live settings** sliders to choose where that session runs. **On-device voice** needs no OpenRouter key and starts no window stream or cloud audio session. It still examines the selected window locally for targeting. Act can call an AI provider to plan or complete a task even when speech recognition runs on the Mac. With the option off, Live sends window images and microphone audio to OpenRouter. Local recognition can provide words and highlights before the cloud connection is ready.

- Say “Find Share” to mark a unique visible Accessibility control. A partial phrase such as “Click Next” can also locate a control. It grants no permission to click.
- In **Act**, “Scroll down now, and find Share” can send one five-line scroll while you speak. The English direction prefix must remain stable for 300 ms. The optional **Quick scroll** setting also accepts an opening “Down” or “Up” after its recognizer is ready. Both share the one-scroll limit. Dry Run disables both.
- In Dry Run, **Finish** stops capture and appends words to the draft. In Act, **Stop Live** ends capture. Bibbles strips a scroll command that already ran before dispatching the rest of the utterance. A posted scroll might have no effect at the end of a page. Later speech corrections cannot retract it.
- **Escape** and **Stop** in Notch Island end Live and stop the current task. Closing the Live card ends capture. When the shared window changes, Act can continue listening locally. Dry Run still finishes after 60 seconds. Ordinary mouse and keyboard input can continue during a task. Changing focus or covering the target can invalidate an action.

## Live planner latency

Act starts the window capture while it reads Accessibility. The Live planner asks for one step at a time, with 1,600 output tokens and a 16-second deadline per provider attempt. The executor still checks the proposed action against the current window. Live's screen planner uses the saved OpenRouter key. The model comparison uses an isolated Chrome profile and measures the first verified action and the final state through Accessibility.

The shipment pilot tested the same three-step task through OpenRouter. GPT-6.1 Terra completed it in 28.06 seconds, with the first verified action at 7.44 seconds and zero wrong clicks. Claude Sonnet 5.5 completed it in 24.81 seconds with a first action at 3.98 seconds and one wrong click. Gemini 3.8 Flash completed one step before the request timed out. Terra starts each task as primary and Sonnet is the backup. After a usable fallback reply, that provider leads the remaining rounds of the same task. Live can reobserve and recover once when it receives no usable plan. That recovery gives each model up to 28 seconds and preserves the separate budget for a stale control or window. One trial per model gives limited evidence. The local fixture does not reproduce Skydive’s OSWorld 2.1 benchmark.

For a deliberate early navigation step, say “Click Next now, then…” and continue with the rest of the task. Only a verified navigation button is eligible. Bibbles tracks whether it already attempted the press so the completed transcript cannot replay it. The follow-up is resolved separately against the current window. In a recorded-speech test, Chrome accepted the Next press 1.26 seconds after speech onset while the recording continued. The field contained the requested text 7.16 seconds after Go Live. The test confirmed that the Next press occurred once. A separate “Click Finish” utterance did not complete in that replay. The ordinary two-turn voice fixture passed in its separate run.

## How a submitted task is handled

The [local decider](../Sources/BibblesApp/Agents/ScreenDecider.swift) checks short, complete requests before asking for a screenshot. It recognizes four scroll directions, browser-only shortcuts such as “New tab” and named presses. An explicit “click X and fill Y with Z” can also run locally when both controls match uniquely in the current window. A named press requires a unique, visible button, link or radio control. An ambiguous match cannot authorize a guessed click. The decider uses rules and Accessibility, with no second paid model call.

Other requests can use an existing shortcut, a validated remembered plan in Act or the configured multimodal [screen planner](../Sources/BibblesApp/Agents/ScreenAgentSession.swift). It validates complete actions against a fresh snapshot. The [executor](../Sources/BibblesApp/Agents/ScreenAgent.swift) rechecks the target and applies local policy. The confirmation vocabulary covers sending, deleting, selling, placing orders, publishing, deploying and merging. Certain actions such as erasing a disk or deleting an account are blocked outright. These label checks cannot cover every app or custom control. Keep secrets out of any material you send for review.

## Recovery and completion

A moved window invalidates the remaining actions. Bibbles captures it again before issuing any fresh actions. A closed window can be replaced by a focused window from the same app. After an explicit app switch, Bibbles waits for the destination to settle and builds a new plan there. A foreground app change outside the task stops input. Named controls are resolved again before use, and a control that changes under the pointer causes a fresh look.

The planner receives a record of completed and unconfirmed actions. A second proposal to activate the same unconfirmed control is blocked even if it uses different wording. Complex Live tasks can make an extra observation before reporting completion. The report still flags unconfirmed effects and calls out when it cannot establish the final state.

Use the signed developer preview with `--test-window-recovery` for the resize and handoff checks, `--test-multi-app-goal` for the OpenRouter-backed Chrome-to-TextEdit transfer, and `--screen-model-benchmark --recovery-pilot` for the three browser workflows. Score a run as clean only if the requested final state is verified, no wrong actions were recorded and no one intervened. In the recovery pilot, Terra completed shipment, incident and inventory with zero wrong clicks. The three runs took 29.88, 25.05 and 27.86 seconds. The resize test blocked input from the stale window observation and advanced Chrome after a refresh. The model-driven handoff copied the revealed record to the scoped TextEdit scratch document with an exact match in 28.97 seconds. A regression test checks that drafted document text is accepted only when the running app is verified as TextEdit and the target is a document text area. The browser pilot and one cross-app fixture are regression checks. Establishing a 95% success rate requires repeated, representative multi-app trials with varied windows, app state and failure conditions.

An explicit one-line transfer into an already-open TextEdit scratch document can finish locally after the source step. Bibbles requires one unambiguous visible record containing every requested field, plus the scoped scratch document and a single empty document body. Incomplete, conflicting or unfamiliar formats continue through the regular planner. The local path checks the written value through Accessibility.

The `--multi-app-reliability` benchmark runs twenty scored Chrome-to-TextEdit workflows in fresh profiles and scratch documents. The cases vary record-selection rules, option order and whether a resize or control replacement happens after planning. Add `--smoke` to run four development cases with separate source values and scratch documents. The twenty acceptance cases have different fixtures from that pilot. JSON reports go into the build directory after each trial. A clean result requires the scheduled change to occur, the expected source record to be opened, an exact destination match, no wrong clicks, no rejected action proposals and no outstanding verification warning. The suite passes at nineteen clean runs out of twenty with zero wrong clicks. The score covers this fixture suite and this app pair. A pass is no longer possible once two runs fail, so the runner saves the partial report and stops. Use `--reliability-case=N` to rerun one failed case or `--local-handoff-proof` to verify a pre-revealed synthetic record without a model. Those isolated runs do not count toward the 20-run gate.

The best partial scored attempt recorded 10 clean runs out of 12 and zero wrong clicks. The 20-case acceptance gate remains unmet. The local proof transferred and verified the already-visible record in 4.66 seconds without a model call. The final provider-dependent retest failed before any input after both configured OpenRouter models exceeded the recovery deadline. The operator report preserves blocked proposals, incomplete outcomes and actual wrong clicks separately.

## Data path

~~~mermaid
sequenceDiagram
    participant Mac as Swift client
    participant Peer as Local aiortc process
    participant Model as OpenRouter Live
    Mac->>Peer: SDP offer and key over private process pipe
    Peer-->>Mac: SDP answer
    Peer->>Model: session.update with transcription and point tool
    Peer-->>Mac: Ready over WebRTC data channel
    Mac->>Peer: ScreenCaptureKit window over video track
    Peer->>Model: First JPEG
    Peer-->>Mac: Video ready
    par During speech
        Mac->>Peer: Continuous video at up to 15 fps
        Peer->>Model: Changed JPEG at up to 2 fps
    and Voice
        Mac->>Peer: 16 kHz mono PCM in ordered 20 ms messages
        Peer->>Model: Streaming realtime audio
    and Local fast path
        Mac->>Mac: Partial recognition, verify window, highlight or scroll once
    and Model feedback
        Model-->>Peer: Transcript deltas and point suggestions
        Peer-->>Mac: Ordered events, AX verification before drawing
    end
    Mac->>Peer: Finish after last audio message
    Peer->>Model: Silence to flush server VAD
    Peer-->>Mac: Finished after bounded transcript drain
~~~

**Transport.** The WebRTC leg connects [Swift](../Sources/BibblesApp/Agents/RealtimePeer.swift) and [aiortc](../Tools/Realtime/bridge.py) on the same Mac, using host ICE candidates and private signaling pipes. The child receives the API key via stdin and authenticates to OpenRouter with a Bearer header over TLS. The [adapter](../Tools/Realtime/openrouter.py) sends updated JPEGs and resamples native 16 kHz mono PCM to 24 kHz for the provider WebSocket. The client plays no spoken model response in this loop.

**Video.** ScreenCaptureKit captures one window at up to 15 fps, excluding the cursor and system audio. The native encoder can repeat a static frame every 500 ms. The bridge keeps the newest decoded frame, samples it at most twice a second and compares color changes against the last accepted sample. After five skips it tries a full JPEG encode. It suppresses identical JPEGs even on a full check. This reduces static traffic, and small changes can take longer to reach the model.

**Privacy.** [Capture protection](../Sources/BibblesApp/Agents/LiveCapturePrivacy.swift) sends neutral video when a password control has focus or the focus check fails. The planner refuses an unsafe still image. Known nonfocused secure fields are masked, with a bounded Accessibility scan and a cache of up to 400 ms. Off-focus detection is best effort. Custom or moving controls, plain-text credentials, terminal output and arbitrary sensitive content can remain visible. Hiding video does not silence audio or remove earlier images from the provider session.

**Voice and recovery.** While connecting, [RealtimeSession](../Sources/BibblesApp/Agents/RealtimeSession.swift) keeps up to 50 recent 20 ms packets when local recognition or a partial transcript is available, otherwise up to 850 packets (17 seconds). It forwards audio after the first image. The ordered channel slows audio sends at 16,000 buffered bytes and gates general sends at 32,000. The receiver caps its queue at 100 messages. Backlog errors end cloud streaming. Generation checks discard old callbacks.

The bridge can retry transient handshake errors once within 7- and 8-second attempt budgets. The client bounds video readiness at 18 seconds per connection and can open one replacement connection for eligible errors. It clears pending cloud audio on failure. Local recognition can preserve useful words through a reconnect and continue alone after fallback. Missing permissions, authentication, billing, rate limits and TLS errors have separate messages. A connected Finish sends a silence tail and allows 1.5 seconds for transcript updates. Late corrections may be lost.

OpenRouter can suggest a control label for a temporary highlight. Only local speech recognition can request early scrolling. The Mac verifies the target window, bounds and center hit before posting a scroll.

## Rebuild and verify

Use macOS 14.2+, full Xcode and an Apple Development identity. Ensure `python3` and `python3.12` resolve to Python 3.12 because the provider adapter relies on `audioop`. From the repository root run

~~~sh
BIBBLES_WEBRTC=1 scripts/update-agentic-dev-preview.sh
BIBBLES_WEBRTC=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --disable-sandbox --jobs 4 -Xswiftc -DBIBBLES_DEVELOPER
PYTHONPATH=Tools/Realtime .build/rtc-python/bin/python -m unittest discover -s Tools/Realtime -p 'test*.py'
~~~

The WebRTC flag adds the pinned framework and installs the receiver in `.build/rtc-python`. The usual developer build without this flag omits the WebRTC dependency. To test an app-local runtime, build with both flags.

~~~sh
BIBBLES_WEBRTC=1 BIBBLES_BUNDLE_MEDIA=1 scripts/update-agentic-dev-preview.sh
~~~

The [packaging script](../scripts/package-realtime-helper.sh) uses Python 3.12 and PyInstaller to freeze the WebRTC bridge and local command decoder into **BibblesMedia**. The build places the signed helper tree at `Contents/Resources/BibblesMedia`, checks its leaf signing identity and runs the self-test again inside the staged app. The app prefers this executable when present and falls back to the adjacent virtual environment for unpackaged development. Its offline self-test exercises PCM conversion, JPEG encoding and a WebRTC offer. A relocated ad hoc copy took 24.4 seconds to start on the first offline test, compared with 0.43–0.59 seconds for warm tests. First launch on a new Mac remains uncharacterized. This is an opt-in development build. Public distribution still requires a clean-Mac installation test, signing and notarization checks, and review of native codec redistribution and third-party notices.

`RealtimePeerTests` checks native WebRTC with synthetic pixels and PCM, an early target, more media after the target and ordered Finish. Other tests cover decider routing, previews, privacy masks, companion geometry, retries and changed-frame filtering. The live provider check is opt-in and can incur charges. See the [WebRTC Swift distribution](https://github.com/stasel/WebRTC) and [aiortc](https://github.com/aiortc).

## Interpreting timing and test results

The [screen timing log](../Sources/BibblesApp/Agents/ScreenTiming.swift) records milliseconds for one planning round and the first instrumented input. Missing fields mean unavailable. These measurements have different boundaries from the [reference implementation](FREEFALL_REVIEW.md#the-six-clocks).

| Log field | Boundary |
|---|---|
| `observationMs` | Round start to observation ready, or to local plan readiness when no separate observation is recorded. |
| `transportMs` | URLSession fetch start through upload, plus first response byte through download for the last measured transaction. |
| `inferenceEstimateMs` | End of upload to first response byte, including network and server wait. The buffered endpoint cannot isolate model computation. |
| `dispatchMs` | Validated plan to first instrumented input, including any approval wait and targeting. |
| `appResponseMs` | First instrumented input to a detectable Accessibility transition for supported presses. |
| `feedbackMs` | That readback to the next ready observation, when the task continues. |

`firstInputMs` measures round start to dispatch. It establishes neither a correct result nor speech-onset latency. Use a fixture that independently verifies the change and count missing results and failed runs.

### Companion checks on 16 December 2026

The lavender developer build ran 681 Swift tests with four skipped and zero failures. Three skips required Docker and one required the opt-in provider check. All five Python bridge tests passed. The panel render check measured 440 × 262 points in Act and Dry Run and 440 × 302 points with a sample two-line transcript. With an extended prior result, the Teach, Act and active Dry Run fixtures measured 369, 487 and 537 points tall respectively, within the 560-point limit. Heights vary with content. The following observations come from signed builds running against a disposable Chrome profile.

| Check | Observed result |
|---|---|
| `--migrated-chrome-self-test --companion-check --test-window-reviews` | The final signed preview showed the crosshair for “Click Next” after 81 ms of local observation. The pointer and page stayed unchanged, actionable steps were discarded and Continue was rejected. The three model reviews returned expected fixture terms with no actions. Approved navigation changed the page after 159 ms and reached Done. A separate run took 211 ms. Both verified navigation, field entry and Undo. |
| `--realtime-hardware-test --test-go-live-button --fixture-pcm --test-voice-preview` | The hardware mic delivered 49 frames during the one-second preflight. The generated phrase produced feedback in 20 ms and first words in 807 ms. Next was marked at 2,982 ms while speech continued. No scroll or click occurred. The session reported no upload and preserved the draft. |
| `--realtime-hardware-test --test-go-live-button --fixture-pcm --test-live-reconnect --test-live-finish-disconnect` | The local panel acknowledged speech in 21 ms. First words arrived in 760 ms, the Next highlight in 1,252 ms and cloud readiness in 7,667 ms. The provider reconnected at 12,498 ms from session start. Words survived both the forced interruption and a second drop at Finish. A separate physical click advanced the page. |
| `--realtime-hardware-test --test-go-live-button --fixture-pcm --test-quick-scroll` | The bundled decoder recognized the initial direction at 440 ms. The page confirmed scrolling after 548 ms while the recording continued. Next was marked at 2,612 ms, and the cloud connection became ready after 7,746 ms. The original draft survived Finish. |

These signed tests used a separate temporary Chrome profile. Both the main app and the bundled media helper passed strict code signature verification. The Notch Island appeared at the top and disappeared on reset. The test centered the practice window and restored its original frame. The previous false error on a successful Next click was caused by the browser retaining focus on its web area. The executor now also recognizes a changed window title together with invalidation of the original Accessibility control. The fixture checks the actual new page independently.

The PCM fixture injects generated speech at normal speed after a separate microphone check. The no-upload check records session state, without inspecting network packets. These observations do not establish subsecond completion of a new, complex spoken task.

## OpenRouter integration

Cloud Live uses [`google/gemini-3.8-live`](https://openrouter.ai/google/gemini-3.8-live) via OpenRouter. The app reads the existing OpenRouter Keychain slot at session start. A Google key is unnecessary.

Run the paid synthetic check with `BIBBLES_LIVE_PROVIDER_TEST=1 BIBBLES_TEST_PACKAGED=1` added to the Swift test command and generate `.build/realtime-spoken.wav` as 16 kHz mono PCM saying “Find the control named Share on the screen.” A normal test run skips the live provider test. The packaged test flag selects the app’s bundled Python script. The Swift test host still uses the adjacent virtual environment. Launch the signed app to exercise the frozen helper in its actual bundle.

Live verification on December 15, 2026 used the existing OpenRouter key. The native peer transmitted generated video and PCM to the live provider and received both a transcription containing “Share” and a target suggestion for “Share.” The test completed in 16.8 seconds. That duration includes connection, generated speech, silence and a deliberate five-second response wait. Actual microphone capture, action latency, physical scrolling and overlay placement were outside this synthetic test.

### Signed hardware test

Run this command from the project directory to exercise the signed preview with the Mac's built-in speaker and microphone. It creates a separate Chrome profile, displays and dismisses the Notch Island, centers the practice window and restores its frame, starts the ordinary Live session, and uses a coordinate click on Next. The click passes only if the practice field appears. The audio device selection applies to the test process.

```sh
open -n -a "$PWD/.build/bibbles-realtime/Bibbles Realtime.app" --args --realtime-hardware-test --builtin-audio
```

For a human voice trial use `--human-speaker` in place of `--builtin-audio`. Speak into the current system microphone after the practice window returns to its original position. The microphone and the practice window are shared with the configured OpenRouter service during Live.

Read the `realtimeHardware` and `realtime` entries in `~/Library/Application Support/Bibbles/diagnostics.log`. Feedback, transcript and highlight times start at the first of two consecutive above-threshold PCM frames. Feedback measures the SwiftUI update showing voice activity. Transcript measures the first local word callback. Highlight measures a verified overlay with visible bounds. Background noise or a quiet first syllable can affect that estimate. Provider readiness starts at session capture. A latency of -1 means that event was not measured. The physical click and window arrangement are separate executor checks outside the speech timer.

On December 16, 2026, a human AirPods trial delivered its first local transcript in 828 ms and its first highlight in 1,385 ms. Two subsequent visible-panel trials played the same phrase through the built-in speaker into the physical microphone. They measured 6 and 3 ms to the panel's voice acknowledgment, 1,061 and 925 ms to the first transcript, and 16,642 and 1,448 ms to the Next highlight. The second highlight appeared during playback. One run connected to OpenRouter in 12.0 seconds. The other reached its connection timeout and continued locally. A subsequent fallback test preserved the transcript in the draft. These observations establish subsecond feedback on this Mac. A subsecond target highlight remains unverified.

Earlier signed hardware runs also verified the island at the top of the display and its dismissal, a centered Chrome window and its restored frame, and a physical click that opened the fixture field. A separate Chrome run verified field filling and Undo.

In the final human AirPods trial, a controlled provider disconnect exercised on-device recognition. The visible panel acknowledged input at 10 ms, the first transcript arrived at 1,235 ms, and the verified Next highlight appeared at 1,465 ms. Further recognized words followed the highlight. Finish preserved the draft, and the physical click advanced the practice page.

### Quick scroll and multi-step execution

In Act, turn on **Quick scroll** before pressing **Go live**. When the direction prompt appears, begin with “Down” or “Up”. The listener accepts one five-line scroll within 15 seconds of capture starting and 1.5 seconds of detected speech onset. A local, limited-vocabulary recognizer listens for a direction at the beginning of the utterance. Say “Down, and find Next” to scroll and let the full transcript guide a control highlight. The toggle resets at session end. For normal dictation leave it off. A short word can be misheard, and corrections after an event is posted cannot retract it.

The signed developer build includes Vosk 0.3.44 for macOS and the small US English model 0.15. The packaging script verifies the downloaded archives against pinned SHA-256 values. The decoder receives the same 16 kHz PCM as Live through a local pipe. A changed window, a conflicting local transcript or expiry stops the early scroll. Ordinary mouse and keyboard input does not cancel Live or an active Screen Agent task. To cancel the task, press Escape or use Stop in Notch Island. The existing three-word command uses its original stability check. Both paths share the same one-shot gate. OpenRouter can suggest a highlight only.

Use the signed hardware test above with the additional flag `--test-quick-scroll`. The fixture changes its window title only after a positive scroll offset. The logged `verifiedScrollMs` ends when Accessibility returns that changed title. The timer begins with the first of two above-threshold microphone frames. The `duringPlayback` flag records whether the test voice was still playing. Add `--test-local-fallback` to simulate a disconnected provider. The benchmark excludes initial model loading and connection setup.

For multi-step tasks, speak the full request in Act and pause briefly. The **Screen Agent · Live** setting requests one action per observation, with a fresh view after each round. Standard plans can group independent field operations. The executor records the actual step indices, marks unconfirmed attempts in the next planning request and stops dependent actions after a failed field. Uncertain outcomes are excluded from successful plan memory. The overlay tries alternative arrow directions and searches for free label positions around nearby controls.

### Quick scroll measurements

The first successful acoustic test used the Mac's built-in speaker and microphone. Chrome reported a changed scroll position at 566 ms during speech. Other acoustic runs either missed the direction or received no detectable speech. The final version keeps a 160 ms audio lead-in and avoids sending extended initial silence to the command decoder.

For reproducible timing, use `--realtime-hardware-test --test-quick-scroll --fixture-pcm`. This generates “Down, and find Next, while I finish this sentence” and feeds 20 ms frames at normal speed after the decoder is ready. This path still uses the real Chrome window and physical scroll event. Two replay trials verified a scroll at 489 ms and 506 ms and highlighted Next at 2,559 ms and 2,565 ms, respectively. Both highlights appeared during playback. The first trial deliberately disconnected the provider. The second encountered a provider timeout. Both preserved a draft. These measurements apply to the short local command after the listener is ready.

### Voice start for a prepared Screen Agent plan

Enable **Ask before starting agent tasks** in Developer settings to see the plan preview. Submit the task in Act, review the preview, and press **Voice start** in Notch Island. When it shows **Say “Start”**, say “Start” to begin the displayed plan. The one-shot listener uses the system microphone and the local command decoder. It expires after 12 seconds and validates the captured window when it receives the command. The plan's existing action confirmations continue to apply. Voice start does not measure model planning time. The first action can also depend on the app responding to Accessibility or on an additional confirmation.

In Live, the microphone picker can select the built-in microphone when the system default routes to a headset. It changes only Bibbles' capture. If no speech registers after five seconds, Live prompts you to check the input. A changed capture format ends the turn. Dry Run can preserve the captured draft.

On December 16, the packaged provider test reported OpenRouter video ready in 5.94 seconds and received a transcript and a screen-target suggestion. A separate run used the physical Mac speaker and microphone, reached video ready in 5.45 seconds, highlighted Next, and produced a draft.

The prepared-plan test replayed a 3.07-second synthetic phrase in real time. It verified Chrome navigation 708 ms and 705 ms after detected speech onset, then verified field entry and Undo. The assisted reproduction command is `--migrated-chrome-self-test --voice-start-self-test`. It creates a disposable Chrome profile. An optional 16 kHz mono PCM WAV at `.build/realtime-voice-start.wav` lets the test use cached speech. The timed action is the first step of a loaded preview. Fresh model planning and handoff through a physical microphone for Voice Start were outside that timing benchmark.

### OpenRouter Screen Agent comparison

Run the signed developer preview with `--screen-model-benchmark` to compare GPT-6.1 Terra and Gemini 3.8 Flash. Each model runs the same shipment, incident and inventory workflows twice in separate Chrome profiles. The test alternates model order, supplies the same visible content and request for each pair, and uses Screen Agent Live's one-action-per-observation loop with model fallback disabled.

The benchmark starts its timer after the fixture window stabilizes. The page records its first correct transition, wrong button activations and successful review. Review requires the two correct choices and the exact case reference. The runner approves only named controls in the disposable page. Trials end after 80 seconds or when the agent stops. Initial fixture setup can retry. API failures and timeouts count against completion. First-action medians use trials with a verified first action. The test covers browser workflows with text, visible controls and a form field. It does not measure voice latency, pixel-only interfaces or cross-app workflows.

Per-trial results are written to `.build/screen-model-benchmark.json` beside the preview. The winner is selected by completion rate, then wrong clicks, then median elapsed time to the first correct action.

The December 16 paired run selected GPT-6.1 Terra. Terra completed 3 of 6 trials, with 0 wrong clicks and a median first correct action of 8.09 seconds across 5 trials with a verified action. Gemini 3.8 Flash completed 0 of 6, with 0 wrong clicks and a median of 46.40 seconds across 4 trials with a verified action. Terra completed shipment twice and incident once. Its three remaining trials stopped on a network error, rate limit or loss of window focus. Flash had five timeouts and one network error. Several Flash replies used an action shape the production parser rejected. Both models ran through their current production request formats, including strict structured output for Terra. This comparison measures the models as integrated in Bibbles with the observed OpenRouter conditions.

### Cursor targeting and reliability

The Screen Agent resolves a named press to a single exact normalized Accessibility match. For a labeled point, it prefers a direct hit and otherwise allows a gap up to one third of the shorter edge, capped at 12 screen points. Competing nearby matches disable the magnet. The overlay rotates around the actual hotspot by at most six degrees. A named card-sized button, link or radio control expands a lavender-edged caption. Reduce Motion skips travel, rotation, expansion and click pulses.

Before a named press the executor checks the live title, enabled state, frame, role, focused window and center hit. Physical clicks hover for 55 ms and recheck the top window, hit identity and label. Unsupported Accessibility clicks can fall back to physical input. An ambiguous response from an attempted Accessibility click stops that action. Focus loss to another app remains a stop condition.

Only OpenRouter screen planning can retry transient connection failures or HTTP 408, 429, 500, 502, 503 and 504. At most two retries fit inside the existing per-model timeout. Numeric Retry-After values above eight seconds and unrecognized hints skip the retry. Retries may incur additional inference charges. No input events are part of the request retry loop.

Use the signed preview with these arguments.

- `--screen-model-benchmark --cursor-probe` verifies a physical click and an exact-label snap from three points outside a card in a disposable Chrome profile. It bypasses model planning. Timing includes control lookup and executor settling. Results go to `.build/cursor-probe.json`.
- `--screen-model-benchmark --terra-only` runs the original six Terra trials and writes `.build/terra-cursor-benchmark.json`, preserving the paired baseline.

### Acceptance criteria for a completion rate above 95%

Keep the six fixtures as a smoke test. Before a release claim, freeze a representative set of independent tasks across apps, layouts, display scales, similar labels, slow pages, interruptions and provider incidents. Predeclare the task deadline and required end state. Verify the resulting state independently. Count a timeout, provider error or missing result as a failed trial, and report blocked attempts separately from wrong activations. Track median and p95 time to first correct action, the fraction with no correct action, and the number of unapproved effects. For an example release gate, 195 successes in 200 independent tasks gives a two-sided 95% Wilson lower bound below 95%. Require at least 197 of 200 to clear the bound, plus no unapproved consequential actions. Repeated runs of the same three tasks do not establish this generalization.

The December 16 cursor probe verified both Chrome transitions with zero wrong clicks. The physical click was observed at 715 ms and both steps finished in 1,540 ms. The Terra-only rerun completed 5/6 trials with zero wrong button activations. The first shipment attempt timed out during planning at 45 seconds. First correct actions on the remaining five trials took 19,267, 13,067, 8,807, 8,511 and 13,626 ms (median 13,067 ms). Network conditions varied between runs. The data cannot isolate a causal effect of retries or cursor changes.

### Input and stop checks with Terra

Run the signed preview with `--screen-model-benchmark --terra-input-check`. This runs the shipment workflow in three disposable Chrome profiles with the configured OpenRouter key. The first run posts mouse movement, a click and three keystrokes into a scratch field while Terra is planning. The other two post Escape or click the visible Notch Stop button after the first correct workflow transition, while Terra is planning the next step. The fixture counts workflow button activations for ten seconds after each stop. Stop latency is measured from posting input to observing the task leave its active state. The report is written to `.build/terra-input-check.json`.

Use the signed preview with `--realtime-hardware-test --fixture-pcm --test-go-live-button --test-live-reconnect --test-live-finish-disconnect` to open a disposable Chrome window, exercise Go Live with a prior draft, simulate a connection failure after video readiness, and verify draft preservation during a second failure at Finish. Use `--test-local-fallback` in place of the three `--test-…` options to exercise a startup failure that exhausts the reconnect attempt.
