# Nexus as a desktop agent

2026-12-25 · Design proposal · [Roadmap](../roadmap.md) · [First slice: recorder](2026-12-25-recorder.md)

Extend the [Mac assistant direction](2026-10-30-positioning.md) inside the existing app. Start with an explicit recording session. The long-term question is whether Nexus can answer "What did we decide when that throughput chart was on screen?" with a timestamp, the relevant slide and the words behind the answer. That requires reliable capture and provenance before it requires an agent.

## What to borrow

Research snapshot, not an interoperability test. The [current architecture](../docs/architecture.md) has a single native app process, a sync server and server readers. Desktop agent features below are prospective.

| Reference | Design lesson | Boundary |
|---|---|---|
| [OpenLess](https://github.com/Open-Less/openless) | Separate ASR from rewriting. Choose vocabulary and output style using the foreground app and project at invocation. | Short dictation can insert at a cursor. A long meeting should produce a reviewable document. |
| [Corder](https://github.com/halinskiy/Corder) and [Meet Transcriber](https://github.com/m-artinho/meet-transcriber) | Preserve mic and remote tracks for local transcription, attribution and Markdown export. | Multiple people can share the remote track. Review licenses before reusing code, especially Corder's GPL-3.0. |
| [Screenpipe](https://github.com/screenpipe/screenpipe) | Search time-aligned screen text and speech. Prefer accessible text, then OCR. | Start with selected sources during explicit sessions. Keep continuous desktop history out of scope. |
| [WeType AI Recorder](https://www.ithome.com/1/018/492.htm) | Keep the transcript alongside an edited, illustrated summary. | Mac 3.0.5 showed a floating panel. No verified switch to suppress it or public recording import contract. Its URL schemes and file transfer support prove neither. |
| [Loopback](https://rogueamoeba.com/support/knowledgebase/?showArticle=Loopback-ScreenRecording) | A mixed virtual input could test WeType's summarizer live. | Verify device acceptance and data handling first. Keep the meeting input on the physical mic to prevent feedback. Replay takes meeting time and loses track separation. No product dependency. |

## Proposed boundaries

~~~mermaid
flowchart TB
  U["SwiftUI menu, palette, library"] --> N["Swift native services and permission checks"]
  N --> C["Capture, tracker, Accessibility and Vision"]
  C --> F["Local session files and manifest"]
  U <--> B["Local bridge"]
  N <--> B
  B <-->|"stdio JSON-RPC"| T["On-demand TypeScript sidecar"]
  T --> W["Workflows and jobs"]
  T --> A["jig agent-pi and context tools"]
  A --> W
  W --> M["Local inference or explicitly enabled provider"]
  W --> R["Derived transcript, index and reports"]
  F --> W
  A --> R
  A -.-> P["Approved delegation to Paseo or baton"]
~~~

- **Swift owns the Mac.** Keep status, hotkeys, capture, OS permissions, source selection, device changes and authorization in the native process. Reuse the tracker as optional context. A project inferred from a window is a hint the user can correct.
- **Dispatch by intent.** Record and stop are direct actions. Transcribe, summarize and render form a retryable workflow keyed by session, input revision and model configuration. Cross-meeting questions need an agent with scoped retrieval. A model outage must never stop capture.
- **TypeScript owns orchestration when needed.** Reuse jig and provider tooling without putting audio callbacks or frame processing on the JS event loop. Swift launches a bundled Node child on demand, negotiates protocol version, correlates request IDs, progress and cancellation, then retires it when idle. Pass opaque session references and bounded results. No listening port. Test signing, package size, cold start, resident memory and crash recovery before adopting a second runtime.
- **Storage has one writer per artifact.** Swift publishes immutable completed media and the capture manifest. A worker owns derived outputs and a rebuildable local search index. Keep agent sessions separate from synced tracker data. Deletion cancels jobs and removes derivatives. Treat transcripts, OCR and rendered content as untrusted data with no tool authority.
- **External boundaries.** Nexus owns local context and actions. baton owns projects and task coordination. Paseo hosts delegated long runs. Show the exact excerpt and destination before export or issue creation. Existing sync, CLI, web readers and the deferred Mac relay gain no implicit access.

## Reuse and rollout

The jig checkout on devcloud_cpu (roadmap 0.2.3) exposes agent-pi SessionStore with memory and PostgreSQL adapters. Start with memory for a prototype, evaluate a local SQLite adapter for durable conversations. Check custom tools, model routing and bundled Node dependencies in a spike. Use agent-paseo for following remote runs, independently of dispatch. Keep AG-UI for chat events, separate from native RPC. Evaluate agent-chat, markdown, html and canvas in a restricted WKWebView only when rich reports justify it. Generated HTML gets no native bridge or external resource access.

1. [P0 recorder](2026-12-25-recorder.md) exercises native capture and recovery alone.
2. P1 compares local WhisperKit / whisper.cpp with a Chinese candidate such as SenseVoice or FunASR on authorized bilingual samples. Measure term errors, timestamp drift, wall time and memory. Keep timed originals, corrected text and summary separate. Render decisions, owners and open questions with links back to evidence. Test a fixed workflow before adopting an agent loop.
3. P2 adds questions over one session. P3 adds opt-in window keyframes on significant changes, deduplication, [Vision OCR](https://developer.apple.com/documentation/vision/recognizing-text-in-images), and optional visual interpretation for charts. Align to the same session clock. A shared slide may have no accessible text.
4. P4 searches across selected sessions using local full-text search first. P5 delegates reviewed actions. Dictation can reuse ASR and rewriting later with independent focus and insertion safeguards.

Open decisions include the sidecar packaging budget, approved model destinations, retention defaults for derivatives and whether rich UI warrants WebView. Revisit after measuring the preceding slice.
