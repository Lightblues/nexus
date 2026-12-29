import SwiftUI
import WebKit

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum WeTypeRecap {
    static func endpoint(_ link: String) -> URL? {
        guard let valid = MeetingReview.weTypeURL(link),
              var parts = URLComponents(url: valid, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/wetype/api/getVoiceRecorderFrame"
        return parts.url
    }

    @MainActor static func fetch(_ link: String, into parent: URL) async throws -> URL {
        guard let url = endpoint(link) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        guard let html = String(data: data, encoding: .utf8), !html.contains("shr-") else {
            throw URLError(.cannotParseResponse)
        }
        return try await save(html, into: parent)
    }

    @MainActor static func save(_ html: String, into parent: URL) async throws -> URL {
        // Parse detached markup. Only rebuild passive formatting elements, never run page scripts.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let js = #"""
        const doc = new DOMParser().parseFromString(input, "text/html");
        if (doc.documentElement.dataset.recapState !== "ok") return null;
        const safe = document.createElement("main");
        function visit(node, target) {
          if(node.nodeType === 3) {target.append(node.data); return}
          if(node.nodeType !== 1) return;
          const tag = node.localName;
          if(/^(script|iframe|svg|style|object|template|noscript|form|video|audio)$/.test(tag)) return;
          const el = document.createElement(/^(div|p|h[1-6]|span|strong|b|em|i|br|section|aside|article|header|footer|main|li|ul|ol|hr|blockquote|table|thead|tbody|tr|th|td|pre|code|small|mark|time)$/.test(tag)?tag:"div");
          for(const a of ["class","id","style"]) if(node.hasAttribute(a)) el.setAttribute(a,node.getAttribute(a));
          for(const child of node.childNodes) visit(child,el);
          target.append(el);
        }
        for(const child of doc.body.childNodes) visit(child,safe);
        const css = Array.from(doc.querySelectorAll("style"),s=>s.textContent).join("\n");
        if(!safe.textContent.trim() || /<\/style/i.test(css)) return null;
        const markup = "<style>"+css+"</style>"+safe.innerHTML;
        for(const h of safe.querySelectorAll("h1,h2,h3,h4,h5,h6")) h.prepend("#".repeat(+h.localName[1])+" ");
        for(const li of safe.querySelectorAll("li")) li.prepend("- ");
        for(const e of safe.querySelectorAll("div,section,p,li,br,h1,h2,h3,h4,h5,h6,tr,header,article")) e.after("\n");
        return [markup,safe.textContent.replace(/\n\s*\n/g,"\n\n").trim()];
        """#
        let value: Any? = try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(js, arguments: ["input": html], in: nil, in: .defaultClient) { result in
                continuation.resume(with: result)
            }
        }
        guard let result = value as? [String],
              result.count == 2 else { throw URLError(.cannotParseResponse) }
        let prefix = """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        </head><body>
        """
        try Task.checkCancellation()
        let dir = parent.appendingPathComponent("WeType-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("recap.html")
        try Data((prefix + result[0] + "</body></html>").utf8).write(to: file, options: .atomic)
        try Data(result[1].utf8).write(to: dir.appendingPathComponent("recap.md"), options: .atomic)
        return file
    }
}

struct RecapSheet: View {
    let parent: URL
    @State var link: String
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var busy = false
    @State private var failed = false
    private func refresh() {
        files = ((try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("WeType-") }.map { $0.appendingPathComponent("recap.html") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }.sorted { date($0) > date($1) }
    }
    private func date(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("WeType summaries").font(.headline)
            Text("Import contacts r.qq.com. Only the summary is saved here as offline HTML and Markdown.")
            SecureField("Paste recorder share link", text: $link)
            HStack {
                Button("Import summary") {
                    busy = true
                    failed = false
                    Task {
                        defer { busy = false }
                        do {
                            let url = try await WeTypeRecap.fetch(link, into: parent)
                            link = ""
                            refresh()
                            NSWorkspace.shared.open(url)
                        } catch { failed = true }
                    }
                }.disabled(busy || WeTypeRecap.endpoint(link) == nil)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.disabled(busy)
            }
            if failed { Text("Import failed. Check the link, sharing access and network.").foregroundStyle(.red) }
            List(files, id: \.self) { file in
                HStack {
                    Text(date(file).formatted())
                    Spacer()
                    Button("HTML") { NSWorkspace.shared.open(file) }
                    Button("Markdown") { NSWorkspace.shared.activateFileViewerSelecting([file.deletingPathExtension().appendingPathComponent("recap.md")]) }
                }.buttonStyle(.borderless)
            }
        }.padding(20).frame(width: 480, height: 350).onAppear { refresh() }.interactiveDismissDisabled(busy)
    }
}
