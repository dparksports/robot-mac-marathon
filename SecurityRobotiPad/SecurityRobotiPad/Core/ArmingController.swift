import Foundation
import UIKit
import os

/// Arming state machine. Applies the battery-saver profile as one atomic
/// transition: dark screen, 1 fps capture, recording on, network blocked.
final class ArmingController: ObservableObject {
    static let shared = ArmingController()

    enum State: String {
        case disarmed
        case countdown
        case armed
        case awaitingPasscode
    }

    static let countdownSeconds = 5
    static let passcodeKey = "securityrobot.passcode"
    static let defaultPasscode = "1234"

    @Published private(set) var state: State = .disarmed
    @Published private(set) var countdownRemaining = 0
    @Published private(set) var passcodeError = false

    var passcode: String {
        UserDefaults.standard.string(forKey: Self.passcodeKey) ?? Self.defaultPasscode
    }

    private var countdownTimer: Timer?

    // MARK: Arming

    func arm() {
        guard state == .disarmed else { return }
        Logger.app.info("Arming requested")
        state = .countdown
        countdownRemaining = Self.countdownSeconds
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.countdownRemaining -= 1
            if self.countdownRemaining <= 0 {
                self.finishArming()
            }
        }
        timer.tolerance = 0.5 // let iOS coalesce wakeups
        countdownTimer = timer
    }

    func cancelCountdown() {
        guard state == .countdown else { return }
        invalidateCountdown()
        state = .disarmed
        Logger.app.info("Arming cancelled")
    }

    private func finishArming() {
        invalidateCountdown()
        state = .armed
        applyArmedProfile()
        Logger.app.info("ARMED — dark screen, 1 fps HEVC, network blocked")
    }

    private func applyArmedProfile() {
        ScreenController.setBrightness(0)
        ScreenController.setIdleTimerDisabled(true)
        CapturePipeline.shared.setTargetFPS(1)
        CapturePipeline.shared.startRecording()
        NetworkGate.shared.block()
    }

    // MARK: Disarming

    /// Called from the double-tap gesture on the dark screen.
    func beginDisarm() {
        guard state == .armed else { return }
        state = .awaitingPasscode
        ScreenController.setBrightness(0.3) // just enough to read the prompt
    }

    func submitPasscode(_ entry: String) {
        guard state == .awaitingPasscode else { return }
        if entry == passcode {
            passcodeError = false
            disarm()
        } else {
            passcodeError = true
            Logger.app.warning("Failed disarm attempt")
        }
    }

    func clearPasscodeError() {
        passcodeError = false
    }

    func cancelDisarm() {
        guard state == .awaitingPasscode else { return }
        state = .armed
        ScreenController.setBrightness(0)
    }

    func disarm() {
        invalidateCountdown()
        state = .disarmed
        applyDisarmedProfile()
        Logger.app.info("Disarmed — preview at 6 fps, network available")
    }

    private func applyDisarmedProfile() {
        ScreenController.setBrightness(0.4)
        ScreenController.setIdleTimerDisabled(false)
        CapturePipeline.shared.setTargetFPS(6)
        CapturePipeline.shared.stopRecording()
        NetworkGate.shared.unblock()
    }

    // MARK: Passcode

    func setPasscode(_ code: String) {
        let digits = code.filter { $0.isNumber }
        guard digits.count == 4 else { return }
        UserDefaults.standard.set(digits, forKey: Self.passcodeKey)
        Logger.app.info("Passcode updated")
    }

    private func invalidateCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }
}
