import SwiftUI

/// Live monitoring tab: camera preview with person boxes, motion %, sound
/// meter, live event feed, and the arm/disarm controls.
struct LiveView: View {
    @ObservedObject private var pipeline = CapturePipeline.shared
    @ObservedObject private var arming = ArmingController.shared
    @ObservedObject private var feed = EventFeed.shared
    @ObservedObject private var network = NetworkGate.shared
    @StateObject private var showingSettings = LocalState(false)
    @StateObject private var passcodeEntry = LocalState("")

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            Divider()

            ZStack {
                GeometryReader { geometry in
                    CameraPreviewView(session: pipeline.session)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    PersonOverlayView(boxes: pipeline.personBoxes,
                                      videoSize: pipeline.videoDimensions)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if arming.state == .countdown {
                    CountdownOverlay(remaining: arming.countdownRemaining)
                }
                if arming.state == .disarmed && !pipeline.cameraAvailable {
                    noCameraNotice
                }
            }
            .frame(maxHeight: .infinity)

            Divider()
            metersRow
            Divider()
            eventFeed
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                armControls
                settingsButton
            }
        }
        .sheet(isPresented: showingSettings.binding) { SettingsSheet() }
        .sheet(isPresented: passcodeBinding) { PasscodeSheet(entry: passcodeEntry.binding) }
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(arming.state == .armed ? Color.red : Color.green)
                .frame(width: 10, height: 10)
            Text(arming.state == .armed ? "ARMED" : "DISARMED")
                .font(.headline.weight(.bold))
                .foregroundStyle(arming.state == .armed ? Color.red : Color.green)

            if pipeline.isRecording {
                Label(pipeline.currentSegmentName, systemImage: "record.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
            }

            if arming.state == .armed && network.blocked {
                Label("network gated", systemImage: "network.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if pipeline.framesWritten > 0 {
                Text("\(pipeline.framesWritten) frames")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let last = pipeline.lastFrameAt {
                Text("last frame \(last.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var noCameraNotice: some View {
        VStack(spacing: 8) {
            Image(systemName: "video.slash")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(pipeline.permissionGranted
                 ? "No camera available"
                 : "Camera permission required — allow access in System Settings → Privacy & Security → Camera")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(40)
    }

    // MARK: Meters

    private var metersRow: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Sound")
                        .font(.caption.weight(.semibold))
                    Text(String(format: "%.0f dB", pipeline.soundDB.isFinite ? pipeline.soundDB : -160))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                SoundMeterView(db: pipeline.soundDB,
                               threshold: RecordingStore.shared.soundThresholdDB)
            }
            .frame(maxWidth: 260)

            HStack(spacing: 6) {
                Image(systemName: "motion")
                    .foregroundStyle(pipeline.motionPercent >= RecordingStore.shared.motionThresholdPercent ? Color.orange : Color.secondary)
                Text("Motion")
                    .font(.caption.weight(.semibold))
                Text(String(format: "%.1f%%", pipeline.motionPercent))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Image(systemName: "person.fill")
                    .foregroundStyle(pipeline.personBoxes.isEmpty ? Color.secondary : Color.green)
                Text("Person")
                    .font(.caption.weight(.semibold))
                Text(pipeline.personBoxes.isEmpty ? "none" : "\(pipeline.personBoxes.count) detected")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(RecordingStore.shared.recordMode.label)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Event feed

    private var eventFeed: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Events")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            if feed.recent.isEmpty {
                Text(arming.state == .armed
                     ? "Armed — listening for person, motion, and sound triggers…"
                     : "No events. Arm to start monitoring.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            } else {
                List(feed.recent) { event in
                    EventRow(event: event)
                }
                .listStyle(.inset)
            }
        }
        .frame(height: feed.recent.isEmpty ? 90 : 200)
    }

    // MARK: Toolbar

    @ViewBuilder
    private var armControls: some View {
        switch arming.state {
        case .disarmed:
            Button {
                arming.arm()
            } label: {
                Label("ARM", systemImage: "lock.fill")
                    .foregroundStyle(.red)
            }
            .disabled(!pipeline.cameraAvailable)
            .help("Start security monitoring and recording")
        case .countdown:
            Button("Cancel arming") { arming.cancelCountdown() }
        case .armed:
            Button {
                passcodeEntry.value = ""
                arming.beginDisarm()
            } label: {
                Label("DISARM", systemImage: "lock.open")
            }
        case .awaitingPasscode:
            EmptyView()
        }
    }

    private var settingsButton: some View {
        Button {
            showingSettings.value = true
        } label: {
            Image(systemName: "gearshape")
        }
        .disabled(arming.state != .disarmed)
        .help("Settings (disabled while armed)")
    }

    private var passcodeBinding: Binding<Bool> {
        Binding(get: { arming.state == .awaitingPasscode },
                set: { shown in
                    if !shown, arming.state == .awaitingPasscode {
                        arming.cancelDisarm()
                    }
                })
    }
}

// MARK: - Countdown overlay

struct CountdownOverlay: View {
    let remaining: Int

    var body: some View {
        ZStack {
            Color(white: 0.05).opacity(0.92)
            VStack(spacing: 12) {
                Text("ARMING")
                    .font(.title.weight(.heavy))
                    .foregroundStyle(.red)
                Text("\(remaining)")
                    .font(.system(size: 110, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text("Click anywhere to cancel")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { ArmingController.shared.cancelCountdown() }
    }
}

// MARK: - Passcode sheet

struct PasscodeSheet: View {
    @Binding var entry: String
    @ObservedObject private var arming = ArmingController.shared
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("Enter passcode to disarm")
                .font(.headline)
            SecureField("Passcode", text: $entry)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit(submit)
            if arming.passcodeError {
                Text("Wrong passcode")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") {
                    arming.cancelDisarm()
                    entry = ""
                }
                .keyboardShortcut(.cancelAction)
                Button("Disarm") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(entry.count < 4)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear { fieldFocused = true }
    }

    private func submit() {
        arming.submitPasscode(entry)
        if arming.state != .awaitingPasscode {
            entry = ""
        }
    }
}

// MARK: - Event row

struct EventRow: View {
    let event: SecurityEvent
    @StateObject private var thumbnail = LocalState<NSImage?>(nil)

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let image = thumbnail.value {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: event.kind == .sound ? "speaker.wave.2.fill" : "video.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 36)
            .clipped()
            .cornerRadius(4)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.kind.label)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(color)
                    if let segment = event.segment {
                        Text(segment)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(event.timestamp.formatted(date: .abbreviated, time: .standard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Text(Self.scoreDescription(event))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .onAppear { loadThumbnail() }
    }

    private var color: Color {
        switch event.kind {
        case .person: return .green
        case .motion: return .orange
        case .sound: return .blue
        }
    }

    static func scoreDescription(_ event: SecurityEvent) -> String {
        switch event.kind {
        case .motion: return String(format: "%.1f%%", event.score)
        case .person: return String(format: "%.0f%% conf", event.score * 100)
        case .sound: return String(format: "%.0f dB", event.score.isFinite ? event.score : -160)
        }
    }

    private func loadThumbnail() {
        guard let relativePath = event.thumbnail, thumbnail.value == nil else { return }
        let url = RecordingStore.shared.root.appendingPathComponent(relativePath)
        if let image = NSImage(contentsOf: url) {
            DispatchQueue.main.async { thumbnail.value = image }
        }
    }
}
