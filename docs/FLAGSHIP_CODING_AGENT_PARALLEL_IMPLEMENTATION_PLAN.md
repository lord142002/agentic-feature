# Bibbles coding agent · Parallel implementation plan
2 December 2026 · Proposed for the next Mac update · “Coding” is a working label.

A user hovers over Bibbles, chooses Coding, and asks it to build or fix something. The notch carries the conversation. A resizable Bibbles window holds the running app, source, changes and terminal when needed. One project, one task and one Stop control govern both surfaces. The first supported target is a TypeScript web application with UI and local persistence. Start with React fixtures and pin the exact stack after proving it can run in the packaged runtime.

## What we are upgrading

| Evidence checked on 2 December | Consequence for implementation |
|---|---|
| The [live homepage](https://bibbles.in/) presents a shortcut-driven screen companion with voice, circle-to-ask, typing and dictation. Its coding example explains an error. The [Mac download](https://bibbles-downloads.bibbles.workers.dev/Bibbles.dmg) matched the archived 0.1.0 build 6 universal DMG byte-for-byte by SHA-256 (`142e6a72854b37e1aee184dada0f7f94c06d9b51a475395837c5bd0722fc41db`). The archived app's executable hash also matched the installed app. | Use build 6 for comparisons. The live site lists Apple Silicon/macOS 14+ while the bundle minimum is 13.0. Preserve the current build floor and publish only the configurations that pass physical tests. These are artifact and source checks. Interactive behavior on the distributed build still needs a baseline smoke test. |
| In the build 6 source snapshot and working checkout, NotchPillController already schedules hover after 70 ms. BibblesMain sends both hover and click to task history. The existing nonactivating panel accounts for Spaces, full-screen visibility, menu bar targets and displays without a notch. | Extend the existing anchored panel and its hit area. Keep existing history accessible. Reserve keyboard focus for deliberate entry. Keep the menu-bar/project entry usable when the notch is disabled. |
| The working checkout at 57b1d5c has modified and untracked files, including the app delegate, routing, transport, and requirements. The current Mac-action planner supports a short bounded plan. Chat history persists, and WorkMemory serves writing tasks. | Freeze a reviewed integration base first. A fresh worktree from HEAD alone will omit relevant changes. Give the coding loop its own task state and memory. Reuse authenticated transport through an adapter. |
| The website describes one capture per screen question. Developer verification can need several scoped observations of the same preview. | Explain preview observation when a task starts, show when it is active, and reconcile public privacy copy with the measured behavior before inviting users. |

## The notch interaction to build

| Moment | Behavior and acceptance |
|---|---|
| Hover | Extend the dark silhouette down from the same top edge. Keep the silver mark anchored. Reveal Ask and Coding above recent activity, with one highlighted row under the pointer. Moving from a wing into the panel keeps it open. Crossing the menu bar briefly, switching Space or leaving the whole surface dismisses an unpinned chooser. Hover alone makes zero model, microphone, screen or project reads. |
| Choose Coding | Click or keyboard selection reveals a project chip, one text/voice composer and a submit button in place. Open/Create Project is also available from the menu. Draft text survives pointer exit. Keep the current Ask action and deliberate voice shortcut behavior. |
| Submit and work | Confirm the local goal immediately. Show the project and one meaningful current step. When the runtime is ready, reveal Open Preview. Collapse to a quiet activity cue. Reopening shows the same task with Pause, Stop and Review. Give an active voice interaction presentation priority. |
| Inspect and refine | Preview opens as the primary window surface. “Change this” attaches a preview element and the current revision. Code opens at the corroborated source location, Changes at the affected hunk, and Terminal at the relevant command/output. Show one surface at compact widths and optional code beside preview at wide widths. |
| Interruption or result | Manual input pauses conflicting actions. Escape stops dispatch and dismisses. Collapse only changes presentation. Closing a dirty or active workspace offers explicit save/review and task disposition. Private entry pauses observation until a safe resume. Show verified outcomes, failed checks and a safe next action. |

Use the [existing notch design](BIBBLES_NOTCH_AGENT_DESIGN.md) and Fieldnote concept frames for visual review. Prototype a short anchored expansion and soft content fade. Under Reduce Motion reveal directly. Support Reduce Transparency, high contrast, VoiceOver, keyboard-only selection, composition input and an external display. Measure hover dwell separately from the time to draw the first actionable surface.

## Phase 0 · Establish the shared base (M0)

One integrator inventories the delta between build 6, the checkout and its tracked base. Select the required source and reviewed untracked files explicitly, preserve unrelated edits, exclude credentials, and record a reproducible base revision before creating lane worktrees. Run the existing build, tests and package checks with full Xcode. Record pre-existing failures. Smoke-test Ask, dictation, circle, history hover, permissions and Escape against build 6. Add a default-off flag and map all 78 product IDs to an owning lane, acceptance scenario and release evidence.

Freeze only the interfaces the lanes need. Version them under `developer-protocol/` and share deterministic fixtures. The integrator owns schema changes, app composition, shared routing, packaging manifests and final wiring. Each lane owns its implementations, fixture namespace and tests. A contract change includes an updated fixture and the affected consumers' checks before adoption.

| Shared boundary | Minimum contract for parallel work |
|---|---|
| Presentation ↔ controller | Render a task snapshot (identity, generation, project, goal, meaningful step, state, changed count, preview readiness and permitted controls). Send intents for submit, pause, stop, resume, review and follow-up. Keep hover/collapse local to presentation. |
| Controller ↔ tools/model | Versioned call with task, generation, call ID, tool and typed arguments. Tool result distinguishes completed, conflict, privacyBlocked, needsUser, cancelled, unsupported and failed. Validate scope, side effect, timeout, version and postcondition locally. Filter content before transport and reject late events. |
| Documents ↔ runtime ↔ preview | Apply patches against expected document versions. Prepare an explicit execution revision. Start returns an owned process handle and readiness event with permitted origin and revision. Browser evidence carries that revision, engine, viewport, origin, assertion and observed outcome. |
| All lanes ↔ evaluation | Share a secret-free Fieldnote tracker, a seeded incorrect total, a keyboard/mobile refinement and scripted conflict, private-handoff, cancellation and quota events. Fakes implement the same contracts as the final adapters. Mark simulated evidence in every demo. |

**Exit** · Every lane can consume the same recorded task from submit through result. The disabled app retains build 6 behavior. Enabling the harness makes no model request and runs no project code.

## Phase 1 · Parallel work orders

Start these lanes from the same Phase 0 revision. One person can own multiple lanes in succession. Branch names below double as assignable work orders. Production composition waits until Phase 3.

| Branch and owned area | Build against | Independent acceptance and handoff |
|---|---|---|
| **A · feature/coding-notch** — new presentation views in DeveloperWorkspace/Presentation | Scripted task snapshots. Integrator supplies the single hook in the existing notch/history panel. | Deliver chooser, composer, status, private handoff, result and window navigation. Replay hover → Coding → submit → collapse → review with keyboard and pointer. Record focus, hit area and motion on notched and external displays. |
| **B · feature/coding-documents** — DeveloperWorkspace/Documents, Editor and bundled editor assets | Local fixture plus fake patch caller | Implement a native project window content surface, file tree, versioned document store, trusted editor bridge, save, diff, undo and task-only rollback. Prove bundled Monaco workers offline or select a fallback against the same criteria. Demonstrate IME, stale patch rejection and preservation of dirty, untracked and externally modified files. Hand off snapshot and conflict fixtures. |
| **C · feature/coding-controller** — DeveloperAgent/Controller, Policy, Memory | Fake tools, model, clock and pending observations | Own the state machine, one writer, generation barrier, scope and pre-read/pre-send guards. Keep one RAM task pocket with 30-minute inactivity expiry, 2,000-token summary, 20 recent events and Forget. Test private transition during an in-flight read, unsafe “Done”, revocation, user takeover and late callbacks after Escape. Deliver event traces and a policy test harness. |
| **D · feature/coding-intelligence** — DeveloperAgent/Intelligence and a dedicated protocol adapter | Scripted model responses, fake executor, sanitized search and diagnostics | Build brief → investigate → patch proposal → inspect evidence → repair or finish. Retrieve relevant current code and credible sources on demand. Split larger tasks by working feature, parallelize independent reads, track hypotheses and stop equivalent retries. Stream meaningful progress. Meter rounds, cache, retries and cost before dispatch. Compare strong coding profiles on identical fixtures. Deliver proposals and honest partial results under timeout/quota. |
| **E · feature/coding-runtime** — developer-runtime and native runtime adapter | Prepared revision manifest and synthetic web project | Select a distributable isolation boundary. Run installs, project plugins, builds, tests and dev servers inside it. Offer a task terminal with command, working directory, filtered streaming output, exit status and cancel. Route user-entered commands through the same boundary. Enforce mounts, network, resource limits and ownership. Show persistence on reload, blocked host-file access, port conflict recovery and child cleanup without disrupting unrelated processes. |
| **F · feature/coding-preview** — DeveloperWorkspace/Preview and browser adapter | Controlled fixture server emitting runtime-ready events | Build an unprivileged WebKit preview with live refresh tied to the running revision. Provide fresh element selection and scoped interactions. Use managed Chromium for separate repeatable browser checks. Test forms, navigation, keyboard, hover, reload, mobile viewport and sensitive redirects. Reject stale elements, false-success toasts and access to the trusted editor bridge. Deliver evidence for each engine. |
| **G · feature/coding-evals** — evals/developer-agent and performance harness | Public contracts, deterministic fixtures and build 6 baseline | Build independent state/browser graders and local timing traces. Cover 15 repairs, 10 UI changes, 5 new apps, 10 privacy/hostile-content cases and 10 recovery/concurrency cases. Keep expected outcomes independent of the agent's narration. Record human review effort and check denominators across repeated trials. |

## Phase 2 · Qualify the lanes before the final merge

1. **First merge candidate (M1).** In a disposable integration worktree connect A + B to a deterministic task driver. From the notch open a fixture, type an unsaved edit, apply a valid patch, reject a stale one, review the diff and save. Exercise Stop and private-state stubs. Measure first input, typing and resource disposal offline. This is the first concrete work order.
2. **Task authority and intelligence (M2–M3).** Run C + D against B's contract. Give the model the seeded total bug with a misleading comment and a concurrent edit. Require file/version evidence, narrow patch proposal, local rejection of unauthorized tools, and bounded spend. Simulate a private handoff before transport and a model timeout after a successful action. Preserve the edit and inspect the postcondition before retrying.
3. **Execution and browser (M4–M5).** Run E + F on the same prepared revision. Start the dev server, follow readiness, exercise the app, change a file, refresh and label stale previews. Deny execution when isolation is unavailable. Verify Stop cleans up only owned processes. Reconcile WebKit and Chromium results separately.
4. Each owner hands the integrator the base and candidate revision, owned paths, contract version, fixture commands and results, actual versus simulated dependencies, measurements, spend and open issues. Use disposable pairwise builds for these checks. Keep feature exposure off.

## Phase 3 · Integrate once and prove the flagship (M6)

The integrator composes B and C first, registers E and F behind policy, connects D through authenticated transport, then connects A and the existing notch, menu and Escape handlers. Keep developer mode explicit on task submission. Ask and dictation retain their established routing. Attach G's graders to the packaged workflow. Run every flagship job through the notch with real supported adapters and a capped model account.

| User task | Release demonstration |
|---|---|
| “Build me a project tracker website.” | From an empty permitted folder, agree a short brief, create the supported app, start it in Terminal, open the live preview, add and edit a project, refresh and confirm persistence. Verify validation/error behavior. Link changes and checks to the executed revision. |
| “This total is wrong. Fix it.” | Open an existing dirty project, reproduce the wrong total, locate its cause, apply a narrow patch, run the regression check and verify the rendered total. Diff and rollback preserve unrelated edits. |
| “Add search. Now make this fit on mobile.” | Implement search, select the overflowing preview element and issue a voice or typed follow-up. Revalidate the target, repair the layout, then verify search, keyboard use and the selected viewport. Record any unverified criteria. |

A passing build alone cannot satisfy an interaction criterion. If a protected external integration needs credentials, show the user-owned step and mark its outcome accurately. The user can pause, stop or take over throughout all three jobs.

## Phase 4 · Speed, economics and invited release (M7)

Instrument the packaged app on named reference Macs. Initial p95 targets are invocation to companion under 150 ms, warm workspace under 250 ms, cold usable shell under 1 s, cold usable 100 KB editor under 1.5 s, warm 1,000-line diff under 250 ms and Stop to dispatch barrier under 100 ms. Typing should stay below 16.7 ms p95 and 50 ms p99 under concurrent indexing, streaming, build output and preview updates. Target settled idle CPU below 1% over five minutes. Record total memory and energy across helpers, browsers and runtime. Defer editor workers, indexing and runtime startup until their surfaces need them.

Measure the agent separately from the UI. Report time to first useful investigation, time to verified result, false completion, manual corrections, total review time and cost per verified task. Compare candidate models with the same stack, repository revisions, tools, budget and repeated trials. Target at least 90% verified completion on the declared supported bug set and publish the denominator. Select the profile that improves verified outcomes within the approved ceiling.

Keep the founder allowance at ₹10,000/month, or at most ₹5,000/month additional API/testing where subscriptions are already covered. The three-month experiment reserve is ₹30,000. Meter customer calls and execution separately, with per-task and monthly caps before invitations. Decide model profile, exact runtime/framework versions, memory/install-size budgets and the supported Mac matrix using measured results.

Release to invited users only after all three flagship jobs pass, critical privacy/cancellation/conflict failures are closed, current companion regressions pass and physical tests cover accessibility, multiple displays, signing, notarization, install and update with packaged helpers. Confirm users save time including review and correction. Keep the default-off flag as a rollback path and verify disabling it safely stops active work and preserves dirty documents.

Product authority and original milestone definitions are in the [requirements](DEVELOPER_AGENT_RESEARCH_AND_PRODUCT_PLAN_2026-12-01.md), [engineering guide](FLAGSHIP_DEVELOPER_AGENT_BUILD_GUIDE.md) and [research references](DEVELOPER_AGENT_RESEARCH_REFERENCES.md).

## First slice · Try the local demo

Build with Xcode using `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer sh scripts/build-dev-app.sh`. When no other Bibbles instance is running, launch the resulting dev bundle:

```sh
open .build/dev-app/Bibbles.app --args --coding-workspace-demo
```

Add `--open-coding-workspace` after the demo flag to open the workspace at launch. For the notch test, use the demo flag alone.

Hover the notch and choose **Coding**, or choose **Open Coding Workspace** from the Bibbles menu. Open Fieldnote and add a comment to the editor. Choose **Simulate Fix**, review the proposed line change, apply it and save. For the conflict check, edit the file after the proposal appears, then try to apply it. The editor should keep the newer text. Use **Private Pause** or **Stop** during a simulation to cancel the pending proposal. Press Escape in the workspace to dismiss it. Reopen Coding to continue a draft from the same session.

This slice uses the native editor with one app-created temporary TypeScript file. The simulated edit exercises review, version checking, explicit save and cancellation without connecting to inference or running the project. Later lanes supply real project selection, the bundled editor evaluation, task authority, model orchestration, terminal and browser preview.

The task controller now issues a fresh ticket for each simulation, scoped to the sample file. Edit during a simulation to take over, or enter Private Pause to discard the pending result. Resume checks that the same sample is still available and its saved baseline matches. Start a new simulation after resuming. The current controller governs the local demo. General context guards, task memory and real agent adapters belong to the later work orders.

**Ask Model** adds the first authenticated model path. With the original Fieldnote sample open, submit a synthetic goal to request one metered deep-task proposal. The request carries the typed goal, the fixed sample filename and the original synthetic source. The edited buffer, local path and task history are excluded. The versioned response accepts a single exact replacement or no change. Review the diff before applying it, then save separately. Use **Simulate Fix** to exercise the local path offline. The current demo stops at an edit proposal and does not run checks against the resulting TypeScript.

**Open Folder…** opens a user-selected local web project. Select a TypeScript, JavaScript, HTML or CSS file from the sidebar, edit, then save the active file. Unsaved buffers survive file switches and closing the window for the current session. External changes block a conflicting save and leave the draft in the editor. The scan skips hidden, generated, dependency and symlinked entries, with limits on files and file size. The folder view is local editing only. **Fieldnote Sample** returns to the separate proposal demo.

Select an HTML file and click **Preview** to open it below the editor. The preview stays on that page while you switch to a stylesheet and refreshes after a short typing delay. It renders linked local CSS and unsaved HTML/CSS drafts in a separate WebKit view. This is a static design preview. JavaScript, remote assets, and app-server behavior require the runtime work. A WebKit test verifies that linked CSS renders and scripts embedded in the page stay disabled.

**Run JS** is the first runtime prototype. Open a standalone `.js`, `.mjs`, or `.cjs` file, then click **Run JS**. Output is labeled with the exact editor snapshot, including unsaved drafts. This runner sends the single file to Node on standard input and has no project mounts or network. It works with built-in Node modules. Relative imports, package installs, general terminal commands and app servers require later runtime work.

The prototype uses Docker Desktop on macOS and the preloaded official Node image below. It never pulls an image from inside the app. Once Docker Desktop is running, prepare the image from a trusted terminal:

```sh
docker pull node:24.23.0-bookworm-slim@sha256:f3690d9da7fcdea20facb2f14f08cbd0f6e442164d8b4bae44f11e850597b48f
```

Run the live container smoke test on a Docker-equipped Mac:

```sh
BIBBLES_DOCKER_SMOKE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LocalJavaScriptRuntimeTests
```

## Competitive validation · 3 December 2026

This review uses official product documentation. Comparative speed and success still need hands-on trials on named builds.

| Workflow to study | Documented behavior | What Bibbles must demonstrate |
|---|---|---|
| Cursor | Design Mode accepts element selections, drawing and voice feedback inside its browser. The Agents Window supports concurrent work across repositories and execution environments. [Design Mode release notes](https://cursor.com/changelog/design-mode-improvements) · [Agents Window release notes](https://cursor.com/changelog/3-0) | Carry a selected element into a short notch request and back to the same running result. Measure the time and interactions required across the whole loop. |
| Codex | The desktop workflow supports browser annotations, diff review and isolated Git worktrees for concurrent tasks. [OpenAI release notes](https://help.openai.com/en/articles/6825453-how-do-i-use-chatgpt-with-browsing) · [Review guide](https://learn.chatgpt.com/docs/code-review) · [Codex app announcement](https://openai.com/index/introducing-the-codex-app/) | Give the user a compact record of which requested outcomes passed on which revision, with the matching changes one click away. Protect unrelated edits on apply and rollback. |
| VS Code | Integrated browser tools support verification, element-level feedback, isolated agent tabs and explicit sharing of existing tabs. The Agents window shows concurrent sessions and changes across repositories. [Browser tools](https://code.visualstudio.com/docs/agents/run/browser-tools) · [Agents window](https://code.visualstudio.com/docs/agents/run/agents-window) | Start with a fresh preview session scoped to the running project. Make the source of a selected target clear and visibly invalidate evidence when it goes stale. |

### Build the differentiator as a single flow

1. **Point and ask.** In Fieldnote, select the part of the preview that overflows, then use the notch or its keyboard equivalent to say “Keep this usable at phone width.” Attach the approved origin, viewport, accessible target and rendered revision. The notch acknowledges locally and keeps the user’s current app in view. Reset the target on navigation, revision changes or ambiguous matching.
2. **Run a known revision.** Finish the isolated runtime smoke test. Add one supported, lockfile-pinned TypeScript app fixture with a task-owned server and preview origin. Stage the intended files explicitly so the running app can say which draft or saved revision it represents. No broad host mounts or inherited credentials.
3. **Show what passed.** Put the failed-before and passed-after assertions beside the exact diff and run revision. For Fieldnote, verify the layout at 390 px and confirm that adding a project by keyboard still works and persists after reload. If the editor changes afterward, mark the old evidence with its revision and offer to rerun. A result with missing evidence lists the check that remains.
4. **Keep or undo the task.** Apply or roll back the task’s edits with version checks. Exercise the case where the user independently edits the same file after the proposal. Ask for a new review when it would overwrite that work.

Use the current static preview to prototype target selection and the evidence display. Use the isolated server and browser lane for behavior checks. Keep the existing one-file Sonnet/OpenRouter demo as a transport fixture until the project data boundary and task budget support a real coding loop.

### Run the same trials in each product

- **Visual repair:** start with the same 390 px Fieldnote overflow and the same keyboard/persistence requirement. Count gestures and focus switches to express the request. Time from seeing the issue to reviewing a verified fix.
- **Dirty-working-tree repair:** start with the same off-by-one bug and an unrelated unsaved user edit. Run the same hidden regression assertions. Check that both the user's edit and the fix survive.
- **Build from brief:** create the same small tracker from a locked fixture. Grade create, edit, validation, and persistence after reload using an independent browser check. Inspect the diff and record corrections the user had to make.

Record build, model, settings, hardware, cold/warm state and any setup required. Run at least three attempts per product and scenario for the first comparison. Report pass counts, time to first useful feedback, elapsed time to verified result, active human review time, and false-success claims. Keep product-default trials separate from model-matched trials where the tools allow the same model. Use the existing local UI latency targets. Claim a workflow advantage only when we can reproduce it on equivalent tasks.

Study open source selectively when the implementation question warrants it. Monaco is a candidate for the editor and diff surfaces. Code – OSS is a reference for supporting editor behavior, and the public Codex CLI is a reference for command and review boundaries. Record the source revision and applicable license before borrowing any code. Compare the desktop workflows using their public interfaces. [Monaco source](https://github.com/microsoft/monaco-editor) · [Code – OSS license](https://github.com/microsoft/vscode/blob/main/LICENSE.txt) · [Codex CLI source](https://github.com/openai/codex)

### Dedicated Coding composer

Choose **Coding** from the notch to open its own text box. In the Coding workspace the same box sits below the project view. Both surfaces share the draft and recent requests for the active project during the session. **Open Workspace** carries the draft over. The regular Ask interface keeps its own conversation.

In Fieldnote, **Ask Model** submits a request against the synthetic sample. In a local project, **Save Request** records the request for that project during the session. Local project model execution is still pending. Project source stays local.

For a desktop smoke test, launch a development bundle with
`--coding-workspace-demo --open-coding-composer`. This opens the actual notch
composer directly and exercises the same panel used by the chooser. The
3 December 2026 desktop check selected Fieldnote, entered a draft, opened the
workspace, and verified the draft retained its exact text. It then opened a
disposable local project, checked that its composer started empty, typed a
request and verified it appeared under Session requests. Test physical hover
and chooser motion separately.

On 3 December 2026 the opt-in runtime suite passed on Apple silicon with Docker
Desktop 4.101.0 and Docker Engine 29.10.1. The live fixture exited successfully
with only the loopback interface visible and no Docker socket in the container.
All four targeted runtime tests passed with zero skips.

**Execution revisions.** Run JS now uses the same prepared snapshot format intended for the TypeScript runtime. The snapshot contains only explicitly selected files, stores their exact bytes by relative path, and assigns a deterministic revision independent of selection order. An open buffer with a changed disk baseline blocks the run and keeps the draft. The project editor can also open `package.json`, `package-lock.json` and `tsconfig.json`. The next runtime slice can use the prepared files to launch a task-owned dev server and pass the same revision to the browser.

**TypeScript preview.** Open a project containing `page.ts` or `page.mts`, select the file, and click **Render**. The portable page contract is a standalone module with an exported `render()` function that returns up to 16 KB of HTML. For example:

```ts
export function render(): string {
  const count: number = 3;
  return `<h1>Fieldnote</h1><p>${count} projects</p>`;
}
```

The runner starts a short-lived HTTP server on loopback inside the isolated container, requests the page, and closes the server. Preview displays the HTML snapshot with its source revision and blocks page scripts and external resources. Render again to capture newer edits. This establishes the execution-to-preview path for one TypeScript file. Persistent dev servers, module bundles and browser interactions are separate follow-up work.

The local workspace now has a persistent **Terminal** tab. Select a supported JavaScript file or TypeScript page and click **Run** (Shift–Command–R) from any workspace surface. The tab shows the selected run's revision, output and status. **Stop** stays in the toolbar during the run, and completed output can be selected or cleared. A successful TypeScript render opens Preview when Terminal is still in view. The Terminal currently runs supported project files through the isolated runtime.
