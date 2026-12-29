import AppKit

/// Run one offline worker at a time, independently of the capture queue.
@MainActor
final class LocalTranscription: ObservableObject {
    static let shared = LocalTranscription()
    private let queue = DispatchQueue(label: "site.easonsi.nexus.transcription", qos: .utility)
    private let support = Paths.supportDir
    // Share only the installed offline model and interpreter, never recordings.
    private var runtime: URL {
        let local = MeetingAI.speech
        if FileManager.default.fileExists(atPath: local.appendingPathComponent("ready").path) { return local }
        return support.deletingLastPathComponent().appendingPathComponent(Paths.primaryID + "/ASR-eval")
    }
    private var python: URL { runtime.appendingPathComponent(".venv/bin/python") }
    private var script: URL? { Bundle.main.url(forResource: "nexus_transcribe", withExtension: "py") }
    private let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    @Published private(set) var pending = Set<String>()
    @Published private(set) var failed = Set<String>()

    var available: Bool {
        let fm = FileManager.default
        return script != nil && fm.isExecutableFile(atPath: python.path) && fm.isExecutableFile(atPath: ffmpeg)
            && fm.fileExists(atPath: runtime.appendingPathComponent("Qwen3-ASR-1.7B-4bit/model.safetensors").path)
    }

    func submit(_ folder: URL) {
        guard available, let script, pending.insert(folder.path).inserted else { return }
        failed.remove(folder.path)
        let marker = folder.appendingPathComponent("asr.pending")
        try? Data().write(to: marker, options: .atomic)
        let executable = python
        let args = ["-I", script.path, folder.path, runtime.path, ffmpeg]
        queue.async { [weak self] in
            let job = Process()
            job.executableURL = executable
            job.arguments = args
            job.standardInput = FileHandle.nullDevice
            job.standardOutput = FileHandle.nullDevice
            job.standardError = FileHandle.nullDevice
            let success: Bool
            do {
                try job.run()
                job.waitUntilExit()
                success = job.terminationStatus == 0
            } catch { success = false }
            DispatchQueue.main.async { [weak self] in
                if success { try? FileManager.default.removeItem(at: marker) }
                self?.pending.remove(folder.path)
                CaptureLevels.shared.change += 1
                if !success { self?.failed.insert(folder.path) }
            }
        }
    }

    private func latest() -> URL? {
        let root = support.appendingPathComponent("Recordings")
        let keys: Set<URLResourceKey> = [.creationDateKey, .isSymbolicLinkKey]
        let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        return folders?.compactMap { url -> (URL, Date)? in
            guard url.lastPathComponent.hasPrefix("Meeting-"),
                  let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink == false,
                  let created = info.creationDate,
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) else { return nil }
            return (url, created)
        }.max { $0.1 < $1.1 }?.0
    }

    func addItems(to menu: NSMenu, idle: Bool) {
        if !pending.isEmpty {
            menu.addItem(NSMenuItem(title: "Transcribing locally (\(pending.count))…", action: nil, keyEquivalent: ""))
        }
        guard let folder = latest() else { return }
        let file = folder.appendingPathComponent("transcript.md")
        let exists = FileManager.default.fileExists(atPath: file.path)
        if exists {
            let item = NSMenuItem(title: "Open Last Transcript", action: #selector(openFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = file
            menu.addItem(item)
        }
        if idle && available && !pending.contains(folder.path) {
            let label = failed.contains(folder.path) ? "Transcription Failed · Retry" :
                (exists ? "Transcribe Last Again…" : "Transcribe Last Recording")
            let item = NSMenuItem(title: label, action: #selector(retry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = folder
            menu.addItem(item)
        }
    }

    @objc private func openFile(_ sender: NSMenuItem) {
        if let file = sender.representedObject as? URL { NSWorkspace.shared.open(file) }
    }

    @objc private func retry(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("transcript.md").path) {
            let alert = NSAlert()
            alert.messageText = "Replace the last generated transcript?"
            alert.informativeText = "Any edits to transcript.md and transcript.json will be lost."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Replace")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        submit(folder)
    }
}
