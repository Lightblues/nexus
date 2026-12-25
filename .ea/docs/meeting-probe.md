# Tencent Meeting audio test (nexus-022)

This is the [P0a feasibility test](../log/2026-12-25-recorder.md), limited to 60 seconds. App isolation has yet to be verified on a call. Use non-sensitive test material only.

## Run the check

1. On macOS 15 or later, join a consented Tencent Meeting test call wearing headphones. Select the intended default input in System Settings. The mic records independently even while muted in Tencent.
2. Right-click the Nexus menu bar icon and choose **Test Tencent Meeting Audio…**. Verify the mic name, then choose **Start Test**. Allow microphone and Screen & System Audio Recording access if prompted. If macOS requires a relaunch, reopen Nexus and retry. The icon turns red during capture.
3. Speak a local marker, have the remote side speak a distinct marker, then play an unrelated sound from a third app. Repeat with Tencent minimized. Right-click **Stop Audio Test** or wait for automatic stop.
4. Choose **Reveal Files**. Listen to mic.m4a and remote.m4a separately. Expect local speech on mic, remote speech on remote and no unrelated playback on remote. A saved file can contain silence. Check report.txt for missing callbacks, first and end presentation timestamps in seconds and jumps over 10 ms. Compare both tracks with the markers before drawing conclusions about alignment.
5. Record OS, Tencent version, headset, CPU and memory observations, any gaps and pass/fail in the issue. Repeat on macOS 15 and the target Mac. Do not attach recordings. Delete the test folder in Finder when done.

## Implementation and limits

AppDelegate owns ProbeController. The action is a local menu selector outside CommandRegistry, with no nexus:// command. The controller asks for confirmation before requesting permission. MeetingProbe requires one exact com.tencent.meeting application match and attaches only audio and microphone outputs to one ScreenCaptureKit stream on the first display. There is no system-wide retry, helper selection, screen frame consumer or sync. ScreenCaptureKit can still require screen recording consent.

A serial sample queue feeds independent AVAssetWriter AAC mono 48 kHz files. Each writer starts at its own first timestamp. The report preserves source timestamps, with no inferred common zero. The probe requests stop on writer failure, stream error, lock, sleep, session switch or quit. A normal quit defers termination for finalization. No crash recovery, mix or retention service exists yet.

Files live in ~/Library/Application Support/site.easonsi.nexus/Recordings/Probe-<UUID>/ with owner-only directory access. Failed starts can leave empty folders. Unit tests use synthetic PCM, require no capture permissions and do not establish live isolation.
