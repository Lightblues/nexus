import SwiftUI
import CryptoKit

struct MeetingDraft: Decodable {
    struct Claim: Decodable {
        let index: Int
        let kind: String
        let text: String
    }
    let model: String
    let digest: String
    let claims: [Claim]

    static func load(_ folder: URL) -> Self? {
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("summary.json")),
              let draft = try? decoder.decode(Self.self, from: data),
              let raw = try? Data(contentsOf: folder.appendingPathComponent("transcript.json")),
              draft.digest == SHA256.hash(data: raw).map({ String(format: "%02x", $0) }).joined(),
              let transcript = try? decoder.decode(Recording.Transcript.self, from: raw),
              !draft.claims.isEmpty,
              draft.claims.allSatisfy({ transcript.segments.indices.contains($0.index) }) else { return nil }
        return draft
    }
}

@MainActor
final class MeetingAI: ObservableObject {
    static let shared = MeetingAI()
    static let speech = Paths.supportDir.appendingPathComponent("Speech")
    private let runtime = Paths.supportDir.appendingPathComponent("AI")
    @Published private(set) var status = ""
    @Published private(set) var folder: URL?
    @Published var error: String?
    var busy: Bool { !status.isEmpty }
    var ready: Bool {
        FileManager.default.fileExists(atPath: runtime.appendingPathComponent("ready").path) &&
        FileManager.default.isExecutableFile(atPath: runtime.appendingPathComponent(".venv/bin/python").path) &&
        FileManager.default.fileExists(atPath: runtime.appendingPathComponent("Qwen3-4B-Instruct-2507-4bit/model.safetensors").path)
    }

    func install(speech: Bool) {
        guard let setup = Bundle.main.url(forResource: "meeting-setup", withExtension: "sh") else {
            error = "Setup script missing. Reinstall Nexus."
            return
        }
        let root = speech ? Self.speech : runtime
        run("/bin/bash", [setup.path, speech ? "asr" : "summary", root.path],
            status: speech ? "Installing ASR…" : "Installing summary model…", folder: nil)
    }

    func generate(_ session: URL) {
        guard let script = Bundle.main.url(forResource: "meeting_summary", withExtension: "py") else {
            error = "Summary worker missing. Reinstall Nexus."
            return
        }
        run(runtime.appendingPathComponent(".venv/bin/python").path,
            ["-I", script.path, session.path, runtime.path], status: "Summarizing locally…", folder: session)
    }

    var progress: String {
        guard busy, folder == nil else { return status }
        let speech = status.contains("ASR")
        let name = speech ? "Qwen3-ASR-1.7B-4bit" : "Qwen3-4B-Instruct-2507-4bit"
        let url = (speech ? Self.speech : runtime).appendingPathComponent(name + "/model.safetensors.part")
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return status }
        let percent = min(100, Int(100.0 * Double(bytes) / (speech ? 1603081617 : 2263022417)))
        return "Model · " + String(percent) + "%"
    }

    private func run(_ executable: String, _ args: [String], status: String, folder: URL?) {
        guard !busy else { return }
        self.status = status
        self.folder = folder
        DispatchQueue.global(qos: .userInitiated).async {
            let job = Process()
            job.executableURL = URL(fileURLWithPath: executable)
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
            DispatchQueue.main.async {
                self.status = ""
                self.folder = nil
                if !success {
                    self.error = folder == nil
                        ? "Setup failed. Check Apple Silicon, Homebrew or uv, available disk space, and access to PyPI and Hugging Face. Retry in Local AI."
                        : "Could not generate a verified draft. Check the transcript and local model, then retry."
                }
                CaptureLevels.shared.change += 1
            }
        }
    }
}

struct MeetingSetup: View {
    @ObservedObject var ai = MeetingAI.shared
    @ObservedObject var asr = LocalTranscription.shared
    @State private var speech = false
    @State private var confirm = false
    var body: some View {
        HStack {
            if ai.busy { ProgressView().controlSize(.small); TimelineView(.periodic(from: Date(), by: 2)) { _ in Text(ai.progress).font(.caption) } }
            Menu("Local AI") {
                Button(asr.available ? "ASR ready · Install fresh runtime…" : "Install local ASR…") {
                    speech = true
                    confirm = true
                }
                Button(ai.ready ? "Summary ready · Repair…" : "Install local summaries…") {
                    speech = false
                    confirm = true
                }
            }.fixedSize().disabled(ai.busy || !asr.pending.isEmpty)
        }
        .alert(speech ? "Install local transcription?" : "Install local summaries?", isPresented: $confirm) {
            Button("Install") { ai.install(speech: speech) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apple Silicon required. Downloads " + (speech ? "Qwen3 ASR (1.6 GB)" : "Qwen3 4B (2.3 GB)") +
                 " and Python dependencies. Uses Homebrew for missing uv or FFmpeg. Meeting data stays local.")
        }
        .alert("Local AI", isPresented: Binding(get: { ai.error != nil }, set: { _ in ai.error = nil })) {
            Button("OK") {}
        } message: { Text(ai.error ?? "") }
    }
}
