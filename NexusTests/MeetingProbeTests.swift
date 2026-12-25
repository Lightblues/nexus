import AVFoundation
import XCTest
@testable import Nexus

final class MeetingProbeTests: XCTestCase {
    func testSelectionRequiresUniqueExactBundle() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires macOS 15") }
        let app = "com.tencent.meeting"
        XCTAssertThrowsError(try MeetingProbe.target([app + ".helper"]) { $0 })
        XCTAssertThrowsError(try MeetingProbe.target([app, app]) { $0 })
        XCTAssertEqual(try MeetingProbe.target(["other", app]) { $0 }, app)
    }

    func testMissingTrack() {
        let track = ProbeTrack(URL(fileURLWithPath: "/unused"))
        track.finish { XCTAssertEqual($0, "Missing audio buffers") }
    }

    func testEncodedTracks() throws {
        for channels in [1, 2] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            let track = ProbeTrack(url)
            let rate: Int32 = channels == 1 ? 44100 : 48000
            let frames = Int(rate / 10)
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate),
                                                    channels: AVAudioChannelCount(channels)))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<channels {
                for i in 0..<frames {
                    buffer.floatChannelData![channel][i] = 0.3 * sin(2 * Float.pi * 440 * Float(i) / Float(rate))
                }
            }
            for i in 0..<3 {
                var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
                    presentationTimeStamp: CMTime(value: Int64(100 * Int(rate) + i * frames), timescale: rate),
                    decodeTimeStamp: .invalid)
                var sample: CMSampleBuffer?
                XCTAssertEqual(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                    makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                    sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
                let pcm = try XCTUnwrap(sample)
                XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(pcm, blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList), noErr)
                XCTAssertEqual(CMSampleBufferSetDataReady(pcm), noErr)
                try track.append(pcm)
            }
            let done = expectation(description: "AAC finalized")
            track.finish { report in
                XCTAssertTrue(report.hasPrefix("Saved:"), report)
                XCTAssertTrue(report.contains("firstPTS=100.0"), report)
                XCTAssertTrue(report.contains("jumpsOver10ms=0"), report)
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.processingFormat.channelCount, 1)
            XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, 0.3, accuracy: 0.05)
            let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000))
            try file.read(into: decoded)
            XCTAssertTrue((0..<Int(decoded.frameLength)).contains { abs(decoded.floatChannelData![0][$0]) > 0.1 })
        }
    }
}
