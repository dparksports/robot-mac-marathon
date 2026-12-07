import CoreVideo
import CoreGraphics
import Foundation
import UIKit

/// Burns text (timestamp) into a BGRA pixel buffer before encoding — the iPad
/// counterpart of the Mac recorder's burned-in timestamp watermark.
enum PixelBufferAnnotator {
    static func draw(_ lines: [String], on pixelBuffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        guard let context = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }

        let fontSize = CGFloat(max(14, height / 24))
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = CGSize(width: 1, height: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white,
            .shadow: shadow,
        ]

        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        let lineHeight = fontSize * 1.2
        var y = CGFloat(height) - lineHeight * CGFloat(lines.count) - 12
        for line in lines {
            (line as NSString).draw(at: CGPoint(x: 12, y: y), withAttributes: attributes)
            y += lineHeight
        }
    }
}
