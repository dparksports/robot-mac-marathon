import SwiftUI

struct DisarmedView: View {
    @ObservedObject private var arming = ArmingController.shared
    @ObservedObject private var pipeline = CapturePipeline.shared
    @State private var showSettings = false

    var body: some View {
        ZStack {
            CameraPreviewView(session: pipeline.session)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                HStack {
                    Spacer()
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.title2)
                            .padding(10)
                            .background(.thinMaterial, in: Circle())
                    }
                    .padding(12)
                }
                Spacer()

                StatusCard()

                Button {
                    arming.arm()
                } label: {
                    Label("ARM — 24h recording", systemImage: "shield.lefthalf.filled")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!pipeline.cameraAvailable)
                .padding(.horizontal)
                .padding(.bottom, 20)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
        }
    }
}

struct StatusCard: View {
    @ObservedObject private var battery = BatteryMonitor.shared
    @ObservedObject private var pipeline = CapturePipeline.shared
    @ObservedObject private var guided = GuidedAccessMonitor.shared
    @ObservedObject private var network = NetworkGate.shared

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("\(battery.displayLevel)% \(battery.isCharging ? "charging" : "battery")",
                      systemImage: battery.isCharging ? "bolt.fill" : "battery.75percent")
                    .foregroundColor(battery.isCritical ? .red : .primary)
                Spacer()
                if battery.isLowPowerMode {
                    Badge(text: "Low Power", color: .yellow)
                }
                if battery.isCritical {
                    Badge(text: "Critical", color: .red)
                }
            }
            .font(.callout)

            HStack {
                Label(guided.isEnabled ? "Kiosk ready" : "Guided Access off",
                      systemImage: guided.isEnabled ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(guided.isEnabled ? .green : .orange)
                Spacer()
                Text("Network \(network.pathStatus)")
                    .foregroundColor(.secondary)
            }
            .font(.callout)

            HStack {
                Text(cameraSummary)
                Spacer()
                Text("Storage \(RecordingStore.bytesDescription(RecordingStore.shared.usedBytes()))")
            }
            .font(.footnote)
            .foregroundColor(.secondary)

            if !guided.isEnabled {
                Text("Enable Guided Access (Settings → Accessibility → Guided Access) before arming for unattended 24h operation.")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal)
    }

    private var cameraSummary: String {
        if !pipeline.cameraAvailable { return "Camera unavailable" }
        return "Camera OK • \(pipeline.targetFPS) fps • motion \(Int(pipeline.motionPercent))%"
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.25), in: Capsule())
            .foregroundColor(color)
    }
}
