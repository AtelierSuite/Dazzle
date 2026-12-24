import AVFoundation
import SwiftUI

struct NarrationRecorder: View {
    let save: (Data) -> Void
    let close: () -> Void
    @State private var recorder: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var started: Date?
    @State private var recording: Data?
    @State private var pending = false
    @State private var failed = false
    @State private var visible = false
    #if os(iOS)
    @State private var priorAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif
    @Environment(\.scenePhase) private var phase

    var body: some View {
        #if os(iOS)
        NavigationStack {
            controls
                .padding()
                .navigationTitle("Record.Narration")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel, action: close)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            if let recording {
                                save(recording)
                                close()
                            }
                        }
                        .disabled(recording == nil || started != nil)
                    }
                }
        }
        .onAppear { visible = true }
        .onChange(of: phase) { _, value in if value == .background { finish() } }
        .onDisappear {
            visible = false
            player?.stop()
            finish()
        }
        #else
        VStack(spacing: 18) {
            Text("Record.Narration").font(.headline)
            controls
            Button("Common.Cancel") { close() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .onAppear { visible = true }
        .onChange(of: phase) { _, value in if value == .background { finish() } }
        .onDisappear {
            visible = false
            player?.stop()
            finish()
        }
        #endif
    }

    private var controls: some View {
        VStack(spacing: 18) {
            if let started {
                Text(started, style: .timer).monospacedDigit().foregroundStyle(.red)
                Button("Record.Stop") { finish() }
            } else {
                if failed { Text("Record.Unavailable").foregroundStyle(.red) }
                HStack {
                    Button("Record.Start") { Task { await begin() } }.disabled(pending)
                    if let recording {
                        Button("Toolbar.Play") {
                            player = try? AVAudioPlayer(data: recording)
                            player?.play()
                        }
                        #if !os(iOS)
                        Button("Common.OK") { save(recording); close() }
                        #endif
                    }
                }
            }
        }
    }

    private func begin() async {
        pending = true
        defer { pending = false }
        failed = false
        player?.stop()
        guard await AVCaptureDevice.requestAccess(for: .audio), visible, phase != .background else { failed = true; return }
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            priorAudio = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try session.setActive(true)
            #endif
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000,
            ])
            guard recorder?.record() == true else { throw CocoaError(.fileWriteUnknown) }
            recording = nil
            started = Date()
        } catch {
            failed = true
            finish()
        }
    }

    private func finish() {
        #if os(iOS)
        defer {
            if let priorAudio {
                let session = AVAudioSession.sharedInstance()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? session.setCategory(priorAudio.0, mode: priorAudio.1, options: priorAudio.2)
                self.priorAudio = nil
            }
        }
        #endif
        guard let recorder else { return }
        recorder.stop()
        if started != nil, let data = try? Data(contentsOf: recorder.url), !data.isEmpty { recording = data } else { failed = true }
        recorder.deleteRecording()
        self.recorder = nil
        started = nil
    }
}
