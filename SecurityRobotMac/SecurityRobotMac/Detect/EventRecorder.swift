import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import os

/// Persists events as JSONL (one per line) in the current session folder and
/// saves JPEG thumbnails for video-backed events. Sound events carry no
/// thumbnail (the audio queue has no pixel buffer at hand).
final class EventRecorder {
    static let shared = EventRecorder()

    private let queue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.events", qos: .utility)
    private static let ciContext = CIContext()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private var sessionURL: URL?
    private var fileHandle: FileHandle?

    /// Called when an armed session starts / ends (any queue).
    func begin(session: URL) {
        queue.sync {
            sessionURL = session
            try? fileHandle?.close()
            fileHandle = nil
            let path = session.appendingPathComponent("events.jsonl").path
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            fileHandle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path))
            _ = try? fileHandle?.seekToEnd()
        }
    }

    func end() {
        queue.sync {
            sessionURL = nil
            try? fileHandle?.close()
            fileHandle = nil
        }
    }

    /// Appends one event line + thumbnail. Safe to call from any queue.
    /// The pixel buffer is retained for the async write, which keeps its
    /// memory alive (the buffer pool won't recycle it while referenced).
    func record(_ event: SecurityEvent, pixelBuffer: CVPixelBuffer? = nil) {
        queue.async { [weak self] in
            guard let self, let session = self.sessionURL else { return }
            self.appendLocked(event, pixelBuffer: pixelBuffer, session: session)
        }
    }

    // MARK: Internals (queue-confined)

    private func appendLocked(_ event: SecurityEvent, pixelBuffer: CVPixelBuffer?, session: URL) {
        var line = event
        if let pixelBuffer, event.kind == .person || event.kind == .motion,
           let relativePath = writeThumbnail(pixelBuffer: pixelBuffer, session: session) {
            line = SecurityEvent(kind: event.kind, score: event.score,
                                 timestamp: event.timestamp, segment: event.segment,
                                 offsetSeconds: event.offsetSeconds, thumbnail: relativePath)
        }
        if let data = try? Self.encoder.encode(line) {
            fileHandle?.write(data + Data("\n".utf8))
        }
    }

    private func writeThumbnail(pixelBuffer: CVPixelBuffer, session: URL) -> String? {
        let thumbnailsDir = session.appendingPathComponent("thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbnailsDir, withIntermediateDirectories: true)

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard ciImage.extent.width > 0 else { return nil }
        let scale = 320.0 / ciImage.extent.width
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = Self.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }

        let name = UUID().uuidString + ".jpg"
        let url = thumbnailsDir.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage,
                                   [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        // Path relative to the Recordings root — resolvable by the UI.
        return session.lastPathComponent + "/thumbnails/" + name
    }

    // MARK: Decoding (Recordings browser)

    static func decodeEvent(from data: Data) -> SecurityEvent? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(SecurityEvent.self, from: data)
    }

    /// All persisted events of a session, oldest first.
    static func events(in session: URL) -> [SecurityEvent] {
        guard let data = try? Data(contentsOf: session.appendingPathComponent("events.jsonl")) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap {
            decodeEvent(from: Data($0))
        }
    }
}
