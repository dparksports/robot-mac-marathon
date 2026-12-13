import CoreVideo
import Foundation
import os
import Vision

/// On-device person detection using the Vision framework. Runs at ~1 Hz
/// inline on the video queue (a 720p pass is a few milliseconds on Apple
/// Silicon, so no downscale pipeline is needed) and returns normalized
/// bounding boxes (origin bottom-left) for the live overlay.
final class PersonDetector {
    /// Minimum seconds between analysis passes.
    static let interval: TimeInterval = 1.0

    private let request = VNDetectHumanRectanglesRequest()
    private var lastRun = Date.distantPast

    /// A detected person: normalized bounding box (origin bottom-left) and
    /// the observation confidence.
    struct Detection {
        let rect: CGRect
        let confidence: Double
    }

    /// Returns person detections for this frame, or nil when this frame
    /// wasn't due for an analysis pass.
    func detect(in pixelBuffer: CVPixelBuffer, at now: Date = Date()) -> [Detection]? {
        guard now.timeIntervalSince(lastRun) >= Self.interval else { return nil }
        lastRun = now

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        do {
            try handler.perform([request])
        } catch {
            Logger.detect.error("Vision pass failed: \(error.localizedDescription, privacy: .public)")
            return []
        }

        guard let observations = request.results else { return [] }
        return observations.map {
            Detection(rect: $0.boundingBox, confidence: Double($0.confidence))
        }
    }
}
