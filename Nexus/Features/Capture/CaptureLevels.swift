import AVFoundation
import SwiftUI

struct TrackLevel {
    var value = 0.0
    var received: Date?
    var audible: Date?

    mutating func update(_ peak: Double, at now: Date) {
        value = min(1, max(0, (20 * log10(max(peak, 0.000001)) + 60) / 60))
        received = now
        if value > 0 { audible = now }
    }

    func label(at now: Date, since start: Date) -> String {
        if now.timeIntervalSince(received ?? start) > 2 { return "No buffers" }
        if received == nil { return "Waiting" }
        if now.timeIntervalSince(audible ?? start) >= 8 { return "Quiet" }
        return value == 0 ? "Silent" : "\(Int(value * 60 - 60)) dB"
    }

    static func peak(_ sample: CMSampleBuffer) -> Double? {
        guard let desc = sample.formatDescription,
              let fmt = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              fmt.mFormatID == kAudioFormatLinearPCM else { return nil }
        return try? sample.withAudioBufferList { list, _ -> Double? in
            var peak = 0.0
            for buf in list {
                guard let data = buf.mData else { continue }
                let bytes = UnsafeRawBufferPointer(start: data, count: Int(buf.mDataByteSize))
                if fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0 && fmt.mBitsPerChannel == 32 {
                    for v in bytes.bindMemory(to: Float.self) { peak = max(peak, abs(Double(v))) }
                } else if fmt.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && fmt.mBitsPerChannel == 16 {
                    for v in bytes.bindMemory(to: Int16.self) { peak = max(peak, abs(Double(v)) / 32768) }
                } else { return nil }
            }
            return peak
        }
    }
}

@MainActor
final class CaptureLevels: ObservableObject {
    static let shared = CaptureLevels()
    @Published var start: Date?
    @Published var receiver: WeTypeInput?
    @Published var micOnly = false
    @Published var title = ""
    @Published var levels: [String: TrackLevel] = [:]
    @Published var change = 0
    var stop: (() -> Void)?
}

struct MeterStrip: View {
    @ObservedObject var live = CaptureLevels.shared

    var body: some View {
        if let start = live.start {
            TimelineView(.periodic(from: start, by: 0.5)) { context in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundColor(.red)
                        Text(live.title).lineLimit(1)
                        Spacer()
                        Text(start, style: .timer).monospacedDigit()
                        Button("Stop") { live.stop?() }
                    }
                    if let receiver = live.receiver {
                        Text(receiver.rawValue)
                            .font(.caption).foregroundColor(receiver == .active ? .green : .orange)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(live.micOnly ? ["mic"] : ["mic", "remote"], id: \.self) { key in
                        let level = live.levels[key] ?? TrackLevel()
                        let label = level.label(at: context.date, since: start)
                        HStack {
                            Text(key == "mic" ? "Mic" : "App").frame(width: 32, alignment: .leading)
                            ProgressView(value: label == "No buffers" ? 0 : level.value)
                                .tint(key == "mic" ? .green : .blue)
                            Text(label).foregroundColor(label == "Quiet" || label == "No buffers" ? .orange : .secondary)
                                .frame(width: 78, alignment: .trailing)
                        }.font(.caption.monospacedDigit())
                    }
                }.padding(12)
            }
        }
    }
}
