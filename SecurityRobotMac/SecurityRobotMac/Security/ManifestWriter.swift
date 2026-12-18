import CryptoKit
import Foundation
import os

/// One line of a session's `manifest.jsonl`. Each line hashes the previous
/// line's exact canonical bytes, so deleting or reordering a line breaks
/// every subsequent hash; rebuilding the file breaks the signature (made by
/// a key that never leaves the Secure Enclave).
struct ManifestLine: Codable, Equatable {
    static let typeHeader = "header"
    static let typeSegment = "segment"
    static let typeEvents = "events"
    static let typeSleep = "sleep"

    let seq: Int
    let type: String
    /// For segment lines: the .mov filename; for events: "events.jsonl".
    let file: String?
    /// SHA-256 hex of the referenced file.
    let sha256: String?
    /// SHA-256 hex of the previous line's canonical JSON bytes
    /// (genesis constant for the header line).
    let prev: String
    let unixTime: Double
    /// Free-form extra info (e.g. "mode=events" on the header).
    let info: String?
}

/// Signature block written to `manifest.sig` after every append.
struct ManifestSignature: Codable {
    let algorithm: String
    let signature: String
    let publicKeyFingerprint: String
    let publicKey: String
    let manifestSHA256: String
}

/// Append-only hash chain for one armed session. All operations run on an
/// internal serial queue and the whole file is re-signed after each append.
final class ManifestWriter {
    static let genesisHash = String(repeating: "0", count: 64)

    let sessionURL: URL
    private let key: IntegrityKey
    private let queue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.manifest", qos: .utility)

    private var lines: [ManifestLine] = []
    private var rawLines: [Data] = [] // canonical bytes of each line, no trailing newline

    init(session: URL, key: IntegrityKey = .shared) {
        sessionURL = session
        self.key = key
    }

    // MARK: Public API (all async — ordering is FIFO on the serial queue)

    func appendHeader(mode: RecordingStore.RecordMode) {
        enqueueLine(ManifestLine(
            seq: 0,
            type: ManifestLine.typeHeader,
            file: nil,
            sha256: nil,
            prev: Self.genesisHash,
            unixTime: Date().timeIntervalSince1970,
            info: "mode=\(mode.rawValue) session=\(sessionURL.lastPathComponent) key=\(key.publicKeyFingerprint)"
        ))
    }

    func appendSegment(_ record: SegmentRecord) {
        enqueueLine(ManifestLine(
            seq: 0, // rewritten below with the true seq (queue-confined)
            type: ManifestLine.typeSegment,
            file: record.file,
            sha256: record.sha256,
            prev: "",
            unixTime: Date().timeIntervalSince1970,
            info: "frames=\(record.frames)"
        ))
    }

    /// System-sleep interruption record (accidental power button,  Sleep,
    /// lid close) — lets the Recordings browser label the resulting gap.
    /// The verifier tolerates unknown line types; the chain walks every
    /// line regardless.
    func appendSleepInterruption(at date: Date = Date()) {
        enqueueLine(ManifestLine(
            seq: 0,
            type: ManifestLine.typeSleep,
            file: nil,
            sha256: nil,
            prev: "",
            unixTime: date.timeIntervalSince1970,
            info: "cause=system-sleep"
        ))
    }

    /// Final line: hashes events.jsonl, then re-signs. Called when the
    /// session ends (after the last segment's line).
    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            let eventsURL = self.sessionURL.appendingPathComponent("events.jsonl")
            if FileManager.default.fileExists(atPath: eventsURL.path) {
                let hash = IntegrityService.hashFile(at: eventsURL) ?? "unreadable"
                self.appendLineLocked(ManifestLine(
                    seq: self.lines.count,
                    type: ManifestLine.typeEvents,
                    file: "events.jsonl",
                    sha256: hash,
                    prev: self.prevHashLocked(),
                    unixTime: Date().timeIntervalSince1970,
                    info: nil
                ))
            }
            self.signLocked()
            Logger.integrity.info("Manifest closed: \(self.lines.count) lines")
        }
    }

    /// Blocks until all queued manifest operations have completed.
    func waitUntilIdle() {
        queue.sync {}
    }

    // MARK: Internals (queue-confined)

    private func enqueueLine(_ line: ManifestLine) {
        queue.async { [weak self] in
            guard let self else { return }
            var line = line
            line = ManifestLine(
                seq: self.lines.count,
                type: line.type,
                file: line.file,
                sha256: line.sha256,
                prev: self.prevHashLocked(),
                unixTime: line.unixTime,
                info: line.info
            )
            self.appendLineLocked(line)
            self.signLocked()
        }
    }

    private func prevHashLocked() -> String {
        guard let last = rawLines.last else { return Self.genesisHash }
        return Self.hex(SHA256.hash(data: last))
    }

    private func appendLineLocked(_ line: ManifestLine) {
        guard let raw = try? Self.canonicalEncoder.encode(line) else { return }
        lines.append(line)
        rawLines.append(raw)
        persistLocked()
    }

    private func persistLocked() {
        var data = Data()
        for raw in rawLines {
            data.append(raw)
            data.append(Data("\n".utf8))
        }
        let manifestURL = sessionURL.appendingPathComponent("manifest.jsonl")
        do {
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            Logger.integrity.error("Manifest write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func signLocked() {
        let bytes = currentManifestBytesLocked()
        let digest = SHA256.hash(data: bytes)
        guard let signature = try? key.sign(Data(digest)) else {
            Logger.integrity.fault("Manifest signing failed")
            return
        }
        let sig = ManifestSignature(
            algorithm: key.algorithmName,
            signature: signature.base64EncodedString(),
            publicKeyFingerprint: key.publicKeyFingerprint,
            publicKey: key.publicKeyExportText,
            manifestSHA256: Self.hex(digest)
        )
        guard let data = try? Self.fileEncoder.encode(sig) else { return }
        do {
            try data.write(to: sessionURL.appendingPathComponent("manifest.sig"), options: .atomic)
        } catch {
            Logger.integrity.error("Manifest signature write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func currentManifestBytesLocked() -> Data {
        var data = Data()
        for raw in rawLines {
            data.append(raw)
            data.append(Data("\n".utf8))
        }
        return data
    }

    // MARK: Encoding

    static let canonicalEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let fileEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        IntegrityKey.hex(digest)
    }
}
