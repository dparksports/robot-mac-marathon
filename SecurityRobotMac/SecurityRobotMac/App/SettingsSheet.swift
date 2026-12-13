import SwiftUI

/// Settings sheet (port of the iPad `SettingsSheet`): security, detection
/// thresholds, recording mode, retention, and live status. Only reachable
/// while disarmed (the toolbar button disables itself).
struct SettingsSheet: View {
    @ObservedObject private var pipeline = CapturePipeline.shared
    @ObservedObject private var power = PowerMonitor.shared
    @ObservedObject private var arming = ArmingController.shared
    @StateObject private var currentPasscode = LocalState("")
    @StateObject private var newPasscode = LocalState("")
    @StateObject private var confirmPasscode = LocalState("")
    @StateObject private var passcodeMessage = LocalState<String?>(nil)
    @StateObject private var passcodeIsError = LocalState(false)
    @StateObject private var confirmDelete = LocalState(false)

    var body: some View {
        NavigationStack {
            Form {
                detectionSection
                alarmSection
                recordingSection
                securitySection
                statusSection
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(width: 460, height: 560)
    }

    @Environment(\.dismiss) private var dismiss

    // MARK: Detection

    private var detectionSection: some View {
        Section("Detection") {
            HStack {
                Text("Sound threshold")
                Spacer()
                Text(String(format: "%.0f dB", RecordingStore.shared.soundThresholdDB))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { RecordingStore.shared.soundThresholdDB },
                set: { RecordingStore.shared.soundThresholdDB = $0 }
            ), in: -60...(-10), step: 1)

            HStack {
                Text("Motion threshold")
                Spacer()
                Text(String(format: "%.1f%%", RecordingStore.shared.motionThresholdPercent))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { RecordingStore.shared.motionThresholdPercent },
                set: { RecordingStore.shared.motionThresholdPercent = $0 }
            ), in: 0.5...10, step: 0.5)

            HStack {
                Text("Person confidence")
                Spacer()
                Text(String(format: "%.0f%%", RecordingStore.shared.personConfidence * 100))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { RecordingStore.shared.personConfidence },
                set: { RecordingStore.shared.personConfidence = $0 }
            ), in: 0.3...0.9, step: 0.05)

            Picker("Clip length", selection: Binding(
                get: { Int(RecordingStore.shared.clipDuration) },
                set: { RecordingStore.shared.clipDuration = Double($0) }
            )) {
                Text("30 s").tag(30)
                Text("60 s").tag(60)
                Text("120 s").tag(120)
            }
        }
    }

    // MARK: Alarm

    private var alarmSection: some View {
        Section("Alarm") {
            Toggle("Notify if not disabled with passcode", isOn: Binding(
                get: { AlarmController.shared.enabled },
                set: { AlarmController.shared.enabled = $0 }
            ))
            Picker("Grace period before notification", selection: Binding(
                get: { AlarmController.shared.graceSeconds },
                set: { AlarmController.shared.graceSeconds = $0 }
            )) {
                Text("10 s").tag(10)
                Text("30 s").tag(30)
                Text("60 s").tag(60)
            }
            Text("Like a home alarm: while armed, a person/motion/sound trigger starts a countdown with a passcode banner. Enter the passcode to cancel; otherwise a notification with a photo of the moment is sent, and repeats on a cooldown until you disarm.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Recording

    private var recordingSection: some View {
        Section("Recording") {
            Picker("Mode", selection: Binding(
                get: { RecordingStore.shared.recordMode },
                set: { RecordingStore.shared.recordMode = $0 }
            )) {
                ForEach(RecordingStore.RecordMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Picker("Continuous segment length", selection: Binding(
                get: { RecordingStore.shared.segmentSeconds },
                set: { RecordingStore.shared.segmentSeconds = $0 }
            )) {
                Text("5 min").tag(300)
                Text("15 min").tag(900)
                Text("30 min").tag(1800)
                Text("60 min").tag(3600)
            }

            Picker("Retention", selection: Binding(
                get: { RecordingStore.shared.retentionBytes },
                set: { newValue in
                    RecordingStore.shared.retentionBytes = newValue
                    RecordingStore.shared.prune()
                }
            )) {
                Text("1 GB").tag(Int64(1_000_000_000))
                Text("2 GB").tag(Int64(2_000_000_000))
                Text("5 GB").tag(Int64(5_000_000_000))
                Text("10 GB").tag(Int64(10_000_000_000))
            }

            Picker("Capture fps while armed", selection: Binding(
                get: { RecordingStore.shared.armedFPS },
                set: { RecordingStore.shared.armedFPS = $0 }
            )) {
                Text("1 fps — best battery").tag(1)
                Text("2 fps — default").tag(2)
                Text("5 fps — smoothest events").tag(5)
            }

            HStack {
                Text("Storage used")
                Spacer()
                Text(RecordingStore.bytesDescription(RecordingStore.shared.usedBytes()))
                    .foregroundStyle(.secondary)
            }

            Button("Delete all recordings", role: .destructive) {
                confirmDelete.value = true
            }
            .confirmationDialog("Delete all recordings?",
                                isPresented: confirmDelete.binding,
                                titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) {
                    for session in RecordingStore.shared.sessions() {
                        try? FileManager.default.removeItem(at: session)
                    }
                }
            } message: {
                Text("Every session, segment, sidecar, and event log will be removed. This cannot be undone.")
            }
        }
    }

    // MARK: Security

    private var securitySection: some View {
        Section("Security") {
            Text("The camera passcode guards disarm and alarm cancellation. It's checked locally — nothing leaves this Mac — and it's stored only as a salted hash, never as readable digits.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if arming.passcodeIsDefault {
                Label("Default passcode (1234) is active — anyone could disarm the camera. Set your own.", systemImage: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            SecureField("Current passcode (to authorize a change)", text: currentPasscode.binding)
                .onChange(of: currentPasscode.value) { _, value in
                    currentPasscode.value = String(value.filter(\.isNumber).prefix(4))
                }
            SecureField("New 4-digit passcode", text: newPasscode.binding)
                .onChange(of: newPasscode.value) { _, value in
                    newPasscode.value = String(value.filter(\.isNumber).prefix(4))
                }
            SecureField("Confirm new passcode", text: confirmPasscode.binding)
                .onChange(of: confirmPasscode.value) { _, value in
                    confirmPasscode.value = String(value.filter(\.isNumber).prefix(4))
                }
            if let message = passcodeMessage.value {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(passcodeIsError.value ? Color.red : Color.green)
            }
            Button("Update passcode") { updatePasscode() }
        }
    }

    private func updatePasscode() {
        // Changing the code requires knowing the current one — like any
        // alarm panel. This is the one place a passcode change is possible.
        guard arming.verifyPasscode(currentPasscode.value) else {
            passcodeMessage.value = "Current passcode is incorrect"
            passcodeIsError.value = true
            return
        }
        guard newPasscode.value.count == 4 else {
            passcodeMessage.value = "New passcode must be 4 digits"
            passcodeIsError.value = true
            return
        }
        guard newPasscode.value == confirmPasscode.value else {
            passcodeMessage.value = "New passcodes don't match"
            passcodeIsError.value = true
            return
        }
        arming.setPasscode(newPasscode.value)
        passcodeMessage.value = "Passcode saved — use it to disarm and to cancel alarm notifications"
        passcodeIsError.value = false
        currentPasscode.value = ""
        newPasscode.value = ""
        confirmPasscode.value = ""
    }

    // MARK: Status

    private var statusSection: some View {
        Section("Live status") {
            HStack {
                Text("Recording")
                Spacer()
                Text(pipeline.isRecording ? pipeline.currentSegmentName : "—")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Frames written")
                Spacer()
                Text("\(pipeline.framesWritten)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Motion")
                Spacer()
                Text(String(format: "%.1f%%", pipeline.motionPercent))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Sound level")
                Spacer()
                Text(String(format: "%.0f dB", pipeline.soundDB.isFinite ? pipeline.soundDB : -160))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if power.hasBattery {
                HStack {
                    Text("Battery")
                    Spacer()
                    Text("\(power.displayLevel)%\(power.isCharging ? " · charging" : "")")
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top) {
                Text("Armed profile")
                Spacer()
                Text("Camera + mic capture while armed, clips/segments recorded, idle system sleep prevented, this app's networking gated. No live preview — the display may sleep and recording continues.")
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
            }
            Text("While disarmed the camera and mic are completely off. Recordings are stored in Application Support → SecurityRobotMac → Recordings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
