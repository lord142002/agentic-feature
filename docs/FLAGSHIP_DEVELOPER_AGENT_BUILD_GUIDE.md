# Bibbles Workspace — Engineering and Lean Delivery Requirements

Version: 1.0 · 1 December 2026  
Status: implementation plan; proposed components are not claimed to exist.

Authority: [product requirements](DEVELOPER_AGENT_RESEARCH_AND_PRODUCT_PLAN_2026-12-01.md).  
Evidence: [research and local codebase inventory](DEVELOPER_AGENT_RESEARCH_REFERENCES.md).

## 1. Delivery model

Build the flagship with founders, Codex and Claude Code, using existing hardware and a capped services allowance. AI tools accelerate implementation; a named human remains accountable for architecture, changes, private information, testing and release decisions.

Do not schedule work by optimistic generated-code volume. Advance when the milestone's observable outcomes pass. Internal milestones are foundations; the flagship remains complete application building, existing-project repair and verified iteration inside Bibbles' own workspace.

## 2. Budget and procurement requirements

These are founder planning allowances, not current price quotations. Actual subscription invoices, local taxes, existing production services and customer inference must be tracked separately.

| Envelope | Initial requirement |
|---|---|
| Development tools/services | Target ₹10,000/month total; review actual existing subscriptions before adding costs |
| Additional API/testing if subscriptions already paid | Maximum initial allowance ₹5,000/month |
| Three-month experiment reserve | ₹30,000; runway, not a promised completion date |
| New hardware | Use existing Macs first; separately approve purchases |
| Hiring | No assumed salaried team in this budget |
| Production usage | Separate ledger and per-task limits; no uncapped public launch |
| Increase | Founder reviews measured need and approves revised cap |

BUD-01: keep one visible spend ledger distinguishing coding subscriptions, prototype API calls, speech, infrastructure, customer agent calls and execution.

BUD-02: use existing paid accounts before purchasing duplicate seats/plans. Each person uses their authorized account; do not share credentials.

BUD-03: upgrade a coding subscription only after measured usage limits repeatedly block useful work. A subscription used to develop the app is not the app's customer inference entitlement. Verify any promotional/included API credits independently.

BUD-04: local execution is the first prototype approach, subject to isolation requirements. Do not buy dedicated GPUs, train a model, deploy Kubernetes or add a vector database by default.

BUD-05: before invited agent access, meter cumulative model rounds, context/cache usage, retries, speech and execution cost. Set an approved per-task ceiling and monthly backend cap. Record cost per verified task, not just cost per request.

## 3. Engineering prerequisites

- Establish a buildable baseline using the full selected Xcode toolchain and existing scripts. Record pre-existing failures rather than quietly attributing them to new work.
- Preserve the inspected checkout's dirty/untracked work. Select an explicit branch/worktree strategy only after identifying which local changes the feature depends on.
- Keep current macOS support unless measured component/runtime requirements justify a deliberate compatibility change.
- Bundle editor assets locally with pinned dependencies and license notices; no editor CDN dependency and no required customer IDE installation.
- Pin supported project/runtime/browser versions after prototypes. Provide clear missing-tool recovery rather than assuming global installs.
- Choose a real execution boundary before running untrusted build/test/package code; never fall back silently to unrestricted host shell.
- Keep editor, untrusted preview, model secrets and app authentication in separate trust domains.
- Test signing, notarization, helper/resource packaging and updates as part of the application, not only as developer scripts.

## 4. Ownership with a small team

One person may fill multiple roles; every change still has a human owner.

| Responsibility | Human obligation | AI assistance |
|---|---|---|
| Product/architecture | Resolve scope and consequential tradeoffs | Compare designs, inspect code and draft contracts |
| Native workspace | Own lifecycle, document state and responsiveness | Implement bounded components and meaningful tests |
| Agent/runtime | Own policy, tool authority and isolation | Implement adapters, fixtures and recovery paths |
| Verification/release | Review diffs, evidence and physical tests | Run checks, investigate failures and prepare reports |

Use Codex and Claude Code on small, reviewable tasks with clear file ownership. Do not have both mutate the same files concurrently. A second agent/model review is useful evidence, not independent proof of correctness. Never paste secrets into development chats.

## 5. Current-app integration requirements

Existing code is a foundation, not proof of new capabilities. The previous inspection covered the local checkout, not the distributed app or remote main.

| Existing component | Integration requirement |
|---|---|
| App/BibblesMain.swift | Compose new modules; avoid placing the full developer loop in the app delegate |
| Routing/ToolGate.swift and HybridRouter.swift | Add an explicit developer-task path while preserving existing routes |
| Intelligence/CommandAgent.swift | Retain supported Mac actions; do not turn its short flat plan into the entire developer runtime |
| Intelligence/WorkerAPI.swift | Reuse authenticated transport; verify/propose a versioned agent protocol without assuming deployed support |
| Interaction/WorkMemory.swift | Leave writing memory intact; implement a separate task pocket |
| Intelligence/ChatConversationStore.swift | Preserve existing behavior; do not silently route private developer context into persisted chat history |
| Spatial/ScreenCaptureService.swift and CoordinateMapper.swift | Add policy-guarded observation and fresh target validation |
| Existing overlays and InteractionState.swift | Reuse visual language; connect cancellation to one task authority |
| Existing tests and build/package scripts | Establish baseline and retain regression coverage |

No production backend change, model switch or live deployment is authorized merely by this requirements document.

## 6. Minimum architecture and component contracts

Build a small cohesive system. Introduce modules as boundaries emerge; do not create dozens of empty abstractions before the first working slice.

| Component | Required authority |
|---|---|
| DeveloperTaskController | State, generation, scope, budgets and cancellation barrier |
| WorkspaceDocumentStore | Current/saved versions, dirty state, edits and conflicts |
| EditorHost | Render document mirrors and report user input through a typed bridge |
| DeveloperToolRegistry/Executor | Validate calls and enforce scope outside the model |
| SensitiveContextGuard | Govern observation, transmission and private pause/resume |
| TaskMemory/EvidenceLedger | Bounded context and provenance of checks |
| RuntimeAdapter | Isolated execution, resource/process ownership and filtered output |
| Preview/BrowserAdapter | Scoped navigation, current targets and engine-specific assertions |
| DeveloperModelClient | Authenticated, bounded model/tool messages and usage |
| WorkspacePresentation | Native task/code/preview/changes surfaces and accessibility |

Proposed locations:
- Native modules: Sources/BibblesApp/DeveloperAgent/ and DeveloperWorkspace/.
- Bundled editor host/workers: developer-workspace/editor/.
- Language adapter manifests: developer-workspace/languages/.
- Runtime/browser prototypes: developer-runtime/.
- Versioned JSON schemas: developer-protocol/.
- Deterministic tests: Tests/BibblesAppTests/DeveloperAgent/.
- Secret-free task fixtures/graders: evals/developer-agent/.

All are proposed paths; documentation does not mean these components have been implemented.

### Shared action envelope

~~~json
{
  "protocolVersion": 1,
  "taskId": "task-123",
  "generation": 4,
  "callId": "call-11",
  "tool": "workspace.applyPatch",
  "arguments": {
    "workspaceId": "local-project-1",
    "relativePath": "src/Menu.tsx",
    "expectedVersion": "content-hash",
    "patch": "bounded-unified-diff"
  }
}
~~~

Results must distinguish completed, conflict, privacyBlocked, needsUser, cancelled, unsupported and failed. A successful tool result is not automatically successful task completion. Check schema, task generation, resource scope and version before execution.

## 7. Milestone build sequence

### M0 — Baseline and executable requirements

Deliver: baseline build/test report, source-change inventory, requirement-to-test map and default-off feature flag.

Accept: existing Bibbles flows remain available; enabling the harness alone performs no action or model request.

### M1 — Own workspace and document core

Deliver: native project window, bundled editor prototype, file navigation, WorkspaceDocumentStore, versioned edits, save/conflict handling and Changes view.

Candidate: Monaco in a dedicated WKWebView. Prove worker/resource loading, IME, accessibility and performance before committing. Do not build a new text engine from scratch.

Accept: open a permitted fixture, edit unsaved text, switch tabs, apply a valid patch and reject a stale patch. External file changes cannot overwrite the newer buffer. No external IDE is installed for the test.

Maps to: SCP-01, UX-01–03, DOC-01–06.

### M2 — Task state, privacy and interruption

Deliver: controller, scope selection, generation tokens, task memory, Pause/Stop, private handoff and safe Resume.

Accept: queued reads/actions are invalidated at sensitive transition; protected fixture values never reach transport/memory/logs; “Done” on a still-sensitive surface remains paused. Escape prevents future dispatch and stale results cannot reopen the workspace.

Maps to: AG-01–08, MEM-01–06, PRV-01–09, EXE-05.

### M3 — Agent investigation and model/tool transport

Deliver: typed registry, validated tool messages, relevant project retrieval, cited research, bounded plans and cost accounting.

Use the current preferred models initially; benchmark alternatives before changing product routing. The primary coding profile must support reliable tools and source reasoning. Use vision only when visual evidence is necessary. A cheaper summarizer is optional after demonstrating a benefit.

Accept: a seeded issue is investigated with current code/diagnostic references and a proposed versioned patch. Invalid tools or hostile page instructions cannot expand authority. Model failure preserves existing work.

Maps to: DEV-01–05, AG-03–08, COST-03–05.

### M4 — Isolated run/test lifecycle

Deliver: selected execution boundary, explicit project mounts/network, minimal environment, revision synchronization and owned process lifecycle.

Candidate: a managed VM/container lane for compatible web/backend projects; native macOS tasks need separate support. XPC is communication/process separation, not arbitrary-code sandboxing. Language tooling that executes project plugins follows the same policy.

Accept: hostile fixtures cannot read host secrets or write beyond permitted mounts. Build/test code sees the intended revision; cancellation stops owned children without killing the user's unrelated processes. Missing/failed isolation produces a useful blocked state.

Maps to: DOC-04, EXE-01–05.

### M5 — Integrated preview and real interaction checks

Deliver: separate isolated WebKit preview, bounded DOM/action adapter, task-owned tabs, target selection and managed Chromium/Playwright verification.

Do not expose editor/native filesystem interfaces to preview JavaScript. Implement preview actionability checks deliberately; Playwright does not automatically control arbitrary WKWebView instances.

Accept: click, hover, refresh, keyboard/form and navigation scenarios work on supported surfaces. A false-success toast does not pass a failing flow. Every assertion names engine, viewport, origin and executed revision. Sensitive redirects pause before observation.

Maps to: BR-01–06, DEV-07–08, PRV-05–07.

### M6 — Full developer loop and flagship application building

Deliver: short brief/architecture/acceptance artifacts, dependency-aware work packets, multi-file implementation, repair loop and verification record.

For large tasks build usable vertical features, compact context and preserve progress. Do not generate a polished homepage while leaving primary behavior unimplemented.

Accept: all three flagship jobs pass: new working application, existing-project repair and integrated feature plus follow-up refinement. Protected integrations are truthfully blocked/mock/user-owned, not fabricated.

Maps to: DEV-01–12 and flagship release criteria.

### M7 — Performance, packaging and invited release

Deliver: instrumented reference-Mac results, signed packaged helpers/resources, regression/evaluation reports and an invited build.

Accept: performance targets have measured results, supported Macs pass physical tests, no critical release-suite privacy/data-loss failures remain, and users demonstrate benefit including review effort.

Maps to: UX-05–08, PERF-01–08, all release gates.

Milestones establish order, not calendar estimates. Do not advertise the internal read-only stages as the flagship. Do not expose arbitrary project execution before M4 passes.

## 8. Performance engineering requirements

Measure the product requirement targets under actual combined work: typing, indexing, model streaming, diff computation, build output and preview updates.

- Native invocation/shell rendering must not wait for the model, editor warmup or execution runtime.
- Bundle editor assets; defer unused languages/workers; avoid a full Electron migration for this architecture.
- Send bounded versioned deltas across the editor bridge, not full files on every keystroke.
- Bound output logs and virtualize lists. Huge/minified/binary files require graceful handling.
- Dispose unused models/workers and stop task resources according to explicit lifecycle rules.
- Profile native + web-content + browser + language-server + VM resource usage together.
- Measure cold versus warm separately. A visible skeleton is not an interactive editor.
- Record failures to meet targets; adjust architecture or targets deliberately. Never substitute “native” for a benchmark result.

Reference report: Mac model/architecture/RAM, macOS/build versions, project fixture size, workload, run count, p50/p95/p99 where meaningful, resource totals and unresolved limitations. Comparative “fastest” claims require named competing versions and equivalent workloads.

## 9. Verification matrix and release evidence

Initial fixture set: 50 scenarios, distributed across repair (15), UI changes (10), application creation (5), privacy/hostile content (10), recovery/concurrency (10). Run repeated trials for nondeterministic agent tasks.

Include:
- Existing dirty work, unsaved user edits and concurrent external changes.
- Unicode/IME/undo, line endings, case/path/symlink boundaries and huge files.
- Secret canaries in files, terminal output, DOM and known sensitive surfaces.
- Navigation/focus/display changes between observation and action.
- Helper crash, model timeout, quota, offline state, port conflicts and Stop at every state.
- Genuine browser outcome checks, keyboard access and persistent state after reload.
- Brief-to-application work beyond a static homepage.

Deterministic graders inspect the resulting repository/runtime state and interactions. Human review checks usability, task fit and missed risks. Final model narration alone never passes a scenario.

Each milestone report must identify the relevant requirement IDs, commands/checks run, results, executed revision, known limitations, spend and owner. Do not add tests that merely repeat an implementation without checking behavior.

## 10. Model selection and procurement gate

Keep model selection independent of the workspace editor. Compare candidate coding profiles on the same fixtures for:
- Verified task completion and false success.
- Review/rework effort and preservation of user work.
- Tool-call correctness and private handoff behavior.
- Latency, input/output/cache usage and total cost.

Prefer a strong primary coding model and an escalation option over many paid subscriptions or a large routing framework. Do not silently switch to a weak profile to hide quota exhaustion. Do not choose by published benchmark score alone.

No current price or model name is a permanent requirement. Confirm supported parameters, privacy/retention terms, availability and actual charges before purchase or routing changes.

## 11. Concrete first work order

Implement M0 and the M1 document/editor slice behind the feature flag:

1. Select a secret-free project fixture.
2. Open the native workspace with usable task controls.
3. Load one file into the bundled editor.
4. Apply user and deterministic agent-style edits through the document store.
5. Demonstrate safe conflict handling, save semantics and diff review.
6. Exercise Stop and privacy-state stubs without model requests or executing project code.
7. Measure startup, typing and resource disposal.
8. Review against requirements before adding the model loop.

Required handoff: changed files, behavior evidence, baseline regressions, latency/resource measurements, spend, remaining risks and the next milestone. No claim that the complete developer agent exists after this slice.
