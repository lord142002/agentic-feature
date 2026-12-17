# Bibbles Live · macOS architecture

The separate [Bibbles Realtime preview](BIBBLES_REALTIME.md) adds continuous WebRTC window video, parallel speech and early actions. This document covers the earlier sampled Live build.

**Status** — Developer MVP, December 15, 2026. The initial user is someone working in a Mac app who wants either a pointer to a control or an approved action in the current window. The primary outcome is a verified task completed under user control. Count uncertain outcomes separately.

This is an independent implementation using the existing Bibbles Swift client and public Apple APIs. OpenAI describes real-time audio, screen context and desktop interaction in [Meet Skydive](https://openai.com/index/meet-skydive/). Its performance figures compare its own systems. The codec, transport and performance targets below are Bibbles design choices. No private client code, protocol traces or proprietary model dependencies are required.

## Shipping paths in the developer build

~~~mermaid
flowchart TD
    Card[Agent card · keyboard or finalized speech] --> Mode{Selected mode}
    Mode -->|Teach| Label[Exact control label]
    Label --> AX[WindowGuideTarget · read-only AX]
    AX --> Verify[Check identity, visibility and hit test]
    Verify --> Overlay[Click-through highlight and tracking]
    Mode -->|Act| Router[Screen or Files agent]
    Router -->|Screen| Session[ScreenAgentSession]
    Router -->|Files| Files[Existing file preview and approval]
    Session --> Tree[ScreenAX snapshot]
    Session --> Feed[Selected window SCStream · Live only]
    Feed --> Slot[Newest complete pixel buffer]
    Slot -->|fresh| Image[One image for this observation]
    Slot -->|miss| Still[Window still capture]
    Still --> Image
    Tree --> Plan[Local rules or configured planner]
    Image --> Plan
    Plan --> Validate[Parse and validate against observation]
    Validate --> Gate[Preview and action-specific confirmation]
    Gate --> Executor[ScreenExecutor · AX or native input]
    Executor -->|another step| Session
    Human[Pointer takeover, Escape, Stop] -->|cancel| Session
~~~

**Teach.** The shared AgentTaskEntry routes a label directly to guideWindow. An action phrase is treated as a label. The observer searches the focused window, checks the owner, role, parents and visible bounds, then tracks a verified element. Ambiguous or missing matches produce a message. A partial scan can identify a single observed match and reports its limited coverage. This route has no planner or input executor. Typed Teach uses local AX. Microphone use retains the configured speech provider's data path.

**Act.** Existing fast paths include opening an app or website and filling known details. The general screen planner receives a compact AX description and, where available, a window JPEG. Local mode can use remote providers with developer keys. Live reduces each model plan to one step. The client owns validation, focus checks, preview, final-action prompts and readback where supported. Some quick-open actions execute immediately. A successful input event alone cannot establish task success.

**Capture lifetime.** On macOS 14.2+ with Live enabled and Screen Recording granted, LiveWindowFeed begins a burst while AX discovery runs. For continuing visual tasks it can warm up during execution. A new host-time boundary at observation start excludes frames from the preceding action. SCStream filters by window ID and process, hides the cursor, excludes audio and requests at most 15 fps with a 2,000-pixel long edge. Its queue depth is three. WindowSamples retains one complete buffer by presentation time and ignores out-of-order arrivals. A 2,000 × 1,250 BGRA surface is about 10 MB. Queue depth, retained surfaces, conversions and JPEG data all contribute to peak memory.

The consumer checks foreground PID, selected window, bounds and age (0–250 ms). Missing or idle samples, late startup, earlier OS versions and geometry changes use ScreenCaptureService's validated still path when capture is allowed. No desktop-wide fallback. Capture stops before a model request, on a confirmation pause, switch, cancellation or completion. The model can receive the same JPEG again on a parse retry. Static windows can incur stream startup plus a still capture. Measure this overhead before enabling Live by default.

**Interrupts.** GlobalHotkeyMonitor checks source PID zero on external pointer motion, drags, clicks, scrolls and key presses. Movement bypasses notch throttling. After execution starts, eligible events stop execution or cancel follow-up planning. Approval UI remains interactive. Escape uses the existing single-press dismissal and Stop remains available. AppKit delivery and source PID are best-effort signals. A blocked main thread can delay them, and already posted input cannot be recalled. An interrupted final step must be inspected before retry. This is a developer preview for supervised use.

## Next architecture milestone

The MVP uses finalized speech and sampled images. Duplex model streaming, a hardware event tap and distributed session infrastructure are design work.

1. **Local session owner.** Give each session a random ID, cancellation epoch and monotonic observation sequence. Bind every proposed action to the epoch, sequence, focused PID, window ID, bounds, AX identity and expiry. Invalidate on user intervention, focus changes, reconnect or mode changes. Consume each action ID once. Never retry an uncertain write automatically.
2. **Concurrent perception.** Start a microphone track only during a visible listening session. Send Opus and selected-window H.264 over WebRTC with short-lived session credentials. Use a reliable ordered control channel and independent media queues. If media negotiation fails, retain the sampled-image path. Restrict speculative partial-speech output to guidance. Require a committed utterance before input.
3. **Grounding.** Resolve stable AX identifiers locally, then use a region crop when a control is missing. Recheck secure fields, role, enabled state, foreground ownership, hit test and expected effect immediately before dispatch. Send redacted AX deltas keyed by observation. Treat screen text as untrusted data. Exclude password surfaces and pause on uncertain sensitive context.
4. **Authority.** Run a listen-only event tap on a dedicated run loop. Tag synthetic events and latch cancellation before the next native input. Fail closed on tap loss. Bind single-use confirmations to destination, payload digest and effect. Never infer approval from text on screen. Keep Teach outside the executor capability set.
5. **Scale.** Route a session to one regional media worker using a renewable lease. Stateless admission checks account limits, outstanding streams and provider capacity. Allocate one in-flight inference and one replaceable pending observation per session. Drop superseded video first. Backpressure or pause audio on overload. Keep Stop local. On worker loss, revoke the lease and require a fresh observation. Store aggregate timing and outcome counters without raw media, transcripts, AX labels or credentials.

At 1,000 simultaneous sessions, 1.2 Mbps video plus 24 kbps audio per session implies 1.224 Gbps ingress before overhead. At 20% visual duty cycle and continuous audio the estimate falls to 264 Mbps. These are sizing assumptions. Measure actual duty cycle, TURN relay traffic, provider concurrency and inference cost per verified task before provisioning.

## Release evidence

Use [the MVP runbook](BIBBLES_LIVE_MVP.md) for reproducible comparisons. Promote live capture only after it improves time to verified success at equivalent task success and acceptable energy cost. Keep the Live toggle as the rollback path. Disabling Live removes the stream, although browser handoff can still use one-step planning.
