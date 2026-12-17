# Bibbles Developer Agent — Supporting Research and Codebase Evidence

Date: 1 December 2026. These are reference findings, not normative requirements or proof of shipped behavior. The current product requirements and build plan take precedence over earlier recommendations.

## 3. Research findings and their implications

### Evidence versus proposals

External findings below support architectural choices, not a claim that Bibbles already achieves a particular success rate. All budgets and release thresholds later in this document are proposed targets, not measurements.

| Finding | Evidence | Implication for Bibbles |
|---|---|---|
| Agent loops need clear tools and external feedback; complexity adds cost and latency. | Anthropic distinguishes predefined workflows from model-directed agents and recommends starting with simple composable patterns. Its older article explicitly notes tooling has evolved. [R1] | Implement a small native controller with typed adapters; add orchestration frameworks only for a measured need. |
| More accumulated context does not guarantee better decisions. | Anthropic recommends selecting high-signal context and managing the finite attention budget. [R2] | Keep a bounded task summary plus fresh file/browser evidence; fetch relevant code when needed. |
| Tool descriptions, namespaces and useful bounded outputs affect agent reliability. | Anthropic's tool-engineering guidance. [R3] | Prefer `workspace.applyPatch` and `browser.click` with clear contracts over a single unrestricted “do anything” tool. |
| Browser actions can wait for actionable elements and assertions can retry. | Playwright documents checks for visibility, stability, event reception and enabled state. [R4] | Use semantic locators and explicit postconditions, not fixed sleeps or guessed coordinates. |
| Browser state can be isolated. | Playwright browser contexts separate cookies and storage. This is browser-profile isolation, not an operating-system sandbox. [R5] | Use a dedicated test profile with synthetic data; do not attach automatically to personal signed-in tabs. |
| Mature editor APIs expose structured project data. | VS Code illustrates document/diagnostic/edit APIs [R6]; Monaco supplies an embeddable editor and LSP standardizes language-server communication [R17, R18]. | Own the Bibbles document model and editor bridge; confirm document versions before applying patches. VS Code is an optional future integration. |
| Opening a repository can lead to code execution through its tooling. | VS Code Workspace Trust documentation. [R7] | Treat build scripts, project dependencies and install steps as execution, even when the command looks routine. |
| Agent evaluations must inspect outcomes across multiple steps. | Anthropic's evaluation guidance distinguishes tasks, trials and graders. [R8] | Test the repository and browser end state, cancellation and side effects—not merely the final answer. |
| Capture can be restricted by app/window. | Apple documents ScreenCaptureKit content filters and window capture. [R9] | Prefer task-window capture with exclusions before any cloud image request. |
| AI speed claims need real-world measurement. | METR's 2025 RCT involved 16 experienced developers and 246 issues; early-2025 tools increased completion time by 19% in that setting. Its February 2026 update reports selection and measurement problems with the follow-up and does not support a clean current speedup estimate. [R10, R11] | Measure developer time including review and rework. Do not claim a universal productivity multiplier. |
| Tool use introduces instruction and data-exposure risks. | OWASP's LLM application risk guidance includes prompt injection and sensitive information disclosure. [R12] | Treat page text, source comments and tool output as untrusted data; policy decisions stay in deterministic code. |

### Useful conclusions

1. The strongest initial value is closing the editor–terminal–browser loop with evidence.
2. Accuracy depends on stable project identity, current file versions and verified outcomes, not just a larger model.
3. A screenshot can identify a visible symptom; it cannot establish the underlying cause alone.
4. Capture minimization must happen before sending content to a vision model. A model noticing a secret after upload is already too late.
5. Existing developer AI tools make generic code generation a weak positioning claim. Bibbles' hypothesis is a better visual handoff from problem to verified change. This still needs user validation.

## 4. Current Bibbles foundation, inspected locally

Checkout inspected: `/Users/jd/Desktop/bibbles`. Base HEAD at inspection: `57b1d5cfa640470872ba213a90efbcaf5b0340d1`. The checkout has substantial uncommitted work. Observations apply to these local files, not necessarily GitHub main or the live distributed app. No app, backend or existing source code was changed for this research.

| Area | Existing evidence | What the developer agent still needs |
|---|---|---|
| Native app | `Package.swift`: Swift package, macOS 13 minimum; SwiftUI/AppKit application | Preserve native invocation, permission and overlay paths |
| Invocation/routing | `Routing/ToolGate.swift`, `HybridRouter.swift`, `IntentRouter.swift` | Add an explicit developer-task route and task scope, not more keyword-only automation |
| Mac tools | `Intelligence/CommandAgent.swift`: declared tools, bounded plans of at most five calls, validation and confirmations; `Interaction/MacActions.swift` executes supported actions | Stateful developer loop, typed nested tool results, process management, patching and postconditions |
| Short memory | `Interaction/WorkMemory.swift`: up to five recent writing items; 30-minute freshness filtering; in-memory storage | Separate developer task state, resource versions, evidence, pending handoff and physical expiry. Freshness filtering alone does not erase stored items |
| Chat history | `Intelligence/ChatConversationStore.swift` persists conversations in defaults | Do not silently reuse persistent chat history as developer-agent memory or advertise history as universally off |
| Screen context | `Spatial/ScreenCaptureService.swift`: one-shot capture, cursor/region/overview paths, display descriptors and exclusion of Bibbles itself | Task-window allowlist, sensitive-surface policy and sanitized observation envelope |
| Targeting | `Spatial/CoordinateMapper.swift`, crop planning, OCR and grounding infrastructure; annotation geometry | Freshness checks before every action, semantic target references, viewport/display-change invalidation |
| Selection | `Interaction/FocusedContextReader.swift`: accessibility selection and copy-shortcut fallback with clipboard restoration | Privacy guard before AX text reads or clipboard fallback; avoid any clipboard read in sensitive handoff |
| Guidance/cancellation | `App/BibblesMain.swift` contains generation IDs, cancellation and screen walkthrough handling; `InteractionState.swift` exposes cancellation | One authoritative task state machine; stop all queued actions and reject stale results after Escape |
| Backend client | `Intelligence/WorkerAPI.swift`: authenticated request infrastructure and chat/vision methods | Versioned tool-call/result contract for a bounded agent loop; existing flat text chat is not proof of agent protocol support |
| Tests | WorkMemory, CommandAgent, ToolGate, CoordinateMapper, capture/circle-focus and grounding tests exist | New end-to-end developer fixtures, privacy race tests, patch conflict and process sandbox tests |

File paths in this table are relative to `Sources/BibblesApp/` except Package.swift and tests. File presence and code inspection are not runtime verification. Do not extend the small legacy Mac-action plan into a giant screen-control prompt.


## 19. Sources and local evidence

External sources accessed 1 December 2026. Prefer original documentation and research. They support the cited findings, not Bibbles performance claims.

- **R1:** [Anthropic — Building effective agents](https://www.anthropic.com/research/building-effective-agents). Published 19 December 2024; historical architectural guidance, with a current tooling caveat on the page.
- **R2:** [Anthropic — Effective context engineering for AI agents](https://www.anthropic.com/research/effective-context-engineering-for-ai-agents). Published 29 September 2025.
- **R3:** [Anthropic — Writing effective tools for agents](https://www.anthropic.com/research/writing-tools-for-agents). Published 11 September 2025.
- **R4:** [Playwright — Auto-waiting](https://playwright.dev/docs/actionability) and [Locators](https://playwright.dev/docs/locators).
- **R5:** [Playwright — Isolation](https://playwright.dev/docs/browser-contexts).
- **R6:** [VS Code — Extension API reference](https://code.visualstudio.com/api/references/vscode-api).
- **R7:** [VS Code — Workspace Trust extension guide](https://code.visualstudio.com/api/extension-guides/workspace-trust).
- **R8:** [Anthropic — Demystifying evals for AI agents](https://www.anthropic.com/research/demystifying-evals-for-ai-agents). Published 9 January 2026.
- **R9:** [Apple — SCContentFilter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter.md).
- **R10:** [METR — Early-2025 developer productivity RCT](https://metr.org/blog/2025-07-10-early-2025-ai-experienced-os-dev-study/). Published 10 July 2025; limited to that study population and tools.
- **R11:** [METR — Changing the developer productivity experiment design](https://metr.org/blog/2026-02-24-uplift-update/). Published 24 February 2026; cautions against a clean current productivity estimate from its follow-up.
- **R12:** [OWASP — Top 10 for Large Language Model Applications](https://owasp.org/projects/top-10-for-large-language-model-applications).
- **R13:** [Playwright — Trace Viewer](https://playwright.dev/docs/trace-viewer).
- **R14:** [Anthropic — Effective harnesses for long-running agents](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents). Published 26 November 2025. Supports incremental delivery and explicit progress artifacts across context windows; not a guarantee of autonomous project completion.
- **R15:** [Anthropic — Advanced tool use](https://www.anthropic.com/research/advanced-tool-use). Published 24 November 2025. Supports loading relevant tool definitions on demand; provider-specific availability must be checked before use.
- **R16:** [VS Code — Testing API](https://code.visualstudio.com/api/extension-guides/testing). Supports structured test discovery/results when adapters/providers expose them; it does not mean every workspace has discoverable tests.
- **R17:** [Microsoft — Monaco Editor](https://github.com/microsoft/monaco-editor). Editor component, not the complete VS Code application or extension ecosystem.
- **R18:** [Microsoft — Language Server Protocol](https://microsoft.github.io/language-server-protocol/). Shared language-service interface; servers require separate integration and validation.
- **R19:** [Apple — WKWebView](https://developer.apple.com/documentation/webkit/wkwebview.md). Native web-content hosting and navigation control; arbitrary application code still needs a separate execution boundary.

Local evidence: `Package.swift`; `Sources/BibblesApp/{Routing/ToolGate.swift,Routing/HybridRouter.swift,Intelligence/CommandAgent.swift,Intelligence/WorkerAPI.swift,Intelligence/ChatConversationStore.swift,Interaction/WorkMemory.swift,Interaction/MacActions.swift,Interaction/FocusedContextReader.swift,Interaction/InteractionState.swift,Spatial/ScreenCaptureService.swift,Spatial/CoordinateMapper.swift,Overlay/AnnotationGeometry.swift,App/BibblesMain.swift}`; relevant test-file inventory under `Tests/BibblesAppTests/`. This was a targeted architectural inspection, not a full security audit or a runtime test.


