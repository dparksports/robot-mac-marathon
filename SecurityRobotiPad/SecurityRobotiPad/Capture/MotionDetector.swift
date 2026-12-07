import CoreVideo
import Foundation

/// Cheap frame-difference score (0...1) computed on a strided luma grid.
/// v1 only surfaces it in the UI; a later version can gate encoding on it.
final class MotionDetector {
    private var previousLuma: [UInt8] = []
    private(set) var lastScore: Double = 0

    func score(for pixelBuffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return lastScore }

        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, width / 64)
        let stepY = max(1, height / 36)

        var samples: [UInt8] = []
        samples.reserveCapacity(64 * 36)
        var row = 0
        while row < height {
            var col = 0
            while col < width {
                let offset = row * bytesPerRow + col * 4 // BGRA: B, G, R, A
                let b = UInt16(pixels[offset])
                let g = UInt16(pixels[offset + 1])
                let r = UInt16(pixels[offset + 2])
                samples.append(UInt8((29 * b + 150 * g + 77 * r) >> 8))
                col += stepX
            }
            row += stepY
        }

        if previousLuma.count == samples.count {
            var total = 0
            for index in 0..<samples.count {
                total += abs(Int(samples[index]) - Int(previousLuma[index]))
            }
            lastScore = Double(total) / Double(samples.count * 255)
        }
        previousLuma = samples
        return lastScore
    }
}
