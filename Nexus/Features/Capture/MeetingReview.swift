import Foundation

struct MeetingReview: Codable {
    struct Highlight: Codable, Equatable {
        let start: Double
        let source: String
        let text: String

        init(_ line: Recording.Line) {
            start = line.start
            source = line.source
            text = line.text
        }

        var markdown: String {
            let t = Int(start)
            return String(format: "- [%02d:%02d] ", t / 60, t % 60) + source + " · " + text
        }
    }

    var highlights: [Highlight] = []
    var notes = ""
    var reference = ""

    static func weTypeURL(_ value: String) -> URL? {
        guard let c = URLComponents(string: value),
              c.scheme == "https", c.host == "r.qq.com", c.port == nil,
              c.user == nil, c.password == nil, c.fragment == nil,
              c.path == "/wetype/voicerecorder",
              let items = c.queryItems, items.count == 1, items[0].name == "share_token",
              let token = items[0].value, !token.isEmpty else { return nil }
        return c.url
    }

    static func load(_ folder: URL) throws -> Self {
        let file = folder.appendingPathComponent("review.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func save(_ folder: URL) throws {
        let file = folder.appendingPathComponent("review.json")
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    mutating func toggle(_ mark: Highlight) {
        if let i = highlights.firstIndex(of: mark) { highlights.remove(at: i) }
        else { highlights.append(mark); highlights.sort { $0.start < $1.start } }
    }

    // Cover the entire meeting, preferring explicit commitments in each section.
    static func excerpts(_ lines: [Recording.Line]) -> [Highlight] {
        let count = min(5, lines.count)
        let cues = ["决定", "结论", "需要", "负责", "下一步", "计划", "确认", "deadline", "agreed", "next step"]
        func score(_ line: Recording.Line) -> Int {
            let text = line.text.lowercased()
            return min(80, text.count) + cues.filter { text.contains($0) }.count * 100
        }
        return (0..<count).compactMap { index in
            let part = lines[(index * lines.count / count)..<((index + 1) * lines.count / count)]
            return part.max { score($0) < score($1) }.map(Highlight.init)
        }
    }

    static func markdown(title: String, date: Date, marks: [Highlight]) -> String {
        (["## " + title, date.formatted(date: .numeric, time: .shortened), ""] + marks.map(\.markdown))
            .joined(separator: "\n")
    }
}
