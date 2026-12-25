# Local meeting recording (nexus-022, nexus-023)

On macOS 15+, right-click the Nexus status icon and choose **Record Meeting…**. Pick a running app, then **Test 60s** or **Record** for manual stop. Right-click **Stop Recording** to finish either mode. The icon turns red during capture. Hover for source and elapsed seconds. **Reveal Files** opens the result. No floating recording panel.

## Source selection and verification

- Choose **企业微信会议 · WeCom Meetings** for the separate WeCom conference process. On the development Mac the active output belonged to com.tencent.wwmapp, distinct from two com.tencent.WeWorkMac host processes. For a direct call the host may be relevant instead. Verify each app version.
- Tencent Meeting, WeCom, WeChat and Feishu appear with preferred sources first. Other regular apps are selectable. The number is a process ID. The ScreenCaptureKit match requires both PID and bundle ID. Missing or ambiguous matches fail closed. An app can play other sounds or delegate audio to a helper. No automatic expansion to all system audio.
- Use headphones, non-sensitive material and participant consent. The default mic records even while muted in the call. Allow microphone and Screen & System Audio Recording access when prompted. If denied, **Open Settings** leads to the corresponding privacy pane. Relaunch if requested. [Upgrade and permission notes](architecture.md#permissions-and-updates). No screen frame consumer or remote upload.
- Test with distinct spoken markers on each side and unrelated third-app playback. Listen to mic and remote separately, then review.m4a. Check isolation with the app minimized. Files can contain silence. The report records source format, PTS seconds and jumps above 10 ms. Verify actual playback per app before relying on it.

## Storage and lifecycle

AppDelegate owns ProbeController. Only the local menu starts recording. No CommandRegistry or URL entry. One SCStream uses the first display and selected application. A serial queue supplies microphone and app audio to separate AAC mono 48 kHz AVAssetWriter instances.

Under ~/Library/Application Support/site.easonsi.nexus/Recordings/Meeting-<UUID>/ the session directory is owner-only. The manual mode rolls each track at the first buffer after 30 seconds. The short test normally produces one file per track. Completed parts are renamed from .partial, and manifest.json is atomically rewritten. Use the manifest timestamps for ordering. AVMutableComposition assembles review.m4a at half gain per track, preserving initial offsets. report.txt includes per-part diagnostics. Keep originals if export fails. Delete the whole folder in Finder to remove the session.

Capture requests stop on source exit, disconnected mic, lock, sleep, session switch, quit, stream or writer error, sustained missing buffers or low space. Long recordings need extra space for the final mix. After a crash finalized segments remain playable. A manifest still marked recording can indicate interruption. Automatic recovery and mix retry are pending. Recordings and transcripts stay outside sync.

Synthetic tests cover source identity, mono and stereo conversion, rollover and delayed-track mixing. The initial Tencent field report showed two continuous timelines around 62 seconds with a roughly 210 ms start offset. This only verifies delivery of buffers. See the [remaining acceptance checks](../log/2026-12-25-recorder.md).

## Local transcripts (nexus-024)

On a configured Mac the recording dialog defaults to **Transcribe locally after recording** for both modes. Clear the checkbox to save only audio. After finalization, capture returns to idle and a serial utility queue launches the bundled nexus_transcribe.py with isolated Python. Right-click the status icon for progress, **Open Last Transcript** or manual transcription of the most recent meeting. Replacing an existing transcript requires confirmation. The queue is in memory. Keep Nexus open until it finishes. Quitting during finalization or with queued work can require a manual retry.

The local prototype uses ~/Library/Application Support/site.easonsi.nexus/ASR-eval/ with .venv/bin/python (3.12, mlx-audio 0.6.13, silero-vad 6.3, onnxruntime 1.32.0), Qwen3-ASR-1.7B-4bit/model.safetensors plus its tokenizer and config, and /opt/homebrew/bin/ffmpeg. The app bundles the script only. Missing runtime paths disable automatic transcription without blocking capture. The model runs offline with a Chinese language hint. No project hints are injected because a short utterance reproduced an entire prompt during evaluation.

Reads finished or partial v1 manifests, orders the two sources independently, trims AAC padding, and processes bounded windows. Zero samples skip inference. Silero VAD selects speech. Short adjacent regions are grouped and Qwen transcribes them. The worker flags excessive or repeated output and writes transcript.json (seconds from earliest part, source and text) and transcript.md atomically per file, in the same local session directory. The timestamps are approximate speech boundaries. A track is not a speaker. Muting or a quiet meeting can legitimately yield a silent application track. Only a known audible remote marker can test isolation. Confirm low-volume speech against the recording before relying on it.

Run scripts/test_nexus_transcribe.py with the configured Python interpreter. For a full check use two known speech fixtures at different manifest offsets, then listen to a consented call with distinct markers on each side. No automatic summarization or uploads.
