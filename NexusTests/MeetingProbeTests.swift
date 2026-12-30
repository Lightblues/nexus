import AVFoundation
import ScreenCaptureKit
import XCTest
@testable import Nexus

final class MeetingProbeTests: XCTestCase {
    func testLiveMixConvertsMonoAndStereo() throws {
        let bus = MixBus()
        for n in [1, 2] {
            let sample = try XCTUnwrap(samples(channels: n).first)
            XCTAssertTrue(bus.feed(sample, microphone: n == 1))
        }
        var stereo = [Float](repeating: 0, count: 9602)
        stereo.withUnsafeMutableBufferPointer { bus.render($0) }
        XCTAssertEqual(stereo[54], 0.3, accuracy: 0.001)
        XCTAssertEqual(stereo[9598], -0.0173, accuracy: 0.001)
        XCTAssertEqual(stereo[9600], 0)
    }

    func testWeTypeControlLabels() {
        XCTAssertTrue(RecorderPolicy.matches("结束录音", attributes: [" ", "00:12", " 结束录音\n"]))
        XCTAssertFalse(RecorderPolicy.matches("结束录音", attributes: ["分享", "是否结束录音"]))
        XCTAssertFalse(RecorderPolicy.matches("开始录音", attributes: ["继续录音"]))
    }

    func testPhysicalMicFallback() {
        XCTAssertTrue(RecorderPolicy.lostRoute(.wrong))
        XCTAssertTrue(RecorderPolicy.lostRoute(.failed))
        XCTAssertFalse(RecorderPolicy.lostRoute(.active))
        XCTAssertFalse(RecorderPolicy.lostRoute(.inactive))
    }

    func testRecorderOwnership() {
        XCTAssertTrue(RecorderPolicy.canStart(input: .inactive, idleButton: true, recording: false))
        for input in [WeTypeInput.active, .unknown, .wrong, .failed] {
            XCTAssertFalse(RecorderPolicy.canStart(input: input, idleButton: true, recording: false))
        }
        XCTAssertFalse(RecorderPolicy.canStart(input: .inactive, idleButton: true, recording: true))
        XCTAssertFalse(RecorderPolicy.canStart(input: .inactive, idleButton: false, recording: false))
        for mask in 0...7 {
            XCTAssertEqual(RecorderPolicy.canStop(rowMatches: mask & 1 != 0, buttonMatches: mask & 2 != 0,
                                                   uninterrupted: mask & 4 != 0), mask == 7)
        }
    }

    func testRestoreOnlyOwnedMicChange() {
        XCTAssertEqual(RecorderPolicy.restore(previous: "自动检测", current: "BlackHole 2ch"), "自动检测")
        XCTAssertNil(RecorderPolicy.restore(previous: "Built-in", current: "AirPods"))
        XCTAssertNil(RecorderPolicy.restore(previous: nil, current: "BlackHole 2ch"))
        XCTAssertNil(RecorderPolicy.restore(previous: "BlackHole 2ch", current: "BlackHole 2ch"))
    }

    func testWeTypeInput() {
        XCTAssertEqual(WeTypeInput.classify(nil, target: 5), .unknown)
        XCTAssertEqual(WeTypeInput.classify([5], target: nil), .unknown)
        XCTAssertEqual(WeTypeInput.classify([], target: 5), .inactive)
        XCTAssertEqual(WeTypeInput.classify([2], target: 5), .wrong)
        XCTAssertEqual(WeTypeInput.classify([2, 5], target: 5), .active)
    }

    func testLiveMix() {
        let bus = MixBus()
        bus.write([1, -1, 0.5], microphone: true)
        bus.write([-1, 0], microphone: false)
        var stereo = [Float](repeating: 9, count: 8)
        stereo.withUnsafeMutableBufferPointer { bus.render($0) }
        XCTAssertEqual(stereo, [0, 0, -0.5, -0.5, 0.25, 0.25, 0, 0])
        XCTAssertTrue(bus.heartbeat())
        XCTAssertFalse(bus.heartbeat())
        var fifo = MixFIFO()
        fifo.push(1)
        for _ in 0..<12000 { fifo.push(0) }
        XCTAssertEqual(fifo.pop(), 0)
    }

    @MainActor
    func testCapturePermissionRouting() {
        let denied = NSError(domain: SCStreamError.errorDomain, code: SCStreamError.userDeclined.rawValue)
        XCTAssertEqual(ProbeController.permissionPane(for: denied), "Privacy_ScreenCapture")
        XCTAssertEqual(ProbeController.permissionPane(for: ProbeFailure.micDenied), "Privacy_Microphone")
        XCTAssertNil(ProbeController.permissionPane(for: ProbeFailure.mic))
        XCTAssertNil(ProbeController.permissionPane(for: NSError(domain: "other", code: denied.code)))
    }

    func testSelectionRequiresUniqueExactBundle() throws {
        let source = MeetingSource(bundle: "com.tencent.wwmapp", pid: 42)
        let other = MeetingSource(bundle: source.bundle, pid: 43)
        let host = MeetingSource(bundle: "com.tencent.WeWorkMac", pid: 42)
        XCTAssertThrowsError(try source.target([other, host]) { $0 })
        XCTAssertThrowsError(try source.target([source, source]) { $0 })
        XCTAssertEqual(try source.target([other, source]) { $0 }, source)
        XCTAssertTrue(source.preferred)
    }

    func testMetersDistinguishMissingBuffersFromSilence() throws {
        let start = Date()
        var level = TrackLevel()
        let now = start.addingTimeInterval(10)
        XCTAssertEqual(level.label(at: now, since: start), "No buffers")
        level.update(0, at: now)
        XCTAssertEqual(level.label(at: now, since: start), "Quiet")
        for sample in try samples(channels: 2) {
            let peak = try XCTUnwrap(TrackLevel.peak(sample))
            XCTAssertEqual(peak, 0.3, accuracy: 0.001)
            level.update(peak, at: now)
            XCTAssertGreaterThan(level.value, 0.7)
        }
    }

    func testLibraryImport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Talk.m4a")
        let writer = ProbeTrack(file)
        for pcm in try samples(channels: 1) { try writer.append(pcm) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finish { _ in done.resume() }
        }
        let before = try Data(contentsOf: file)
        let folder = try await Recording.imported(file, in: root)
        let item = try XCTUnwrap(Recording.scan(in: root).first)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: item.id.path)[.systemFileNumber] as? NSNumber,
                       try FileManager.default.attributesOfItem(atPath: folder.path)[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(item.title, "Talk")
        XCTAssertGreaterThan(item.duration, 0.2)
        try item.rename("Review")
        XCTAssertEqual(Recording.scan(in: root).first?.title, "Review")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertGreaterThan(try AVAudioFile(forReading: item.playback).length, 0)
    }

    func testRebuildInterruptedCapture() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("mic-00000.m4a")
        let writer = ProbeTrack(file)
        for pcm in try samples(channels: 1) { try writer.append(pcm) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finish { _ in done.resume() }
        }
        let before = try Data(contentsOf: file)
        var info = CaptureManifest(bundle: "test")
        info.parts = [.init(role: "mic", name: file.lastPathComponent, start: 1, end: 1.3, jumps: 0, stats: "")]
        try info.save(in: folder)
        let item = Recording(id: folder, title: "Test", started: info.started, duration: 0.3, partial: false, interrupted: true)
        try await item.recover(before: .distantFuture)
        XCTAssertGreaterThan(try AVAudioFile(forReading: item.playback).length, 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(CaptureManifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        XCTAssertEqual(restored.state, "partial")
    }

    func testTranscriptSelection() {
        let transcript = Recording.Transcript(tracks: [:], segments: [
            .init(role: "import", start: 2, end: 4, text: "A"),
            .init(role: "import", start: 5, end: 8, text: "B")
        ])
        XCTAssertNil(transcript.active(at: 1))
        XCTAssertEqual(transcript.active(at: 2), 0)
        XCTAssertNil(transcript.active(at: 4))
        XCTAssertEqual(transcript.active(at: 6), 1)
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
            for sample in try samples(channels: channels) {
                try track.append(sample)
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

    private func samples(channels: Int, offset: Int = 0) throws -> [CMSampleBuffer] {
        var result: [CMSampleBuffer] = []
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
        for i in offset..<(offset + 3) {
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
            result.append(pcm)
        }
        return result
    }

    func testSegmentedMixRetainsDelay() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires macOS 15") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let probe = try MeetingProbe(folder: folder, bundle: "example", segmentLength: 0.2) {
            XCTFail("Capture aborted")
        }
        for sample in try samples(channels: 2) { probe.enqueue(sample, role: "remote") }
        for sample in try samples(channels: 1, offset: 2) { probe.enqueue(sample, role: "mic") }
        let report = await probe.finish(reason: "Stopped")
        XCTAssertTrue(report.contains("finished"), report)
        XCTAssertTrue(report.contains("Mic: 2 parts, app: 2 parts"), report)
        XCTAssertTrue(report.contains("review.m4a"), report)
        let file = try AVAudioFile(forReading: folder.appendingPathComponent("review.m4a"))
        XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, 0.5, accuracy: 0.05)
    }
}

extension MeetingProbeTests {
    @MainActor
    func testRecentCaptureChoices() {
        XCTAssertEqual(CaptureChoice.remember("b", in: ["a", "b", "c"]), ["b", "a", "c"])
        XCTAssertEqual(CaptureChoice.remember("f", in: ["a", "b", "c", "d", "e"]), ["f", "a", "b", "c", "d"])
    }

    @MainActor
    func testOfflineRecap() async throws {
        XCTAssertNil(WeTypeRecap.endpoint("https://example.org/wetype/voicerecorder?share_token=x"))
        XCTAssertEqual(WeTypeRecap.endpoint("https://r.qq.com/wetype/voicerecorder?share_token=x")?.path, "/wetype/api/getVoiceRecorderFrame")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let html = "<html data-recap-state='ok'><body><h1 onclick='alert()'>标题</h1><script>throw 1</script><p>正文</p></body></html>"
        let file = try await WeTypeRecap.save(html, into: folder)
        let output = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(output.contains("script"))
        XCTAssertFalse(output.contains("onclick"))
        XCTAssertTrue(output.contains("正文"))
        let md = file.deletingPathExtension().appendingPathExtension("md")
        XCTAssertTrue(try String(contentsOf: md, encoding: .utf8).contains("# 标题"))
    }

    func testSingleMicPlayback() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires macOS 15") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let probe = try MeetingProbe(folder: folder, bundle: "Voice") { XCTFail("Capture aborted") }
        for sample in try samples(channels: 1) { probe.enqueue(sample, role: "mic") }
        let report = await probe.finish(reason: "Stopped")
        XCTAssertTrue(report.contains("finished"), report)
        let file = try AVAudioFile(forReading: folder.appendingPathComponent("review.m4a"))
        XCTAssertGreaterThan(file.length, 0)
    }
}

extension MeetingProbeTests {
    func testSmartMinutes() throws {
        let link = SmartMinutes.prefix + "9999999999999999999"
        let entry = try XCTUnwrap(SmartMinutes.parse("智能纪要：Demo\n 日期：2026-01-02 11:00:00\n智能纪要文件：" + link))
        XCTAssertEqual(entry.link, link)
        XCTAssertEqual(entry.title, "Demo")
        let date = try XCTUnwrap(entry.date)
        XCTAssertEqual(ISO8601DateFormatter().string(from: date), "2026-01-02T03:00:00Z")
        func item(_ offset: Double, _ bundle: String = "com.tencent.wwmapp") -> Recording {
            Recording(id: URL(fileURLWithPath: "/demo"), title: "Demo", started: date.addingTimeInterval(offset),
                      duration: 60, partial: false, interrupted: false, sourceBundle: bundle)
        }
        XCTAssertEqual(entry.suggestion([item(648), item(0, "Voice"), item(901)]), "demo")
        XCTAssertNil(entry.suggestion([item(0), item(60)]))
        XCTAssertNil(SmartMinutes.parse(link + "&next=x"))
        XCTAssertNil(SmartMinutes.parse(link.replacingOccurrences(of: "app.work.weixin.qq.com", with: "example.com")))
        XCTAssertNil(SmartMinutes.parse(link)?.suggestion([item(0)]))
    }
}
