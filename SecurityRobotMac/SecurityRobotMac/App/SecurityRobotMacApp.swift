import AppKit
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Show alarm notifications as banners even while the app is in the
        // foreground (the alarm banner is visible, but the user may be on
        // another display or the screen may be locked).
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Finalize + sign the last segment and close the manifest even on
        // quit-while-armed. A hard crash leaves the last segment unsigned —
        // the verifier flags that by design.
        CapturePipeline.shared.finishEverythingSync()
    }
}

@main
struct SecurityRobotMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 1040, minHeight: 660)
        }
    }
}
