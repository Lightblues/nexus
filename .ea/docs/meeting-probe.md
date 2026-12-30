# Local meeting recording (nexus-022, nexus-023)

On macOS 15+, choose **Record…** in Recordings or the status menu, or **Record audio…** in the palette. Pick a meeting app or **Microphone only**, then **Test 60s** or **Record** for manual stop. Right-click **Stop Recording** to finish either mode. The icon turns red during capture. Hover for source and elapsed seconds. **Reveal Files** opens the result. No floating recording panel.
Use **Open Recordings** in the palette (search 录音 or 会议) to review or stop capture. Denied microphone access and reported screen capture denials show an **Open Settings** shortcut in Recordings. Returning to the app refreshes access. Retry explicitly after granting permission.

## Source selection and verification

- Choose **企业微信会议 · WeCom Meetings** for the separate WeCom conference process. On the development Mac the active output belonged to com.tencent.wwmapp, distinct from two com.tencent.WeWorkMac host processes. For a direct call the host may be relevant instead. Verify each app version.
- Up to five recently captured running apps appear first by bundle ID, then Tencent Meeting, WeCom, WeChat and Feishu. Other regular apps are selectable. The number is a process ID. The ScreenCaptureKit match requires both PID and bundle ID. Missing or ambiguous matches fail closed. An app can play other sounds or delegate audio to a helper. No automatic expansion to all system audio.
- Use headphones, non-sensitive material and participant consent. The selected mic records even while muted in the call. Allow microphone and Screen & System Audio Recording access when prompted. If denied, **Open Settings** leads to the corresponding privacy pane. Relaunch if requested. [Upgrade and permission notes](architecture.md#permissions-and-updates). No screen frame consumer or remote upload.
- Test with distinct spoken markers on each side and unrelated third-app playback. Listen to mic and remote separately, then review.m4a. Check isolation with the app minimized. Files can contain silence. The report records source format, PTS seconds and jumps above 10 ms. Verify actual playback per app before relying on it.

## Storage and lifecycle

AppDelegate owns ProbeController. Only the local menu starts recording. No CommandRegistry or URL entry. One SCStream uses the first display and selected application. A serial queue supplies microphone and app audio to separate AAC mono 48 kHz AVAssetWriter instances.

Under ~/Library/Application Support/site.easonsi.nexus/Recordings/Meeting-<UUID>/ the session directory is owner-only. The manual mode rolls each track at the first buffer after 30 seconds. The short test normally produces one file per track. Completed parts are renamed from .partial, and manifest.json is atomically rewritten. Use the manifest timestamps for ordering. AVMutableComposition assembles review.m4a at half gain per track, preserving initial offsets. report.txt includes per-part diagnostics. Keep originals if export fails. Delete the whole folder in Finder to remove the session.

Capture requests stop on source exit, disconnected mic, lock, sleep, session switch, quit, stream or writer error, sustained missing buffers or low space. Long recordings need extra space for the final mix. After a crash finalized segments remain playable. A manifest still marked recording can indicate interruption. See the manual recovery path below. Recordings and transcripts stay outside sync.

Synthetic tests cover source identity, mono and stereo conversion, rollover and delayed-track mixing. The initial Tencent field report showed two continuous timelines around 62 seconds with a roughly 210 ms start offset. This only verifies delivery of buffers. See the [remaining acceptance checks](../log/2026-12-25-recorder.md).

## Local transcripts (nexus-024)

On a configured Mac the recording dialog defaults to **Transcribe locally after recording** for both modes. Clear the checkbox to save only audio. After finalization, capture returns to idle and a serial utility queue launches the bundled nexus_transcribe.py with isolated Python. Right-click the status icon for progress, **Open Last Transcript** or manual transcription of the most recent meeting. Replacing an existing transcript requires confirmation. The queue is in memory. Keep Nexus open until it finishes. Quitting during finalization or with queued work can require a manual retry.

The legacy local prototype uses ~/Library/Application Support/site.easonsi.nexus/ASR-eval/ with .venv/bin/python (3.12, mlx-audio 0.6.13, silero-vad 6.3, onnxruntime 1.32.0), Qwen3-ASR-1.7B-4bit/model.safetensors plus its tokenizer and config, and /opt/homebrew/bin/ffmpeg. The app bundles the script only. Missing runtime paths disable automatic transcription without blocking capture. The model runs offline with a Chinese language hint. No project hints are injected because a short utterance reproduced an entire prompt during evaluation.

Reads finished or partial v1 manifests, orders the two sources independently, trims AAC padding, and processes bounded windows. Zero samples skip inference. Silero VAD selects speech. Short adjacent regions are grouped and Qwen transcribes them. The worker flags excessive or repeated output and writes transcript.json (seconds from earliest part, source and text) and transcript.md atomically per file, in the same local session directory. The timestamps are approximate speech boundaries. A track is not a speaker. Muting or a quiet meeting can legitimately yield a silent application track. Only a known audible remote marker can test isolation. Confirm low-volume speech against the recording before relying on it.

Run scripts/test_nexus_transcribe.py with the configured Python interpreter. For a full check use two known speech fixtures at different manifest offsets, then listen to a consented call with distinct markers on each side. Summary generation is on demand only. No automatic uploads.

## Library and live levels (nexus-026)

Choose Recordings from the status menu or sidebar. The library lists finished and partial v1 sessions by start time, including local imports. Legacy probe folders lack a manifest. Search matches titles and local transcript segments. Rename changes title.txt only. Moving a session to Trash requires confirmation and moves its local transcript and audio together. Keep copies of any manual edits before retranscribing.

Play review.m4a, scrub the slider or select a transcript line to seek to its approximate start. Follow scrolls to the active segment. Markdown opens the generated file. Transcription requires the configured local runtime. The queue is shared with capture.

During capture the library and status menu display each track's PCM peak on a -60 to 0 dBFS scale. Silent indicates a low peak. Quiet means eight seconds below the display floor. No buffers means callbacks with supported PCM have not arrived for two seconds. The existing capture health check still handles sustained missing callbacks. No floating panel appears.

Import selects a local audio or movie file readable by AVFoundation. Export cloud recordings using the provider's download controls first. Nexus saves a private M4A copy of the first audio stream, preserves the source, and labels it File. The date is the import date. Video frames and additional streams are excluded. The worker decodes imports up to 24 hours in 120-second windows. Words spanning boundaries can be split. No external account, cloud upload, speaker attribution or external recorder integration is involved.

## Optional live output (nexus-027)

Select **Send mic + app to BlackHole 2ch** per recording. Requires the BlackHole 2ch driver at 48 kHz and a separate default mic. Keep the conference on a physical microphone to avoid feedback. Any app listening to BlackHole can receive both sources, including your mic while muted in the meeting. Get permission for third-party processing first.

In WeType settings select 语音输入 → 麦克风 → BlackHole 2ch, dismiss the device preview, then start a fresh AI recorder session. Verify live text. Stop the recorder independently and restore the preferred WeType mic after use. This also affects ordinary dictation. Manual forwarding leaves system devices and WeType controls alone.

The Core Audio callback targets only BlackHole2ch_UID. Both inputs are downmixed to mono, resampled to 48 kHz and summed at half gain into both channels. Each queue holds at most 250 ms. Underflow produces silence. This is a low-latency monitor without timestamp alignment. Output failure disables forwarding and warns without stopping local capture. No automatic reconnect.

### WeType input indicator (nexus-028)

With forwarding enabled, right-click the status icon or open Recordings. The meter strip and status tooltip show the current WeType input check. Once per second Nexus queries Core Audio for active input devices of the WeType process. Idle means no active WeType input was detected. A different device means the current session may still use the physical mic even if settings show BlackHole. Dismiss the device picker and restart the AI recorder, then verify live text. Device activity can include preview or dictation. It cannot prove transcription or summary delivery.

Keep the macOS default input and the meeting client's microphone on physical devices. WeType can override its own input independently. This check does not change preferences, start another app, or inspect transcript contents.

### WeType automation (nexus-029)

On macOS 15+, grant Accessibility to the signed Nexus app and leave the Chinese WeType 3.x 录音笔 window open and idle. Close its microphone picker. Keep system and call inputs on physical devices. Choose **Auto start/stop WeType via BlackHole** in Record Meeting. This option includes forwarding even if the manual output checkbox is off. It is off for each new session. Obtain consent for WeType processing before enabling. Do not use dictation or change recording sessions during the call.

Nexus starts local capture first. It uses Accessibility to open WeType Settings, remember the previous microphone, select BlackHole 2ch, dismiss preview, close settings and press 开始录音. Check live text because startup can miss the first seconds. The input indicator observes Core Audio activity only. If setup fails, local recording continues. Check WeType and stop it manually if prompted. Nexus does not modify the default system input.

On normal stop Nexus checks the recording row and stop control, refuses an observed interruption or changed session, then presses 结束录音 and restores the previous microphone if still on BlackHole. UI identity is best effort. Lock, crash, detached devices, UI changes and rapidly replacing one session with another can defeat these checks. Verify the mic after interruptions. No automatic sharing or scraping of summary contents. The summary view uses about:blank. Share links contain bearer tokens and should be treated as private.

The WeType settings panel may expose an extra accessibility group and keep its input preview active after selection. Nexus closes and reopens settings to verify a changed microphone. A detected switch to a different input or a failed virtual output triggers an attempt to end the owned WeType session while local recording continues. Polling is not instantaneous. A short interval of ambient audio can still be recorded, and a missing or changed UI may require manual intervention.

On-device tests observed WeType switching from BlackHole to the built-in microphone about five seconds after starting with silent input. The cause is unconfirmed. Start/stop automation remains experimental. Always verify the final recorder state. A local stop does not prove a remote stop.

## Local review (nexus-032)

Search scans local transcript JSON in a background task after typing pauses. A title match opens the full session. A text-only match filters the transcript. No persistent full-text index. Scrub, select a passage or change playback speed (0.75–2×). A timestamp refers to the mixed audio, and a source identifies an audio track, not an individual participant.

Overview samples up to five verbatim excerpts. Split the ordered segments into equal-count groups and pick one per group using length and Chinese or English decision and follow-up cues. This is a deterministic navigation aid. It does not reason about speakers, owners, agreement or deadlines. Transcript shows ASR output. Highlights stores chosen snapshots in chronological order. Retranscription does not rewrite them. Use Edit notes & link to save notes or an existing HTTPS WeType recorder share URL. Review data lives in the session's review.json with owner-only file permissions, without separate encryption. Links are not fetched on save. Open them deliberately. Copy writes the chosen excerpt or visible list to the system clipboard as Markdown with meeting title, date, track and timestamp. Notes and the reference field are excluded. Clipboard managers and Universal Clipboard may retain copied text.

A recording manifest predating app launch with sealed, locally present regular audio segments can appear as Interrupted. Recover saved audio rebuilds playback and marks the result partial. It preserves source files and retains any previous playback file. It cannot recover unfinished buffers, missing parts or an unsealed final segment. A pending ASR marker survives interruption or failure for a manual retry. It is removed on success. No background resubmission or automatic external processing occurs.

## Local AI setup and drafts (nexus-033)

Open Recordings → Local AI even with an empty library. Each installer needs Apple Silicon, internet access for packages and model files, and either uv or Homebrew. ASR also requires /opt/homebrew/bin/ffmpeg (installed with Homebrew if missing). Allow several GB beyond the model sizes for Python 3.12 and packages. Confirm each install separately. The bundled meeting-setup.sh fetches pinned MLX community snapshots over HTTPS, verifies weight SHA-256 and loads each model offline before creating its ready marker. Package versions are specified for the direct inference dependencies, not a full lockfile.

- ASR uses Speech/ under this app's Application Support directory. Existing ASR-eval users keep their previous runtime until an installation succeeds. Lab never replaces the primary runtime.
- Summaries use AI/ with mlx-lm and Qwen3-4B-Instruct-2507-4bit. Installation is per app and per Mac. No model weights ship in the app.
- For terminal diagnostics from the repository root, use the same installer with the correct app root. Example for Lab:
  ```bash
  root="$HOME/Library/Application Support/site.easonsi.nexus.lab"
  bash scripts/meeting-setup.sh asr "$root/Speech"
  bash scripts/meeting-setup.sh summary "$root/AI"
  ```

After transcription choose Overview → Summarize locally. A worker reads only transcript segments and local model files. It groups up to 100 segments or 6,000 characters per chunk. The output is a chronological list of Chinese draft claims grouped by input chunk, with one segment reference each. No global reconciliation, inferred participant identity, automatic task creation or upload. Invalid references or malformed JSON trigger one retry per chunk. An invalid result leaves any existing draft in place. Summary JSON is atomically replaced and bound to the transcript's SHA-256. A changed transcript hides the draft. Click a timestamp to seek, or hover to see the original words. Valid references establish provenance only. Check the meaning, names, dates and commitments against the audio.

Tests: run `./scripts/ci-checks.sh unit` and, from scripts/, run `python -m unittest test_meeting_summary test_nexus_transcribe` in the speech environment.

## Voice notes and recap imports

The setup panel excludes BlackHole 2ch from input choices to prevent feedback. Selecting another input does not modify system defaults. Meeting forwarding needs the 48 kHz virtual output. Microphone only uses AVCaptureSession and the mic sample queue without ScreenCaptureKit, forwarding or WeType automation. Voice manifests require only the mic track for health, completion and ASR.

**Import… → WeType summaries…** lists standalone imports under Application Support/Recaps. **Overview → WeType…** attaches snapshots to the selected recording instead. Only explicit import requests the share frame from r.qq.com over HTTPS without redirects or saved credentials. This undocumented endpoint may change. A detached parser rebuilds static formatted HTML with a restrictive content policy and Markdown text under a private per-import directory. The share URL is not part of these snapshots. Saving a review link remains separate. Open HTML in the default browser or reveal Markdown in Finder. Snapshots contain sensitive text. No audio or verbatim transcript is imported.

## WeCom smart minutes

Use Recordings → Import → WeCom smart minutes. Paste a three-line Chinese share message or an exact smart minutes URL. A bare link carries no date. For dated messages, interpret the date in Asia/Shanghai and suggest a recording only when exactly one non-interrupted WeCom or Tencent Meeting recording started within 15 minutes either way. A suggestion is not proof of identity. Confirm, override or save standalone. No background clipboard reads or network requests.

The client-only link can be copied into WeChat or WeCom. Paste optional text for offline review. Saved entries live in the private SmartMinutes directory keyed by the decimal code as a string. Saved entries can be re-opened and relinked from the same menu. Linked entries appear in Overview. Trashing audio does not delete the independent minutes. Lab and signed app libraries remain separate.
