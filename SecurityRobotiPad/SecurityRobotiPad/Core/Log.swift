import os

extension Logger {
    static let app = Logger(subsystem: "com.dparksports.SecurityRobotiPad", category: "app")
    static let capture = Logger(subsystem: "com.dparksports.SecurityRobotiPad", category: "capture")
    static let network = Logger(subsystem: "com.dparksports.SecurityRobotiPad", category: "network")
    static let battery = Logger(subsystem: "com.dparksports.SecurityRobotiPad", category: "battery")
}
