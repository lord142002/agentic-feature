# Bibbles Developer Agent — Notch-first interaction design

Design proposal · 2 December 2026. Applies the [product requirements](DEVELOPER_AGENT_RESEARCH_AND_PRODUCT_PLAN_2026-12-01.md) to a notch-first interface. See the [engineering guide](FLAGSHIP_DEVELOPER_AGENT_BUILD_GUIDE.md) and [research](DEVELOPER_AGENT_RESEARCH_REFERENCES.md) for execution and verification requirements.

## One interaction in three sizes

- **At the notch.** The resting mark and small activity cue frame the physical cutout. While working, use a short status in the available wing or small drop beneath it. Preserve menu bar targets and the existing Space and full-screen visibility rules. On a display without a notch, use the existing top-center fallback.
- **Below the notch.** Deliberate invocation expands a compact panel for the request, a necessary decision or a result. One primary action per state. A single request can start a whole task. Use an optional selected project or create a new one. Show scope only when needed. A free-text request, microphone and submit control share the existing Ask Bibbles composer.
- **Room to work.** “Open preview,” “See what changed” and “Read plan” open focused surfaces on demand. The preview is a normal resizable window showing the user's application. Task controls stay at the notch. Keep one selected project and one task across surfaces. Code, diff, diagnostics, research sources and runtime output are available through relevant links. Each opens the needed item directly.

## Journey and controls

| State | What people see | What they can do |
|---|---|---|
| Ready | Small Bibbles mark. Expanded prompt reads “What would you like to make or fix?” | Ask by voice or text. Open an existing project or start a new one. |
| Clarify | One question with the choices that affect the outcome. For larger work, expandable short plan with sources. | Answer, adjust the plan, or stop. |
| Build or fix | One meaningful status, such as “Checking that projects save,” and access to the running preview when ready. | Open preview, pause or stop. |
| Refine | “Ask about this” on a selected preview element. The companion highlights the target outside the controls. | Describe the change. The agent resolves the selection against fresh evidence and keeps recent task context. |
| Checked | A plain-language result and actual outcomes, such as “Projects save after reload.” If a check is missing, show that separately. | Open preview, inspect changes or evidence, undo this task’s changes where safe. |
| Private step | A neutral panel “Your turn” with “Screen access paused.” Protected surfaces stay concealed. | Complete the step personally. Resume from the panel or say “Done” through deliberate invocation. Recheck context before dispatch. |
| Blocked | Plain-language explanation and preserved progress. Examples include a preview that could not start, a changed file or a reached spending limit. | Try again when appropriate, review changes, or leave the task paused. |

Collapse is a separate control from Stop. Escape stops the active task and dismisses the panel per the product requirements. Background work has a visible notch state while present under the existing visibility policy. Closing the preview keeps its task relationship and follows the explicit unsaved-work policy.

## Materials and motion

Use the existing silver folded Bibbles mark, small white companion, system typography and restrained blue/periwinkle accent. Use regular Liquid Glass on the compact control layer where available. Keep the task body readable with standard material and preserve solid preview content. Status includes an icon and text. Use amber for private action or attention, green only for verified evidence. Honor Reduce Transparency, Increase Contrast and Reduce Motion. Keep the panel keyboard navigable and announce only meaningful state changes for VoiceOver. A short expansion preserves the relationship with the physical notch. Under Reduce Motion, use a direct reveal. [Apple HIG materials](https://developer.apple.com/design/human-interface-guidelines/materials)

Local status must appear before model and runtime responses. Scope selection, preview launch and disclosure controls should feel immediate. Reuse the baseline performance targets and verify fit on physical Macs, including external displays, menu bar pressure, Spaces and full-screen transitions.

## Mockup sequence

Use “Fieldnote,” a fictional project tracker, across the set. Show the request surface, a preview with a targeted visual refinement, and the compact completion and private handoff states. The preview and check labels illustrate intended product behavior.
