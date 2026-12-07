import SwiftUI

struct RootView: View {
    @ObservedObject private var arming = ArmingController.shared

    var body: some View {
        Group {
            switch arming.state {
            case .disarmed:
                DisarmedView()
            case .countdown:
                CountdownView()
            case .armed:
                ArmedView()
            case .awaitingPasscode:
                PasscodeView()
            }
        }
    }
}

/// Fully dark screen. Double-tap anywhere to wake and start the disarm flow.
struct ArmedView: View {
    @ObservedObject private var arming = ArmingController.shared

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                arming.beginDisarm()
            }
    }
}

struct CountdownView: View {
    @ObservedObject private var arming = ArmingController.shared
    @ObservedObject private var guided = GuidedAccessMonitor.shared

    var body: some View {
        ZStack {
            Color(white: 0.05).ignoresSafeArea()
            VStack(spacing: 28) {
                Text("ARMING")
                    .font(.largeTitle.bold())
                    .foregroundColor(.red)
                Text("\(arming.countdownRemaining)")
                    .font(.system(size: 120, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .monospacedDigit()
                VStack(spacing: 6) {
                    Text("Screen goes dark • 1 fps • network blocked")
                    Text("Tap anywhere to cancel")
                        .foregroundColor(.gray)
                }
                .font(.subheadline)
                if !guided.isEnabled {
                    Label("Guided Access is off", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.footnote)
                }
            }
        }
        .onTapGesture {
            arming.cancelCountdown()
        }
    }
}

struct PasscodeView: View {
    @ObservedObject private var arming = ArmingController.shared
    @State private var entry = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 22) {
                Image(systemName: "lock.open.fill")
                    .font(.system(size: 44))
                    .foregroundColor(.white)
                Text("Enter passcode to disarm")
                    .foregroundColor(.white)
                    .font(.headline)
                SecureField("4-digit passcode", text: $entry)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
                if arming.passcodeError {
                    Text("Wrong passcode")
                        .foregroundColor(.red)
                        .font(.footnote)
                }
                HStack(spacing: 16) {
                    Button("Cancel") {
                        entry = ""
                        arming.clearPasscodeError()
                        arming.cancelDisarm()
                    }
                    .buttonStyle(.bordered)
                    Button("Disarm") {
                        arming.submitPasscode(entry)
                        entry = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(entry.count < 4)
                }
            }
            .padding()
        }
    }
}
