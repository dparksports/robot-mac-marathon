import Foundation
import UIKit
import os

final class BatteryMonitor: NSObject, ObservableObject {
    static let shared = BatteryMonitor()

    @Published private(set) var levelPercent: Int = 100 // -1 when unknown
    @Published private(set) var isCharging = false
    @Published private(set) var isLowPowerMode = false

    var isCritical: Bool { !isCharging && levelPercent >= 0 && levelPercent <= 15 }
    var displayLevel: Int { max(levelPercent, 0) }

    private override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        refresh()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh),
                           name: UIDevice.batteryStateDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(refresh),
                           name: UIDevice.batteryLevelDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(powerModeChanged),
                           name: .NSProcessInfoPowerStateDidChange, object: nil)
    }

    @objc private func refresh() {
        let raw = UIDevice.current.batteryLevel // 0.0...1.0, or -1 if unknown
        let level = raw < 0 ? -1 : Int((raw * 100).rounded())
        let state = UIDevice.current.batteryState
        let charging = state == .charging || state == .full
        DispatchQueue.main.async {
            self.levelPercent = level
            self.isCharging = charging
            Logger.battery.debug("Battery \(self.levelPercent)% charging \(self.isCharging)")
        }
    }

    @objc private func powerModeChanged() {
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        DispatchQueue.main.async {
            self.isLowPowerMode = low
            Logger.battery.info("Low power mode \(self.isLowPowerMode)")
        }
    }
}
