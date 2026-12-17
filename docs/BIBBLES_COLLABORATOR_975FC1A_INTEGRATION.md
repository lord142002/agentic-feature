# Collaborator integration at 975fc1a

The [collaborator branch](https://github.com/lord142002/agentic-feature/tree/claude/dreamy-cannon-8db8ls) was cloned at `975fc1a001e39d4b66a6c09e30a6077ff0ba4f85`. Its 46 new commits change 44 paths from the previously reviewed `e6083fd7d2c783ad18b8c77fac671a105e1e2791` snapshot. The [file inventory](BIBBLES_COLLABORATOR_975FC1A_INVENTORY.tsv) records all 238 tracked upstream paths against the local working tree.

| Area | Integrated behavior |
| --- | --- |
| Unified chat | The existing chat composer routes eligible requests to assistant answers or agents. Jev is the default router in Local mode, with explicit saved selections honored. Follow-up requests can resolve to the previous agent task in the current conversation. |
| Agent planning | Jev task sizing and the medium-task planner setting apply to regular agent tasks. The Live planner still uses its Sonnet-first OpenRouter routes, bounded recovery, and scoped observation loop. |
| Connected Apps | Composio account linking, action discovery, file previews and uploads, and connected-app results. Accounts are scoped to the current Bibbles profile. Actions outside the read-only set require approval. Files are rechecked against the approved identity before upload. |
| Notch and history | Agent task entry, Apps and Files progress, action cards, table reopening, app logos, and task filters. Existing Live, Teach, and review controls remain accessible from the notch entry. |
| Screen actions | Browser Accessibility reading, named control reacquisition, scoped PNG export, keyboard-only app input, and human handoffs. The automatic microphone activation in the incoming branch has been adapted to explicit on-device code dictation outside Live. |
| Existing local coverage | Drawing and chart annotation implementations are untouched. Device identification, account OAuth, and the agent pointer retain their current local implementations. The Windows build specification and reference design assets accompany the code. |

The Swift suite passed all 730 runnable tests with four skipped. Coverage includes local routing, cards, planner requests, connected-app request construction, window validation, and WebRTC. The updated macOS preview passed strict signature verification.

The signed preview rendered a support and resistance annotation on the chart fixture. It also transferred the correct record from Chrome to TextEdit in 3.849 seconds with zero wrong actions. In an on-device Live test with speech playback, the first click landed at 1.562 seconds, the form was filled, and Stop ended the session. The second voice command was recognized and remained in planning at the fixture deadline. Cloud Live and a real Composio OAuth connection were outside these smoke tests. Connecting a third-party app requires a Composio project key and authorization in that app.
