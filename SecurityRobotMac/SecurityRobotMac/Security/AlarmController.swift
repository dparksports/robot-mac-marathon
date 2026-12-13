import CoreImage
import CoreVideo
import Foundation
import os
import UserNotifications

/// One alarm-worthy detection. The pixel buffer is retained so the photo
/// can be written when the grace countdown expires (home-alarm semantics:
/// the notification goes out only if the PIN wasn't entered in time).
struct AlarmPayload {
    let kind: SecurityEvent.Kind
    let score: Double
    let timestamp: Date
    let pixelBuffer: CVPixelBuffer?
}

/// Delivers an alarm. Protocol-injected so tests can observe without
/// touching UNUserNotificationCenter.
protocol AlarmDispatching {
    func send(_ payload: AlarmPayload, attachmentURL: URL?)
}

/// Posts a macOS user notification with the event photo attached.
struct UNNotificationDispatcher: AlarmDispatching {
    func send(_ payload: AlarmPayload, attachmentURL: URL?) {
        let content = UNMutableNotificationContent()
        content.title = "Security Robot alarm"
        content.body = "\(payload.kind.label) detected at "
            + Self.formatter.string(from: payload.timestamp)
            + " — enter the passcode in the app to stop further alarms."
        content.sound = .default
        if let attachmentURL,
           let attachment = try? UNNotificationAttachment(identifier: "photo.jpg", url: attachmentURL) {
            content.attachments = [attachment]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Logger.integrity.error("Alarm notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}

/// Home-alarm flow for armed sessions:
/// trigger → grace countdown with in-app PIN banner → (PIN entered? cancel)
/// → macOS notification with photo; while the alarm is out, further triggers
/// repeat the notification on a cooldown until disarm resets everything.
///
/// The countdown runs on a dedicated DispatchSourceTimer with lock-guarded
/// state (not main-runloop timers), so it works even when the UI run loop is
/// busy and is deterministic in tests. @Published properties are mirrored to
/// the main queue for SwiftUI; `currentPhase()` is the thread-safe source of
/// truth.
final class AlarmController: ObservableObject {
    static let shared = AlarmController()

    enum Phase: Equatable {
        case idle
        case pending
        case sent
    }

    // UserDefaults keys
    static let enabledKey = "securityrobotmac.alarmEnabled"
    static let graceKey = "securityrobotmac.alarmGraceSeconds"

    // Mirrored to the main queue for SwiftUI
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var countdownRemaining: Int = 0
    @Published private(set) var passcodeError = false
    @Published private(set) var latestPayload: AlarmPayload?
    @Published private(set) var lastSentAt: Date?

    /// Injectable for tests.
    var dispatcher: AlarmDispatching = UNNotificationDispatcher()

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    var graceSeconds: Int {
        get { UserDefaults.standard.object(forKey: Self.graceKey) as? Int ?? 30 }
        set { UserDefaults.standard.set(newValue, forKey: Self.graceKey) }
    }

    /// Repeat-alarm cooldown once the first notification is out.
    static let notificationCooldown: TimeInterval = 60

    private struct LockedState {
        var phase: Phase = .idle
        var countdownRemaining = 0
        var passcodeError = false
        var latestPayload: AlarmPayload?
        var deadline: Date?
        var lastNotificationAt: Date?
        var lastSentAt: Date?
    }

    private let lock = NSLock()
    private var state = LockedState()
    private let timerQueue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.alarm")
    private let sendQueue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.alarm-send", qos: .userInitiated)
    private var countdownTimer: DispatchSourceTimer?

    private init() {}

    // MARK: Thread-safe accessors (tests + non-UI checks)

    func currentPhase() -> Phase {
        lock.lock()
        defer { lock.unlock() }
        return state.phase
    }

    func currentCountdownRemaining() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return state.countdownRemaining
    }

    // MARK: Authorization

    func requestAuthorization() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus != .authorized else { return }
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error {
                    Logger.app.error("Notification auth error: \(error.localizedDescription, privacy: .public)")
                } else {
                    Logger.app.info("Notification authorization granted: \(granted)")
                }
            }
        }
    }

    // MARK: Trigger flow (callable from any queue)

    func trigger(_ payload: AlarmPayload) {
        lock.lock()
        guard enabled else {
            lock.unlock()
            return
        }
        state.latestPayload = payload
        switch state.phase {
        case .idle:
            startCountdownLocked()
        case .pending:
            break // keep the original deadline; the photo updates above
        case .sent:
            // Alarm already delivered — repeat on cooldown until disarmed.
            if Date().timeIntervalSince(state.lastNotificationAt ?? .distantPast) >= Self.notificationCooldown {
                state.lastNotificationAt = Date()
                let repeatPayload = payload
                sendQueue.async { [weak self] in
                    self?.dispatchPayload(repeatPayload)
                }
            }
        }
        let mirrored = state
        lock.unlock()
        mirrorToMain(mirrored)
        Logger.app.info("Alarm trigger: \(payload.kind.rawValue) — phase \(self.currentPhase() == .pending ? "countdown" : "active")")
    }

    private func startCountdownLocked() {
        state.phase = .pending
        state.countdownRemaining = graceSeconds
        state.deadline = Date().addingTimeInterval(Double(graceSeconds))
        state.passcodeError = false

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        countdownTimer = timer
        Logger.app.info("Alarm countdown started (\(self.graceSeconds)s) — enter PIN to cancel")
    }

    /// Timer-queue tick: update the remaining seconds, fire when expired.
    private func tick() {
        lock.lock()
        guard state.phase == .pending, let deadline = state.deadline else {
            lock.unlock()
            return
        }
        let remaining = Int(ceil(deadline.timeIntervalSinceNow))
        if remaining <= 0 {
            countdownTimer?.cancel()
            countdownTimer = nil
            state.deadline = nil
            state.countdownRemaining = 0
            state.phase = .sent
            state.lastSentAt = Date()
            state.lastNotificationAt = Date()
            let payload = state.latestPayload
            let mirrored = state
            lock.unlock()
            mirrorToMain(mirrored)
            Logger.app.info("Alarm grace period expired — notification sent")
            if let payload {
                sendQueue.async { [weak self] in
                    self?.dispatchPayload(payload)
                }
            }
        } else {
            state.countdownRemaining = remaining
            let mirrored = state
            lock.unlock()
            mirrorToMain(mirrored)
        }
    }

    // MARK: PIN gate (main thread from the banner)

    @discardableResult
    func submitPasscode(_ entry: String) -> Bool {
        lock.lock()
        guard state.phase != .idle else {
            lock.unlock()
            return false
        }
        if ArmingController.shared.verifyPasscode(entry) {
            state.passcodeError = false
            cancelAlarmLocked()
            let mirrored = state
            lock.unlock()
            mirrorToMain(mirrored)
            Logger.app.info("Alarm cancelled with passcode")
            return true
        }
        state.passcodeError = true
        let mirrored = state
        lock.unlock()
        mirrorToMain(mirrored)
        return false
    }

    private func cancelAlarmLocked() {
        countdownTimer?.cancel()
        countdownTimer = nil
        state.phase = .idle
        state.deadline = nil
        state.countdownRemaining = 0
    }

    /// Called on disarm — clears everything, including a sent-alarm state.
    func reset() {
        lock.lock()
        cancelAlarmLocked()
        state.latestPayload = nil
        state.passcodeError = false
        state.lastSentAt = nil
        let mirrored = state
        lock.unlock()
        mirrorToMain(mirrored)
    }

    // MARK: Delivery

    /// Runs on sendQueue. Photo write + dispatcher call.
    private func dispatchPayload(_ payload: AlarmPayload) {
        let attachmentURL = payload.pixelBuffer.flatMap { Self.writeAlarmPhoto(from: $0) }
        dispatcher.send(payload, attachmentURL: attachmentURL)
        Logger.app.info("Alarm notification sent (photo: \(attachmentURL != nil))")
    }

    /// Publishes the locked state to SwiftUI observers.
    private func mirrorToMain(_ mirrored: LockedState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.phase = mirrored.phase
            self.countdownRemaining = mirrored.countdownRemaining
            self.passcodeError = mirrored.passcodeError
            self.latestPayload = mirrored.latestPayload
            self.lastSentAt = mirrored.lastSentAt
        }
    }

    // MARK: Alarm photo

    /// Writes the evidence JPEG next to the session's other thumbnails so it
    /// persists after the notification is dismissed.
    static func writeAlarmPhoto(from pixelBuffer: CVPixelBuffer) -> URL? {
        let dir: URL
        if let session = RecordingStore.shared.currentSession {
            dir = session.appendingPathComponent("thumbnails", isDirectory: true)
        } else {
            dir = FileManager.default.temporaryDirectory
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard ciImage.extent.width > 0 else { return nil }
        let scale = 480.0 / ciImage.extent.width
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let url = dir.appendingPathComponent("alarm-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage,
                                   [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return url
    }
}
