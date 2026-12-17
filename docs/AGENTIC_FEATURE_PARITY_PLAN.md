# Bring the collaborator’s Local mode to Bibbles

Use the running collaborator app and its source checkout as the reference. Bring its user-visible workflows and supporting behavior into the original Bibbles project. Preserve the original app’s interaction design and existing features. Measure both builds on the same tasks before deciding which implementation is faster or more reliable.

## Verified starting point

| Item | Observed |
| --- | --- |
| Running reference | `/Users/jd/Desktop/agentic-feature-collaborator/.build-dev/dev-app/Bibbles.app`. The process executable resolves to this bundle. |
| Reference source | Clean checkout of `claude/amazing-knuth-97warv` at `2492034`. The running binary’s exact source revision has yet to be established. |
| Reference settings | Bundle ID `com.bibbles.desktop.dev.dev`. Local mode, Files Agent, and Screen Agent are enabled. The separately configurable Screen Agent Live mode preference is unset and its source default is off. |
| Destination | `/Users/jd/Desktop/bibbles` on `bibbles-zcode` at `37a05ef`, with substantial working-tree changes. Include those changes in the baseline. |
| Git ancestry | The two complete local histories share no commit. Use a file and behavior comparison to select and adapt code. |

The reference’s Local mode uses developer-managed keys and sends AI requests directly to providers. The original project’s similarly named feature selects a planner for its scoped Screen Agent practice workflows. Both modes need explicit coverage in the migration.

## 1. Freeze and verify the reference

- Record branch, commit, binary hash, bundle ID, signing requirement, and the enabled developer options. Keep the running reference as the comparison app. Build any source-verification copy separately.
- Save the original project’s complete tracked and untracked working state before integrating. Use an isolated integration checkout and give its app its own internal bundle identity and credential scope. Keep a certificate-signed identity stable across rebuilds and verify the macOS grants and Keychain scope separately.
- Read the collaborator’s source, settings, task entry points, and test sheet. Compare changed and unique components across both trees. Catalog each user-visible flow, background behavior, preference, keyboard or voice entry point, and expected fallback. Record the source, reference runtime result, original equivalent, migration owner, fixture, and outcome for each. Mark source-only and unavailable behavior explicitly. Reconcile those entries before claiming parity.
- Capture fixture baselines with the same hardware, task, provider and model where applicable. Use disposable documents, folders, browser profiles, and test forms. Direct provider measurements use approved test credentials, with timing and outcome metadata kept free of user content.

## 2. Port Local mode and routing

Bring in the backend boundary, direct provider adapters, developer Keychain settings, model selection, and developer diagnostics as one vertical slice. Cover ordinary and streaming chat, deep reasoning and effort selection, web research and citations, vision, transcription, spoken replies, and model routing. Carry over provider and key testing, local cost estimates, cached allowance display, and clear behavior for account operations that require the server. Exercise both the developer and customer build configurations.

Use the original router and add the collaborator’s Files, Screen, and Live behavior behind explicit settings. Build a shared routing corpus for multilingual typed and spoken requests, guidance versus action, batch versus single-file operations, dictation, and ambiguous requests. Preserve the original’s handling of explicit instructions, local quick actions, Screen Guide, research, and the Coding Workspace. Measure routing accuracy and fallback frequency. Verify from the transport layer that Local mode has zero requests to the Bibbles backend.

## 3. Port the Files Agent

Start with the collaborator’s scan and summary, typed rules, scoped preview, and deterministic executor. Bring over folder creation, moving, batch renaming, Trash, collision handling, progress, Stop, and Undo. Integrate task status and Undo with the original’s task history and write checkpoints. Preserve the preview and approved scope from decision through execution.

Run the same seeded folder cases in both builds. Check the exact paths before and after, collision handling, symlinks and hidden items, unrelated paths, user cancellation and permissions, mid-run interruption, and the items restored by Undo. Verify that the planning request carries the folder summary and request.

## 4. Port Screen Agent capabilities in increasing order of scope

| Slice | Behavior to match and verify |
| --- | --- |
| Target discovery and planning | Numbered Accessibility and visible OCR targets, validated actions, batched planning, fresh observation after each Live step, bounded step and stall budgets, task memory, and reusable plans restricted to revalidated controls. Reuse the original’s window binding, capture validation, and readback. |
| Native controls and forms | Menus, buttons, toggles, choices, editing and undo, Contacts import and editable My Details, on-device profile filling, appearance, volume and brightness actions, and local quick opens. Exercise changed focus, secure fields, and duplicate control names. |
| Pointer and keyboard actions | Approved clicks, double-clicks, typing, keys, waits, scrolling, drag, and timed notes, chords, or strums. Use the original’s geometry checks and test browser canvases, scaled displays, overlay avoidance, pointer restoration, and takeover. |
| Files and cross-app workflows | Open a requested document, export with a chosen name and destination, verify the saved result, open its location, attach a matched file, switch among approved apps, compose mail, and confirm external effects at the point of action. Verify the target and outcome at each transition. |

Exercise stale observations, wrong windows, unexpected prompts, timeouts, and partial execution in each slice. Treat screen content as data, bind approval to the specific destination and action, and recheck live state immediately before side effects. Surface an uncertain result for review. Use fixture accounts and a local simulated send action for automated coverage.

## 5. Integrate the agent experience into the original UI

Use the original notch, task history, settings, and red cursor as the presentation layer. Match the collaborator robot’s persistent task access, show/hide behavior, attention indicator, and ability to start a task by typing or voice. Present scope, preview, progress, Start or Continue, Stop, confirmation, completion, and Undo when available. Preserve the original’s drawing, guidance, window lookup, research, and chat behavior.

Verify that every visible control drives the same task state, including when switching chats, reopening a task card, speaking Stop, or using Escape. Check keyboard access, focus, readability, and cursor placement on the actual Mac.

## 6. Prove parity and measure improvement

- Run the collaborator’s checked-in agent cases and the original’s regression suite against their intended build configurations. Add missing reproduction cases to the parity catalog. Run native smoke tests on the certificate-signed integration app, including the existing Chrome Screen Guide capture and overlay flow.
- Compare routing accuracy, median and 95th-percentile time to first feedback and task completion, verified task completion rate, Stop latency, model calls, tokens, and estimated cost. Run warm and cold cases. Record timeouts and failures alongside successful runs. Optimize the measured bottlenecks and rerun the same fixtures.
- Parity is complete when each catalog entry is demonstrated in the original app or has an explicit user decision on how the behavior should map. Deployment and customer enablement remain separate decisions. Preserve a rollback point until the final regression pass.

## Source entry points

The collaborator checkout contains `docs/AGENT_TEST_SHEET.md`, `Sources/BibblesApp/Intelligence/Backend.swift`, `LocalBackend.swift`, `Routing/HybridRouter.swift`, `Agents/ScreenAgent.swift`, `ScreenAgentSession.swift`, `FilesAgent.swift`, `FilesAgentSession.swift`, and `Overlay/AgentRobotController.swift` under the corresponding source directories.

The original project’s starting points are [the upgrade roadmap](AGENT_UPGRADE.md), `Sources/BibblesApp/Intelligence/DesktopAgent.swift`, `Interaction/ScreenTaskGuide.swift`, `Overlay/TaskHistoryPanelController.swift`, `Configuration/CredentialScope.swift`, and `scripts/update-screen-agent-preview.sh`.

## Implementation and verification ledger

The integration preview uses its own developer bundle, `com.bibbles.desktop.agentic.dev`. The reference and original preview retain their separate paths. Build the integration preview with `scripts/update-agentic-dev-preview.sh`.

| Reference workflow | Integrated path | Runtime evidence still needed |
| --- | --- | --- |
| Direct provider Local mode | Provider credentials, models, chat and streaming, vision, search with citations, STT, speech, cached usage and cost log | Run authenticated and signed-out flows with test keys, capture destination hosts, compare synthesis and transcription behavior, and check the measured costs. |
| AI routing and quick actions | Hybrid routing with Files and Screen routes gated by Local mode and their toggles, configurable direct routers, scoped deep effort | Compare the multilingual corpus on the same models, including typed input, voice and disabled-agent fallbacks. |
| Files Agent | Scan, preview, scoped execution, collision handling, Trash, Stop, Undo and history | Use a seeded disposable home folder to verify permissions, exact filesystem changes, cancellation and Undo in both apps. |
| Screen Agent batched and Live modes | Window binding, numbered targets, fresh captures, confirmation, readback and stop conditions | Toggle both modes on each build and exercise the same fixture pages and app windows. |
| My Details and native controls | Keychain profile, optional Contacts import, local field matching, menus, toggles and workspace actions | Test with a disposable contact and form, including denied access, secure fields and undo. |
| Mouse, keyboard and instrument playback | Exact-window checks on pointer dispatch, simple and timed actions, drag and scroll | Run with local Chrome fixtures, clipped and partially obscured controls, multiple displays and human takeover. |
| Export and cross-app tasks | File lookup and open, save/export, attachments, cross-app context, Mail drafts and side-effect confirmation | Use dummy files and a controlled compose fixture to check destination restrictions and prevent an actual send. |
| Agent task controls | Agent card, compact robot button with click-through during actions, typed and voice entry, notch Stop, task history and Files Undo | Verify native keyboard focus, Stop during execution, opening old results and original Chat and Screen Guide behavior. |
| Remembered plans | Account-bound identifiers, validated reusable steps and a generated display summary | Verify reuse and invalidation through relaunch with two test accounts. Named export destinations are replanned to keep filenames out of the cache. |

The installed collaborator binary reported 110 of 117 checks passing in its offline self-test. The seven failed checks concern router timing, keyword expectations and prompt-example leakage. That run exercises deterministic routing and temporary-folder operations. Native UI actions, paid provider results and performance need separate evidence.

### Latest checks

- Developer configuration: 586 Swift tests passed and 3 were skipped. The provider fixtures verified that the legacy chat and vision entry points use the direct backend in Local mode, and the file fixtures verified that a planned path under an out-of-scope symlink is rejected.
- Original configuration: 463 Swift tests passed and 3 were skipped. All 19 Worker tests passed locally.
- The signed integration preview passed 117 of 117 offline checks on its initial build. Its separate development signing requirement was verified across a rebuild. The preview preferences now match the reference’s Local, Files, and Screen toggles.
- The signed integration build returned `accessibilityDenied` from the migrated Chrome test and `screenRecordingDenied` from Screen Guide. Run `--migrated-chrome-self-test` after granting Accessibility to test Next, verified entry, and Undo in the migrated engine on its disposable practice page. The read-only capture check remains `--screen-guide-chrome-self-test`.
