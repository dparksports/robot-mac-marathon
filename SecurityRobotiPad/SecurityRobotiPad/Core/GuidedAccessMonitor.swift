import Foundation
import UIKit
import os

/// Tracks Guided Access (kiosk) availability. Guided Access itself cannot be
/// enabled programmatically — the app can only detect it and warn.
final class GuidedAccessMonitor: ObservableObject {
    static let shared = GuidedAccessMonitor()

    @Published private(set) var isEnabled: Bool

    private var observer: NSObjectProtocol?

    private init() {
        isEnabled = UIAccessibility.isGuidedAccessEnabled
        observer = NotificationCenter.default.addObserver(
            forName: UIAccessibility.guidedAccessStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isEnabled = UIAccessibility.isGuidedAccessEnabled
            Logger.app.info("Guided Access \(self.isEnabled ? "enabled" : "disabled")")
        }
    }
}
