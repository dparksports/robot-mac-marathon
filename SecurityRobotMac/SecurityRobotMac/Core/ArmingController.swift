import Foundation
import os

/// Port of the iPad `ArmingController`: disarmed → user-configurable
/// countdown (default 30 s) → armed, disarm requires the passcode. On the
/// Mac the armed profile keeps the
/// screen on (it's the monitor), throttles capture to the configured fps,
/// enables recording, and prevents system sleep.
///
/// Passcode storage: a salted PBKDF2 hash under `passcodeHashKey` — the
/// digits themselves are never written to disk. Changing the code requires
/// verifying the current one (enforced in Settings); a `passcodeIsDefault`
/// flag drives the "default passcode in use" warnings.
final class ArmingController: ObservableObject {
    static let shared = ArmingController()

    enum State: String {
        case disarmed
        case countdown
        case armed
        case awaitingPasscode
    }

    /// Grace between pressing Arm and the armed session starting, so the
    /// user can leave the room. UserDefaults-backed and read at use time
    /// like the other settings, so changes apply to the next countdown.
    static let countdownSecondsKey = "securityrobotmac.armingCountdownSeconds"
    var countdownSeconds: Int {
        get { UserDefaults.standard.object(forKey: Self.countdownSecondsKey) as? Int ?? 30 }
        set { UserDefaults.standard.set(newValue, forKey: Self.countdownSecondsKey) }
    }

    static let defaultPasscode = "1234"

    /// Salted hash of the current passcode ("rounds:salt:hash"), v1.7.0+.
    static let passcodeHashKey = "securityrobotmac.passcodeHash"
    /// Pre-1.7.0 plaintext passcode — migrated to a hash on first load.
    static let legacyPasscodeKey = "securityrobotmac.passcode"

    @Published private(set) var state: State = .disarmed
    @Published private(set) var countdownRemaining: Int = 0
    @Published private(set) var passcodeError = false
    /// True while the factory default (1234) is still the active code.
    @Published private(set) var passcodeIsDefault = true

    private var countdownTimer: Timer?

    private init() {
        ensurePasscodeHash()
    }

    // MARK: Passcode

    /// Local-only check: PBKDF2 verify against the stored hash. Nothing
    /// about the passcode ever leaves this Mac.
    func verifyPasscode(_ entry: String) -> Bool {
        guard entry.count == 4, entry.allSatisfy(\.isNumber) else { return false }
        guard let stored = UserDefaults.standard.string(forKey: Self.passcodeHashKey) else {
            return false
        }
        return PasscodeHasher.verify(entry, stored: stored)
    }

    /// Stores a new passcode as a salted hash. (The Settings UI requires the
    /// current passcode to be verified before calling this.)
    func setPasscode(_ code: String) {
        let digits = code.filter(\.isNumber)
        guard digits.count == 4, let hash = PasscodeHasher.hash(digits) else { return }
        let defaults = UserDefaults.standard
        defaults.set(hash, forKey: Self.passcodeHashKey)
        defaults.removeObject(forKey: Self.legacyPasscodeKey)
        passcodeIsDefault = digits == Self.defaultPasscode
        Logger.app.info("Camera passcode updated (salted hash stored)")
    }

    /// Creates the hash on first run and transparently migrates a legacy
    /// plaintext passcode. Internal so the test harness can exercise it.
    func ensurePasscodeHash() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.passcodeHashKey) == nil else {
            passcodeIsDefault = verifyPasscode(Self.defaultPasscode)
            return
        }
        if let legacy = defaults.string(forKey: Self.legacyPasscodeKey),
           legacy.count == 4, legacy.allSatisfy(\.isNumber),
           let hash = PasscodeHasher.hash(legacy) {
            defaults.set(hash, forKey: Self.passcodeHashKey)
            passcodeIsDefault = legacy == Self.defaultPasscode
            Logger.app.info("Legacy plaintext passcode migrated to salted hash")
        } else if let hash = PasscodeHasher.hash(Self.defaultPasscode) {
            defaults.set(hash, forKey: Self.passcodeHashKey)
            passcodeIsDefault = true
        }
        defaults.removeObject(forKey: Self.legacyPasscodeKey)
    }

    // MARK: Arming

    /// Main thread only.
    func arm() {
        guard state == .disarmed else { return }
        state = .countdown
        countdownRemaining = max(countdownSeconds, 1)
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
        if verifyPasscode(entry) {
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
}
