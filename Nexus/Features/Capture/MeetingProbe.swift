import AppKit
import AVFoundation
import ScreenCaptureKit

enum ProbeFailure: String, LocalizedError {
    case target = "Selected app is unavailable for capture. Reopen the app or check Screen & System Audio Recording access."
    case micDenied = "Microphone access denied."
    case mic = "Check the selected microphone and microphone access in System Settings."
    case write = "A recording could not be written."
    case missing = "No audio buffers for ten seconds. Check the selected app and microphone."
    case gap = "The encoder fell behind. The sample is incomplete."
    var errorDescription: String? { rawValue }
}

/// Used exclusively on the stream's serial sample queue.
final class ProbeTrack: @unchecked Sendable {
    fileprivate let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private(set) var first: CMTime?
    private(set) var end: CMTime?
    private var count = 0
    private(set) var discontinuities = 0
    private var format = ""

    init(_ url: URL) { self.url = url }

    func append(_ sample: CMSampleBuffer) throws {
        let pts = sample.presentationTimeStamp
        guard pts.isNumeric, CMSampleBufferDataIsReady(sample), sample.numSamples > 0,
              let description = sample.formatDescription,
              let audio = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              audio.mSampleRate > 0 else { throw ProbeFailure.write }
        if writer == nil {
            let file = try AVAssetWriter(outputURL: url, fileType: .m4a)
            let output = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
            ], sourceFormatHint: description)
            output.expectsMediaDataInRealTime = true
            guard file.canAdd(output) else { throw ProbeFailure.write }
            file.add(output)
            guard file.startWriting() else { throw file.error ?? ProbeFailure.write }
            file.startSession(atSourceTime: pts)
            writer = file
            input = output
            first = pts
            format = "\(audio.mSampleRate) Hz, \(audio.mChannelsPerFrame) channels"
        }
        guard let input, input.isReadyForMoreMediaData else { throw writer?.error ?? ProbeFailure.gap }
        guard input.append(sample) else { throw writer?.error ?? ProbeFailure.write }
        if let end, abs((pts - end).seconds) > 0.01 { discontinuities += 1 }
        end = pts + CMTime(seconds: Double(sample.numSamples) / audio.mSampleRate, preferredTimescale: 1_000_000)
        count += 1
    }

    func finish(_ completion: @escaping (String) -> Void) {
        guard let writer, let first, let end else {
            completion("Missing audio buffers")
            return
        }
        let stats = "\(format), buffers=\(count), firstPTS=\(first.seconds), lastEnd=\(end.seconds), jumpsOver10ms=\(discontinuities)"
        guard writer.status == .writing else { completion("Failed: " + stats); return }
        input?.markAsFinished()
        writer.finishWriting {
            completion((writer.status == .completed ? "Saved: " : "Failed: ") + stats)
        }
    }
}

struct MeetingSource: Equatable {
    let bundle: String
    let pid: pid_t
    var preferred: Bool {
        ["com.tencent.wwmapp", "com.tencent.meeting", "com.electron.lark",
         "com.tencent.xinWeChat", "com.tencent.WeWorkMac"].contains(bundle)
    }

    func target<T>(_ apps: [T], identify: (T) -> MeetingSource) throws -> T {
        let matches = apps.filter { identify($0) == self }
        guard matches.count == 1, let match = matches.first else { throw ProbeFailure.target }
        return match
    }
}

@available(macOS 15, *)
// Mutable state lives on queue. Only immutable segment metadata crosses to the mixer.
final class MeetingProbe: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "site.easonsi.nexus.probe")
    private let folder: URL
    private var tracks: [String: ProbeTrack] = [:]
    private var peaks: [String: Double] = [:]
    private var lastMeter = Date.distantPast
    private var levels: [String: TrackLevel] = [:]
    private var recent: [String: Date] = [:]
    private var manifest: CaptureManifest
    private let pending = DispatchGroup()
    private var writing = 0
    private var closed = false
    private var failure: String?
    private let interrupted: () -> Void
    private let segmentLength: Double
    private var mix: LiveMix?

    init(folder: URL, bundle: String, segmentLength: Double = 30, forward: Bool = false, interrupted: @escaping () -> Void) throws {
        self.folder = folder
        self.segmentLength = segmentLength
        manifest = CaptureManifest(bundle: bundle)
        self.interrupted = interrupted
        super.init()
        try manifest.save(in: folder)
        if forward {
            mix = LiveMix()
            if mix == nil { reportMixFailure() }
        }
    }

    private func reportMixFailure() {
        DispatchQueue.main.async {
            CaptureLevels.shared.receiver = .failed
            CaptureLevels.shared.title = CaptureLevels.shared.title.replacingOccurrences(of: " · BlackHole 2ch", with: "")
            let alert = NSAlert()
            alert.messageText = "BlackHole output unavailable"
            alert.informativeText = "Recording locally only. Check the virtual device and its 48 kHz format."
            alert.runModal()
        }
    }

    func attach(to stream: SCStream) throws {
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .microphone: receive(sample, role: "mic")
        case .audio: receive(sample, role: "remote")
        default: break
        }
    }

    private func receive(_ sample: CMSampleBuffer, role: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed, failure == nil else { return }
        do {
            if let first = tracks[role]?.first, (sample.presentationTimeStamp - first).seconds >= segmentLength {
                seal(role)
            }
            if tracks[role] == nil {
                guard writing < 6 else { throw ProbeFailure.gap }
                let path = folder.appendingPathComponent("\(role)-\(UUID().uuidString).partial")
                tracks[role] = ProbeTrack(path)
            }
            try tracks[role]?.append(sample)
            if mix?.feed(sample, microphone: role == "mic") == false {
                mix = nil
                reportMixFailure()
            }
            let now = Date()
            recent[role] = now
            if let peak = TrackLevel.peak(sample) { peaks[role] = max(peaks[role] ?? 0, peak) }
            if now.timeIntervalSince(lastMeter) >= 0.1 {
                lastMeter = now
                for (key, value) in peaks { levels[key, default: TrackLevel()].update(value, at: now) }
                peaks.removeAll(keepingCapacity: true)
                DispatchQueue.main.async { [snapshot = levels] in
                    if CaptureLevels.shared.start != nil { CaptureLevels.shared.levels = snapshot }
                }
            }
        } catch { fail(error) }
    }

    #if DEBUG
    func enqueue(_ sample: CMSampleBuffer, role: String) {
        queue.sync { receive(sample, role: role) }
    }

    #endif

    private func seal(_ role: String) {
        guard let track = tracks.removeValue(forKey: role) else { return }
        pending.enter()
        writing += 1
        track.finish { [self] stats in
            queue.async { [self] in
                defer { writing -= 1; pending.leave() }
                do {
                    guard stats.hasPrefix("Saved:"), let first = track.first, let end = track.end else {
                        throw ProbeFailure.write
                    }
                    let name = "\(role)-\(String(format: "%05d", manifest.parts.filter { $0.role == role }.count)).m4a"
                    try FileManager.default.moveItem(at: track.url, to: folder.appendingPathComponent(name))
                    manifest.parts.append(.init(role: role, name: name, start: first.seconds, end: end.seconds,
                                                jumps: track.discontinuities, stats: stats))
                    try manifest.save(in: folder)
                } catch { fail(error) }
            }
        }
    }

    func checkHealth() {
        queue.async {
            guard !self.closed else { return }
            if self.manifest.roles.contains(where: { Date().timeIntervalSince(self.recent[$0] ?? .distantPast) > 10 }) {
                self.fail(ProbeFailure.missing)
            }
            if let bytes = try? self.folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               bytes < 128 * 1024 * 1024 { self.fail(ProbeFailure.write) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if !self.closed { self.fail(error) } }
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error.localizedDescription
        if !closed { DispatchQueue.main.async(execute: interrupted) }
    }

    func finish(reason: String) async -> String {
        let snapshot: CaptureManifest = await withCheckedContinuation { continuation in
            queue.async {
                self.closed = true
                self.mix = nil
                self.seal("mic")
                self.seal("remote")
                self.pending.notify(queue: self.queue) {
                    self.manifest.reason = self.failure ?? reason
                    self.manifest.state = self.failure == nil && reason == "Stopped" && self.manifest.complete
                        ? "finished" : "partial"
                    continuation.resume(returning: self.manifest)
                }
            }
        }
        return await snapshot.finalize(in: folder)
    }
}

@available(macOS 15, *)
extension MeetingProbe {
    func microphoneSession(_ device: AVCaptureDevice) throws -> AVCaptureSession {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else { throw ProbeFailure.mic }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw ProbeFailure.mic }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        return session
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(sample, role: "mic")
    }
}
