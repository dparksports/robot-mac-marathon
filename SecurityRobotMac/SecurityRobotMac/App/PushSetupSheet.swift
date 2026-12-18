import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Guided setup for the sleep-interruption push channel — the terminal
/// steps from the docs, automated down to: one tap to generate a topic,
/// one camera scan (or typed topic) on the phone, one confirmation that a
/// test push arrived. The test posts through NetworkGate's gated path, so
/// "received" proves the endpoint AND the armed allowlist both work.
///
/// View-local state uses LocalState (not @State): @State is a macro whose
/// plugin ships only with full Xcode, and this repo's CLI-toolchain
/// typecheck (ci.sh) can't expand it — see LocalState.swift.
struct PushSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var monitor = SleepInterruptionMonitor.shared

    private enum Phase { case choose, phone, verify }
    @StateObject private var phase = LocalState<Phase>(.choose)
    @StateObject private var draftURL = LocalState("")
    @StateObject private var shareWithCLI = LocalState(false)
    @StateObject private var sending = LocalState(false)
    @StateObject private var sendFailed = LocalState(false)
    @StateObject private var cliEndpointFound = LocalState(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch phase.value {
            case .choose: choosePhase
            case .phone: phonePhase
            case .verify: verifyPhase
            }
            Spacer()
            HStack {
                if phase.value != .choose {
                    Button("Back") { phase.value = .choose }
                }
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 430, height: 470)
        .onAppear(perform: loadExisting)
    }

    // MARK: Phase 1 — generate or enter the endpoint

    private var choosePhase: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Push notifications for sleep interruptions")
                .font(.headline)

            if let current = monitor.pushURL {
                Label {
                    Text("Push is on — \(Self.describe(current))")
                        .font(.callout)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "bell.badge.fill").foregroundStyle(.green)
                }
            } else {
                Text("When armed, an explicit sleep (power button,  Sleep, lid close) pauses recording until the Mac wakes. A push is the only way to know while you're away.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Button("Generate a new ntfy.sh topic") {
                apply(url: SleepInterruptionMonitor.generateTopicURL()?.absoluteString)
            }

            if cliEndpointFound.value, monitor.pushURL == nil {
                Button("Use existing CLI endpoint (~/.securityrobot/push_url)") {
                    apply(url: monitor.pushURL)
                }
            }

            Divider()
            TextField("Custom endpoint (self-hosted ntfy, webhook)…", text: $draftURL.value)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            Toggle("Mirror to ~/.securityrobot/push_url (share with the CLI recorder)", isOn: $shareWithCLI.value)
            Button("Use custom endpoint") { apply(url: draftURL.value) }
                .disabled(draftURL.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if monitor.pushURL != nil {
                Button("Turn push off (also clears the shared CLI config)", role: .destructive) {
                    SleepInterruptionMonitor.applyPushURL(nil)
                }
            }

            Text("Endpoint messages carry timestamps and status only — never footage.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Phase 2 — subscribe the phone

    private var phonePhase: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Subscribe your phone")
                .font(.headline)

            HStack(spacing: 16) {
                if let qr = qrImage {
                    qr
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(width: 150, height: 150)
                        .padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(topicName)
                        .font(.title3.monospaced())
                        .lineLimit(3)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Install **ntfy** (App Store / Play Store), then Subscribe — scan the code, or type the topic:")
                        .font(.callout)
                    HStack {
                        Text(topicName)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.setString(topicName, forType: .string)
                        }
                    }
                }
            }

            Text("The topic name is the only credential on a public ntfy topic — this one is 16 random bytes, so only your devices know it.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("I subscribed — send test push") { sendTest() }
                .disabled(sending.value)
            if sending.value { ProgressView() }
        }
    }

    // MARK: Phase 3 — verify the round trip

    private var verifyPhase: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sendFailed.value {
                Label("Test push failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("The endpoint didn't accept the POST. Check the URL (and that a self-hosted endpoint is reachable), then resend.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Label("Test push sent", systemImage: "paperplane.fill")
                    .foregroundStyle(.green)
                Text("Did it arrive on your phone? Real sleep pushes use the same path — this confirms the whole chain.")
                    .font(.callout)
            }

            HStack {
                if sendFailed.value {
                    Button("Resend") { sendTest() }
                } else {
                    Button("Yes — finish setup") { dismiss() }
                    Button("No — resend") { sendTest() }
                }
                Button("Start over") { phase.value = .choose }
            }

            Text("Note: the interrupt push races the ~30 s before the Mac sleeps — best effort by design. The wake push always arrives.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Helpers

    private func apply(url: String?) {
        guard let url, !url.isEmpty else { return }
        SleepInterruptionMonitor.applyPushURL(url, shareWithCLI: shareWithCLI.value)
        draftURL.value = url
        sendFailed.value = false
        phase.value = .phone
    }

    private func sendTest() {
        sending.value = true
        sendFailed.value = false
        Task {
            let ok = await monitor.sendTestPush()
            sending.value = false
            sendFailed.value = !ok
            if ok { phase.value = .verify }
        }
    }

    private func loadExisting() {
        cliEndpointFound.value = FileManager.default.fileExists(
            atPath: NSHomeDirectory() + "/.securityrobot/push_url")
        if let current = monitor.pushURL {
            draftURL.value = current
        }
    }

    private var topicName: String {
        URL(string: draftURL.value)?.lastPathComponent ?? draftURL.value
    }

    /// Native CoreImage QR of the topic URL — no third-party dependency.
    private var qrImage: Image? {
        guard let data = draftURL.value.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        return Image(nsImage: nsImage)
    }

    private static func describe(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let topic = url.lastPathComponent
        let shortened = topic.count > 18
            ? String(topic.prefix(12)) + "…" + String(topic.suffix(4))
            : topic
        return "\(url.host ?? url.absoluteString)/\(shortened)"
    }
}
