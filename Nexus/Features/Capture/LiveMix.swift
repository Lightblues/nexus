import AVFoundation
import CoreAudio

// Fixed capacity per input. Drop stale samples instead of building up delay.
struct MixFIFO {
    private var data = [Float](repeating: 0, count: 12000)
    private var head = 0
    private var count = 0

    mutating func push(_ value: Float) {
        if count == data.count { _ = pop() }
        data[(head + count) % data.count] = value
        count += 1
    }

    mutating func pop() -> Float {
        guard count > 0 else { return 0 }
        let value = data[head]
        head = (head + 1) % data.count
        count -= 1
        return value
    }
}

final class MixBus: @unchecked Sendable {
    private let lock = NSLock()
    private var mic = MixFIFO()
    private var app = MixFIFO()
    private var rendered = false

    func heartbeat() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let result = rendered
        rendered = false
        return result
    }

    func write(_ samples: [Float], microphone: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if microphone { for v in samples { mic.push(v) } }
        else { for v in samples { app.push(v) } }
    }

    func render(_ stereo: UnsafeMutableBufferPointer<Float>) {
        guard lock.try() else { stereo.update(repeating: 0); return }
        defer { lock.unlock() }
        rendered = true
        var i = 0
        while i + 1 < stereo.count {
            let v = min(1, max(-1, (mic.pop() + app.pop()) * 0.5))
            stereo[i] = v
            stereo[i + 1] = v
            i += 2
        }
    }
}

final class LiveMix: @unchecked Sendable {
    static let uid = "BlackHole2ch_UID"
    static var device: AudioDeviceID? {
        var key: CFString = uid as CFString
        var id: UInt32 = 0
        var size: UInt32 = 4
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        let status = withUnsafePointer(to: &key) {
            AudioObjectGetPropertyData(1, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        guard status == 0, id != 0 else { return nil }
        var format = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout.size(ofValue: format))
        address.mSelector = kAudioDevicePropertyStreamFormat
        address.mScope = kAudioDevicePropertyScopeOutput
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &format) == 0,
              format.mSampleRate == 48000, format.mChannelsPerFrame == 2,
              format.mFormatID == kAudioFormatLinearPCM, format.mBytesPerFrame == 8,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return nil }
        return id
    }

    let bus = MixBus()
    private let id: AudioDeviceID
    private var proc: AudioDeviceIOProcID?
    private var lastCheck = Date()

    init?() {
        guard let device = Self.device else { return nil }
        id = device
        guard AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil, { [bus] _, _, _, output, _ in
            let list = UnsafeMutableAudioBufferListPointer(output)
            guard list.count == 1, list[0].mNumberChannels == 2, let raw = list[0].mData else { return }
            bus.render(.init(start: raw.assumingMemoryBound(to: Float.self), count: Int(list[0].mDataByteSize)/4))
        }) == 0, let proc, AudioDeviceStart(id, proc) == 0 else { return nil }
    }

    deinit {
        if let proc {
            AudioDeviceStop(id, proc)
            AudioDeviceDestroyIOProcID(id, proc)
        }
    }

    func feed(_ sample: CMSampleBuffer, microphone: Bool) -> Bool {
        if Date().timeIntervalSince(lastCheck) > 2 {
            guard bus.heartbeat(), Self.device == id else { return false }
            lastCheck = Date()
        }
        return bus.feed(sample, microphone: microphone)
    }
}

extension MixBus {
    func feed(_ sample: CMSampleBuffer, microphone: Bool) -> Bool {
        guard let desc = sample.formatDescription,
              let f = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              f.mFormatID == kAudioFormatLinearPCM, f.mChannelsPerFrame > 0,
              f.mSampleRate <= 192000, f.mSampleRate >= 8000, sample.numSamples > 0 else { return false }
        let frames = sample.numSamples
        var mono = [Float](repeating: 0, count: frames)
        do {
            let ok = try sample.withAudioBufferList { list, _ -> Bool in
                guard !list.isEmpty else { return false }
                for buf in list {
                    let channels = Int(buf.mNumberChannels)
                    guard let raw = buf.mData, channels > 0 else { return false }
                    let bytes = UnsafeRawBufferPointer(start: raw, count: Int(buf.mDataByteSize))
                    let n = frames * channels
                    if f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32, bytes.count == n*4 {
                        let values = bytes.bindMemory(to: Float.self)
                        for i in 0..<n { mono[i/channels] += values[i] }
                    } else if f.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0, f.mBitsPerChannel == 16, bytes.count == n*2 {
                        let values = bytes.bindMemory(to: Int16.self)
                        for i in 0..<n { mono[i/channels] += Float(values[i])/32768 }
                    } else { return false }
                }
                return true
            }
            guard ok else { return false }
        } catch { return false }
        let ratio = f.mSampleRate / 48000
        let output = (0..<Int((Double(frames)/ratio).rounded())).map { i -> Float in
            let pos = Double(i)*ratio
            let j = min(Int(pos), frames-1)
            return (mono[j] + Float(pos-Double(j))*(mono[min(j+1,frames-1)]-mono[j])) / Float(f.mChannelsPerFrame)
        }
        write(output, microphone: microphone)
        return true
    }
}
