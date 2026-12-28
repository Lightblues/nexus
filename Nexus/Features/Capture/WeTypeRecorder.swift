import AppKit
import ApplicationServices

enum RecorderPolicy {
    static func restore(previous: String?, current: String?) -> String? {
        guard let previous, !previous.isEmpty, current == "BlackHole 2ch", previous != current else { return nil }
        return previous
    }

    static func canStart(input: WeTypeInput, idleButton: Bool, recording: Bool) -> Bool {
        input == .inactive && idleButton && !recording
    }

    static func matches(_ label: String, attributes: [String]) -> Bool {
        attributes.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == label }
    }

    static func lostRoute(_ input: WeTypeInput) -> Bool {
        input == .wrong || input == .failed
    }

    static func canStop(rowMatches: Bool, buttonMatches: Bool, uninterrupted: Bool) -> Bool {
        rowMatches && buttonMatches && uninterrupted
    }
}

/// WeType 3.x Chinese UI. No private URLs, preference writes or global shortcuts.
@available(macOS 15, *)
@MainActor
final class WeTypeRecorder {
    private let hole = "BlackHole 2ch"
    private var previous: String?
    private var session: AXUIElement?
    private var stopButton: AXUIElement?
    private var uninterrupted = true
    private var started = false

    private var cleanup: Task<String, Never>?

    func observe(_ input: WeTypeInput) {
        if started && !finished && cleanup == nil && RecorderPolicy.lostRoute(input) {
            issue = "WeType input changed. Automatic recording interrupted."
            cleanup = Task { [weak self] in
                guard let self else { return "" }
                let note = await self.endSession()
                if !note.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Check WeType now"
                    alert.informativeText = note
                    alert.runModal()
                }
                return note
            }
        }
        // Reused table rows alone cannot identify a manually restarted session.
        if started && !finished && input == .inactive { uninterrupted = false }
    }
    private var settings: AXUIElement?
    private var owner: NSRunningApplication?
    // The recorder replaces its window when entering live mode.
    private var recorder: AXUIElement? {
        guard let owner, !owner.isTerminated else { return nil }
        return window(owner, title: "录音笔")
    }
    private var issue = ""
    private var finished = false

    private func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func text(_ e: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let s: String = attribute(e, key), !s.isEmpty { return s }
        }
        return ""
    }

    private func role(_ e: AXUIElement) -> String { attribute(e, kAXRoleAttribute) ?? "" }

    // Skip generated web pages and transcript text areas. Bound work on a stale tree.
    private func nodes(_ root: AXUIElement?) -> [AXUIElement] {
        guard let root else { return [] }
        var pending = [root], result = [AXUIElement]()
        while let e = pending.popLast(), result.count < 600 {
            result.append(e)
            if ["AXWebArea", "AXTextArea", "AXStaticText", "AXButton"].contains(role(e)) { continue }
            let children: [AXUIElement] = attribute(e, kAXChildrenAttribute) ?? []
            pending.append(contentsOf: children.reversed())
        }
        return result
    }

    private func window(_ app: NSRunningApplication, title: String? = nil) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        if app.bundleIdentifier == "com.tencent.WeTypeSettings" {
            _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
        return windows.first { title == nil || text($0) == title }
    }

    private func control(_ label: String) -> AXUIElement? {
        // Some icon buttons have a blank title and expose their label only
        // through AXHelp or AXDescription. Never guess by button position.
        let keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
                    kAXValueAttribute, "AXLabel", "AXIdentifier"]
        let buttons = nodes(recorder).filter { e in
            guard role(e) == "AXButton" else { return false }
            let labels: [String] = keys.compactMap { attribute(e, $0) }
            return RecorderPolicy.matches(label, attributes: labels)
        }
        return buttons.count == 1 ? buttons.first : nil
    }

    private func marker() -> AXUIElement? {
        nodes(recorder).first { role($0) == "AXRow" && nodes($0).contains { text($0).hasSuffix("录音中") } }
    }

    private func wait(_ test: () -> Bool) async -> Bool {
        for _ in 0..<14 {
            if test() { return true }
            try? await Task.sleep(for: .milliseconds(180))
        }
        return test()
    }

    private func press(_ e: AXUIElement) -> Bool {
        AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }

    // Flutter exposes the device picker as an image. Only click a verified
    // element in the active settings process, never a global screen coordinate.
    private func select(_ e: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.tencent.WeTypeSettings" else { return false }
        if press(e) { return true }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let pos: AXValue = attribute(e, kAXPositionAttribute),
              let size: AXValue = attribute(e, kAXSizeAttribute) else { return false }
        var point = CGPoint.zero, bounds = CGSize.zero
        guard AXValueGetValue(pos, .cgPoint, &point), AXValueGetValue(size, .cgSize, &bounds),
              bounds.width > 0, bounds.height > 0 else { return false }
        point.x += bounds.width / 2
        point.y += bounds.height / 2
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, CFEqual(hit, e) || nodes(e).contains(where: { CFEqual($0, hit) }) else { return false }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.postToPid(pid)
        }
        return true
    }

    private func picker() -> AXUIElement? {
        let items = nodes(settings)
        guard let idx = items.firstIndex(where: { text($0).hasPrefix("麦克风") }) else { return nil }
        // Flutter may insert an unlabeled group before the device image.
        for item in items.dropFirst(idx + 1).prefix(3) {
            if role(item) == "AXImage" { return item }
            if role(item) != "AXGroup" || !text(item).isEmpty { break }
        }
        return nil
    }

    private func option(_ name: String) -> AXUIElement? {
        let matches = nodes(settings).filter { role($0) == "AXStaticText" && text($0) == name }
        return matches.count == 1 ? matches.first : nil
    }

    private func openSettings() async -> Bool {
        let url = URL(fileURLWithPath: "/Library/Input Methods/WeType.app/Contents/MacOS/WeTypeSettings.app")
        guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()),
              app.bundleIdentifier == "com.tencent.WeTypeSettings" else { return false }
        app.unhide()
        app.activate()
        guard await wait({ settings = window(app); return nodes(settings).count > 8 }) else { return false }
        if picker() == nil {
            guard let tab = nodes(settings).last(where: { text($0) == "语音输入" }), select(tab) else { return false }
        }
        return await wait { picker() != nil }
    }

    private func change(to name: String) async -> Bool {
        guard let item = picker() else { return false }
        if text(item) == name && option(hole) == nil { return true }
        if option(hole) == nil {
            guard select(item), await wait({ option(hole) != nil }) else { return false }
        }
        guard let target = option(name), select(target),
              await wait({ picker().map(text) == name }) else { return false }
        // The picker stays open after selection. Closing Settings dismisses
        // the preview. Verify the persisted value in a new window.
        closeSettings()
        try? await Task.sleep(for: .milliseconds(1200))
        guard await openSettings() else { return false }
        return option(hole) == nil && picker().map(text) == name
    }

    private func closeSettings() {
        if let settings, let close: AXUIElement = attribute(settings, kAXCloseButtonAttribute) { _ = press(close) }
    }

    func start(allowed: () -> Bool) async {
        let front = NSWorkspace.shared.frontmostApplication
        defer { front?.activate() }
        issue = "Open the WeType recorder (录音笔), leave it idle and allow Accessibility."
        guard Permissions.isAccessibilityTrusted, allowed(), WeTypeInput.current() == .inactive,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.tencent.inputmethod.wetype")
                .first(where: { window($0, title: "录音笔") != nil }) else { return }
        owner = app
        guard RecorderPolicy.canStart(input: WeTypeInput.current(), idleButton: control("开始录音") != nil,
                                      recording: marker() != nil) else { return }
        issue = "Check WeType Voice Input and select BlackHole 2ch."
        guard await openSettings(), let original = picker().map(text), !original.isEmpty else { return }
        previous = original
        guard allowed(), await change(to: hole) else { closeSettings(); return }
        closeSettings()
        try? await Task.sleep(for: .milliseconds(800))
        issue = "WeType was not started. Check the recorder window."
        guard await wait({ WeTypeInput.current() == .inactive }), allowed(),
              let button = control("开始录音"), marker() == nil, press(button) else { return }
        started = true
        issue = "Check WeType manually. Its active input or recording could not be verified."
        guard await wait({ control("结束录音") != nil && marker() != nil }) else {
            // Roll back only the transition just requested, before yielding control.
            if let stop = control("结束录音"), control("开始录音") == nil {
                _ = press(stop)
                _ = await wait { control("开始录音") != nil }
            }
            return
        }
        session = marker()
        stopButton = control("结束录音")
        guard await wait({ WeTypeInput.current() == .active }) else { return }
        try? await Task.sleep(for: .milliseconds(650))
        guard WeTypeInput.current() == .active else { return }
        issue = ""
    }

    var problem: String { issue }

    func finish() async -> String {
        if let cleanup { return await cleanup.value }
        return await endSession()
    }

    private func endSession() async -> String {
        if finished { return issue }
        finished = true
        let front = NSWorkspace.shared.frontmostApplication
        defer { front?.activate() }
        if started {
            if control("结束录音") == nil && control("开始录音") == nil, let session,
               let current = marker(), CFEqual(session, current), let back = control("返回") {
                _ = press(back)
                _ = await wait { control("结束录音") != nil }
            }
            if let stop = control("结束录音") {
                guard let session, let current = marker(), let stopButton,
                      RecorderPolicy.canStop(rowMatches: CFEqual(session, current),
                                             buttonMatches: CFEqual(stopButton, stop), uninterrupted: uninterrupted),
                      press(stop),
                      await wait({ control("开始录音") != nil }) else {
                    issue = "WeType session changed or unavailable. It may still be recording. Check and stop it manually."
                    return issue
                }
            } else if control("开始录音") == nil {
                issue = "WeType may still be recording ambient sound. Stop it manually and check its microphone now."
                return issue
            }
        }
        if let previous, previous != hole {
            let opened = await openSettings()
            defer { closeSettings() }
            if !opened || picker() == nil {
                issue += " Restore the WeType microphone manually."
            } else if let restore = RecorderPolicy.restore(previous: previous, current: picker().map(text)),
                      !(await change(to: restore)) {
                issue += " Restore the WeType microphone manually."
            }
        }
        return issue
    }
}
