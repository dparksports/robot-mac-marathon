import os

extension Logger {
    static let app = Logger(subsystem: "com.dparksports.SecurityRobotMac", category: "app")
    static let capture = Logger(subsystem: "com.dparksports.SecurityRobotMac", category: "capture")
    static let detect = Logger(subsystem: "com.dparksports.SecurityRobotMac", category: "detect")
    static let integrity = Logger(subsystem: "com.dparksports.SecurityRobotMac", category: "integrity")
}
