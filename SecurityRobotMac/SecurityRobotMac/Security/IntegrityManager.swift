import Foundation
import os

/// Shared verification state for the Verify tab and the integrity badges in
/// the Recordings browser.
final class IntegrityManager: ObservableObject {
    static let shared = IntegrityManager()

    @Published private(set) var results: [Verifier.SessionResult] = []
    @Published private(set) var lastVerifiedAt: Date?
    @Published private(set) var running = false

    func verifyAll(stampCheck: Bool = true) {
        guard !running else { return }
        running = true
        Logger.integrity.info("Verification started (stamp check: \(stampCheck))")
        Task.detached(priority: .utility) { [weak self] in
            let results = await Verifier.verifyAll(stampCheck: stampCheck)
            guard let self else { return }
            await MainActor.run {
                self.results = results
                self.lastVerifiedAt = Date()
                self.running = false
            }
            Logger.integrity.info("Verification finished: \(results.count) sessions")
        }
    }

    /// Cached verdict for a segment (nil = not verified yet).
    func status(for segment: URL) -> Verifier.IntegrityStatus? {
        let session = segment.deletingLastPathComponent()
        guard let result = results.first(where: { $0.session == session }) else { return nil }
        return result.segments.first(where: { $0.file == segment.lastPathComponent })?.status
    }

    func issue(for segment: URL) -> String? {
        let session = segment.deletingLastPathComponent()
        guard let result = results.first(where: { $0.session == session }) else { return nil }
        return result.segments.first(where: { $0.file == segment.lastPathComponent })?.issue
    }
}
