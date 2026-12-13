import SwiftUI

struct RootView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case live
        case recordings
        case verify

        var id: String { rawValue }

        var label: String {
            switch self {
            case .live: return "Live"
            case .recordings: return "Recordings"
            case .verify: return "Verify"
            }
        }

        var systemImage: String {
            switch self {
            case .live: return "video"
            case .recordings: return "film.stack"
            case .verify: return "checkmark.shield"
            }
        }
    }

    @StateObject private var selection = LocalState(Tab.live)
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
                case .live: LiveView()
                case .recordings: RecordingsView()
                case .verify: VerifyView()
                }
            }
            .safeAreaInset(edge: .top) { AlarmBanner() }
        }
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
            if pipeline.cameraAvailable {
                Label("\(pipeline.targetFPS) fps preview", systemImage: "camera")
                    .font(.caption2)
            } else {
                Label("No camera", systemImage: "video.slash")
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
}
