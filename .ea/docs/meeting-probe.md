# Local meeting recording (nexus-022, nexus-023)

On macOS 15+, right-click the Nexus status icon and choose **Record Meeting…**. Pick a running app, then **Test 60s** or **Record** for manual stop. Right-click **Stop Recording** to finish either mode. The icon turns red during capture. Hover for source and elapsed seconds. **Reveal Files** opens the result. No floating recording panel.

## Source selection and verification

- Choose **企业微信会议 · WeCom Meetings** for the separate WeCom conference process. On the development Mac the active output belonged to com.tencent.wwmapp, distinct from two com.tencent.WeWorkMac host processes. For a direct call the host may be relevant instead. Verify each app version.
- Tencent Meeting, WeCom, WeChat and Feishu appear with preferred sources first. Other regular apps are selectable. The number is a process ID. The ScreenCaptureKit match requires both PID and bundle ID. Missing or ambiguous matches fail closed. An app can play other sounds or delegate audio to a helper. No automatic expansion to all system audio.
- Use headphones, non-sensitive material and participant consent. The default mic records even while muted in the call. Allow microphone and Screen & System Audio Recording access when prompted. Relaunch if requested. No screen frame consumer or remote upload.
- Test with distinct spoken markers on each side and unrelated third-app playback. Listen to mic and remote separately, then review.m4a. Check isolation with the app minimized. Files can contain silence. The report records source format, PTS seconds and jumps above 10 ms. Verify actual playback per app before relying on it.

## Storage and lifecycle

AppDelegate owns ProbeController. Only the local menu starts recording. No CommandRegistry or URL entry. One SCStream uses the first display and selected application. A serial queue supplies microphone and app audio to separate AAC mono 48 kHz AVAssetWriter instances.

Under ~/Library/Application Support/site.easonsi.nexus/Recordings/Meeting-<UUID>/ the session directory is owner-only. The manual mode rolls each track at the first buffer after 30 seconds. The short test normally produces one file per track. Completed parts are renamed from .partial, and manifest.json is atomically rewritten. Use the manifest timestamps for ordering. AVMutableComposition assembles review.m4a at half gain per track, preserving initial offsets. report.txt includes per-part diagnostics. Keep originals if export fails. Delete the whole folder in Finder to remove the session.

Capture requests stop on source exit, disconnected mic, lock, sleep, session switch, quit, stream or writer error, sustained missing buffers or low space. Long recordings need extra space for the final mix. After a crash finalized segments remain playable. A manifest still marked recording can indicate interruption. Automatic recovery and mix retry are pending. There is no transcription or sync.

Synthetic tests cover source identity, mono and stereo conversion, rollover and delayed-track mixing. The initial Tencent field report showed two continuous timelines around 62 seconds with a roughly 210 ms start offset. This only verifies delivery of buffers. See the [remaining acceptance checks](../log/2026-12-25-recorder.md).
