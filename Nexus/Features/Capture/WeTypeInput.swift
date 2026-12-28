import AppKit
import CoreAudio

enum WeTypeInput: String {
    case failed = "BlackHole stopped · Local recording only"
    case inactive = "WeType idle · Start AI Recorder"
    case wrong = "WeType · Select BlackHole 2ch in Voice Input"
    case active = "WeType using BlackHole · Check live text"
    case unknown = "WeType input unknown · Check live text"

    static func classify(_ devices: [UInt32]?, target: UInt32?) -> Self {
        guard let devices, let target else { return .unknown }
        if devices.isEmpty { return .inactive }
        return devices.contains(target) ? .active : .wrong
    }

    @available(macOS 15, *)
    static func read(_ id: UInt32, _ selector: UInt32, input: Bool = false) -> [UInt32]? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == 0 else { return nil }
        if size == 0 { return [] }
        var values = [UInt32](repeating: 0, count: Int(size)/4)
        guard size % 4 == 0, AudioObjectGetPropertyData(id, &address, 0, nil, &size, &values) == 0 else { return nil }
        return Array(values.prefix(Int(size)/4))
    }

    @available(macOS 15, *)
    @MainActor
    static func current() -> Self {
        guard let processes = read(1, kAudioHardwarePropertyProcessObjectList) else { return .unknown }
        var devices = [UInt32]()
        for process in processes {
            guard let pid = read(process, kAudioProcessPropertyPID)?.first,
                  let app = NSRunningApplication(processIdentifier: Int32(bitPattern: pid)),
                  app.bundleIdentifier == "com.tencent.inputmethod.wetype" else { continue }
            guard let running = read(process, kAudioProcessPropertyIsRunningInput)?.first else { return .unknown }
            if running == 0 { continue }
            guard let ids = read(process, kAudioProcessPropertyDevices, input: true), !ids.isEmpty else { return .unknown }
            devices += ids
        }
        return classify(devices, target: LiveMix.device)
    }
}
