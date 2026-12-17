# Bibbles Live · developer preview

The separate [Bibbles Realtime preview](BIBBLES_REALTIME.md) adds continuous WebRTC window video, parallel speech and early actions. This document covers the earlier sampled Live build.

[Architecture, trust boundaries and scale plan](BIBBLES_LIVE_ARCHITECTURE.md)

## Try the preview

1. Quit the earlier Bibbles Agentic Dev process before opening `.build/bibbles-live/Bibbles Live.app`. Both use the same developer bundle identity, preferences, credentials and global shortcuts. The developer app may still display its original internal name.
2. In Settings → Developer enable Local mode and Screen Agent. Enable Screen Agent · Live for capture bursts on macOS 14.2 or newer. Configure a model and key for Act. Check Accessibility in macOS Privacy & Security, plus Screen Recording for visual tasks and Microphone for speech. A typed Teach request needs no model key.
3. Focus a Finder window and open the floating agent robot. Choose **Teach** and type the exact Accessibility name of a visible button. Use `/window` in the composer to discover names. A unique visible match gets a tracking highlight. Try a missing label and verify that no action runs. The microphone submits the final transcript as a label in Teach.
4. Choose **Act** in the card. In an empty TextEdit document, request “Type Bibbles demo into this document.” Review the preview and verify the text once. Use a disposable document. Moving the mouse during execution or pressing Escape should stop further work. If interrupted, inspect the last step before retrying.
5. For a multi-step check, use a local mock form with a text field and a harmless Next button. Test focus loss, moving the window, declining a final action and stopping while a model response is pending. Confirm no late action reaches another window.

A new chat command such as `/agent open Safari` uses the action router. Teach is a selection on the agent card. Use `/find Share` in chat for an explicit read-only lookup.

## Build and verify

From the repository root with full Xcode installed, run

~~~sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --disable-sandbox --jobs 4 -Xswiftc -DBIBBLES_DEVELOPER
~~~

The repository's `scripts/update-agentic-dev-preview.sh` builds and signs the standard developer bundle, replacing the standard preview on disk. The separate Live preview was staged from that bundle with the tested executable and signed under the same development identity.

LiveWindowFeedTests exercise capacity-one replacement across 1,000 arrivals, invalid timestamps, freshness boundaries and Teach dispatch isolation. Automated coverage cannot establish real device timing, permission behavior, provider accuracy or physical event provenance.

## Validation protocol

Run fixtures on the same Mac, display scale, provider and model. Randomize run order, record warm and cold starts separately, and reset each fixture between runs. Use at least 30 paired runs per fixture for an exploratory comparison. Compare capture implementations with the same one-step planner by using a browser handoff with Live off and on. For general tasks the Live toggle also changes planning, so report those results separately.

| Fixture | Observable success | Failure signal |
| --- | --- | --- |
| Dense toolbar | Correct control highlighted without input | Wrong or ambiguous target marked |
| Static editor | Requested text appears once | Duplicate write or wrong window |
| Animated local form | Correct field after transition | Prior frame used after action |
| Confirmation | Decline leaves mock counter at zero | Any external effect |
| Pointer or Escape during action | No subsequent step dispatched | Late model response acts |
| Permission revoked or window closed | Clear stop or permitted AX-only path | Broad capture or cross-window input |

Record request-to-verified-effect p50/p95, successful tasks, uncertain outcomes, model calls, JPEG bytes, CPU seconds, peak resident memory and energy per verified task. In the local Bibbles diagnostics log, count liveFrame and windowStill outcomes under screenAgentCapture. The live hit rate is liveFrame divided by their sum. streamFallback describes startup errors and must not be counted as an extra observation.

Proposed gates for a wider pilot include zero cross-window writes, zero inputs in Teach, zero post-cancellation dispatches, no drop in verified success, and at least 20% lower median capture latency on dynamic windows without increasing cost per successful task. Measure interruption latency separately with event and dispatch timestamps. A sub-50 ms p95 local grounding target requires instrumentation on actual hardware. These are targets, with comparative results still pending.
