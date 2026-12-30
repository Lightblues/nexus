import SwiftUI

struct SmartMinutes: Codable, Identifiable {
    let id: String
    let title: String
    let date: Date?
    var notes = ""
    var recording: String?
    static let prefix = "https://app.work.weixin.qq.com/xweb/smartMinutes/index?meet_code="
    var link: String { Self.prefix + id }

    static func parse(_ text: String) -> Self? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func field(_ key: String) -> String? {
            for line in lines {
                let pair = line.split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
                if pair.count == 2 && pair[0].trimmingCharacters(in: .whitespaces) == key {
                    return pair[1].trimmingCharacters(in: .whitespaces)
                }
            }
            return nil
        }
        let url = field("智能纪要文件") ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.hasPrefix(prefix) else { return nil }
        let code = String(url.dropFirst(prefix.count))
        guard (1...32).contains(code.count), code.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return Self(id: code, title: field("智能纪要") ?? "WeCom smart minutes",
                    date: field("日期").flatMap { formatter.date(from: $0) })
    }

    func suggestion(_ items: [Recording]) -> String? {
        guard let date else { return nil }
        let candidates = items.filter {
            ["com.tencent.wwmapp", "com.tencent.meeting", "com.tencent.WeWorkMac"].contains($0.sourceBundle)
                && !$0.interrupted && abs($0.started.timeIntervalSince(date)) <= 900
        }
        return candidates.count == 1 ? candidates.first?.id.lastPathComponent : nil
    }
}

@MainActor
final class MinutesStore: ObservableObject {
    static let shared = MinutesStore()
    @Published private(set) var entries: [SmartMinutes] = []
    private let folder = Paths.supportDir.appendingPathComponent("SmartMinutes")
    private init() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        entries = files.compactMap { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(SmartMinutes.self, from: data),
                  SmartMinutes.parse(entry.link) != nil, file.lastPathComponent == entry.id + ".json" else { return nil }
            return entry
        }
    }

    func save(_ entry: SmartMinutes) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(entry).write(to: folder.appendingPathComponent(entry.id + ".json"), options: .atomic)
        entries = [entry] + entries.filter { $0.id != entry.id }
    }
}

struct MinutesEditor: View {
    let items: [Recording]
    @ObservedObject private var store = MinutesStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var draft: SmartMinutes?
    @State private var notes = ""
    @State private var target = ""
    @State private var failed = false

    private func select(_ entry: SmartMinutes?) {
        draft = entry
        notes = entry?.notes ?? ""
        if let entry, store.entries.contains(where: { $0.id == entry.id }) {
            target = entry.recording ?? ""
        } else { target = entry?.suggestion(items) ?? "" }
        failed = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("WeCom smart minutes").font(.headline)
                Spacer()
                Menu("Saved (\(store.entries.count))") {
                    ForEach(store.entries) { entry in
                        Button(entry.title + " · " + (entry.date?.formatted() ?? String(entry.id.suffix(6)))) {
                            input = entry.link
                            select(entry)
                        }
                    }
                }.fixedSize().disabled(store.entries.isEmpty)
            }
            Text("Paste the full WeCom share message or link. Dates use China Standard Time.")
            TextEditor(text: $input).frame(height: 80).border(Color.secondary.opacity(0.4))
                .onChange(of: input) { value in
                    let parsed = SmartMinutes.parse(value)
                    if let existing = store.entries.first(where: { $0.id == parsed?.id }) {
                        if let parsed, parsed.date != nil {
                            var updated = parsed
                            updated.notes = existing.notes
                            updated.recording = existing.recording
                            select(updated)
                        } else { select(existing) }
                    } else { select(parsed) }
                }
            if let entry = draft {
                Text(entry.title + " · " + (entry.date?.formatted() ?? "No date")).bold()
                Picker("Recording", selection: $target) {
                    Text("Save without recording").tag("")
                    if !target.isEmpty && !items.contains(where: { $0.id.lastPathComponent == target }) {
                        Text("Linked recording unavailable").tag(target)
                    }
                    ForEach(items) { item in
                        Text(item.title + " · " + item.started.formatted()).tag(item.id.lastPathComponent)
                    }
                }
                Text(entry.suggestion(items) == target ? "Suggested by start time (±15 min). Verify before saving." : "Choose a recording manually or keep a standalone note.")
                    .foregroundColor(.secondary)
                Button("Copy link for WeCom") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.link, forType: .string)
                }
                Text("Open in WeChat or WeCom. Paste the minutes below if you want an offline copy.")
                TextEditor(text: $notes).border(Color.secondary.opacity(0.4))
            } else if !input.isEmpty { Text("Expected an app.work.weixin.qq.com smart minutes link.").foregroundColor(.orange) }
            Spacer()
            if failed { Text("Could not save minutes.").foregroundColor(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    guard var entry = draft else { return }
                    entry.notes = notes
                    entry.recording = target.isEmpty ? nil : target
                    do { try store.save(entry); dismiss() } catch { failed = true }
                }.disabled(draft == nil)
            }
        }.padding(20).frame(width: 540, height: 490)
    }
}

struct LinkedMinutes: View {
    let item: Recording
    @ObservedObject private var store = MinutesStore.shared
    var body: some View {
        ForEach(store.entries.filter { $0.recording == item.id.lastPathComponent }) { entry in
            DisclosureGroup("WeCom · " + entry.title) {
                Button("Copy link for WeCom") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.link, forType: .string)
                }
                Text(entry.notes).textSelection(.enabled)
            }
        }
    }
}
