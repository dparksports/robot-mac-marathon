import Foundation
import Network
import os

enum NetworkGateError: Error {
    case blocked
}

/// In-app equivalent of airplane mode: while armed, no request may leave this
/// app. iOS has no public API to toggle the radios themselves, so we gate every
/// outgoing request through this object instead.
final class NetworkGate: ObservableObject {
    static let shared = NetworkGate()

    @Published private(set) var isBlocked = false
    @Published private(set) var pathStatus = "unknown"

    private let session: URLSession
    private let monitor = NWPathMonitor()

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        monitor.pathUpdateHandler = { [weak self] path in
            let status = path.status == .satisfied ? "connected" : "offline"
            DispatchQueue.main.async {
                self?.pathStatus = status
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.dparksports.SecurityRobotiPad.pathmonitor"))
    }

    var isAllowed: Bool { !isBlocked }

    /// Cancels in-flight requests and refuses all new ones until unblocked.
    func block() {
        isBlocked = true
        Logger.network.info("Network blocked (armed)")
        session.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
    }

    func unblock() {
        isBlocked = false
        Logger.network.info("Network unblocked (disarmed)")
    }

    /// The only sanctioned way to make a request through this app.
    func fetch(_ request: URLRequest) async throws -> Data {
        guard isAllowed else { throw NetworkGateError.blocked }
        let (data, _) = try await session.data(for: request)
        return data
    }
}
