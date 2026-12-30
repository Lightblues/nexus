import AVFoundation
import AppKit

struct Recording: Identifiable {
    struct Line: Decodable, Sendable {
        let role: String
        let start: Double
        let end: Double
        let text: String
        var source: String { role == "mic" ? "Mic" : (role == "import" ? "File" : "App") }
    }
    struct Transcript: Decodable, Sendable {
        let tracks: [String: String]
        let segments: [Line]

        func active(at seconds: Double) -> Int? {
            segments.lastIndex { $0.start <= seconds && seconds < $0.end }
        }
    }
    static let root = Paths.supportDir.appendingPathComponent("Recordings")
    let id: URL
    let title: String
    let started: Date
    let duration: Double
    let partial: Bool
    let interrupted: Bool
    var sourceBundle = ""
    static let launch = NSRunningApplication.current.launchDate ?? Date.distantPast
    var needsRetry: Bool {
        FileManager.default.fileExists(atPath: id.appendingPathComponent("asr.pending").path)
    }

    static func recoverable(_ info: CaptureManifest, folder: URL, before launch: Date) -> Bool {
        guard info.state == "recording", info.started < launch, !info.parts.isEmpty,
              let modified = try? folder.appendingPathComponent("manifest.json")
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified < launch else { return false }
        return info.parts.allSatisfy { part in
            guard ["mic", "remote"].contains(part.role), part.start.isFinite, part.end > part.start,
                  part.name.range(of: "^" + part.role + "-[0-9]+[.]m4a$", options: .regularExpression) != nil,
                  let values = try? folder.appendingPathComponent(part.name)
                    .resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink == false
        }
    }

    func recover(before launch: Date = Self.launch) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let url = id.appendingPathComponent("manifest.json")
        var info = try decoder.decode(CaptureManifest.self, from: Data(contentsOf: url))
        guard Self.recoverable(info, folder: id, before: launch) else { throw ProbeFailure.write }
        info.state = "partial"
        info.reason = "Recovered sealed segments after interruption"
        let temp = id.appendingPathComponent("recovery-" + UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await info.mix(in: id, to: temp)
        if FileManager.default.fileExists(atPath: playback.path) {
            let backup = id.appendingPathComponent("previous-" + UUID().uuidString + ".m4a")
            try FileManager.default.moveItem(at: playback, to: backup)
        }
        try FileManager.default.moveItem(at: temp, to: playback)
        info.review = "review.m4a"
        try info.save(in: id)
    }
    var playback: URL { id.appendingPathComponent("review.m4a") }
    var markdown: URL { id.appendingPathComponent("transcript.md") }

    func rename(_ name: String) throws {
        try Data(name.utf8).write(to: id.appendingPathComponent("title.txt"), options: .atomic)
    }

    func transcript() -> Transcript? {
        guard let data = try? Data(contentsOf: id.appendingPathComponent("transcript.json")) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    static func scan(in root: URL = root) -> [Recording] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        return items.compactMap { url -> Recording? in
            guard url.lastPathComponent.hasPrefix("Meeting-"),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let data = try? Data(contentsOf: url.appendingPathComponent("manifest.json")),
                  let info = try? decoder.decode(CaptureManifest.self, from: data),
                  ["finished", "partial"].contains(info.state) || recoverable(info, folder: url, before: launch) else { return nil }
            let title = try? String(contentsOf: url.appendingPathComponent("title.txt"), encoding: .utf8)
            let names = ["Voice": "Voice note", "com.tencent.wwmapp": "WeCom Meetings", "com.tencent.meeting": "Tencent Meeting",
                         "com.tencent.xinWeChat": "WeChat", "com.electron.lark": "Feishu"]
            let duration = (info.parts.map(\.end).max() ?? 0) - (info.parts.map(\.start).min() ?? 0)
            return Recording(id: url.resolvingSymlinksInPath(), title: title ?? names[info.bundle] ?? info.bundle, started: info.started,
                             duration: max(0, duration), partial: info.state == "partial", interrupted: info.state == "recording", sourceBundle: info.bundle)
        }.sorted { $0.started > $1.started }
    }

    static func imported(_ source: URL, in root: URL = root) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw ImportError.noAudio }
        let composition = AVMutableComposition()
        let range = try await audio.load(.timeRange)
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ImportError.noAudio }
        try track.insertTimeRange(range, of: audio, at: .zero)
        guard let job = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
        else { throw ImportError.noAudio }
        let folder = root.appendingPathComponent("Meeting-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let output = folder.appendingPathComponent("review.m4a")
            job.outputURL = output
            job.outputFileType = .m4a
            await job.export()
            guard job.status == .completed else { throw job.error ?? ImportError.noAudio }
            let file = try AVAudioFile(forReading: output)
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            guard seconds.isFinite, seconds > 0 else { throw ImportError.noAudio }
            var info = CaptureManifest(bundle: "Imported")
            info.state = "finished"
            info.review = "review.m4a"
            info.parts = [.init(role: "import", name: info.review, start: 0, end: seconds, jumps: 0, stats: "Imported audio")]
            let title = source.deletingPathExtension().lastPathComponent
            try Data(title.utf8).write(to: folder.appendingPathComponent("title.txt"), options: .atomic)
            try info.save(in: folder)
            return folder.resolvingSymlinksInPath()
        } catch {
            // Only the newly allocated, unpublished staging folder can be removed.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    enum ImportError: LocalizedError {
        case noAudio
        var errorDescription: String? { "No readable audio track. Select a local audio file or an exported meeting video." }
    }
}
