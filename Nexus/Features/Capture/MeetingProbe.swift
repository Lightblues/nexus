import AppKit
import AVFoundation
import ScreenCaptureKit

enum ProbeFailure: String, LocalizedError {
    case target = "Open one Tencent Meeting app and check Screen & System Audio Recording access."
    case mic = "Check the selected microphone and microphone access in System Settings."
    case write = "A recording could not be written."
    case gap = "The encoder fell behind. The sample is incomplete."
    var errorDescription: String? { rawValue }
}

/// Used exclusively on the stream's serial sample queue.
final class ProbeTrack {
    private let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var first: CMTime?
    private var end: CMTime?
    private var count = 0
    private var discontinuities = 0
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

@available(macOS 15, *)
// Mutable capture state is confined to queue. Finalization closes the queue to further writes.
final class MeetingProbe: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static func target<T>(_ apps: [T], bundle: (T) -> String) throws -> T {
        let matches = apps.filter { bundle($0) == "com.tencent.meeting" }
        guard matches.count == 1, let match = matches.first else { throw ProbeFailure.target }
        return match
    }

    private let queue = DispatchQueue(label: "site.easonsi.nexus.probe")
    private let folder: URL
    private let mic: ProbeTrack
    private let remote: ProbeTrack
    private var closed = false
    private var failure: String?
    private let interrupted: () -> Void

    init(folder: URL, interrupted: @escaping () -> Void) {
        self.folder = folder
        mic = ProbeTrack(folder.appendingPathComponent("mic.m4a"))
        remote = ProbeTrack(folder.appendingPathComponent("remote.m4a"))
        self.interrupted = interrupted
    }

    func attach(to stream: SCStream) throws {
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !closed, failure == nil else { return }
        do {
            switch type {
            case .microphone: try mic.append(sample)
            case .audio: try remote.append(sample)
            default: break
            }
        } catch { fail(error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.fail(error) }
    }

    private func fail(_ error: Error) {
        guard failure == nil, !closed else { return }
        failure = error.localizedDescription
        DispatchQueue.main.async(execute: interrupted)
    }

    func finish(reason: String) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                self.closed = true
                let status = self.failure ?? reason
                self.mic.finish { mic in
                    self.remote.finish { remote in
                        let report = "\(status)\nMic: \(mic)\nTencent: \(remote)\n"
                        do {
                            try report.write(to: self.folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
                            continuation.resume(returning: report)
                        } catch { continuation.resume(returning: error.localizedDescription + "\n" + report) }
                    }
                }
            }
        }
    }
}
