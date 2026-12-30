import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct RecordingLibrary: View {
    @ObservedObject private var probe = ProbeController.shared
    @ObservedObject private var live = CaptureLevels.shared
    @ObservedObject private var ai = MeetingAI.shared
    @ObservedObject private var asr = LocalTranscription.shared
    @State private var items: [Recording] = []
    @State private var selection: URL?
    @State private var search = ""
    @State private var importing = false
    @State private var recaps = false
    @State private var minutes = false
    @State private var message: String?
    @State private var rename: String = ""
    @State private var editing = false
    @State private var trash = false
    @State private var recovering: URL?
    @State private var replace = false
    @State private var hits = Set<URL>()
    private var matching: [Recording] {
        items.filter { search.isEmpty || hits.contains($0.id) || $0.title.localizedCaseInsensitiveContains(search) }
    }
    private var current: Recording? { matching.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            MeterStrip()
            if #available(macOS 15, *), let pane = probe.blockedPane {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text("Allow " + ProbeController.permissionName(pane) + " to record meetings.")
                    Spacer()
                    Button("Open Settings…") { ProbeController.openSettings(pane) }
                }.padding(12).background(Color.orange.opacity(0.1))
            }
            HStack {
                TextField("Search titles and transcripts", text: $search).textFieldStyle(.roundedBorder)
                if #available(macOS 15, *), live.start == nil {
                    Button { probe.toggle() } label: {
                        Label(probe.label, systemImage: "record.circle")
                    }.buttonStyle(.borderedProminent).disabled(!probe.idle)
                }
                MeetingSetup()
                if importing { ProgressView().controlSize(.small) }
                Menu("Import…") {
                    Button("Audio or video…") { pick() }
                    Button("WeType summaries…") { recaps = true }
                    Button("WeCom smart minutes…") { minutes = true }
                }.fixedSize()
                    .disabled(importing)
            }.padding(12)
            Divider()
            HSplitView {
                List(matching, selection: $selection) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).fontWeight(.medium).lineLimit(2)
                        Text(item.started.formatted(date: .abbreviated, time: .shortened))
                        HStack {
                            Text(clock(item.duration))
                            if item.interrupted { Text("Interrupted").foregroundColor(.orange) }
                            if item.needsRetry && !asr.pending.contains(item.id.path) { Text("Retry ASR").foregroundColor(.orange) }
                            if item.partial { Text("Partial").foregroundColor(.orange) }
                            if asr.pending.contains(item.id.path) { ProgressView().controlSize(.small) }
                        }
                    }.font(.callout).padding(.vertical, 6)
                }.frame(minWidth: 145, idealWidth: 215, maxWidth: 320)
                if let item = current {
                    VStack(spacing: 0) {
                        HStack {
                            Text(item.title).font(.headline).lineLimit(1)
                            Spacer()
                            Button { NSWorkspace.shared.open(item.id) } label: { Image(systemName: "folder") }
                                .help("Reveal files")
                            Menu {
                                Button("Rename…") { rename = item.title; editing = true }
                                Button("Move to Trash…") { trash = true }.disabled(asr.pending.contains(item.id.path) || recovering == item.id || ai.folder == item.id)
                            } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
                        }.padding(12)
                        if item.interrupted {
                            VStack(spacing: 10) {
                                Text("Recording interrupted").font(.headline)
                                Text("Rebuild playback from saved segments. The last unfinished segment may be missing.").foregroundColor(.secondary)
                                Button("Recover saved audio") {
                                    recovering = item.id
                                    Task {
                                        defer { recovering = nil; refresh() }
                                        do { try await item.recover() }
                                        catch { message = error.localizedDescription }
                                    }
                                }.disabled(recovering != nil || live.start != nil)
                                if recovering == item.id { ProgressView() }
                            }.padding()
                        } else {
                            RecordingDetail(item: item, query: item.title.localizedCaseInsensitiveContains(search) ? "" : search, replace: $replace).id(item.id)
                        }
                    }.frame(minWidth: 290, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform").font(.largeTitle)
                        Text(items.isEmpty ? "Record a voice note or meeting, or import a file" : "Select a recording")
                    }.foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sheet(isPresented: $minutes) { MinutesEditor(items: items) }
        .sheet(isPresented: $recaps) { RecapSheet(parent: Paths.supportDir.appendingPathComponent("Recaps"), link: "") }
        .onAppear { refresh(); probe.refreshAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            probe.refreshAccess()
        }
        .task(id: SearchKey(query: search, ids: items.map(\.id), revision: live.change)) {
            let term = search
            if term.isEmpty { hits = []; return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let snapshot = items
            let found = await Task.detached(priority: .utility) {
                Set(snapshot.compactMap { item -> URL? in
                    guard item.transcript()?.segments.contains(where: { $0.text.localizedCaseInsensitiveContains(term) }) == true else { return nil }
                    return item.id
                })
            }.value
            guard !Task.isCancelled else { return }
            hits = found
            if current == nil { selection = matching.first?.id }
        }
        .onChange(of: live.change) { _ in refresh() }
        .onChange(of: search) { _ in hits = []; if current == nil { selection = matching.first?.id } }
        .alert("Rename recording", isPresented: $editing) {
            TextField("Title", text: $rename)
            Button("Save") {
                do { try current?.rename(rename.trimmingCharacters(in: .whitespacesAndNewlines)); refresh() }
                catch { message = error.localizedDescription }
            }.disabled(rename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move recording and transcript to Trash?", isPresented: $trash) {
            Button("Move to Trash", role: .destructive) {
                guard let item = current, !asr.pending.contains(item.id.path) else { return }
                do { try FileManager.default.trashItem(at: item.id, resultingItemURL: nil); refresh() }
                catch { message = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The original imported file will stay in place.") }
        .alert("Replace the generated transcript and any edits?", isPresented: $replace) {
            Button("Replace", role: .destructive) { if let item = current { asr.submit(item.id) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Recording library", isPresented: Binding(get: { message != nil }, set: { _ in message = nil })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
    }

    private func refresh() {
        items = Recording.scan()
        if current == nil { selection = matching.first?.id }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Save an audio copy in Nexus and transcribe locally if available."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let folder = try await Recording.imported(file)
                search = ""
                refresh()
                selection = items.first { $0.id.lastPathComponent == folder.lastPathComponent }?.id
                if asr.available { asr.submit(folder) }
            } catch { message = error.localizedDescription }
        }
    }
}

private func clock(_ seconds: Double) -> String {
    let t = Int(max(0, seconds))
    return String(format: "%02d:%02d", t / 60, t % 60)
}

private struct SearchKey: Equatable {
    let query: String
    let ids: [URL]
    let revision: Int
}

private struct RecordingDetail: View {
    let item: Recording
    let query: String
    @Binding var replace: Bool
    @ObservedObject private var live = CaptureLevels.shared
    @ObservedObject private var ai = MeetingAI.shared
    @ObservedObject private var asr = LocalTranscription.shared
    @State private var player: AVAudioPlayer?
    @State private var position: Double = 0
    @State private var playing = false
    @State private var transcript: Recording.Transcript?
    @State private var follow = true
    private var active: Int? { transcript?.active(at: position) }
    private var busy: Bool { asr.pending.contains(item.id.path) }

    var body: some View {
        VStack(spacing: 0) {
            if let player {
                HStack {
                    Button {
                        if playing { player.pause(); playing = false }
                        else { play(from: position >= player.duration ? 0 : position) }
                    } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                    Text(clock(position))
                    Slider(value: Binding(get: { position }, set: { position = $0; player.currentTime = $0 }),
                           in: 0...max(0.01, player.duration))
                    Text(clock(player.duration))
                    Picker("Speed", selection: $speed) {
                        ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                            Text(String(format: "%g×", rate)).tag(rate)
                        }
                    }.labelsHidden().frame(width: 74).onChange(of: speed) { player.rate = $0 }
                }.monospacedDigit().padding(12)
            } else { Text("Playback unavailable · Check source files").foregroundColor(.secondary) }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Transcribing…") }
                else if asr.available {
                    Button(transcript == nil ? "Transcribe" : "Transcribe again") {
                        if transcript == nil { asr.submit(item.id) } else { replace = true }
                    }.disabled(ai.folder == item.id)
                } else { Text("ASR unavailable") }
                Spacer()
                if transcript != nil {
                    Toggle("Follow", isOn: $follow)
                    Button("Markdown") { NSWorkspace.shared.open(item.markdown) }.disabled(!FileManager.default.fileExists(atPath: item.markdown.path))
                }
            }.controlSize(.small).padding(10)
            if !busy && (asr.failed.contains(item.id.path) || item.needsRetry) { Text("Transcription interrupted or failed. Check the local runtime and retry.").foregroundColor(.orange) }
            reviewPane
        }
        .sheet(isPresented: $linkedRecaps) { RecapSheet(parent: item.id, link: review.reference) }
        .sheet(isPresented: $editingReview) { editor }
        .alert("Meeting notes", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
        .onAppear {
            player = try? AVAudioPlayer(contentsOf: item.playback)
            player?.enableRate = true
            do { review = try MeetingReview.load(item.id) }
            catch { readOnly = true; failure = error.localizedDescription }
            loadTranscript()
        }
        .onChange(of: query) { _ in tab = .transcript }
        .onChange(of: live.change) { _ in loadTranscript() }
        .onDisappear { player?.stop(); playing = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notice in
            if (notice.object as? NSWindow)?.title == MainRoute.recordings.label {
                player?.pause()
                playing = false
            }
        }
        .onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
            guard playing, let player else { return }
            playing = player.isPlaying
            position = playing ? player.currentTime : player.duration
        }
    }

    enum Section: String, CaseIterable {
        case overview = "Overview", transcript = "Transcript", highlights = "Highlights"
    }
    @State private var tab: Section = .overview
    @State private var speed: Float = 1
    @State private var review = MeetingReview()
    @State private var linkedRecaps = false
    @State private var draft = MeetingReview()
    @State private var editingReview = false
    @State private var readOnly = false
    @State private var failure: String?
    @State private var draftAI: MeetingDraft?
    @State private var overview: [MeetingReview.Highlight] = []

    private var results: [MeetingReview.Highlight] {
        let lines = transcript?.segments ?? []
        if tab == .highlights { return review.highlights }
        if tab == .overview { return overview }
        return lines.filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) }.map(MeetingReview.Highlight.init)
    }

    private func loadTranscript() {
        transcript = item.transcript()
        draftAI = MeetingDraft.load(item.id)
        overview = MeetingReview.excerpts(transcript?.segments ?? [])
        if !query.isEmpty { tab = .transcript }
    }

    private func save(_ updated: MeetingReview) {
        do {
            try updated.save(item.id)
            review = updated
            editingReview = false
        } catch { failure = error.localizedDescription }
    }

    private func copy(_ marks: [MeetingReview.Highlight]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MeetingReview.markdown(title: item.title, date: item.started, marks: marks), forType: .string)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Meeting notes").font(.headline)
            TextEditor(text: $draft.notes).border(Color.secondary.opacity(0.3))
            TextField("WeType summary link (optional)", text: $draft.reference)
            Text("Paste an existing r.qq.com recorder link. Anyone with it may have access. Stored locally and excluded from copied excerpts.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { editingReview = false }.keyboardShortcut(.cancelAction)
                Button("Save") { save(draft) }.keyboardShortcut(.defaultAction)
                    .disabled(!draft.reference.isEmpty && MeetingReview.weTypeURL(draft.reference) == nil)
            }
        }.padding(20).frame(width: 450, height: 320)
    }

    @ViewBuilder private var overviewHeader: some View {
        LinkedMinutes(item: item)
        HStack {
            Button("Edit notes & link…") { draft = review; editingReview = true }.disabled(readOnly)
            Button("WeType…") { linkedRecaps = true }
            if let url = MeetingReview.weTypeURL(review.reference) {
                Link("WeType ↗", destination: url)
            }
        }
        if !review.notes.isEmpty { Text(review.notes).textSelection(.enabled).padding(.vertical, 6) }
        if let transcript {
            Divider()
            HStack {
                Text("AI draft").font(.headline)
                Spacer()
                if ai.ready {
                    Button(draftAI == nil ? "Summarize locally" : "Regenerate") { ai.generate(item.id) }
                        .disabled(ai.busy || busy || transcript.segments.isEmpty)
                } else { Text("Install via Local AI").foregroundColor(.secondary) }
            }.padding(.vertical, 6)
            if let draftAI {
                Text("Qwen3 · Check claims against the audio").font(.caption).foregroundColor(.secondary)
                ForEach(draftAI.claims.indices, id: \.self) { i in
                    let claim = draftAI.claims[i]
                    if transcript.segments.indices.contains(claim.index) {
                        let line = transcript.segments[claim.index]
                        HStack(alignment: .top) {
                            Button(clock(line.start)) { play(from: line.start) }
                                .buttonStyle(.link).disabled(player == nil).help(line.text)
                            Text(claim.kind).font(.caption).foregroundColor(.secondary)
                            Text(claim.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 4)
                    }
                }
            }
            Divider()
            ForEach(transcript.tracks.keys.sorted(), id: \.self) { role in
                Text("\(role.capitalized) · \(transcript.tracks[role] ?? "")").font(.caption).foregroundColor(.secondary)
            }
            Text("Key excerpts · Selected locally from the transcript")
                .font(.caption).foregroundColor(.secondary).padding(.top, 6)
        }
    }

    private func row(_ mark: MeetingReview.Highlight, selected: Bool) -> some View {
        let marked = review.highlights.contains(mark)
        return HStack(alignment: .top, spacing: 6) {
            Button { play(from: mark.start) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(clock(mark.start))   \(mark.source)").font(.caption.monospacedDigit()).foregroundColor(.accentColor)
                    Text(mark.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.disabled(player == nil)
            Button { copy([mark]) } label: { Image(systemName: "doc.on.doc") }.help("Copy with source and timestamp")
            Button {
                var updated = review
                updated.toggle(mark)
                save(updated)
            } label: { Image(systemName: marked ? "bookmark.fill" : "bookmark") }
                .help(marked ? "Remove highlight" : "Save highlight").disabled(readOnly)
        }.buttonStyle(.plain).padding(9)
            .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
    }

    private var reviewPane: some View {
        let marks = results
        let currentStart = active.flatMap { transcript?.segments[$0].start }
        return VStack(spacing: 0) {
            Picker("Review", selection: $tab) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 10)
            if !marks.isEmpty {
                HStack {
                    Text(marks.count == 1 ? "1 segment" : "\(marks.count) segments").foregroundColor(.secondary)
                    Spacer()
                    Button(marks.count == 1 ? "Copy excerpt" : "Copy \(marks.count) excerpts") { copy(marks) }
                }.font(.caption).padding(10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        if tab == .overview { overviewHeader }
                        if marks.isEmpty && !busy {
                            Text(tab == .highlights ? "Bookmark a passage to keep it here." :
                                (transcript == nil ? "No transcript yet" : "No matching passages"))
                                .foregroundColor(.secondary)
                        }
                        ForEach(marks.indices, id: \.self) { i in
                            row(marks[i], selected: currentStart == marks[i].start).id(i)
                        }
                    }.padding(10)
                }.onChange(of: active) { i in
                    if tab == .transcript && query.isEmpty && follow && playing, let i { proxy.scrollTo(i, anchor: .center) }
                }.onChange(of: tab) { _ in proxy.scrollTo(0, anchor: .top) }
            }
        }
    }

    private func play(from time: Double) {
        guard let player else { return }
        player.currentTime = time
        position = time
        player.rate = speed
        playing = player.play()
    }
}
