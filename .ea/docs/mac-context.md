# Nexus on the Mac

Nexus captures the parts of a person's attention that individual applications cannot see. It helps the person review that evidence and take a small action where the work is happening. Activity is a signal, not proof of attention. Preserve explicit intent (a focus timer), observation (a foreground window) and interpretation (a meeting summary) separately.

## Feature test

1. Does direct access to a Mac event, permissioned device or cross-app interaction make the task better?
2. Can the person verify the source and decide what leaves this Mac?
3. Can Nexus finish the action in a short interaction? For longer reasoning or execution, let the user take the relevant context to their existing tool.

Keep Pomodoro for intent, Tracker for observed activity and Recordings for spoken context. Maintain the uploader as a small native convenience. Defer investment in hosted storage, a general chat window, background planning and autonomous tool execution. Swift keeps the menu bar lifecycle, ScreenCaptureKit, Core Audio and Accessibility in one permissioned process. Electron could host a timer and call native bridges. The decision reflects the existing stack and integration cost.

## Context flow

```mermaid
flowchart LR
  F[Focus timer] --> D[Local activity data]
  W[Foreground app] --> D
  M[Meeting or import] --> R[Local recording and timestamps]
  R --> V[Review, listen and select]
  V --> C[Copy selected Markdown]
  C --> H[User chooses destination]
  D --> S[Existing activity sync and day summaries]
  X[Future explicit selection or screenshot] -.-> V
```

intake owns the information inbox. vibeu owns its shared life workflows. baton owns orchestration and daily review. Claude and Codex handle open-ended tasks. A meeting heard while a browser is foregrounded is one interval with multiple signals. Never add those durations as independent attention totals. Cross-Mac merging should retain device, timezone, source and interval.

Future entry points to evaluate separately: invoke the palette on selected text, explicitly paste one clipboard item, or select a screenshot region for local OCR. Preview the exact excerpt, origin and destination before handing off. No background clipboard history, periodic screenshots, or automatic routing of work content. Consider a [Youtu-Tip](https://github.com/TencentCloudADP/youtu-tip) style invocation only after validating a concrete shortcut.

## Meeting interaction target

- Before: select the playing app, confirm microphone and consent, test both meters. Keep local capture independent of external summarizers.
- During: menu bar status and one-click stop. No persistent floating assistant. A future hotkey may mark a timestamp.
- After: open the latest meeting from Recordings. Overview shows notes and local source excerpts. Transcript finds exact wording and plays from the matching segment. Highlights preserve selected original passages. Copy only the chosen evidence.
- Next: allow corrected transcript text without losing raw ASR. Generate a draft with decisions, actions and open questions. Each claim must cite a valid segment, and unassigned owners and dates must remain unknown. Compare against WeType using consented, identical source audio. Measure factual errors, missed commitments, timestamp usefulness, term recognition and time to correct. Keep links optional and private.
- Delivery gate: test a long bilingual meeting, a silent track, interrupted capture, a missing runtime, and a second Mac before treating setup and recovery as complete. Current behavior is in [meeting-probe.md](meeting-probe.md).
