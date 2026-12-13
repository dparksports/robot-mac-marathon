import Foundation
import os

/// While armed, prevents idle SYSTEM sleep — a dozing Mac would silently
/// stop recording. The DISPLAY is deliberately allowed to sleep: it is the
/// single biggest battery draw, and the capture pipeline (camera → encode →
/// disk) doesn't need it. There is no live preview by design, so a sleeping
/// screen costs nothing except the alarm banner visibility.
///
/// (The iPad app dims its screen to 0 instead; macOS has no public
/// brightness API, so display sleep is the equivalent lever here.)
enum SleepKeeper {
    private static var activity: NSObjectProtocol?

    static func begin() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled],
            reason: "Security Robot armed"
        )
        Logger.app.info("Sleep assertion: idle system sleep disabled (display may sleep)")
    }

    static func end() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
        Logger.app.info("Sleep assertion: released")
    }
}
