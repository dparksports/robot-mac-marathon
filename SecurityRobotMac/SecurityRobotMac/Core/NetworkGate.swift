import Foundation
import Network
import os

/// Monitors network availability and, while armed, marks the app's own
/// networking as blocked. (macOS has no API to force airplane mode the way
/// iOS apps can fake it, so on the Mac this is an informational gate: it
/// blocks this app's own `URLSession` usage and reports path status in the
/// UI. System traffic is unaffected by design.)
final class NetworkGate: ObservableObject {
    static let shared = NetworkGate()

    enum GateError: Error { case blocked }

    @Published private(set) var pathStatus = "—"
    @Published private(set) var blocked = false

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.pathmonitor")
    private lazy var gatedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let status: String
            switch path.status {
            case .satisfied: status = "connected"
            case .unsatisfied: status = "offline"
            case .requiresConnection: status = "requires connection"
            @unknown default: status = "unknown"
            }
            DispatchQueue.main.async {
                self?.pathStatus = status
            }
        }
        monitor.start(queue: monitorQueue)
    }

    /// Host exempt from the armed block — the configured push endpoint, so
    /// the sleep-interruption cushion can notify the user while armed.
    /// Main thread only.
    @Published private(set) var allowlistedHost: String?

    /// Main thread only. Called when the armed profile applies.
    func block() {
        blocked = true
        gatedSession.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
        Logger.app.info("Network gate: blocked (armed)")
    }

    /// Main thread only.
    func unblock() {
        blocked = false
        Logger.app.info("Network gate: unblocked (disarmed)")
    }

    /// Main thread only. nil clears the exemption.
    func allowHost(_ host: String?) {
        allowlistedHost = host
        Logger.app.info("Network gate: push allowlist \(host ?? "none", privacy: .public)")
    }

    /// The only sanctioned way for app code to make a network request.
    /// While armed, only the allowlisted push host may pass.
    func fetch(_ request: URLRequest) async throws -> Data {
        if blocked, request.url?.host != allowlistedHost { throw GateError.blocked }
        let (data, _) = try await gatedSession.data(for: request)
        return data
    }
}
