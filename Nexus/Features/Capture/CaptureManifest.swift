import AVFoundation

struct CaptureManifest: Codable, Sendable {
    struct Part: Codable, Sendable {
        let role: String
        let name: String
        let start: Double
        let end: Double
        let jumps: Int
        let stats: String
    }

    var version = 1
    let bundle: String
    var started = Date()
    var state = "recording"
    var reason = ""
    var parts: [Part] = []
    var review = "pending"

    func ordered(_ role: String) -> [Part] {
        parts.filter { $0.role == role }.sorted { $0.start < $1.start }
    }

    var roles: [String] { bundle == "Voice" ? ["mic"] : ["mic", "remote"] }

    var complete: Bool {
        roles.allSatisfy { role in
            let track = ordered(role)
            return !track.isEmpty && track.allSatisfy { $0.jumps == 0 } &&
                zip(track, track.dropFirst()).allSatisfy { abs($0.end - $1.start) <= 0.01 }
        }
    }

    func save(in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
    }

    func finalize(in folder: URL) async -> String {
        var result = self
        do {
            try save(in: folder)
            try await mix(in: folder)
            result.review = "review.m4a"
        } catch { result.review = "Unavailable: " + error.localizedDescription }
        let summary = "\(bundle) · \(state) · \(reason)\nMic: \(ordered("mic").count) parts, app: \(ordered("remote").count) parts\nPlayback: \(result.review)"
        do {
            try result.save(in: folder)
            let details = parts.map { "\($0.name): \($0.stats)" }.joined(separator: "\n")
            try (summary + "\n" + details).write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        } catch { return summary + "\n" + error.localizedDescription }
        return summary
    }

    // Use the actual first PTS of each part, including the initial mic delay.
    func mix(in folder: URL, to target: URL? = nil) async throws {
        guard let origin = parts.map(\.start).min() else { throw ProbeFailure.write }
        let composition = AVMutableComposition()
        var levels: [AVAudioMixInputParameters] = []
        for role in ["mic", "remote"] where !ordered(role).isEmpty {
            guard let dest = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw ProbeFailure.write }
            let level = AVMutableAudioMixInputParameters(track: dest)
            level.setVolume(0.5, at: .zero)
            levels.append(level)
            let track = ordered(role)
            for (index, part) in track.enumerated() {
                let file = AVURLAsset(url: folder.appendingPathComponent(part.name))
                guard let src = try await file.loadTracks(withMediaType: .audio).first else { throw ProbeFailure.write }
                let range = try await src.load(.timeRange)
                let next = index + 1 < track.count ? track[index + 1].start : part.end
                let limit = CMTime(seconds: min(next, part.end) - part.start, preferredTimescale: 48000)
                guard limit > .zero else { throw ProbeFailure.write }
                let start = CMTime(seconds: part.start - origin, preferredTimescale: 48000)
                try dest.insertTimeRange(CMTimeRange(start: range.start, duration: min(limit, range.duration)),
                                         of: src, at: start)
            }
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
            else { throw ProbeFailure.write }
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = levels
        export.audioMix = audioMix
        let output = target ?? folder.appendingPathComponent("review.m4a")
        export.outputURL = output
        export.outputFileType = .m4a
        await export.export()
        guard export.status == .completed, try AVAudioFile(forReading: output).length > 0 else {
            throw export.error ?? ProbeFailure.write
        }
    }
}
