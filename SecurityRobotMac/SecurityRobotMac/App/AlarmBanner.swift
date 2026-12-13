import SwiftUI

/// The home-alarm banner: shown on every tab while a detection trigger is
/// counting down (PIN cancels) or after the notification went out.
struct AlarmBanner: View {
    @ObservedObject private var alarm = AlarmController.shared
    @StateObject private var pinEntry = LocalState("")

    var body: some View {
        switch alarm.phase {
        case .idle:
            EmptyView()
        case .pending:
            banner(title: "\(kindLabel) detected — alarm in \(alarm.countdownRemaining)s",
                   tint: .orange,
                   icon: "exclamationmark.triangle.fill",
                   caption: "Enter your camera passcode to cancel. Otherwise a notification with a photo is sent. Checked locally.")
        case .sent:
            banner(title: "ALARM SENT — \(kindLabel) at \(sentTime)",
                   tint: .red,
                   icon: "bell.badge.fill",
                   caption: "Repeat alarms are cooling down. Enter your camera passcode to stop them. Checked locally.")
        }
    }

    private var kindLabel: String {
        alarm.latestPayload.map { "\($0.kind.label) (\(Self.score($0)))" } ?? "Trigger"
    }

    private var sentTime: String {
        alarm.lastSentAt?.formatted(date: .omitted, time: .standard) ?? "—"
    }

    private func banner(title: String, tint: Color, icon: String, caption: String) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                Spacer()
            }
            HStack(spacing: 8) {
                SecureField("Camera passcode", text: pinEntry.binding)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .onSubmit(submit)
                    .onChange(of: pinEntry.value) { _, newValue in
                        if newValue.count == 4 { submit() } // auto-submit at 4 digits
                    }
                Button("Cancel alarm") { submit() }
                    .disabled(pinEntry.value.count < 4)
                if alarm.passcodeError {
                    Text("Wrong passcode")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer()
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(tint.opacity(0.12))
        .overlay(Divider(), alignment: .bottom)
    }

    private func submit() {
        alarm.submitPasscode(pinEntry.value)
        pinEntry.value = "" // start fresh on failure too — the error explains what happened
    }

    static func score(_ payload: AlarmPayload) -> String {
        switch payload.kind {
        case .motion: return String(format: "%.1f%%", payload.score)
        case .person: return String(format: "%.0f%% conf", payload.score * 100)
        case .sound: return String(format: "%.0f dB", payload.score.isFinite ? payload.score : -160)
        }
    }
}
