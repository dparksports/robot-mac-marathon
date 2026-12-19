import AppKit
import CoreImage
import CoreVideo
import Foundation
import os

/// Injectable for tests: delivers the first-frame photo push.
protocol PhotoPushDispatching {
    func send(_ payload: AlarmPayload, attachmentData: Data, filename: String)
}

/// Posts the event photo to the configured ntfy-style topic as an
/// attachment (binary body + `Filename` header). Same gated path as every
/// other push, so the armed network allowlist applies automatically; the
/// phone's ntfy app renders the image inline in the notification.
struct NTFYPhotoPushDispatcher: PhotoPushDispatching {
    func send(_ payload: AlarmPayload, attachmentData: Data, filename: String) {
        guard let urlString = SleepInterruptionMonitor.shared.pushURL,
              let url = URL(string: urlString) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Person detected \(Self.clockFormatter.string(from: payload.timestamp))",
                         forHTTPHeaderField: "Title")
        request.setValue("rotating_light", forHTTPHeaderField: "Tags")
        request.setValue("high", forHTTPHeaderField: "Priority")
        request.setValue(filename, forHTTPHeaderField: "Filename")
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.httpBody = attachmentData
        request.timeoutInterval = 15
        Task {
            do {
                _ = try await NetworkGate.shared.fetch(request)
                Logger.app.info("Photo push sent (\(attachmentData.count) bytes)")
            } catch {
                Logger.app.error("Photo push failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}

/// Away-mode delivery for armed sessions: the first frame of a person
/// detection event goes straight to the phone as a photo push — immediately
/// at trigger time, deliberately not behind the alarm PIN grace, which is a
/// home-alarm concept (nobody is home to enter the PIN). Opt-in, off by
/// default: photos of the monitored space leave the Mac for the push
/// endpoint, and the setup sheet already supports a self-hosted endpoint.
///
/// One push per event with a cooldown, mirroring the alarm repeat cooldown,
/// so a person lingering in frame can't flood the topic (public ntfy
/// servers rate-limit aggressively).
final class PhotoPushController {
    static let shared = PhotoPushController()

    static let enabledKey = "securityrobotmac.photoPushEnabled"

    /// Minimum spacing between photo pushes. Same number as the alarm's
    /// repeat cooldown so the two channels stay in sync.
    static let cooldown: TimeInterval = 60

    /// Injectable for tests.
    var dispatcher: PhotoPushDispatching = NTFYPhotoPushDispatcher()

    var enabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    private let lock = NSLock()
    private let sendQueue = DispatchQueue(label: "com.dparksports.SecurityRobotMac.photo-push",
                                         qos: .userInitiated)
    private var lastPushAt: Date?

    /// Runs on the caller's queue (the capture video queue) — only the
    /// decision + cooldown bookkeeping happen here; render and network are
    /// async on sendQueue so frame flow is never blocked.
    func pushFirstFrame(_ payload: AlarmPayload, personRects: [CGRect]) {
        guard enabled,
              SleepInterruptionMonitor.shared.pushURL != nil,
              let pixelBuffer = payload.pixelBuffer else { return }
        lock.lock()
        let cooledDown = Date().timeIntervalSince(lastPushAt ?? .distantPast) >= Self.cooldown
        if cooledDown { lastPushAt = Date() }
        lock.unlock()
        guard cooledDown else { return }

        let rects = personRects
        sendQueue.async { [weak self] in
            guard let self else { return }
            guard let data = Self.renderPushPhoto(from: pixelBuffer,
                                                  personRects: rects,
                                                  timestamp: payload.timestamp) else {
                Logger.app.error("Photo push: could not render the event frame")
                return
            }
            let filename = "person-" + Self.fileFormatter.string(from: payload.timestamp) + ".jpg"
            self.dispatcher.send(payload, attachmentData: data, filename: filename)
        }
    }

    // MARK: Photo rendering

    /// Scales the triggering frame to 1280 px wide, draws the person boxes
    /// (normalized, origin bottom-left — Vision convention) and a timestamp
    /// burn-in so the push carries its own wall-clock evidence, then JPEGs
    /// it small enough for ntfy's attachment limit (512 KB on the hosted
    /// service; ~100–200 KB here).
    static func renderPushPhoto(from pixelBuffer: CVPixelBuffer,
                                personRects: [CGRect],
                                timestamp: Date) -> Data? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard ciImage.extent.width > 0 else { return nil }
        let scale = 1280.0 / ciImage.extent.width
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = Int(scaled.extent.width)
        let height = Int(scaled.extent.height)
        let ciContext = CIContext()
        guard let frame = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }

        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))

        ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.35, blue: 0.1, alpha: 0.95))
        ctx.setLineWidth(max(2.0, CGFloat(width) / 320))
        for rect in personRects {
            let box = CGRect(x: rect.minX * CGFloat(width),
                             y: (1 - rect.maxY) * CGFloat(height),
                             width: rect.width * CGFloat(width),
                             height: rect.height * CGFloat(height))
            ctx.stroke(box)
        }

        // Timestamp burn-in, top-right — same visual language as the
        // recorded frames' PixelBufferAnnotator stamp.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let fontSize = max(16.0, CGFloat(width) / 48.0)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black
        shadow.shadowBlurRadius = max(2.0, fontSize / 12)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
        ]
        let text = Self.stampFormatter.string(from: timestamp) as NSString
        let size = text.size(withAttributes: attrs)
        let margin = max(12.0, CGFloat(width) / 48.0)
        // AppKit drawing is y-up like the bitmap context — no flip needed
        text.draw(at: NSPoint(x: CGFloat(width) - size.width - margin,
                              y: CGFloat(height) - size.height - margin),
                  withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()

        guard let composed = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, composed,
                                   [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static let fileFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
