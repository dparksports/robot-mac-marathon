import Foundation
import os

/// Owns the recordings directory, segment naming, and retention pruning.
final class RecordingStore {
    static let shared = RecordingStore()

    static let retentionKey = "securityrobot.retentionBytes"
    static let segmentMinutesKey = "securityrobot.segmentMinutes"

    let directory: URL

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = documents.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var retentionBytes: UInt64 {
        get {
            let stored = UserDefaults.standard.object(forKey: Self.retentionKey) as? Int
            return UInt64(stored ?? 5_000_000_000)
        }
        set { UserDefaults.standard.set(Int(newValue), forKey: Self.retentionKey) }
    }

    var segmentSeconds: TimeInterval {
        get {
            let minutes = UserDefaults.standard.object(forKey: Self.segmentMinutesKey) as? Int ?? 15
            return TimeInterval(minutes * 60)
        }
        set { UserDefaults.standard.set(Int(newValue / 60), forKey: Self.segmentMinutesKey) }
    }

    func newSegmentURL(date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return directory.appendingPathComponent("rec-\(formatter.string(from: date)).mov")
    }

    func recordings() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "mov" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func usedBytes() -> UInt64 {
        recordings().reduce(0) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return total + UInt64(size)
        }
    }

    /// Deletes oldest segments until total usage fits the retention limit.
    func prune() {
        let limit = retentionBytes
        var total = usedBytes()
        guard total > limit else { return }
        for file in recordings() {
            guard total > limit else { break }
            let size = UInt64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            try? FileManager.default.removeItem(at: file)
            total -= size
            Logger.capture.info("Pruned \(file.lastPathComponent, privacy: .public)")
        }
    }

    static func bytesDescription(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb >= 1_000 ? String(format: "%.2f GB", mb / 1_000) : String(format: "%.0f MB", mb)
    }
}
