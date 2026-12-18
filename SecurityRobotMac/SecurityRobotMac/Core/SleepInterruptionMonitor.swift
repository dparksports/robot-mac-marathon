import AppKit
import Foundation
import os
import Security
import UserNotifications

/// "Cushion" for the accidental power-button press (or  Sleep / lid close)
/// while armed. Explicit sleep is a demand macOS never lets an app veto:
/// the camera stops within seconds and the whole process freezes within
/// ~30 s. So the monitor tells the user at every moment they can still be
/// reached:
///   - willSleep: seal the open segment (pre-sleep footage stays valid),
///     banner + sound notification, optional remote push, manifest record
///   - didWake: restart capture immediately (no 12 s stall-watchdog wait),
///     resume banner with pause length, push
///   - the resulting coverage gap is labeled "system sleep" in the
///     Recordings browser (SessionTimeline reads the manifest sleep record)
///
/// NSWorkspace notifications are observed on the main queue; network push
/// is fire-and-forget via NetworkGate (the push host is allowlisted while
/// armed — see `pushURL` and the armed network gate).
final class SleepInterruptionMonitor: ObservableObject {
    static let shared = SleepInterruptionMonitor()
    static let pushURLKey = "securityrobotmac.pushURL"

    struct Interruption: Equatable {
        let sleepAt: Date
        var wakeAt: Date?
    }

    /// Last sleep interruption this process observed (armed sessions only);
    /// drives the StatusView ribbon while armed.
    @Published private(set) var current: Interruption?

    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.systemWillSleep() })
        observers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.systemDidWake() })
    }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    // MARK: Events

    private func systemWillSleep() {
        guard ArmingController.shared.state == .armed else { return }
        let sleepAt = Date()
        current = Interruption(sleepAt: sleepAt, wakeAt: nil)

        CapturePipeline.shared.sealForSystemSleep(at: sleepAt)
        let ts = Self.stamp(sleepAt)
        notify(body: "Recording stopped by system sleep at \(ts). Footage so far is saved. Recording resumes automatically on wake.",
               sound: true)
        push("⚠️ Security recording interrupted by system sleep at \(ts).")
    }

    private func systemDidWake() {
        guard ArmingController.shared.state == .armed, current != nil else { return }
        let wakeAt = Date()
        current?.wakeAt = wakeAt

        CapturePipeline.shared.resumeAfterSystemSleep()
        let ts = Self.stamp(wakeAt)
        let paused = pauseDescription(asOf: wakeAt)
        notify(body: "Recording resumes\(paused). Camera starts once the Mac is unlocked.",
               sound: false)
        push("✅ Security recording resumed at \(ts)\(paused).")
    }

    /// " (paused 3 min)" / " (paused 2 h 15 min)" — empty when unknown.
    func pauseDescription(asOf date: Date = Date()) -> String {
        guard let sleepAt = current?.sleepAt else { return "" }
        let mins = max(1, Int(date.timeIntervalSince(sleepAt) / 60))
        return mins >= 60 ? " (paused \(mins / 60) h \(mins % 60) min)" : " (paused \(mins) min)"
    }

    // MARK: Push configuration

    /// UserDefaults key first, then the CLI recorder's
    /// `~/.securityrobot/push_url` so both tools can share one endpoint.
    /// nil = push disabled.
    var pushURL: String? {
        if let stored = UserDefaults.standard.string(forKey: Self.pushURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            return stored
        }
        let cliPath = NSHomeDirectory() + "/.securityrobot/push_url"
        guard let data = FileManager.default.contents(atPath: cliPath),
              let text = String(data: data, encoding: .utf8)?
              .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// Keeps the armed network gate's allowlist in sync with the configured
    /// push endpoint. Main thread only.
    func applyGateAllowlist() {
        NetworkGate.shared.allowHost(URL(string: pushURL ?? "")?.host)
    }

    /// Fresh unguessable topic URL for the setup sheet: on a public ntfy
    /// topic the name is the only credential, so it's 16 random bytes from
    /// SecRandomCopyBytes.
    static func generateTopicURL() -> URL? {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://ntfy.sh/secrobot-\(hex)")
    }

    /// Applies a push endpoint from the setup sheet: stores it, mirrors it
    /// to the CLI recorder's config when asked, and syncs the armed gate
    /// allowlist so the very next push (test or real) can leave the Mac.
    /// Clearing also removes the shared CLI file — one switch, both tools.
    /// Main thread only.
    static func applyPushURL(_ urlString: String?, shareWithCLI: Bool = false) {
        let trimmed = (urlString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cliPath = NSHomeDirectory() + "/.securityrobot/push_url"
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: pushURLKey)
            try? FileManager.default.removeItem(atPath: cliPath)
        } else {
            UserDefaults.standard.set(trimmed, forKey: pushURLKey)
            if shareWithCLI {
                try? FileManager.default.createDirectory(
                    atPath: (cliPath as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true)
                try? trimmed.write(toFile: cliPath, atomically: true, encoding: .utf8)
            }
        }
        shared.applyGateAllowlist()
    }

    /// Round-trip test from the setup sheet: posts through the same gated
    /// path as real pushes, so a received test proves the endpoint AND the
    /// armed allowlist both work. False = nothing configured or the POST
    /// threw.
    func sendTestPush() async -> Bool {
        guard let urlString = pushURL, let url = URL(string: urlString) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Security Robot", forHTTPHeaderField: "Title")
        request.httpBody = Data("Test push from SecurityRobotMac — if this arrived, the sleep cushion is live.".utf8)
        request.timeoutInterval = 8
        do {
            _ = try await NetworkGate.shared.fetch(request)
            Logger.app.info("Test push sent to \(url.host ?? "-", privacy: .public)")
            return true
        } catch {
            Logger.app.error("Test push failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: Delivery

    private func notify(body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Security Robot"
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Logger.app.error("Sleep notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Best effort by design: the request races the ~30 s suspend on the
    /// sleep side, and is delivered normally on the wake side.
    private func push(_ message: String) {
        guard let urlString = pushURL, let url = URL(string: urlString) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Security Robot", forHTTPHeaderField: "Title")
        request.httpBody = Data(message.utf8)
        request.timeoutInterval = 8
        Task.detached {
            _ = try? await NetworkGate.shared.fetch(request)
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}
