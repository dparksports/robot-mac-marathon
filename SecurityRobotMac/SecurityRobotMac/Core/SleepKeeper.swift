import Foundation
import os

/// While armed, prevents idle system and display sleep — an unattended Mac
/// that dozes would silently stop recording. This is the macOS analogue of
/// the iPad app's `UIApplication.isIdleTimerDisabled` + kiosk setup.
enum SleepKeeper {
    private static var activity: NSObjectProtocol?

    static func begin() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "Security Robot armed"
        )
        Logger.app.info("Sleep assertions: system + display sleep disabled")
    }

    static func end() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
        Logger.app.info("Sleep assertions: released")
    }
}
