import SwiftUI

/// Guided passcode change: current → new → confirm, one field at a time.
/// Opened from the default-passcode warning on the Status dashboard and
/// from Settings → Security.
///
/// Safe while armed too (it verifies the current passcode, like any alarm
/// panel). The factory default code is never printed on screen — the
/// warning says "factory default" without revealing digits.
struct ChangePasscodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var arming = ArmingController.shared
    @StateObject private var current = LocalState("")
    @StateObject private var newCode = LocalState("")
    @StateObject private var confirm = LocalState("")
    @StateObject private var message = LocalState<String?>(nil)
    @StateObject private var isError = LocalState(false)
    @FocusState private var focused: Field?

    private enum Field { case current, newCode, confirm }

    var body: some View {
        VStack(spacing: 14) {
            Text("Change camera passcode")
                .font(.headline)
            Text("Guards disarm and alarm cancellation. Checked locally — nothing leaves this Mac — and stored only as a salted hash, never as readable digits.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if arming.passcodeIsDefault {
                Label("You're still using the factory default passcode.", systemImage: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            SecureField("Current passcode", text: current.binding)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .current)
                .onChange(of: current.value) { _, value in
                    current.value = String(value.filter(\.isNumber).prefix(4))
                }
                .onSubmit { focused = .newCode }

            SecureField("New 4-digit passcode", text: newCode.binding)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .newCode)
                .onChange(of: newCode.value) { _, value in
                    newCode.value = String(value.filter(\.isNumber).prefix(4))
                }
                .onSubmit { focused = .confirm }

            SecureField("Confirm new passcode", text: confirm.binding)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .confirm)
                .onChange(of: confirm.value) { _, value in
                    confirm.value = String(value.filter(\.isNumber).prefix(4))
                }
                .onSubmit(save)

            if let text = message.value {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(isError.value ? Color.red : Color.green)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save passcode") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(current.value.count < 4 || newCode.value.count < 4 || confirm.value.count < 4)
            }
        }
        .padding(24)
        .frame(width: 360)
        .onAppear { focused = .current }
    }

    private func save() {
        guard arming.verifyPasscode(current.value) else {
            fail("Current passcode is incorrect")
            return
        }
        guard newCode.value.count == 4 else {
            fail("New passcode must be 4 digits")
            return
        }
        guard newCode.value == confirm.value else {
            fail("New passcodes don't match")
            return
        }
        arming.setPasscode(newCode.value)
        // Success feedback = the sheet closes and the warning badge vanishes.
        dismiss()
    }

    private func fail(_ text: String) {
        message.value = text
        isError.value = true
    }
}
