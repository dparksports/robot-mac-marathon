import AVFoundation
import CoreMedia
import Foundation

/// RMS level in dBFS computed from the raw Int16 mic buffers — direct port of
/// `timelapse_security.swift measureAudioLevel`. The capture pipeline requests
/// 16-bit little-endian mono PCM from `AVCaptureAudioDataOutput`, so the
/// Int16 assumption below is always valid.
enum SoundMeter {
    static let silence = Float(-160.0)

    static func level(for sampleBuffer: CMSampleBuffer) -> Float {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return silence
        }

        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var data: UnsafeMutablePointer<Int8>?

        let status = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0,
                                                 lengthAtOffsetOut: &lengthAtOffset,
                                                 totalLengthOut: &totalLength,
                                                 dataPointerOut: &data)
        guard status == kCMBlockBufferNoErr, let samples = data else {
            return silence
        }

        let sampleCount = totalLength / 2
        guard sampleCount > 0 else { return silence }

        let int16Ptr = UnsafeRawPointer(samples).bindMemory(to: Int16.self, capacity: sampleCount)
        var sumSquares: Float = 0.0
        for i in 0..<sampleCount {
            let sample = Float(int16Ptr[i]) / Float(Int16.max)
            sumSquares += sample * sample
        }
        let rms = sqrt(sumSquares / Float(sampleCount))
        return rms > 0 ? 20.0 * log10(rms) : silence
    }
}
