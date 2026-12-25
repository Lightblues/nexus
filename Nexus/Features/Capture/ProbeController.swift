import AppKit
import AVFoundation
import ScreenCaptureKit

@MainActor
final class ProbeController {
    private enum State { case idle, preparing, recording, stopping }
    private var state = State.idle
    private var stopAction: (() async -> Void)?
    private var deadline: Task<Void, Never>?
    private weak var button: NSStatusBarButton?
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
        case .idle: return "Test Tencent Meeting Audio…"
        case .preparing: return "Preparing Audio Test…"
        case .recording: return "Stop Audio Test"
        case .stopping: return "Saving Audio Test…"
        }
    }

    @available(macOS 15, *)
    func toggle(_ button: NSStatusBarButton?) {
        if state == .recording { stop(); return }
        guard state == .idle else { return }
        self.button = button
        stopRequested = false
        state = .preparing
        Task {
            do { try await prepare() }
            catch {
                reset()
                guard !quitting else { return }
                NSAlert(error: error).runModal()
            }
        }
    }

    @available(macOS 15, *)
    private func prepare() async throws {
        guard !stopRequested else { reset(); return }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw ProbeFailure.mic }
        let alert = NSAlert()
        alert.messageText = "Test Tencent Meeting and microphone for 60 seconds?"
        alert.informativeText = """
        Record only with everyone's consent. \(device.localizedName) records even when muted in Tencent. Use headphones. Two local audio files and a timing report will be saved. Right-click Nexus to stop early.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Start Test")
        guard alert.runModal() == .alertSecondButtonReturn else { reset(); return }
        guard !stopRequested else { reset(); return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ProbeFailure.mic }
        guard !stopRequested else { reset(); return }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard !stopRequested else { reset(); return }
        let target = try MeetingProbe.target(content.applications) { $0.bundleIdentifier }
        guard let display = content.displays.first else { throw ProbeFailure.target }
        let filter = SCContentFilter(display: display, including: [target], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.captureMicrophone = true
        config.microphoneCaptureDeviceID = device.uniqueID
        config.sampleRate = 48000
        config.channelCount = 2
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
            .appendingPathComponent("site.easonsi.nexus/Recordings/Probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let probe = MeetingProbe(folder: folder) { [weak self] in self?.stop() }
        let stream = SCStream(filter: filter, configuration: config, delegate: probe)
        try probe.attach(to: stream)
        stopAction = { [weak self] in
            var reason = "Stopped"
            do { try await stream.stopCapture() }
            catch { reason = error.localizedDescription }
            let report = await probe.finish(reason: reason)
            self?.reset()
            guard self?.quitting == false else { return }
            let result = NSAlert()
            result.messageText = "Audio test ended"
            result.informativeText = report + "\nCheck both tracks by ear. Saved buffers can contain silence."
            result.addButton(withTitle: "Reveal Files")
            result.addButton(withTitle: "Close")
            if result.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(folder) }
        }
        original = button?.image
        button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
        button?.contentTintColor = .systemRed
        try await stream.startCapture()
        state = .recording
        if stopRequested { stop(); return }
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            self?.stop()
        }
    }

    private func stop() {
        if state == .preparing { stopRequested = true; return }
        guard state == .recording, let action = stopAction else { return }
        state = .stopping
        deadline?.cancel()
        Task { await action() }
    }

    private func reset() {
        if let original { button?.image = original; button?.contentTintColor = nil }
        original = nil
        stopAction = nil
        deadline = nil
        state = .idle
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
