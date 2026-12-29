import SwiftUI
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
        case .idle: return "Record…"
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
        let preferred = AVCaptureDevice.default(for: .audio)?.uniqueID
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices.filter { $0.isConnected && $0.uniqueID != LiveMix.uid }
            .sorted { $0.uniqueID == preferred && $1.uniqueID != preferred }
        guard !devices.isEmpty else { throw ProbeFailure.mic }
        let recent = UserDefaults.standard.stringArray(forKey: CaptureChoice.key) ?? []
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> (MeetingSource, String)? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, let name = app.localizedName else { return nil }
            let source = MeetingSource(bundle: id, pid: app.processIdentifier)
            let title = id == "com.tencent.wwmapp" ? "企业微信会议 · WeCom Meetings" : name
            return (source, "\(title)  (\(app.processIdentifier))")
        }.sorted {
            let a = recent.firstIndex(of: $0.0.bundle) ?? Int.max
            let b = recent.firstIndex(of: $1.0.bundle) ?? Int.max
            if a != b { return a < b }
            if $0.0.preferred != $1.0.preferred { return $0.0.preferred }
            return $0.1.localizedStandardCompare($1.1) == .orderedAscending
        }
        let choice = CaptureChoice()
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = ProcessInfo.processInfo.processName
        panel.contentView = NSHostingView(rootView: RecordingSetup(choice: choice, devices: devices, apps: apps, recent: recent) {
            NSApp.stopModal(withCode: $0 ? .OK : .cancel)
        })
        panel.setContentSize(NSSize(width: 470, height: 460))
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        let answer = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        guard answer == .OK else { reset(); return }
        let device = devices[choice.mic]
        let source: MeetingSource? = choice.voice ? nil : apps[choice.app].0
        let title = choice.voice ? "Voice note" : apps[choice.app].1
        let autoTranscribe = choice.transcribe
        let recorder = !choice.voice && choice.manage ? WeTypeRecorder() : nil
        let forward = !choice.voice && (recorder != nil || choice.forward)
        let timed = choice.timed
        guard !stopRequested else { reset(); return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ProbeFailure.micDenied }
        guard !stopRequested else { reset(); return }
        var filter: SCContentFilter?
        if let source {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !stopRequested else { reset(); return }
            let target = try source.target(content.applications) { MeetingSource(bundle: $0.bundleIdentifier, pid: $0.processID) }
            guard let display = content.displays.first else { throw ProbeFailure.target }
            filter = SCContentFilter(display: display, including: [target], exceptingWindows: [])
        }
        let folder = Recording.root.appendingPathComponent("Meeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard device.isConnected else { throw ProbeFailure.mic }
        CaptureLevels.shared.receiver = forward ? .unknown : nil
        CaptureLevels.shared.title = title + (forward ? " · BlackHole 2ch" : "")
        let probe = try MeetingProbe(folder: folder, bundle: source?.bundle ?? "Voice", segmentLength: timed ? 90 : 30, forward: forward) { [weak self] in self?.stop() }
        let end: () async throws -> Void
        if let filter, let source {
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = device.uniqueID
            config.sampleRate = 48000
            config.channelCount = 2
            let stream = SCStream(filter: filter, configuration: config, delegate: probe)
            try probe.attach(to: stream)
            try await stream.startCapture()
            UserDefaults.standard.set(CaptureChoice.remember(source.bundle, in: recent), forKey: CaptureChoice.key)
            end = { try await stream.stopCapture() }
        } else {
            let session = try probe.microphoneSession(device)
            await Task.detached { session.startRunning() }.value
            guard session.isRunning else { throw ProbeFailure.mic }
            end = { await Task.detached { session.stopRunning() }.value }
        }
        CaptureLevels.shared.micOnly = choice.voice
        stopAction = { [weak self] in
            var reason = "Stopped"
            do { try await end() }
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
                if (timed && seconds >= 60) || !device.isConnected || (source.map { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier != $0.bundle } ?? false) {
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
