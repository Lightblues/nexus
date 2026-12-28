import XCTest
@testable import Nexus

final class MeetingReviewTests: XCTestCase {
    func testSourceAndPersistence() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var review = try MeetingReview.load(folder)
        review.notes = "Private note"
        review.reference = "https://r.qq.com/wetype/voicerecorder?share_token=test"
        let mark = MeetingReview.Highlight(.init(role: "remote", start: 65.3, end: 70, text: "决定采用 Swift"))
        review.toggle(mark)
        try review.save(folder)
        let loaded = try MeetingReview.load(folder)
        XCTAssertEqual(loaded.highlights, [mark])
        XCTAssertEqual(review.reference, loaded.reference)
        let context = MeetingReview.markdown(title: "Meeting", date: Date(), marks: loaded.highlights)
        XCTAssertTrue(context.contains("[01:05] App · 决定采用 Swift"))
        XCTAssertFalse(context.contains("share_token"))
        XCTAssertFalse(context.contains("Private note"))
        review.toggle(mark)
        XCTAssertTrue(review.highlights.isEmpty)
    }

    func testReferenceValidation() {
        let suffix = "/wetype/voicerecorder?share_token=test"
        XCTAssertNotNil(MeetingReview.weTypeURL("https://r.qq.com" + suffix))
        for prefix in ["https://r.qq.com.evil.test", "file://r.qq.com", "https://user@r.qq.com", "http://r.qq.com"] {
            XCTAssertNil(MeetingReview.weTypeURL(prefix + suffix))
        }
    }

    func testExcerptsPreserveSource() {
        let lines: [Recording.Line] = (0..<10).map { (i: Int) -> Recording.Line in
            let phrase: String = i.isMultiple(of: 2) ? "嗯" : "下一步"
            return Recording.Line(role: "mic", start: Double(i), end: Double(i) + 1, text: phrase)
        }
        XCTAssertTrue(MeetingReview.excerpts([]).isEmpty)
        XCTAssertEqual(MeetingReview.excerpts(lines).map(\.start), [1,3,5,7,9])
    }

    func testInterruptedCaptureBoundary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var info = CaptureManifest(bundle: "test")
        try info.save(in: folder)
        XCTAssertFalse(Recording.recoverable(info, folder: folder, before: .distantFuture))
        let file = folder.appendingPathComponent("mic-00000.m4a")
        try Data().write(to: file)
        info.parts = [.init(role: "mic", name: file.lastPathComponent, start: 0, end: 3, jumps: 0, stats: "")]
        XCTAssertTrue(Recording.recoverable(info, folder: folder, before: .distantFuture))
        XCTAssertFalse(Recording.recoverable(info, folder: folder, before: .distantPast))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: folder.appendingPathComponent("manifest.json"))
        XCTAssertFalse(Recording.recoverable(info, folder: folder, before: .distantFuture))
    }
}
