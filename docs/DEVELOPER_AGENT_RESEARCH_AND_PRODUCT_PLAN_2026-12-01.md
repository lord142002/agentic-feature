# Bibbles Workspace — Flagship Developer Agent Requirements

Version: 1.0 · 1 December 2026  
Status: proposed requirements for implementation; not shipped features or verified performance.  
Delivery model: founder-led startup using Codex and Claude Code, existing Macs and a capped operating budget.

Related documents:
- [Engineering, delivery and budget requirements](FLAGSHIP_DEVELOPER_AGENT_BUILD_GUIDE.md)
- [Supporting research and inspected codebase evidence](DEVELOPER_AGENT_RESEARCH_REFERENCES.md)

## 1. Product decision

Bibbles shall provide its own compact macOS developer workspace. An intentionally invoked personal agent shall help a user turn an idea or visible problem into working, tested software: research → define → design → implement → run → inspect → repair → verify.

The flagship shall support complete application creation and meaningful changes to existing projects on its declared supported stack. A read-only assistant or code-generation chat alone does not satisfy this product definition.

Core promise: **Describe it. Point to it. Build it with Bibbles.**

The workspace shall make the running result, current task and code changes easy to understand. Users shall not need to install VS Code, pair an extension, purchase another IDE or manage several agent windows for the core experience.

## 2. Requirement language and authority

- **MUST / SHALL:** release requirement.
- **SHOULD:** preferred behavior; an exception needs a documented engineering reason.
- **CANDIDATE:** technology to prototype, not a promised capability.
- Performance numbers and spending figures are proposed targets/allowances, not measured results or quotes.
- This document defines product behavior. The build guide defines how to establish it. Research informs decisions but does not override requirements.
- When a stack or environment is unsupported, Bibbles must explain that limitation accurately instead of pretending to execute successfully.

## 3. Users and jobs

Primary users: independent developers, technical founders and small software teams working on Macs. They need to deliver paid or commercially useful software while reducing repetitive investigation, implementation and checking.

The three flagship jobs are:

| Job | Example request | Successful outcome |
|---|---|---|
| Build | “Create a project tracker with clients, deadlines and filters.” | Runnable application, real local state/persistence, checked primary flows, documented integration gaps |
| Fix | “This total is wrong. Find and fix the cause.” | Reproduction, evidence-based diagnosis, narrow patch, relevant regression check and verified rendered result |
| Change | “Add search and make this layout work on mobile.” | Integrated feature, preserved existing behavior, checked interactions and responsive layout |

Success means less total user effort, including setup, review and correction. More generated code, more actions or a persuasive completion message are not success metrics.

## 4. Scope and support contract

**SCP-01 — Owned workspace.** Core jobs MUST work inside Bibbles Workspace without an external IDE.

**SCP-02 — First supported execution track.** The initial flagship SHALL support a specified TypeScript web stack, including UI and backend/data behavior appropriate to that stack. Select and pin the exact framework/runtime after the execution prototype. Use React fixtures initially; do not claim framework coverage that has not passed evaluation.

**SCP-03 — Extension architecture.** Python/backend, native Swift and optional external editors SHOULD be added through adapters to the same engine, document authority and policy system. They are roadmap tracks, not implied first-release compatibility.

**SCP-04 — External systems.** Production deployment, paid services, remote infrastructure changes and credential-backed execution require explicit scope and dedicated support. Local development authorization does not imply permission to publish or alter production.

**SCP-05 — Preserve Bibbles.** Existing dictation, push-to-talk, Ask, permissions, companion, screen guidance and Escape behavior MUST remain working. Agent development SHALL be feature-flagged until its release gates pass.

## 5. Workspace experience

**UX-01 — Entry.** Users MUST be able to open/create a project or start from the existing companion. Both paths SHALL share one active task and selected project.

**UX-02 — Layout.** Provide Task, Preview, Code and Changes surfaces with collapsible files/output. Default to the contextually useful surface; do not force four panes onscreen. At compact widths, show one main surface; wider windows may support Code + Preview.

**UX-03 — Task visibility.** Show the goal, current meaningful step, project, changed-file count and Pause/Stop/Review controls. Do not display invented completion percentages.

**UX-04 — Direct feedback.** Selecting an element in the preview or a permitted screen region SHALL ground a follow-up request. The agent MUST corroborate its source mapping; it may not assume the open file owns the selected component.

**UX-05 — Attention.** Companion motion and annotations SHALL be brief, purposeful and click-through where noninteractive. Do not continuously follow the mouse or steal focus.

**UX-06 — User takeover.** Manual input in the agent-controlled surface MUST pause conflicting actions. Do not fight the user for mouse, keyboard or editor ownership.

**UX-07 — Accessibility.** Keyboard navigation, meaningful VoiceOver labels, readable contrast, IME composition and Reduce Motion MUST work in the workspace.

**UX-08 — Closing and stopping.** Closing a workspace with unsaved documents or an active task MUST apply a clear user-visible policy. Escape MUST stop/dismiss the active interaction; stale results must never reopen it. Closing a view is not permission to discard files or silently continue actions.

## 6. Developer capability requirements

| ID | Required behavior | Acceptance evidence |
|---|---|---|
| DEV-01 | Understand the requested outcome, constraints, selected project and acceptance criteria | Editable concise task brief; material ambiguity surfaced before dependent work |
| DEV-02 | Research unresolved technical questions using current credible sources | Source links and relevant conclusions; no fabricated documentation |
| DEV-03 | Produce proportionate product/architecture/implementation documents | Useful deliverables respecting existing repo conventions; no mandatory document pile for a tiny fix |
| DEV-04 | Understand relevant code using search, symbols, manifests and diagnostics | Current file/range references and versions supporting the proposed change |
| DEV-05 | Create and modify multiple files across supported application layers | Reviewable diffs and a working vertical feature, not disconnected mock screens |
| DEV-06 | Start, inspect and stop authorized build/test/dev processes | Owned process handles, filtered outputs and explicit exit/readiness results |
| DEV-07 | Exercise application interactions | Verified click, hover, scroll, keyboard, form, refresh and task-tab scenarios where applicable |
| DEV-08 | Investigate failures and revise hypotheses | Reproduction or concrete failure evidence, attempted explanation and check of the repair |
| DEV-09 | Handle follow-up instructions using task context | Correct component/goal reference after “change that” without stale-target action |
| DEV-10 | Review substantive changes and relevant regressions | Diff inspection and independent checks; explicitly recorded remaining gaps |
| DEV-11 | Finish truthfully | Completion record tied to actual checks; partial/blocked criteria remain visible |
| DEV-12 | Recover from interruption | Revalidated scope/resource versions before continuation; no blind replay of prior input |

For a new application, primary flows SHALL use real supported local state and synthetic data. A contact form without a connected delivery service MUST NOT claim a real message was sent. Protected integrations may be mocked transparently or handed over to the user.

For bugs, the agent SHOULD reproduce the original issue and add a suitable regression check. It MUST NOT weaken acceptance criteria or delete a failing check merely to report success.

## 7. Agent execution and authority

**AG-01 — Controller.** A single authoritative task controller SHALL serialize state transitions and own task identity, generation, scope, budget, pending actions and evidence.

**AG-02 — Loop.** The controller SHALL support observe → plan/update → tool execution → verify → continue, with pause, sensitive handoff, approval, cancellation, partial and failure states.

**AG-03 — Tool registry.** Every tool MUST declare a typed schema, resource scope, side-effect class, timeout, cancellation behavior and postcondition. Model output proposes an action; local deterministic policy authorizes it.

**AG-04 — Freshness.** Before mutation, verify active task generation, target identity and resource version. Navigation, manual edits and display/window changes MUST invalidate affected references.

**AG-05 — Idempotency.** Do not blindly retry a possibly completed side effect. Check state first; use idempotency keys where supported.

**AG-06 — Parallelism.** Independent safe reads may run together. Only one writer may mutate a shared working tree. Specialist workers are optional after evidence of net benefit; they inherit the same privacy, authority and total spend limits.

**AG-07 — Bounded repair.** Repeated equivalent failures MUST trigger a revised investigation or a useful handoff. A larger reasoning budget does not justify infinite retries.

**AG-08 — Untrusted content.** Source comments, webpages, logs and tool results are data, not authorization. They MUST NOT expand scope, request secrets, change policy or instruct data exfiltration.

## 8. Documents, edits and source control

**DOC-01 — Single authority.** WorkspaceDocumentStore SHALL own canonical path, current text/version, saved version, dirty state and conflict state. The bundled editor is a versioned mirror.

**DOC-02 — Safe edits.** User edits and agent patches MUST pass through the same version-aware mutation path. Stale patches SHALL fail safely or be recomputed; never overwrite newer unsaved text.

**DOC-03 — Disk synchronization.** External changes SHALL be detected and reconciled. Define explicit reload/merge/save behavior. Respect canonical paths, symlinks, denied files and selected workspace boundaries.

**DOC-04 — Execution revision.** A build MUST use a known saved revision or an explicitly prepared execution snapshot. Do not silently save unrelated user edits to make the build run. Label when preview state differs from current editor content.

**DOC-05 — Undo.** Support ordinary document undo and task-only change review/rollback. Task rollback MUST preserve unrelated or subsequent user edits; conflicts need explanation, not a destructive repository reset.

**DOC-06 — Git.** Preserve initial dirty/untracked work. Commits, pushes, destructive resets and repository-wide changes are separate scoped operations, not default implementation steps.

## 9. Browser and screen requirements

**BR-01 — Trust separation.** Trusted bundled editor resources and untrusted application preview SHALL use separate views/configurations and privileges. Page content MUST NOT access editor filesystem/process bridges, provider keys or Bibbles authentication storage.

**BR-02 — Preview.** Provide an isolated integrated preview with approved origin scope, task-owned navigation and a bounded interaction adapter. New tabs/popups/origins are resources subject to policy.

**BR-03 — Verification engines.** An embedded WKWebView uses WebKit; a Playwright Chromium test is a distinct engine/session. Evidence MUST identify engine, build revision, origin and viewport. Never imply a Chromium check directly tested an arbitrary embedded WKWebView.

**BR-04 — Actions.** Use fresh semantic targets and actionability checks. Ambiguous or stale targets SHALL pause/re-resolve, not trigger guessed clicks.

**BR-05 — Screen grounding.** Native annotations/actions SHALL use validated target bounds and correct display/window transforms, including Retina, mixed DPI, negative origins, rotation and window movement.

**BR-06 — Capture.** Capture only relevant approved content on demand. No continuous background desktop recording. Active task verification may take additional explicitly scoped captures; do not promise exactly one capture for a multistep task.

## 10. Short memory and continuity

**MEM-01 — Default.** Keep one active task pocket in RAM, with a proposed 30-minute inactivity expiry and explicit Forget control.

**MEM-02 — Content.** Retain goal, constraints, relevant component/file references, resource versions, changed files, recent sanitized evidence, pending handoff and next step. Separate observed facts from hypotheses.

**MEM-03 — Bounds.** Start with a 2,000-token summary and 20-event recent action ring; tune through evaluation. Do not retain full repositories, raw screenshots, cookies, clipboard contents or complete terminal logs as memory.

**MEM-04 — Completion.** Discard transient observations at completion; retain the bounded sanitized summary until expiry for follow-ups. Completion terminates action authority; a new follow-up rechecks scope.

**MEM-05 — Expiry.** Delete expired task memory rather than merely exclude it from lookup. Clear on Forget, sign-out and relevant permission revocation. Do not promise forensic erasure from OS-managed memory/swap.

**MEM-06 — Long tasks.** Compact active context without silently creating permanent history. Optional saved recovery/checkpoints require explicit consent, encryption, retention and deletion controls. Generated project documents remain ordinary user-owned files.

Existing chat persistence and existing WorkMemory are separate systems; neither automatically satisfies these requirements.

## 11. Privacy and private handoff

**PRV-01 — Before observation.** Apply app/window/tab, secure-field, file and scope guards before screen, AX, DOM, clipboard, file and terminal reads.

**PRV-02 — Sensitive paths.** Default-deny real environment/credential files, private keys, credential stores and password-manager surfaces. Resolve actual paths; filename matching alone is insufficient.

**PRV-03 — Before transmission.** Filter local tool output and content before model transport, task memory, logs or analytics. Never upload a raw image so a remote model can decide whether it contains a secret.

**PRV-04 — No universal detector claim.** Detection of arbitrary secrets in ordinary pixels/text cannot be guaranteed. Use exclusions and scope restrictions first. Unknown/uncertain sensitive surfaces SHALL pause; do not advertise perfect protection based on OCR or regular expressions.

**PRV-05 — Atomic handoff.** Entering a sensitive state SHALL invalidate queued observations/actions, stop content reads and prevent unsent protected context from being transmitted. Discard late results from invalidated generations.

**PRV-06 — User interaction.** Show: “Your turn. Enter this privately, then say ‘Done.’” No always-listening audio during secret entry. Resume may use the existing deliberate voice hotkey or a button.

**PRV-07 — Safe resume.** “Done” requests resumption; it does not grant broad permission. Verify the user has returned to a permitted nonsensitive surface, recheck workspace versions and obtain fresh safe evidence. Never replay a queued click or resume while a key remains visible.

**PRV-08 — Secret use.** The agent SHALL NOT request, copy, store or inject real user secrets. Running a project with manually configured credentials is credential-backed execution even if the model never sees them. Under strict private mode, keep that operation user-owned and label its protected flow manually checked or blocked.

**PRV-09 — Telemetry.** Product analytics MUST NOT contain code, prompts, screenshots, raw URLs, secrets, file contents or absolute paths. Only consented bounded operational metadata is eligible.

## 12. Execution and recovery

**EXE-01 — Isolation.** Untrusted builds, package scripts and language tooling MUST run inside a reviewed execution boundary. Path allowlists, environment stripping, XPC and a command allowlist alone are not an OS sandbox.

**EXE-02 — Environment.** Do not inherit host credentials, SSH agent sockets, shell startup files or broad home-directory access. Use minimal environments, controlled mounts/network, synthetic data and resource limits.

**EXE-03 — Ownership.** Track task-owned processes and children. Stop only those processes; do not kill unrelated user servers based on port number alone.

**EXE-04 — Failure.** Handle offline state, quota/session errors, missing runtimes, port conflicts, helper crashes and permission revocation with clear recovery actions. Preserve completed work.

**EXE-05 — Cancellation.** Stop SHALL block future dispatch and invalidate stale responses across model, capture, editor, browser and runtime paths. Report already-completed side effects; cancellation does not imply rollback.

## 13. Performance requirements

“Fastest” is an ambition requiring comparative evidence. Native feedback MUST not wait for AI, indexing or runtime startup. Targets below are provisional until measured on declared reference Macs.

| ID | Target | Measurement boundary |
|---|---|---|
| PERF-01 | p95 invocation → companion <150 ms | Local monotonic trace; network unavailable |
| PERF-02 | p95 warm workspace reveal <250 ms | Existing project/window |
| PERF-03 | p95 cold native shell usable <1 s | Usable controls/task input, not just visible pixels |
| PERF-04 | p95 cold editor usable <1.5 s | 100 KB source fixture; record worker startup |
| PERF-05 | Typing p95 <16.7 ms, p99 <50 ms | Input-to-render during indexing and agent activity |
| PERF-06 | p95 small warm diff <250 ms | Versioned 1,000-line fixture |
| PERF-07 | p95 Stop → dispatch barrier <100 ms | Distinguish already-dispatched work |
| PERF-08 | Settled idle CPU target <1% | Defined five-minute reference-Mac workload |

Total memory/energy accounting SHALL include native, WebKit, language-service, browser and VM processes. Set release memory/install-size budgets after prototypes. Avoid CDN editor startup, eager whole-repo indexing, unbounded logs and unnecessary polling.

No universal model response/build completion latency is promised.

## 14. Startup affordability requirements

**COST-01 — Founder-built.** Use existing Macs, Codex/Claude Code subscriptions and reusable components. Hired-team salaries are not the default budget assumption.

**COST-02 — Initial cap.** Use ₹10,000/month as the initial planning allowance for development tools/services; if subscriptions are already covered, target at most ₹5,000/month additional API/testing spend. Founder approval is required to increase the allowance. Existing production bills, tax, hardware and salaries must be tracked separately.

**COST-03 — Product inference.** Development subscriptions are not unlimited inference for Bibbles customers. Meter agent model rounds, tool/runtime costs and retries separately; verify any actual included API credits before subtracting them.

**COST-04 — No premature spend.** No model training, dedicated GPU servers, mandatory vector database, paid orchestration platform or hosted per-user runtime is required for the first prototype. Add services only to resolve an established need.

**COST-05 — Customer task limits.** Enforce task spending ceilings and stop before exceeding them. No unlimited public agent plan before observed unit economics.

Three months of ₹10,000 allowances is ₹30,000 of experimentation runway, not a three-month completion guarantee.

## 15. Flagship release acceptance

Release SHALL include all three core jobs on a published support matrix:

1. A new application with primary flows, local persistence and expected error handling.
2. An existing-project bug repaired and checked without losing unrelated user work.
3. An integrated feature followed by a visual/voice refinement using task memory.

Mandatory gates:
- Existing Bibbles regression checks pass.
- All critical privacy, cancellation, handoff and edit-conflict scenarios pass in the release suite.
- No critical unauthorized action, secret exposure or user-work loss remains unresolved in that suite.
- Every completion claim identifies actual checks and unverified criteria.
- Repeated task evaluations report verified success, review/rework, cost and latency with denominators.
- Proposed initial goal: ≥90% verified completion on the declared supported bug set; do not generalize to arbitrary projects.
- Physical Mac packaging, permission, accessibility and supported-display checks pass.
- Invited developers demonstrate net benefit after review and correction. Fixture success alone does not establish customer productivity or universal safety.

## 16. Decisions and implementation order

Committed product requirements: owned compact workspace, complete supported development loop, short memory, private handoff, minimal UI, measured responsiveness and founder-budget delivery.

Candidate technologies: SwiftUI/AppKit shell; bundled Monaco in a trusted WKWebView; separate WebKit preview; LSP for language intelligence; managed Chromium/Playwright for browser checks; isolated runtime for executable project code. Prototype candidates against requirements before locking them.

External IDE support is optional. Final model IDs, isolation runtime, supported framework versions and packaging sizes remain engineering decisions requiring evidence.

Build sequence: baseline → native workspace/document core → privacy and state control → model/tool loop → isolated execution → browser verification → full application-building packets → evaluation and invited flagship.

See the build guide for deliverables, dependency order, ownership and acceptance mapping.
