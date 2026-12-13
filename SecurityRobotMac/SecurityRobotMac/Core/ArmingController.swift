import Foundation
import os

/// Port of the iPad `ArmingController`: disarmed → 5 s countdown → armed,
/// disarm requires the passcode. On the Mac the armed profile keeps the
/// screen on (it's the monitor), throttles capture to 5 fps, enables
/// recording, and prevents sleep.
final class ArmingController: ObservableObject {
    static let shared = ArmingController()

    enum State: String {
        case disarmed
        case countdown
        case armed
        case awaitingPasscode
    }

    static let countdownSeconds = 5
    static let passcodeKey = "securityrobotmac.passcode"
    static let defaultPasscode = "1234"

    @Published private(set) var state: State = .disarmed
    @Published private(set) var countdownRemaining: Int = 0
    @Published private(set) var passcodeError = false

    var passcode: String {
        UserDefaults.standard.string(forKey: Self.passcodeKey) ?? Self.defaultPasscode
    }

    private var countdownTimer: Timer?

    // MARK: Arming

    /// Main thread only.
    func arm() {
        guard state == .disarmed else { return }
        state = .countdown
        countdownRemaining = Self.countdownSeconds
        Logger.app.info("Arming countdown started")
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            timer.tolerance = 0.5
            self.countdownRemaining -= 1
            if self.countdownRemaining <= 0 {
                timer.invalidate()
                self.finishArming()
            }
        }
        countdownTimer = timer
    }

    /// Main thread only.
    func cancelCountdown() {
        guard state == .countdown else { return }
        countdownTimer?.invalidate()
        countdownTimer = nil
        state = .disarmed
        Logger.app.info("Arming cancelled")
    }

    private func finishArming() {
        countdownTimer = nil
        state = .armed
        Logger.app.info("Armed — recording profile applied")

        CapturePipeline.shared.beginArmedSession()
        SleepKeeper.begin()
        NetworkGate.shared.block()
        AlarmController.shared.requestAuthorization()
    }

    // MARK: Disarming

    /// Main thread only.
    func beginDisarm() {
        guard state == .armed else { return }
        state = .awaitingPasscode
    }

    /// Main thread only.
    func cancelDisarm() {
        guard state == .awaitingPasscode else { return }
        passcodeError = false
        state = .armed
    }

    /// Main thread only.
    func submitPasscode(_ entry: String) {
        guard state == .awaitingPasscode else { return }
        if entry == passcode {
            passcodeError = false
            disarm()
        } else {
            passcodeError = true
        }
    }

    private func disarm() {
        state = .disarmed
        Logger.app.info("Disarmed")

        AlarmController.shared.reset()
        CapturePipeline.shared.endArmedSession()
        SleepKeeper.end()
        NetworkGate.shared.unblock()
    }

    // MARK: Passcode management

    /// Main thread only. (v1: UserDefaults-backed, matching the iPad app.)
    func setPasscode(_ code: String) {
        let digits = code.filter(\.isNumber)
        guard digits.count == 4 else { return }
        UserDefaults.standard.set(digits, forKey: Self.passcodeKey)
    }
}
