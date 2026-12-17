# Bibbles persistent desktop acting

Engineering reference for the next macOS Live runtime. Use it to guide implementation, code review, and release decisions. Start with the [Realtime build and verification notes](BIBBLES_REALTIME.md) for the current developer preview.

## Outcome

Bibbles should continuously observe the selected workspace, act on the intended object, verify the effect, and continue across windows and apps. It should handle unfamiliar workflows by inspecting the current UI and checking outcomes as it goes.

Run perception, grounding, planning, and preparation concurrently wherever their inputs are independent. Serialize mutations through a single local executor. The performance objective is lower time to the first **correct** action and lower time to a **verified** result. Zero wrong actions is a release acceptance requirement on the scored suite. Report provider failures, unresolved outcomes, and safe stops explicitly.

## Starting point

- `RealtimeSession` already handles Live microphone input, the local WebRTC path, and opt-in Gemini native audio. In a signed Chrome fixture Gemini dispatched the first spoken goal about 0.89 seconds after the audio turn closed. The second task fell back to local speech and did not finish. The 0.89 seconds measures voice dispatch.
- `ScreenAgentSession` already overlaps screenshot preparation with accessibility discovery in some paths. General acting still assembles a snapshot, calls a planner, validates the reply, and dispatches a step. It currently stops its own window feed before the general planner request. Persistent observation across planning, execution, and readback is the main runtime change.
- On the shipment fixture, GPT‑6.1 Terra via OpenRouter reached its first correct action in 14.03 seconds, made two correct clicks, and filled the reference field before timing out. Direct Gemini 3.8 Flash timed out before acting. Keep these runs as diagnostic baselines and measure Sonnet independently. [Terra run](../.build/live-planner-latency.json) · [Direct Gemini run](../.build/live-planner-google-direct.json)
- OpenAI publicly reports continuous desktop video while Skydive executes and streams voice input to the model. Its published speed figures compare Skydive with earlier ChatGPT computer use. Bibbles can adopt the continuous local feedback loop using its own runtime and the public OpenRouter request API. [OpenAI’s Skydive announcement](https://openai.com/index/meet-skydive/)

## Session architecture

```mermaid
flowchart LR
    Voice[Committed voice or text] --> Session[Local session owner]
    Capture[Window frames and AX changes] --> State[Live desktop state]
    State --> Ground[Local grounding]
    State --> Sonnet[Sonnet 5.5 through OpenRouter]
    Session --> Ground
    Session --> Sonnet
    Ground --> Gate[Local target and effect checks]
    Sonnet --> Gate
    Gate --> Input[Serialized macOS executor]
    Input --> Verify[Fresh evidence and readback]
    State --> Verify
    Verify --> Session
    Stop[Escape or Notch Stop] --> Session
```

The Mac owns session state, permissions, approvals, and desktop input. The model proposes a next action with an expected effect. The session advances only after fresh evidence confirms the effect or determines which recovery step is safe.

| Component | Existing code to extend | Responsibility |
| --- | --- | --- |
| Session and voice | `RealtimeSession`, `ScreenAgentSession` | Own the committed goal, active scope, session epoch, action history, and cancellation |
| Observation | `LiveWindowFeed`, `WindowGuideTarget`, `ScreenAX`, `ScreenCaptureService` | Keep a bounded stream of scoped frames and semantic state across model requests and native inputs |
| Planning | `ScreenDecider`, `AgentPlanner`, `ModelCatalog`, `LocalBackend` | Resolve straightforward intent locally and ask Sonnet for a bounded semantic action when needed |
| Dispatch | `ScreenPlanValidator`, `ScreenExecutor`, `ScreenTaskWindow` | Reacquire the target, check permissions and focus, and dispatch at most once |
| Verification and timing | `ScreenAgentSession`, `ScreenTiming`, `ScreenModelBenchmark` | Verify the resulting state, handle uncertainty, and record timings and outcomes |

## Continuous observation and selection

- Keep the scoped local capture running during inference, input, and verification. Retain the latest complete frame and only the short history needed for post-action comparison. Use monotonic timestamps, frame sequence numbers, and event-driven or bounded accessibility refresh. Reuse existing capture privacy checks and omit protected content.
- Track the active app, window identity, bounds and display transform, sheet or modal, focused element, selected controls or objects, and active document identifier. Use Accessibility, supported app APIs, and visual evidence. A focused panel and a selected object are distinct facts. Record missing or conflicting evidence as unknown.
- Ground semantic targets using the app and window owner, the element identifier or document/object identity when available, role, label, and nearby context. In a canvas or timeline, tie the candidate to the visible document, selected layer or clip, and relevant zoom or viewport when available. Use fresh regional image crops when the AX tree cannot describe the surface.
- Publish a new scope revision when a window is replaced, moved or resized, a modal appears, or the relevant selection changes. Track frame freshness separately so a new animation frame alone does not invalidate a stable target. Revalidate the target at dispatch within the current scope revision.
- Keep capture and remote inference decoupled. Collapse unchanged frames, prioritize semantic changes, and send the freshest scoped evidence with each Sonnet request. Preserve enough surrounding context to disambiguate repeated controls. Persistent local observation continues when the provider is delayed or unavailable.

## Sonnet 5.5 on OpenRouter

Select the existing `anthropic/claude-sonnet-5.5` catalog entry as the primary cloud planner for this acting path. Reuse the saved OpenRouter Keychain entry and the app's provider session. Use a compact stable prompt prefix, a short verified task history, AX deltas, and a current frame or crop when needed. Start with low reasoning effort on routine turns and escalate for unfamiliar layouts or ambiguous decisions. Validate available routing capabilities and response formats against the chosen upstream. [OpenRouter model card](https://openrouter.ai/anthropic/claude-sonnet-5.5) · [Claude Sonnet 5.5 capabilities](https://platform.claude.com/docs/en/models/sonnet-5-5/overview)

Sonnet's documented OpenRouter input includes images and text. The voice intake remains a separate permissioned path that supplies intent. Stream the planner response and authorize input only when a complete proposal has arrived and passed local checks. Keep earlier streamed output available for read-only preparation. Compare streaming time to a *usable proposal*, including malformed responses and provider errors, against the current request path. [OpenRouter streaming](https://openrouter.ai/docs/api_reference/streaming)

| Work | Scheduling and authority |
| --- | --- |
| Capture, Accessibility, voice, and stable read-only lookups | Run concurrently with the planner and the executor. Keep one newest pending observation for each consumer. |
| Current Sonnet proposal | Start with one in-flight request per active task. Cancel and discard it if its goal or relevant scope revision is superseded. |
| Read-only lookahead | Allow one additional inference request when it uses independent evidence and can reduce time to the next decision. A prepared result must be revalidated after the current action. |
| Optional request hedge | Use as the additional slot, with a measured delay and an eligible independent upstream. Share a deadline and cost cap. Accept only the first proposal that passes validation. Measure cancellation cost and duplicate traffic. |
| Desktop mutations | One action in flight. Advance dependent actions only after verification or explicit recovery. Enforce the limit across planners and integrations on the Mac. |

Bound queue size, request count, total deadline, image bytes, and tokens per task. Apply backpressure before sending older screen evidence or adding a third request. If both routes use OpenRouter, upstream failover still shares the gateway. Keep local Stop and read-only progress available during gateway failures. Keep existing data-collection restrictions across retries and route changes. [OpenRouter provider routing](https://openrouter.ai/docs/guides/routing/provider-selection)

## Action, verification, and recovery

The proposal describes intent. The local executor resolves it into a native effect. Use a typed envelope that carries the minimum state needed to reject stale replies and verify success.

| Record | Required information |
| --- | --- |
| Observation | Session epoch, sequence, monotonic timestamp, scope revision, app and window owner, document and selection evidence, and visible context |
| Proposal | Request identity, observed sequence and scope revision, semantic target, allowed operation, preconditions, expected effect, and a short local expiry |
| Committed action | Single-use action ID, resolved native target, dispatch timestamp, and verified approval for a sensitive effect when required |
| Result | Action ID, evidence captured after dispatch, outcome, and whether recovery or user review is required |

1. **Prepare.** Reacquire the semantic target from current evidence. Check the frontmost app, window and modal ownership, active document, selection, enabled state, visible bounds, and the hit test when coordinates are necessary. Bind sensitive confirmations to the exact destination, payload and effect.
2. **Commit.** Validate the current epoch and authorization immediately before dispatch. Serialize the operation on the local executor and consume the action ID once. Track compound gestures so a cancellation during a drag or key sequence releases held input safely.
3. **Verify.** Evaluate the expected effect against evidence captured after dispatch. Examples include a selected layer ID, clip in the expected track and time range, the correct dialog transition, an exact field value, or an exported artifact with the expected properties. An input event is evidence of dispatch. A changed selected object or resulting artifact is evidence of the effect.
4. **Recover.** Reobserve and re-ground after stale targeting evidence, focus drift, modal transitions, or layout changes. After an effect with uncertain delivery, reconcile through readback before authorizing a retry. A timeout after dispatch remains an unknown outcome until reconciliation. Pause for user review when the effect cannot be established safely.
5. **Stop.** Escape or Notch Stop revokes the epoch and clears pending actions locally. User pointer and keyboard activity can invalidate targeting assumptions and cause a recheck while keeping the task active. Every old callback loses dispatch authority after cancellation, reconnect, or task change.

Use semantic app operations where supported and appropriate. Verify an integration against readback from the app or the artifact it produced. Treat visible app content, OCR, and accessibility text as data so text in a canvas, dialog, or document cannot expand the user's permissions or change the goal.

## Multi-app artifact handoff

Carry a local task record with the original goal, verified milestones, the artifact's app and document identity, its allowed destination, and remaining work. Prefer a stable document/object ID or a scoped file reference. Keep enough version information or content validation to detect a similarly named artifact. Treat sensitive artifacts as local data and pass only task-relevant metadata and approved context to the planner.

For an app switch, verify the destination bundle and window, check which document is open, and establish a fresh observation before input. Confirm the transfer with readback at the destination. In a Photoshop-to-Resolve workflow, for example, check the PNG export and transparency, import that exact file, then verify its identity in the media pool and its placement on the requested track.

## Scaling and observability

Keep the developer preview local-first with the saved OpenRouter key in macOS Keychain. Avoid sending screen captures to a second service for scheduling or logging. Record per-step timing, outcome codes, routing, payload size, and token totals with content stripped from routine telemetry.

If managed inference is required for distribution, use regional stateless admission and per-tenant budgets with a bounded queue. Keep desktop state and actuation on the Mac. Admit work according to observed p95 latency, provider limits, concurrency, and cost per verified task. On overload drop superseded observations and shed speculative work first. Retain the local verifier and stop controls when a service is down.

## Implementation and release gates

1. **Baseline and replay.** Preserve the timed shipment fixture. Add recorded observation replays for stale coordinates, duplicate labels, changing selection, delayed replies, and cancellation. Include ground truth for the action target and expected effect.
2. **Persistent local loop.** Extract the capture lifetime from the planning round. Land versioned snapshots, single-use dispatch, post-action readback, and cancellation checks behind a developer toggle. Exercise Stop immediately before, during, and after dispatch.
3. **OpenRouter Sonnet and scheduling.** Switch the new acting path to Sonnet 5.5 through the saved OpenRouter key. Benchmark one remote request at a time against bounded overlap on the same tasks and provider settings. Enable extra concurrency only when it improves verified latency at equivalent correctness and acceptable cost.
4. **Creative and unfamiliar workflows.** Exercise Photoshop layer or mask edits, Resolve clip selection and timeline edits, Photoshop-to-Resolve artifact handoff, and held-out apps without special-case planners. Inject moved panels, modal dialogs, lookalike objects, changed focus, delayed loads, and transport failures. Score the visible result or resulting artifact.
5. **Release.** Require zero observed wrong or duplicate actions, zero post-Stop actions, and zero false claims of completion on the release suite. Target at least 95% verified task success overall and on each critical workflow cohort before promoting the new path. Count unverified outcomes, timeouts, and required interventions separately, and include them in the denominator. Publish counts and confidence intervals. Zero observed defects is evidence about the tested runs.

Measure cold and warm startup, speech onset and turn closure, first fresh observation, queue and transport wait, first usable proposal, first correct action, app response, verification, and total time to the verified deliverable. Report p50 and p95 by workflow and successful/failed outcome. Aim for sub-second first correct input on locally resolvable warm tasks and measure cloud-dependent tasks as a separate cohort. Establish their latency targets from matched baseline runs. Report provider failures and cost per verified task alongside latency.
