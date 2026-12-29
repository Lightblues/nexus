import AppKit
import AVFoundation
import ScreenCaptureKit

@MainActor
final class ProbeController: ObservableObject {
    static let shared = ProbeController()
    @Published private(set) var blockedPane: String?

    func refreshAccess() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .denied || mic == .restricted {
            blockedPane = "Privacy_Microphone"
        } else if blockedPane == "Privacy_Microphone" ||
                    (blockedPane == "Privacy_ScreenCapture" && CGPreflightScreenCaptureAccess()) {
            blockedPane = nil
        }
    }

    static func permissionName(_ pane: String) -> String {
        pane == "Privacy_Microphone" ? "Microphone" : "Screen & System Audio Recording"
    }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    private enum State { case idle, preparing, recording, stopping }
    @Published private var state = State.idle
    let transcription = LocalTranscription.shared
    var idle: Bool { state == .idle }
    private var stopAction: (() async -> Void)?
    private var deadline: Task<Void, Never>?
    weak var button: NSStatusBarButton?
    private var originalTip: String?
    private var original: NSImage?

    private var choiceButtons: [NSButton] = []
    @objc private func picked(_ picker: NSPopUpButton) {
        choiceButtons.forEach { $0.isEnabled = picker.indexOfSelectedItem > 0 }
    }

    private var stopRequested = false
    private var quitting = false

    init() {
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(interrupt), name: event, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(interrupt),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    }

    @objc private func interrupt(_ notification: Notification) {
        Task { @MainActor in stop() }
    }

    func requestQuit() -> NSApplication.TerminateReply {
        guard state != .idle else { return .terminateNow }
        quitting = true
        stop()
        return .terminateLater
    }

    var label: String {
        switch state {
        case .idle: return "Record Meeting…"
        case .preparing: return "Preparing Recording…"
        case .recording: return "Stop Recording"
        case .stopping: return "Saving Recording…"
        }
    }

    @available(macOS 15, *)
    func toggle() {
        if state == .recording { stop(); return }
        guard state == .idle else { return }
        refreshAccess()
        if blockedPane == "Privacy_Microphone" {
            Self.presentCaptureError(ProbeFailure.micDenied)
            return
        }
        stopRequested = false
        state = .preparing
        Task {
            do { try await prepare() }
            catch {
                reset()
                guard !quitting else { return }
                blockedPane = Self.permissionPane(for: error)
                Self.presentCaptureError(error)
            }
        }
    }

    static func permissionPane(for error: Error) -> String? {
        let ns = error as NSError
        if ns.domain == SCStreamError.errorDomain && ns.code == SCStreamError.userDeclined.rawValue {
            return "Privacy_ScreenCapture"
        }
        if case ProbeFailure.micDenied = error { return "Privacy_Microphone" }
        return nil
    }

    private static func presentCaptureError(_ error: Error) {
        guard let pane = permissionPane(for: error) else {
            NSAlert(error: error).runModal()
            return
        }
        let alert = NSAlert()
        let name = permissionName(pane)
        alert.messageText = "Nexus needs access to " + name
        alert.informativeText = "Enable \(ProcessInfo.processInfo.processName) in Privacy & Security → " + name +
            ". Reopen Nexus if macOS asks, then start the recording again."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { openSettings(pane) }
    }

    @available(macOS 15, *)
    private func prepare() async throws {
        guard !stopRequested else { reset(); return }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw ProbeFailure.mic }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> (MeetingSource, String)? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, let name = app.localizedName else { return nil }
            let source = MeetingSource(bundle: id, pid: app.processIdentifier)
            let title = id == "com.tencent.wwmapp" ? "企业微信会议 · WeCom Meetings" : name
            return (source, "\(title)  (\(app.processIdentifier))")
        }.sorted {
            if $0.0.preferred != $1.0.preferred { return $0.0.preferred }
            return $0.1.localizedStandardCompare($1.1) == .orderedAscending
        }
        guard !apps.isEmpty else { throw ProbeFailure.target }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        picker.addItems(withTitles: ["Select a running app…"] + apps.map { $0.1 })
        picker.target = self
        picker.action = #selector(picked(_:))
        let alert = NSAlert()
        let automatic = NSButton(checkboxWithTitle: "Transcribe locally after recording", target: nil, action: nil)
        automatic.isEnabled = transcription.available
        automatic.state = automatic.isEnabled ? .on : .off
        if !automatic.isEnabled { automatic.title = "Local transcription unavailable" }
        let mix = NSButton(checkboxWithTitle: "Send mic + app to BlackHole 2ch", target: nil, action: nil)
        mix.state = .off
        mix.isEnabled = LiveMix.device != nil && device.uniqueID != LiveMix.uid
        if !mix.isEnabled { mix.title = "Needs BlackHole 2ch (48 kHz) + separate mic" }
        let manage = NSButton(checkboxWithTitle: "WeType auto start/stop (experimental)", target: nil, action: nil)
        manage.state = .off
        manage.isEnabled = mix.isEnabled && Permissions.isAccessibilityTrusted
        if !Permissions.isAccessibilityTrusted { manage.title = "WeType automation needs Accessibility" }
        let controls = NSStackView(views: [picker, automatic, mix, manage])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 8
        picker.widthAnchor.constraint(equalToConstant: 320).isActive = true
        controls.setFrameSize(controls.fittingSize)
        alert.accessoryView = controls
        alert.messageText = "Record meeting audio"
        alert.informativeText = """
        Choose the app playing the call. All audio from that app may be recorded. Get everyone's consent first.

        \(device.localizedName) records even if muted in the call. Use headphones. Right-click Nexus to stop. Local files stay on this Mac.

        BlackHole lets other apps hear both tracks. Keep the call on a physical mic. Auto mode includes forwarding and sends audio to WeType for processing. Open its idle 录音笔 window first. WeType may switch to a physical microphone after silence. Verify it stops. Nexus switches the WeType mic and restores it on stop. Check live text before relying on it.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Test 60s")
        alert.addButton(withTitle: "Record")
        choiceButtons = Array(alert.buttons.dropFirst())
        picked(picker)
        let answer = alert.runModal()
        choiceButtons.removeAll()
        guard answer == .alertSecondButtonReturn || answer == .alertThirdButtonReturn else { reset(); return }
        guard picker.indexOfSelectedItem > 0 else { throw ProbeFailure.target }
        let (source, title) = apps[picker.indexOfSelectedItem - 1]
        let autoTranscribe = automatic.state == .on
        let recorder = manage.state == .on ? WeTypeRecorder() : nil
        let forward = recorder != nil || mix.state == .on
        let timed = answer == .alertSecondButtonReturn
        guard !stopRequested else { reset(); return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ProbeFailure.micDenied }
        guard !stopRequested else { reset(); return }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard !stopRequested else { reset(); return }
        let target = try source.target(content.applications) { MeetingSource(bundle: $0.bundleIdentifier, pid: $0.processID) }
        guard let display = content.displays.first else { throw ProbeFailure.target }
        let filter = SCContentFilter(display: display, including: [target], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.captureMicrophone = true
        config.microphoneCaptureDeviceID = device.uniqueID
        config.sampleRate = 48000
        config.channelCount = 2
        let folder = Recording.root.appendingPathComponent("Meeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard device.isConnected else { throw ProbeFailure.mic }
        CaptureLevels.shared.receiver = forward ? .unknown : nil
        CaptureLevels.shared.title = title + (forward ? " · BlackHole 2ch" : "")
        let probe = try MeetingProbe(folder: folder, bundle: source.bundle, segmentLength: timed ? 90 : 30, forward: forward) { [weak self] in self?.stop() }
        let stream = SCStream(filter: filter, configuration: config, delegate: probe)
        try probe.attach(to: stream)
        stopAction = { [weak self] in
            var reason = "Stopped"
            do { try await stream.stopCapture() }
            catch { reason = error.localizedDescription }
            let finalReason = reason
            async let localReport = probe.finish(reason: finalReason)
            let note = await recorder?.finish() ?? ""
            let report = await localReport + (note.isEmpty ? "" : "\nWeType: " + note)
            if autoTranscribe { self?.transcription.submit(folder) }
            CaptureLevels.shared.change += 1
            self?.reset()
            guard self?.quitting == false else { return }
            let result = NSAlert()
            result.messageText = "Recording ended"
            result.informativeText = report + (autoTranscribe
                ? "\nLocal transcription queued. Open Last Transcript from the Nexus menu when ready."
                : "\nTranscription off. Saved buffers can contain silence.")
            result.addButton(withTitle: "Reveal Files")
            result.addButton(withTitle: "Close")
            if result.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(folder) }
        }
        originalTip = button?.toolTip
        original = button?.image
        button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
        button?.contentTintColor = .systemRed
        try await stream.startCapture()
        CaptureLevels.shared.levels = [:]
        CaptureLevels.shared.stop = { [weak self] in self?.stop() }
        CaptureLevels.shared.start = Date()
        var automationWarning: String?
        if let recorder {
            await recorder.start { !self.stopRequested && CaptureLevels.shared.receiver != .failed }
            if !recorder.problem.isEmpty {
                automationWarning = await recorder.finish()
            }
        }
        blockedPane = nil
        state = .recording
        if stopRequested { stop(); return }
        deadline = Task { [weak self] in
            let start = CaptureLevels.shared.start ?? Date()
            while !Task.isCancelled {
                let seconds = Int(Date().timeIntervalSince(start))
                let live = CaptureLevels.shared
                if live.receiver != nil && live.receiver != .failed {
                    let receiver = WeTypeInput.current()
                    if live.receiver != receiver { live.receiver = receiver }
                }
                if let input = live.receiver { recorder?.observe(input) }
                let route = live.receiver.map { " · " + $0.rawValue } ?? ""
                self?.button?.toolTip = "\(title) · \(seconds)s\(route) · Right-click to stop"
                if (timed && seconds >= 60) || !device.isConnected || NSRunningApplication(processIdentifier: source.pid)?.bundleIdentifier != source.bundle {
                    self?.stop()
                    return
                }
                if seconds >= 10 { probe.checkHealth() }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
        if let automationWarning {
            let alert = NSAlert()
            alert.messageText = "Local recording continues. Check WeType."
            alert.informativeText = automationWarning
            alert.runModal()
        }
    }

    private func stop() {
        if state == .preparing { stopRequested = true; return }
        guard state == .recording, let action = stopAction else { return }
        CaptureLevels.shared.start = nil
        CaptureLevels.shared.stop = nil
        state = .stopping
        deadline?.cancel()
        Task { await action() }
    }

    private func reset() {
        CaptureLevels.shared.receiver = nil
        if let original { button?.image = original; button?.contentTintColor = nil; button?.toolTip = originalTip }
        original = nil
        stopAction = nil
        deadline = nil
        state = .idle
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
