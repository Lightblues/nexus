import SwiftUI
import AVFoundation

@MainActor
final class CaptureChoice: ObservableObject {
    @Published var voice = false
    @Published var app = -1
    @Published var mic = 0
    @Published var transcribe = LocalTranscription.shared.available
    @Published var forward = false
    @Published var manage = false
    var timed = false
    static let key = "recentRecordingApps"
    static func remember(_ id: String, in ids: [String]) -> [String] {
        Array(([id] + ids.filter { $0 != id }).prefix(5))
    }
}

struct RecordingSetup: View {
    @ObservedObject var choice: CaptureChoice
    let devices: [AVCaptureDevice]
    let apps: [(MeetingSource, String)]
    let recent: [String]
    let finish: (Bool) -> Void
    private let canMix = LiveMix.device != nil
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New recording").font(.title2.bold())
            Picker("Source", selection: $choice.voice) {
                Text("Meeting").tag(false)
                Text("Microphone only").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if !choice.voice {
                Picker("Application", selection: $choice.app) {
                    Text("Select a running app…").tag(-1)
                    ForEach(apps.indices, id: \.self) { i in
                        Text((recent.contains(apps[i].0.bundle) ? "Recent · " : "") + apps[i].1).tag(i)
                    }
                }
            }
            Picker("Microphone", selection: $choice.mic) {
                ForEach(devices.indices, id: \.self) { i in Text(devices[i].localizedName).tag(i) }
            }
            Text(choice.voice ? "Only the selected input is recorded. No app or screen access." :
                "Get consent first. All audio from the selected app is included. The mic records even when muted in the call. Use headphones.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Transcribe locally after recording", isOn: $choice.transcribe)
                .disabled(!LocalTranscription.shared.available)
            if !choice.voice {
                Divider()
                Toggle("Send mic + app to BlackHole 2ch", isOn: $choice.forward)
                    .disabled(!canMix || choice.manage)
                if !canMix { Text("BlackHole 2ch unavailable. Check its 48 kHz format in Audio MIDI Setup.").font(.caption) }
                Toggle("WeType auto start/stop (experimental)", isOn: $choice.manage)
                    .disabled(!canMix || !Permissions.isAccessibilityTrusted)
                    .onChange(of: choice.manage) { if $0 { choice.forward = true } }
                if !Permissions.isAccessibilityTrusted {
                    Button("Allow Accessibility for WeType…") { ProbeController.openSettings("Privacy_Accessibility") }
                }
                if choice.forward {
                    Text("Other apps can hear both tracks. Keep the call on a physical mic. Auto mode sends audio to WeType. Open its idle recorder first. It may switch mics after silence. Verify it stops.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            HStack {
                Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button("Test 60s") { choice.timed = true; finish(true) }
                    Button("Record") { finish(true) }.buttonStyle(.borderedProminent)
                }.disabled(!choice.voice && choice.app < 0)
            }
        }.padding(22).frame(width: 470, height: 460)
    }
}
