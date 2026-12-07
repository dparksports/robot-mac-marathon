import Foundation
import UIKit
import os

/// Screen brightness and idle-timer control. Brightness persists while this
/// app stays foreground; the armed profile uses 0 (backlight essentially off).
enum ScreenController {
    static func setBrightness(_ value: CGFloat) {
        DispatchQueue.main.async {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let screen = scenes.first(where: { $0.activationState == .foregroundActive })?.screen
                ?? scenes.first?.screen
            guard let screen else {
                Logger.app.warning("No window scene available; cannot set brightness")
                return
            }
            screen.brightness = value
        }
    }

    /// While armed the app must never auto-lock: it would suspend in the
    /// background and stop the recording.
    static func setIdleTimerDisabled(_ disabled: Bool) {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = disabled
        }
    }
}
