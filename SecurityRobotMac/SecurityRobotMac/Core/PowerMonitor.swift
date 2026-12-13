import Foundation
import IOKit.ps
import os

/// Battery level + charging state via IOKit power sources. macOS port of the
/// iPad `BatteryMonitor` (same published shape) and the CLI recorder's
/// `getBatteryLevel`. On a desktop Mac without a battery, level stays -1
/// ("AC power").
final class PowerMonitor: NSObject, ObservableObject {
    static let shared = PowerMonitor()

    @Published private(set) var level: Int = -1 // -1 = unknown / no battery
    @Published private(set) var isCharging = true

    var isCritical: Bool { !isCharging && level >= 0 && level <= 15 }
    var displayLevel: Int { max(level, 0) }
    var hasBattery: Bool { level >= 0 }

    private var refreshTimer: Timer?

    private override init() {
        super.init()
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return
        }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            guard description[kIOPSTypeKey] as? String == kIOPSBatteryPowerValue else { continue }
            guard let percent = description[kIOPSCurrentCapacityKey] as? Int else { continue }
            let state = description[kIOPSPowerSourceStateKey] as? String
            let charging = description[kIOPSIsChargingKey] as? Bool
            DispatchQueue.main.async {
                self.level = percent
                self.isCharging = charging ?? (state == kIOPSACPowerValue)
            }
            return
        }
        // No battery power source found — desktop Mac on AC.
        DispatchQueue.main.async {
            self.level = -1
            self.isCharging = true
        }
    }
}
