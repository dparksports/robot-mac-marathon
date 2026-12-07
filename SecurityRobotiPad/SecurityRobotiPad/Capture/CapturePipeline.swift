import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import UIKit
import os

/// Camera capture pipeline: hardware-throttled fps, segmented HEVC writer with
/// burned-in timestamps, motion score, and the stall watchdog (ported from the
/// Mac timelapse recorder).
///
/// Threading: @Published properties are updated on the main queue; session
/// configuration happens on `sessionQueue`; sample buffers arrive on `videoQueue`.
final class CapturePipeline: NSObject, ObservableObject {
    static let shared = CapturePipeline()

    // MARK: Published status (main queue)
    @Published private(set) var permissionGranted = false
    @Published private(set) var cameraAvailable = false
    @Published private(set) var targetFPS: Int32 = 6
    @Published private(set) var isRecording = false
    @Published private(set) var framesWritten = 0
    @Published private(set) var currentSegmentName = "—"
    @Published private(set) var lastFrameAt: Date?
    @Published private(set) var motionPercent: Double = 0

    let session = AVCaptureSession()

    // MARK: Queues and non-UI state
    private let sessionQueue = DispatchQueue(label: "com.dparksports.SecurityRobotiPad.session")
    private let videoQueue = DispatchQueue(label: "com.dparksports.SecurityRobotiPad.video")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let motionDetector = MotionDetector()
    private var observers: [NSObjectProtocol] = []

    private var videoDeviceInput: AVCaptureDeviceInput?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var segmentStartPTS = CMTime.invalid
    private var lastAppendedPTS = CMTime.invalid
    private var activeFPS: Int32 = 6 // written on sessionQueue, read on videoQueue
    private var recordingRequested = false
    private var framesThisSegment = 0

    // Watchdog state
    private var watchdog: DispatchSourceTimer?
    private var lastBufferDate = Date()
    private var sceneActive = true

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private override init() {
        super.init()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.handleSceneActivity(active: true)
        })
        observers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.handleSceneActivity(active: false)
        })

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                self?.permissionGranted = granted
            }
            guard granted else {
                Logger.capture.error("Camera permission denied")
                return
            }
            self?.configureSession()
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Configuration

    private func configureSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                Logger.capture.error("No back camera available (running on a simulator?)")
                DispatchQueue.main.async { self.cameraAvailable = false }
                return
            }
            guard self.session.canAddInput(input) else {
                Logger.capture.error("Cannot add camera input to session")
                return
            }
            guard self.session.canAddOutput(self.videoOutput) else {
                Logger.capture.error("Cannot add video output to session")
                return
            }

            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1280x720
            self.session.addInput(input)
            self.session.addOutput(self.videoOutput)
            if let connection = self.videoOutput.connection(with: .video),
               connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
            self.session.commitConfiguration()

            self.videoDeviceInput = input
            self.applyFrameDuration(self.activeFPS, on: input.device)
            self.session.startRunning()
            DispatchQueue.main.async { self.cameraAvailable = true }
            self.startWatchdog()
            Logger.capture.info("Capture session running at \(self.activeFPS) fps")
        }
    }

    /// Main thread only.
    func setTargetFPS(_ fps: Int32) {
        targetFPS = fps
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activeFPS = fps
            if let device = self.videoDeviceInput?.device {
                self.applyFrameDuration(fps, on: device)
            }
            Logger.capture.info("Target FPS set to \(fps)")
        }
    }

    /// On iOS the frame-rate throttle lives on the device, not the connection.
    private func applyFrameDuration(_ fps: Int32, on device: AVCaptureDevice) {
        let duration = CMTime(value: 1, timescale: max(fps, 1))
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            Logger.capture.error("Cannot lock camera for frame-rate config: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Recording control

    /// Main thread only.
    func startRecording() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            self.recordingRequested = true
            RecordingStore.shared.prune()
            Logger.capture.info("Recording requested")
        }
    }

    /// Main thread only.
    func stopRecording() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            self.recordingRequested = false
            self.finishCurrentSegment()
            DispatchQueue.main.async { self.isRecording = false }
            Logger.capture.info("Recording stopped")
        }
    }

    // MARK: Segments (video queue)

    private func beginSegment(at pts: CMTime) {
        let url = RecordingStore.shared.newSegmentURL()
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else {
            Logger.capture.error("Cannot create segment writer at \(url.path, privacy: .public)")
            return
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: 1280,
            AVVideoHeightKey: 720,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_000_000
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 1280,
                kCVPixelBufferHeightKey as String: 720
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            Logger.capture.error("startWriting failed: \(writer.error?.localizedDescription ?? "unknown", privacy: .public)")
            return
        }
        writer.startSession(atSourceTime: pts)

        self.writer = writer
        self.writerInput = input
        self.adaptor = adaptor
        self.segmentStartPTS = pts
        self.framesThisSegment = 0

        let name = url.lastPathComponent
        DispatchQueue.main.async { self.currentSegmentName = name }
        Logger.capture.info("Segment started: \(name, privacy: .public)")
    }

    private func finishCurrentSegment() {
        guard let writer, let input = writerInput else { return }
        input.markAsFinished()
        writer.finishWriting { [weak self] in
            guard let self else { return }
            if writer.status == .failed {
                Logger.capture.error("Segment failed: \(writer.error?.localizedDescription ?? "unknown", privacy: .public)")
                try? FileManager.default.removeItem(at: writer.outputURL)
            } else {
                Logger.capture.info("Segment saved: \(writer.outputURL.lastPathComponent, privacy: .public)")
            }
            DispatchQueue.main.async { self.currentSegmentName = "—" }
            RecordingStore.shared.prune()
        }
        self.writer = nil
        self.writerInput = nil
        self.adaptor = nil
        self.segmentStartPTS = .invalid
        self.framesThisSegment = 0
    }

    // MARK: Stall watchdog (port of the Mac sleep-stall watchdog)

    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + 15, repeating: 10, leeway: .seconds(8))
        timer.setEventHandler { [weak self] in
            self?.checkForStall()
        }
        timer.resume()
        watchdog = timer
    }

    private func checkForStall() {
        guard sceneActive, cameraAvailable else { return }
        let idle = Date().timeIntervalSince(lastBufferDate)
        guard idle > 12 else { return }
        Logger.capture.error("Stall detected: \(Int(idle))s without frames — restarting session")
        session.stopRunning()
        session.startRunning()
    }

    private func handleSceneActivity(active: Bool) {
        sceneActive = active
        if active {
            lastBufferDate = Date()
            sessionQueue.async { [weak self] in
                self?.session.startRunning()
            }
        }
    }
}

// MARK: - Sample buffer handling (video queue)

extension CapturePipeline: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        lastBufferDate = Date()

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Motion score (cheap, once per delivered frame)
        let motion = motionDetector.score(for: pixelBuffer)
        DispatchQueue.main.async { self.motionPercent = (motion * 100).rounded() }

        // Burn-in before encode
        PixelBufferAnnotator.draw(
            [Self.timestampFormatter.string(from: Date())],
            on: pixelBuffer
        )

        guard recordingRequested else { return }

        // Software rate-limit on top of the hardware throttle
        if lastAppendedPTS.isValid {
            let elapsed = CMTimeSubtract(pts, lastAppendedPTS)
            let gate = CMTime(value: 850, timescale: 1000 * max(activeFPS, 1))
            if CMTimeCompare(elapsed, gate) < 0 { return }
        }

        // Rotate segments by PTS age
        if segmentStartPTS.isValid,
           CMTimeGetSeconds(CMTimeSubtract(pts, segmentStartPTS)) >= RecordingStore.shared.segmentSeconds {
            finishCurrentSegment()
        }

        if writer == nil {
            beginSegment(at: pts)
            guard writer != nil else { return }
            DispatchQueue.main.async { self.isRecording = true }
        }

        guard let input = writerInput, let adaptor,
              let writer, writer.status == .writing,
              input.isReadyForMoreMediaData else { return }

        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            lastAppendedPTS = pts
            framesThisSegment += 1
            DispatchQueue.main.async {
                self.framesWritten += 1
                self.lastFrameAt = Date()
            }
        } else {
            Logger.capture.error("Append failed (writer status \(writer.status.rawValue)); rotating segment")
            finishCurrentSegment()
            beginSegment(at: pts)
            lastAppendedPTS = .invalid
        }
    }
}
