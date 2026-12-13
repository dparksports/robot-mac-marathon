import SwiftUI

struct RootView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case status
        case recordings
        case verify

        var id: String { rawValue }

        var label: String {
            switch self {
            case .status: return "Status"
            case .recordings: return "Recordings"
            case .verify: return "Verify"
            }
        }

        var systemImage: String {
            switch self {
            case .status: return "gauge"
            case .recordings: return "film.stack"
            case .verify: return "checkmark.shield"
            }
        }
    }

    @StateObject private var selection = LocalState(Tab.status)
    @StateObject private var showingSettings = LocalState(false)
    @StateObject private var passcodeEntry = LocalState("")
    @ObservedObject private var arming = ArmingController.shared
    @ObservedObject private var pipeline = CapturePipeline.shared
    @ObservedObject private var power = PowerMonitor.shared
    @ObservedObject private var network = NetworkGate.shared

    var body: some View {
        NavigationSplitView {
            List(selection: selection.binding) {
                ForEach(Tab.allCases) { tab in
                    Label(tab.label, systemImage: tab.systemImage)
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) { footer }
        } detail: {
            Group {
                switch selection.value {
                case .status: StatusView()
                case .recordings: RecordingsView()
                case .verify: VerifyView()
                }
            }
            .safeAreaInset(edge: .top) { AlarmBanner() }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    armControls
                    settingsButton
                }
            }
        }
        .sheet(isPresented: showingSettings.binding) { SettingsSheet() }
        .sheet(isPresented: passcodeBinding) { PasscodeSheet(entry: passcodeEntry.binding) }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(arming.state == .armed ? Color.red : Color.green)
                    .frame(width: 8, height: 8)
                Text(arming.state == .armed ? "ARMED" : "Disarmed")
                    .font(.caption.weight(.semibold))
            }
            if arming.state == .armed {
                Label("Recording @ \(RecordingStore.shared.armedFPS) fps", systemImage: "record.circle")
                    .font(.caption2)
            } else {
                Label("Camera + mic idle", systemImage: "moon.zzz")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Label("Network \(network.pathStatus)", systemImage: "network")
                .font(.caption2)
            if power.hasBattery {
                HStack(spacing: 4) {
                    Image(systemName: power.isCharging ? "battery.100.bolt" : "battery.75")
                        .font(.caption2)
                    Text("\(power.displayLevel)%")
                        .font(.caption2)
                    if power.isCritical {
                        Text("LOW")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.red)
                    }
                }
            } else {
                Label("AC power", systemImage: "bolt")
                    .font(.caption2)
            }
            Label(RecordingStore.bytesDescription(RecordingStore.shared.usedBytes()) + " used",
                  systemImage: "internaldrive")
                .font(.caption2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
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
            .disabled(!pipeline.permissionGranted)
            .help("Start security monitoring and recording (camera turns on)")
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
