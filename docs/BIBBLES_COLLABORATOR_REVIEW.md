# Collaborator integration into Bibbles Realtime

The reference checkout is the collaborator’s `claude/dreamy-cannon-8db8ls` at `e6083fd7d2c783ad18b8c77fac671a105e1e2791`. Compare it against the previous collaborator snapshot `2492034e789ec92333e703314bee07c440999e0d` and the actual Bibbles working tree, including its uncommitted Realtime work. The reference contains 217 tracked paths. The branch delta spans 32 commits and 29 changed paths. The [path inventory](BIBBLES_COLLABORATOR_INVENTORY.tsv) covers the entire reference and the four paths it removed.

## What came over

| Capability | Integrated behavior |
| --- | --- |
| Apps & Windows | Typed and voice routing, checked application targets, previews, opening and showing, graceful quit, hiding, minimizing, window layout, Stop and Undo. Settings expose the agent and the preview preference. Quitting always waits for approval. |
| Notch Island | Screen tasks show their checklist, progress, approval questions, Stop, results, saved files and Undo at the notch. The optional compact robot still opens the entry card for Go live, Teach and typed tasks. Files and Apps & Windows have their own task cards. |
| Browser grounding | An opt-in reader for Safari and supported Chromium browsers adds visible text and controls. It falls back to Accessibility and the selected window image. Calendar days, matching location suggestions, direct search links and sorting instructions are available to the planner. |
| Screen planner | Parallel window capture and Accessibility work, a guide grid, full-quality JPEG and high image detail. Routine looks request less model reasoning. The parser handles common JSON mistakes and raw line breaks. When a step is skipped, downstream actions wait for replanning. Slow launches get extra time to yield the expected app. Waits do not count toward the action limit. |
| Tables and Notes | Write styled Excel or Numbers tables, with a CSV fallback, and create Apple Notes directly from prepared text or a verified copy from the target app. The CSV fallback chooses a free filename. |
| Off-screen tools | Web research, scoped file listing and reads, writing new files, folders, copy/move, rename, image conversion and local arithmetic. The file text preview identifies when it will be sent to the planner. File paths are checked before dispatch and against symlinks. Undo checks item identity before changing a file or empty folder. |
| Models and costs | Kimi K3 is an additional Screen Agent option. Existing model selections, including Qwen, still work. Anthropic prompt caching, lower reasoning effort for routine planning and OpenRouter-reported costs are wired into the planner. |

## Choices made in the integration

- Kept the continuous WebRTC and OpenRouter Live pipeline, on-device partial speech, local highlighting and early scroll, and its interrupt controls. The collaborator's sampled planner and checklist also work with Bibbles’ existing one-action-per-look Screen Agent setting.
- Kept selected-window capture and dispatch validation. Applied the collaborator’s grid to the selected window. The collaborator’s full-display capture, arbitrary frontmost-app fallback following a launch, and temporary click-through for any overlay would widen that scope. The existing cursor handles red pointer feedback and user-pointer restoration.
- Kept start previews on by default. A setting allows automatic start for eligible Screen and Apps tasks. File content sharing, modifications and sensitive actions still use review or confirmation. The Files Agent always previews.
- Kept the selected account’s task history and plan memory, the current authentication and build scripts, and the existing Files Agent. The older collaborator device-fingerprint helper, standalone OAuth wrapper, and draft pricing art are outside the latest feature delta. The code retains developer-only gating.
- The collaborator reverted per-look Apple OCR on its own branch. The integration preserves the destination’s existing OCR features and visible Accessibility text for exact canvas targeting.

## Checks

The test suite covers the Apps parser, validation, window geometry and routing, Screen parsing and action sequencing, calculator, structured tables and Notes, browser control mapping, and Realtime transport. Native Apple Events, physical window moves and microphone behavior require the relevant macOS permissions and an interactive test. The OpenRouter smoke test uses generated speech and an artificial window image.

The signed integration preview passed the 648 runnable Swift regression tests. Three Docker fixtures were skipped. The opt-in OpenRouter test ran separately against the signed app's bundled helper and passed. It reached first video in 4.10 seconds, transcribed the generated audio, and located the generated Share target. All three offline helper retry tests passed. The native Chrome form check reached the macOS Accessibility preflight and returned `accessibilityDenied`. The physical UI workflow remains unverified.
