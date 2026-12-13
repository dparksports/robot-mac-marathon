import AVFoundation
import CryptoKit
import CoreGraphics
import Foundation
import os

/// Read side of the tamper protection: verifies signature → chain →
/// per-segment digests → sidecar signatures → unlisted files → burned-in
/// stamp presence. Port of the white-pixel stamp heuristic from
/// `detect_gaps.py check_stamp_region` (the full glyph decode stays in the
/// Python tooling).
enum Verifier {
    enum IntegrityStatus: String {
        case verified
        case warning
        case tampered
    }

    struct SegmentRow: Identifiable {
        let id = UUID()
        let file: String
        let bytes: Int64
        let status: IntegrityStatus
        let issue: String?
        let stamp: String?
    }

    struct SessionResult: Identifiable {
        let id = UUID()
        let session: URL
        let signatureVerified: Bool
        let chainVerified: Bool
        let issues: [String]
        let segments: [SegmentRow]
        let skipped: Bool

        var overall: IntegrityStatus {
            if skipped { return .verified }
            if segments.contains(where: { $0.status == .tampered }) ||
                issues.contains(where: { Self.tamperKeywords.contains($0) }) { return .tampered }
            if segments.contains(where: { $0.status == .warning }) || !issues.isEmpty { return .warning }
            return .verified
        }

        var summary: String {
            switch overall {
            case .verified: return "All checks passed"
            case .warning: return "\(issues.count) warning\(issues.count == 1 ? "" : "s")"
            case .tampered: return "TAMPERING DETECTED"
            }
        }

        private static let tamperKeywords = ["modified", "missing", "invalid", "break", "deleted", "inserted", "rebuilt", "digest mismatch"]
    }

    // MARK: Entry points

    /// Verifies every retained session, skipping the one being recorded.
    static func verifyAll(stampCheck: Bool = true) async -> [SessionResult] {
        let activeSession = RecordingStore.shared.currentSession
        var results: [SessionResult] = []
        for session in RecordingStore.shared.sessions() {
            if session == activeSession {
                results.append(SessionResult(session: session, signatureVerified: false,
                                             chainVerified: false,
                                             issues: ["Skipped — session is being recorded right now"],
                                             segments: [], skipped: true))
                continue
            }
            results.append(await verifySession(at: session, stampCheck: stampCheck))
        }
        return results
    }

    // MARK: Per-session verification

    static func verifySession(at url: URL, stampCheck: Bool) async -> SessionResult {
        let fm = FileManager.default
        var issues: [String] = []
        var rows: [SegmentRow] = []
        var listedFiles: Set<String> = []
        var signatureVerified = false
        var chainVerified = false

        let manifestURL = url.appendingPathComponent("manifest.jsonl")
        guard fm.fileExists(atPath: manifestURL.path),
              let manifestData = try? Data(contentsOf: manifestURL) else {
            issues.append("No manifest — session was never closed cleanly or manifest.jsonl was deleted")
            for segment in RecordingStore.shared.segments(in: url) {
                rows.append(await row(for: segment, status: .warning,
                                      issue: "unsigned (no manifest)", stampCheck: stampCheck))
            }
            return SessionResult(session: url, signatureVerified: false, chainVerified: false,
                                 issues: issues, segments: rows, skipped: false)
        }

        // 1. Manifest signature (the manifest binds the whole session together)
        if let sigData = try? Data(contentsOf: url.appendingPathComponent("manifest.sig")),
           let sig = try? JSONDecoder().decode(ManifestSignature.self, from: sigData) {
            let digest = SHA256.hash(data: manifestData)
            let key = IntegrityKey.shared
            if IntegrityKey.hex(digest) != sig.manifestSHA256 {
                issues.append("Manifest digest mismatch — manifest.jsonl was modified after signing")
            } else if let signature = Data(base64Encoded: sig.signature),
                      key.verify(signature, for: Data(digest)) {
                signatureVerified = true
            } else if sig.publicKeyFingerprint != key.publicKeyFingerprint {
                issues.append("Manifest was signed with a different key — verify externally with the exported public key")
            } else {
                issues.append("Manifest signature invalid — the file was rebuilt or replaced")
            }
        } else {
            issues.append("Missing or unreadable manifest.sig")
        }

        // 2. Chain walk + line parsing
        let rawLines = manifestData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        var chainOK = true
        var previousRaw: Data?
        var segmentLines: [ManifestLine] = []
        var eventsLine: ManifestLine?

        for (index, raw) in rawLines.enumerated() {
            guard !raw.isEmpty else { continue }
            guard let line = try? JSONDecoder().decode(ManifestLine.self, from: Data(raw)) else {
                issues.append("Manifest line \(index) is unparseable")
                chainOK = false
                continue
            }
            let expectedPrev = previousRaw.map { IntegrityKey.hex(SHA256.hash(data: $0)) } ?? ManifestWriter.genesisHash
            if line.seq != index || line.prev != expectedPrev {
                issues.append("Chain break at line \(index) — lines were deleted, reordered, or inserted")
                chainOK = false
            }
            previousRaw = Data(raw)
            switch line.type {
            case ManifestLine.typeSegment:
                segmentLines.append(line)
            case ManifestLine.typeEvents:
                eventsLine = line
            default: break
            }
        }
        chainVerified = chainOK && signatureVerified

        // 3. Per-segment: sidecar signature + file digest
        for line in segmentLines {
            guard let file = line.file else { continue }
            listedFiles.insert(file)
            let segmentURL = url.appendingPathComponent(file)
            guard fm.fileExists(atPath: segmentURL.path) else {
                rows.append(SegmentRow(file: file, bytes: 0, status: .tampered,
                                       issue: "File missing — deleted", stamp: nil))
                continue
            }
            let bytes = Int64((try? segmentURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)

            guard let sidecar = SegmentRecord.loadSidecar(for: segmentURL) else {
                rows.append(await row(for: segmentURL, bytes: bytes, status: .tampered,
                                      issue: "Unsigned — sidecar missing", stampCheck: stampCheck))
                continue
            }

            var status = IntegrityStatus.verified
            var issue: String?
            let key = IntegrityKey.shared
            let canonical = try? sidecar.record.canonicalData()
            let signature = Data(base64Encoded: sidecar.signature)
            if sidecar.record.keyFingerprint != key.publicKeyFingerprint {
                status = .warning
                issue = "Signed with a different key — verify externally with the exported public key"
            } else if canonical == nil || signature == nil || !key.verify(signature!, for: canonical!) {
                status = .tampered
                issue = "Sidecar signature invalid — record was rewritten"
            } else if sidecar.record.sha256 != line.sha256 {
                status = .tampered
                issue = "Record/manifest digest mismatch"
            } else if let actual = IntegrityService.hashFile(at: segmentURL), actual != sidecar.record.sha256 {
                status = .tampered
                issue = "Content modified — digest mismatch"
            } else if sidecar.record.endWallClock < sidecar.record.startWallClock {
                status = .warning
                issue = "Implausible timestamps in record"
            }
            rows.append(await row(for: segmentURL, bytes: bytes, status: status,
                                  issue: issue, stampCheck: stampCheck))
        }

        // 4. Unlisted .mov files (insertion)
        for segment in RecordingStore.shared.segments(in: url) where !listedFiles.contains(segment.lastPathComponent) {
            rows.append(SegmentRow(file: segment.lastPathComponent,
                                   bytes: Int64((try? segment.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0),
                                   status: .tampered,
                                   issue: "Unlisted file — inserted into the session", stamp: nil))
        }

        // 5. Events file
        if let eventsLine, let file = eventsLine.file {
            let eventsURL = url.appendingPathComponent(file)
            if !fm.fileExists(atPath: eventsURL.path) {
                issues.append("events.jsonl missing (listed in manifest)")
            } else if let actual = IntegrityService.hashFile(at: eventsURL), actual != eventsLine.sha256 {
                issues.append("events.jsonl was modified after the session closed")
            }
        }

        return SessionResult(session: url, signatureVerified: signatureVerified,
                             chainVerified: chainVerified, issues: issues,
                             segments: rows.sorted { $0.file < $1.file }, skipped: false)
    }

    private static func row(for segment: URL, bytes: Int64? = nil,
                            status: IntegrityStatus, issue: String?,
                            stampCheck: Bool) async -> SegmentRow {
        let size = bytes ?? Int64((try? segment.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        var stamp: String?
        if status != .tampered, stampCheck {
            stamp = await stampVerdict(for: segment)
        }
        return SegmentRow(file: segment.lastPathComponent, bytes: size,
                          status: status, issue: issue, stamp: stamp)
    }

    // MARK: Burned-in stamp presence check

    /// Samples frames and checks the top-right stamp region for white stamp
    /// pixels (min channel > 200), replicating detect_gaps.py's heuristic.
    static func stampVerdict(for url: URL, samples: Int = 9) async -> String {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0 else {
            return "unreadable"
        }
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !videoTracks.isEmpty else { return "unreadable" }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        var present = 0
        var checked = 0
        for index in 0..<max(samples, 2) {
            let fraction = 0.05 + 0.90 * Double(index) / Double(max(samples, 2) - 1)
            let time = CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: time).image else { continue }
            checked += 1
            if stampPresent(in: cgImage) { present += 1 }
        }
        guard checked > 0 else { return "unreadable" }
        if present == checked { return "stamp ok" }
        if present > 0 { return "STAMP GAPS" }
        return "no watermark"
    }

    private static func stampPresent(in image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        let region = StampGeometry.region(width: CGFloat(width), height: CGFloat(height))
        let x0 = max(0, Int(region.x0))
        let y0Top = max(0, Int(region.y0))
        let x1 = min(width, Int(region.x1))
        let y1Top = min(height, Int(region.y1))
        guard x1 > x0, y1Top > y0Top else { return false }
        let rectWidth = x1 - x0
        let rectHeight = y1Top - y0Top

        guard let ctx = CGContext(data: nil, width: rectWidth, height: rectHeight,
                                  bitsPerComponent: 8, bytesPerRow: rectWidth * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // CG origin is bottom-left; the region is measured from the top.
        ctx.draw(image, in: CGRect(x: -CGFloat(x0), y: -CGFloat(height - y1Top),
                                   width: CGFloat(width), height: CGFloat(height)))
        guard let data = ctx.data else { return false }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var white = 0
        let total = rectWidth * rectHeight
        for index in 0..<total {
            let offset = index * 4
            let r = pixels[offset]
            let g = pixels[offset + 1]
            let b = pixels[offset + 2]
            if min(min(r, g), b) > 200 { white += 1 }
        }
        return Double(white) / Double(total) >= 0.03
    }
}
