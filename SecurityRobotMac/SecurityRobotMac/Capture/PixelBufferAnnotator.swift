import AppKit
import CoreVideo

/// Burns the wall-clock timestamp into the frame's pixels (top-right).
/// Port of `timelapse_security.swift drawTimestamp` — already AppKit-based,
/// only restructured as an enum with a cached attribute dictionary. Geometry
/// lives in `StampGeometry` so the Python stamp-decode tools stay compatible.
///
/// Call from the video queue only (the attribute cache is not thread-safe).
enum PixelBufferAnnotator {
    private static var cachedAttrs: [NSAttributedString.Key: Any]?
    private static var cachedWidth = 0

    static func draw(_ text: String, on pixelBuffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        // Text attributes depend on frame size — rebuild only when it changes
        if cachedWidth != width {
            let fontSize = StampGeometry.fontSize(forWidth: CGFloat(width))
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black
            shadow.shadowBlurRadius = max(2.0, fontSize / 12.0)
            cachedAttrs = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: NSColor.white,
                .shadow: shadow,
            ]
            cachedWidth = width
        }
        guard let attrs = cachedAttrs else { return }

        // Draw directly over the BGRA buffer: little-endian ARGB == BGRA bytes
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }

        let nsText = text as NSString
        let size = nsText.size(withAttributes: attrs)
        let margin = StampGeometry.margin(forWidth: CGFloat(width))

        // AppKit drawing is y-up like CGBitmapContext — no flip needed
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsText.draw(at: NSPoint(x: CGFloat(width) - size.width - margin,
                                y: CGFloat(height) - size.height - margin),
                    withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
}
