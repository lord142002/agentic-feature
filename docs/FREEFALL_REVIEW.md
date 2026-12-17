# Freefall and Bibbles Realtime

**Engineering review · 16 December 2026**

**Decision** — Keep the Mac in charge of input. Use a small local decision layer for clear commands and risky targets. Give the planner the remaining tasks. Use exactly the same target checks for a preview and an action, and give preview code no input capability.

## What was examined

The public [Freefall source snapshot][repo] is commit `4fbea320c251e3f579616a553fb0d8d7a5b68b91`. This review traces the Swift client, Python session, decision and planning paths, capture, overlay, input, risk checks, retry handling and published benchmark data. The [MIT license][license] requires preserving the copyright and permission notice in copies or substantial portions of the software. No Freefall runtime, model or source code is needed by this review. The source was available, so binary reverse engineering offered no advantage.

See the [Bibbles Realtime implementation and validation guide](BIBBLES_REALTIME.md) for the integrated design, current limitations and measured results. The Bibbles column below describes the working tree **before** this integration. The recommendations and release checks are design decisions for evaluation. A row in this document does not establish that a feature has shipped.

## Architecture comparison

| Area | Evidence in Freefall | Bibbles baseline and decision |
|---|---|---|
| Audio and video | The [Live agent][live] runs separate audio, video and event loops. It favors fresh frames, speeds up when speaking or running tools, skips unchanged images and optionally sends a crop with context. A full audio queue can drop incoming packets. | [RealtimeSession](../Sources/BibblesApp/Agents/RealtimeSession.swift) runs macOS recognition alongside microphone capture. [RealtimePeer](../Sources/BibblesApp/Agents/RealtimePeer.swift) and the [bridge](../Tools/Realtime/bridge.py) use WebRTC locally and send sampled images and audio over OpenRouter's socket. Preserve local transcription across reconnects. Count gaps and high-water events so missing words are visible. |
| Observation quality | The Swift [frame filter][frame] samples 256 × 160 luminance locations. The reference changes only when a change is reported, so repeated small changes accumulate. The Python [loop][loop] can skip rechecks for repeated motion in the same area. | [LiveWindowFeed](../Sources/BibblesApp/Agents/LiveWindowFeed.swift) retains the latest complete window buffer. Planning rejects samples over 250 ms old or before the observation boundary. The bridge compares encoded JPEGs. Prefer a pre-encode change filter, retain the last accepted baseline and force a fresh observation after input. Never infer success from an animated ticker. |
| Decision layer | The [decision interface][decision] covers addressee, target selection, risk, completion and replanning. The Python [configuration][config] selects an OpenAI decision provider by default. The [server launch path][cli] switches to local heuristics when the key is unavailable. [Local scoring][local] uses language rules and word overlap. Its completion probability can be neutral. | [ScreenAgentSession](../Sources/BibblesApp/Agents/ScreenAgentSession.swift) already has deterministic shortcuts, remembered plans, structured planning and per-round validation. Keep a local policy check independent of model confidence. Narrow exact matches can avoid an extra network call. Send unresolved tasks to the configured planner once. A heuristic confidence score cannot establish success. |
| Planning | Freefall's [parser][grammar] accepts streamed command lines. [StreamGuard][guard] reassembles offset-tagged text, suppresses replays and aborts conflicting attempts. Plain strings pass through. The client also remembers recent [command IDs][seen]. | [ScreenAgent](../Sources/BibblesApp/Agents/ScreenAgent.swift) parses structured actions and validates them against a snapshot. Keep complete structured steps, round limits and separate authorization. Never execute a JSON prefix. If streaming is introduced, attach a session, observation and step ID at dispatch. Re-observe an uncertain effect before retrying. |
| Fast commands | [Instant commands][instant] use a narrow grammar and known app context. A browser shortcut can run a program in an IDE. The [session][session] sends matched commands through its normal safety path. | Local Live already supports limited early scrolling and pointing. Prefer reversible visual previews during incomplete speech. Limit shortcuts by bundle identifier, front window and exact utterance. Reject a command followed by qualifications or negation. Keep non-idempotent operations out of partial speech. |
| Target resolution | The [resolver][resolve] tries accessibility data and then optional visual grounding. [Dispatch][dispatch] checks stale coordinate regions. The [native executor][executor] checks target ownership for restricted physical events, and can use Accessibility for background work. | Retain unique AX matches and [bounded cursor snapping](../Sources/BibblesApp/Agents/AgentCursor.swift). Recheck the hit after flight and after any confirmation. Disagreement between role, name, point and focused window requires a fresh look. Approximating a point can be useful for guidance, but an ambiguous match must never authorize a click. |
| Safety | The [gate][gate] separates denials, mandatory confirmation, risk estimates and a lower bound based on the actual element and dialog. It examines held modifiers and keyboard equivalents. Its configurable risk timeout is 2.5 seconds. | `ScreenSafety`, `ScreenPlanValidator` and `ScreenExecutor` already evaluate labels and final steps. Include live AX names, dialog context, focused Return or Space targets, menu items, shortcuts and drag destinations. A model-supplied safe label must never lower risk. Preserve single Escape and Notch Stop. Ordinary typing and pointer movement should leave the task running while invalidating stale targets. |
| Preview and guidance | In [the client][executor], dry-run normally receives a recording event poster. Guide refuses mutating commands. Opens, clipboard changes and element commands have distinct handling. [BuddyModel][buddy] separates pointer movement, speech level, confirmation, error and completion. | A plan list alone does not show where the next click would land. Use a labeled crosshair on the actual resolved target. Show descriptions for nonspatial steps. Keep Preview separate from Act and gate app opens, file writes, clipboard operations, hotkeys, early voice actions and provider tools too. Previewing cannot prove a future screen state. |
| Privacy | The Swift [secure field mask][mask] checks focused fields, holds frames it cannot classify, and refreshes other secure field bounds on a budget. [Upstream limits][security] include custom fields and browser uncertainty. [Telemetry][telemetry] can retain prompts and typed content locally. | Preserve single-window scope. Inspect before pixels leave the Mac. Treat voice, screen pixels, AX labels, web page content, saved task memory and network logs as separate disclosure surfaces. Test still screenshots separately from video. Store timing and result categories without customer text. |
| Recovery | The [session][session] coordinates active tasks, held frames, stop, mode and tool ownership. The [Live agent][live] cancels remaining calls on stop. | Keep Live transport recovery distinct from planner HTTP retries and native effect retries. A transport reconnect may restore observation. It must never post an earlier action again. Keep useful words as an editable draft. Show the active provider or local-only state accurately. |

## How the interaction should feel

| State | What a person should see | What changes the state |
|---|---|---|
| Idle | A small companion offset from the pointer without covering its target | The user opens the relevant surface. Closing it removes the companion. |
| Listening | Rings track the real microphone level. Silence stays quiet. | Audio capture starts and ends, independently of cloud readiness. |
| Thinking | A subtle shimmer and a short status | Planning or resolving a target is in progress. |
| Working | A flight to a verified target, or a short label for a nonspatial step | The executor begins the step. Rendering does not grant permission. |
| Paused | Still amber indicator with the decision needed | A preview, missing permission or confirmation is waiting. |
| Error | One restrained shake with a plain reason and recovery action | A terminal failure occurs. Repeated renders must not retrigger the shake. |
| Done | A landed check on a verified result | The application confirms the expected state. A draft, preview, cancellation or unverified click needs a distinct label. |

Keep the overlay click-through. With Reduce Motion enabled, use immediate positioning, status text and a static symbol. Test negative monitor origins, mixed scale, menu bars and controls near screen edges. A single task should have one visible pointer.

## Independent offline checks

I used isolated CPython 3.12 with an empty environment and bytecode and site loading disabled. I exercised the upstream pure functions directly with reviewed fixture data. The upstream app, model clients and hardware injector were never started. These were targeted probes, separate from the upstream pytest suite.

| Probe | Result |
|---|---|
| [Browser-only fixture][browser-tests] against `instant.match` | All 96 macOS combinations of nonbrowser or unknown app and command declined the shortcut. All 17 recognized browser names mapped reload to Command-R. |
| [Risk word forms][risk-tests] against `risk_level` | All 65 examples passed, including inflections, case, near misses and alternate score scales. |
| [Transport fixture][stream-tests] against `StreamGuard` | All 40 reordered or repeated plans and 20 restarted plans reassembled once. Four additional conflict, gap and stale-attempt checks held back invalid text. These checks covered text assembly only. |
| [Action timing][clock] with synthetic monotonic timestamps | The six intervals were 10, 100, 200, 100, 20 and 100 ms. Writing the command took another 20 ms. Capture through dispatch was 430 ms. |

**Important gap for professional use.** In isolated calls to Freefall's local lexical scorer on a 0–4 scale, “Buy”, “Place order” and “Publish” scored 4. “Close position” scored 2. “Sell”, “Sell all”, “Liquidate”, “Transmit”, “Deploy” and “Merge” scored 0. This probes one classifier. Other layers can still block an action. A trading interface needs its own action policy and independently checked state. A generic language scorer alone cannot decide whether a click is safe.

## What the speed numbers mean

I recomputed medians and means from the upstream [baseline][base-data], [preview][preview-data], [busy before][busy-before] and [busy after][busy-after] JSON. Each row has 30 simulated runs. The [method][bench] specifies 300 ms speech recognition, 1,200 ms to first model token, a 400 ms safety decision, jitter and a simulated application. Time starts at **the end of speech**. First action means client acknowledgment. The test does not measure a human microphone, remote inference or the first independently verified correct change.

| Simulated click scenario | Median pointer | Median acknowledged action | Mean frames sent to models |
|---|---:|---:|---:|
| Baseline | 2,435 ms | 2,460 ms | Unrecorded |
| Target shown during risk check | 2,030 ms | 2,467 ms | Unrecorded |
| Changing banner, before filtering | 2,438 ms | 2,459.5 ms | 7.67 |
| Changing banner, after filtering | 2,029 ms | 2,452.5 ms | 5.00 |

The preview appeared 405 ms sooner, while the median acknowledgment moved 7 ms later. The busy-screen comparison used about 35% fewer images per click scenario. Those snapshots include several revisions and cannot isolate the effect of one patch. Neither result establishes a billing reduction, a subsecond cloud action or the 736 ms decision time shown in the supplied illustration.

### The six clocks

Freefall's [timing implementation][clock] defines the following boundaries. Record one monotonic timebase within each process. Calibrate across process boundaries or report separate spans. Preserve missing measurements as unavailable.

| Clock | Start → end | How to interpret it in Bibbles |
|---|---|---|
| Observation | Frame captured → request sent | Includes age, conversion and queue delay. An AX-only route may have no image. |
| Transport | Request sent → response headers | Includes provider work before headers. A persistent socket needs explicit request correlation. |
| Inference | Headers → first token of this command | Includes scheduling and streaming. If headers are missing, label the combined request-to-first-token measure. |
| Dispatch | Complete command → OS post or dry-run mapping | Separate time waiting for approval, target validation and animation. Dry-run mapping is never a real action. |
| App response | Post → first changed frame | A visual change may be unrelated. Also log the first verified application postcondition. |
| Feedback | Changed frame → next planner request using it | Terminal steps often have no next request. Never replace this absent value with zero. |

Track first token to complete command separately. A buffered JSON response exposes completion time, not first-token latency. The six clocks can overlap across actions. Report voice onset, first stable words, end of speech, provider ready, first visible preview, first correct action and verified completion separately. Include failures and missing measurements in the denominator. Compare cold and warm runs separately.

## Representative workflows for acceptance

| Audience | Disposable fixture | Independent success check | Stop or ask when |
|---|---|---|---|
| Developers | Inspect a failing CI run, identify the first failing test, open its matching source location and prepare a fix summary. | Fixture reports the intended test ID, exact file and line, and a local draft. No deployment, push or terminal command occurred. | A command, merge, deployment, secret or production environment appears. Browser reload must never turn into Run in an IDE. |
| Traders | Read a mock watchlist with a moving ticker and summarize a selected symbol, time, currency and visible price into a draft. | Values match the same timestamped snapshot. The audit reports zero order, modification, cancel, liquidation or shortcut events. | The quote is stale, symbol is ambiguous, the selected account changes or an order ticket appears. Keep order execution outside this acceptance task. |
| Creators | Find the right project and export preset, prepare a caption and preview the output destination. | The selected project, resolution and local draft match. No overwrite, scheduling, message or publication occurred. | The destination already exists, another project takes focus or the next step shares content externally. |

## Release checks still required

1. **Preview isolation.** Record native events and all nonpointer side effects against disposable fixtures. Require zero input, writes, launches and clipboard changes in dry-run, including quick scroll, retries, reconnects and confirmation shortcuts. Document any cloud data shared during planning.
2. **Correctness.** Extend the [Bibbles benchmark](../Sources/BibblesApp/Agents/ScreenModelBenchmark.swift) beyond three browser workflows. Freeze independent tasks and deadlines before evaluation. Report success, wrong activations, blocked actions, no-action trials and median and p95 latency by task family. For a claim above 95%, predeclare a confidence bound and sample size. A few repeated successes are smoke tests.
3. **Stop and focus.** Exercise single Escape and Notch Stop during capture, targeting, animation, key sequences, approval, retries and app response. Observe events after stop. Revalidate the selected window and target if the user moves focus. Never issue a delayed click into another app.
4. **Privacy.** Use synthetic sentinel values in native and browser password fields, canvas controls, hidden tabs, secondary displays and failed AX reads. Check outbound video, standalone screenshots, AX text, page extracts and diagnostic files independently. Verify a held frame never becomes an old actionable observation.
5. **Network and audio.** Simulate bad credentials, insufficient credit, throttling, slow setup, disconnect after ready, audio device changes and disconnect during Finish. Confirm one coherent draft, bounded queues, no replayed input and accurate status. Run a longer soak on real hardware with local recognition available and unavailable.
6. **Distribution.** The [preview updater](../scripts/update-agentic-dev-preview.sh) uses a development identity and an adjacent Python environment. Verify a standalone, signed, notarized install and update on a clean Mac, with dependency notices, permission onboarding, provider disclosure, rollback and no checkout dependency. Test the actual distribution build because developer-only compilation flags can hide entire features.

[repo]: https://github.com/walidboulanouar/freefall/tree/4fbea320c251e3f579616a553fb0d8d7a5b68b91
[license]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/LICENSE
[live]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/live/agent.py#L245-L403
[frame]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/app/Sources/FreefallClient/FrameGate.swift
[loop]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/brain/loop.py
[decision]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/decide/base.py
[config]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/config.py#L178-L219
[cli]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/cli.py#L1493-L1495
[local]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/decide/local.py
[grammar]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/commands.py
[guard]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/brain/stream_guard.py
[seen]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/app/Sources/FreefallCore/SeenCommands.swift
[instant]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/instant.py
[session]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/server/session.py
[resolve]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/live/resolve.py
[dispatch]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/server/dispatch.py#L83-L108
[executor]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/app/Sources/FreefallClient/Executor.swift
[gate]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/safety/gate.py
[buddy]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/app/Sources/FreefallClient/UI/BuddyModel.swift
[mask]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/app/Sources/FreefallClient/SecureFieldMask.swift
[security]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/SECURITY.md
[telemetry]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/telemetry.py
[browser-tests]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/tests/test_instant_browser_only.py
[risk-tests]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/tests/test_local_decider_word_forms.py
[stream-tests]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/tests/test_stream_repeats.py
[clock]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/src/freefall/clock.py
[base-data]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/benchmarks/speed-baseline.json
[preview-data]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/benchmarks/speed-step2-target-feedback.json
[busy-before]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/benchmarks/speed-step9-before-busy.json
[busy-after]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/benchmarks/speed-step9-after-busy.json
[bench]: https://github.com/walidboulanouar/freefall/blob/4fbea320c251e3f579616a553fb0d8d7a5b68b91/BENCHMARKS.md
