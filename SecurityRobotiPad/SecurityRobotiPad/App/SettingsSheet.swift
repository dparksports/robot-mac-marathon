import SwiftUI

struct SettingsSheet: View {
    @ObservedObject private var pipeline = CapturePipeline.shared
    @ObservedObject private var arming = ArmingController.shared
    @Environment(\.dismiss) private var dismiss

    @State private var passcodeDraft = ""
    @State private var segmentMinutes = Int(RecordingStore.shared.segmentSeconds / 60)
    @State private var retentionGB = Int(RecordingStore.shared.retentionBytes / 1_000_000_000)
    @State private var showWipeConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Security") {
                    HStack {
                        TextField("New 4-digit passcode", text: $passcodeDraft)
                            .keyboardType(.numberPad)
                        Button("Save") {
                            arming.setPasscode(passcodeDraft)
                            passcodeDraft = ""
                        }
                        .disabled(passcodeDraft.count < 4)
                    }
                }

                Section("Recording") {
                    Picker("Segment length", selection: $segmentMinutes) {
                        ForEach([10, 15, 30, 60], id: \.self) { minutes in
                            Text("\(minutes) min").tag(minutes)
                        }
                    }
                    .onChange(of: segmentMinutes) { value in
                        RecordingStore.shared.segmentSeconds = TimeInterval(value * 60)
                    }

                    Picker("Retention", selection: $retentionGB) {
                        ForEach([1, 2, 5, 10], id: \.self) { gb in
                            Text("\(gb) GB").tag(gb)
                        }
                    }
                    .onChange(of: retentionGB) { value in
                        RecordingStore.shared.retentionBytes = UInt64(value) * 1_000_000_000
                        RecordingStore.shared.prune()
                    }

                    LabeledContent("Segments", value: "\(RecordingStore.shared.recordings().count)")
                    LabeledContent("Storage used",
                                   value: RecordingStore.bytesDescription(RecordingStore.shared.usedBytes()))

                    Button("Delete all recordings", role: .destructive) {
                        showWipeConfirm = true
                    }
                    .confirmationDialog("Delete all recordings?",
                                        isPresented: $showWipeConfirm,
                                        titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            RecordingStore.shared.recordings().forEach {
                                try? FileManager.default.removeItem(at: $0)
                            }
                        }
                    }
                }

                Section("Live status") {
                    LabeledContent("Recording", value: pipeline.isRecording ? "yes" : "no")
                    LabeledContent("Current segment", value: pipeline.currentSegmentName)
                    LabeledContent("Frames written", value: "\(pipeline.framesWritten)")
                    LabeledContent("Last frame", value: Self.stamp(pipeline.lastFrameAt))
                    LabeledContent("Motion score", value: "\(Int(pipeline.motionPercent))%")
                }

                Section("Armed profile") {
                    LabeledContent("Screen", value: "dark (brightness 0)")
                    LabeledContent("Capture", value: "1 fps HEVC, timestamp burned in")
                    LabeledContent("Network", value: "blocked (in-app airplane mode)")
                    LabeledContent("Watchdog", value: "restart after 12s without frames")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private static func stamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}
