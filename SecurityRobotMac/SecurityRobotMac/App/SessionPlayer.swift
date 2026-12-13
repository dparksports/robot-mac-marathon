import AVFoundation
import Combine
import Foundation
import os

/// Owns playback across a session's segments: maps wall-clock ↔ player
/// time, transparently advances into the next segment when one finishes
/// (press play at 08:00 → the whole session plays like one video), and
/// publishes the current wall-clock instant for the master scrubber's
/// playhead. `seek(to:)` takes a wall-clock date anywhere in the session
/// window — including gap positions, which clamp to the nearest segment.
final class SessionPlayer: NSObject, ObservableObject {
    let player = AVPlayer()

    @Published private(set) var currentWallClock: Date?
    @Published private(set) var currentSpan: SessionTimeline.Span?
    @Published private(set) var isPlaying = false
    @Published private(set) var timeline: SessionTimeline?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    // MARK: Loading / navigation

    func load(_ newTimeline: SessionTimeline, startAt: Date? = nil) {
        teardown()
        timeline = newTimeline
        registerObservers()
        let span = startAt.flatMap { newTimeline.nearestSpan(to: $0) } ?? newTimeline.spans.first
        if let span {
            let at = startAt.flatMap { start -> Date? in
                (start >= span.start && start < span.end) ? start : nil
            } ?? span.start
            play(span: span, at: at, autoplay: false)
        } else {
            currentSpan = nil
            currentWallClock = nil
            player.replaceCurrentItem(with: nil)
        }
    }

    /// Wall-clock seek anywhere in the window; gap instants clamp to the
    /// nearest segment.
    func seek(to date: Date) {
        guard let timeline = timeline else { return }
        guard let span = timeline.span(containing: date) ?? timeline.nearestSpan(to: date) else { return }
        let clamped = min(max(date, span.start), span.end.addingTimeInterval(-0.05))
        if span != currentSpan {
            play(span: span, at: clamped, autoplay: isPlaying)
        } else {
            player.seek(to: CMTime(seconds: clamped.timeIntervalSince(span.start),
                                   preferredTimescale: 600))
            currentWallClock = clamped
        }
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    // MARK: Internals

    private func play(span: SessionTimeline.Span, at date: Date, autoplay: Bool) {
        let item = AVPlayerItem(url: span.segment)
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: max(date.timeIntervalSince(span.start), 0),
                               preferredTimescale: 600))
        if autoplay {
            player.play()
        } else {
            player.pause()
        }
        currentSpan = span
        isPlaying = autoplay
        currentWallClock = date
    }

    private func registerObservers() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            guard let self, let span = self.currentSpan else { return }
            let seconds = time.seconds
            self.currentWallClock = span.start.addingTimeInterval(seconds.isFinite && seconds >= 0 ? seconds : 0)
            // Keep in sync with AVPlayerView's built-in transport controls.
            let playing = self.player.rate > 0
            if playing != self.isPlaying {
                self.isPlaying = playing
            }
        }
        // Any item that finishes belongs to this player (the only AVPlayer
        // in the app), so a nil object filter is safe.
        endObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.AVPlayerItemDidPlayToEndTime,
            object: nil, queue: .main) { [weak self] _ in
            self?.advanceToNextSpan()
        }
    }

    private func advanceToNextSpan() {
        guard let timeline = timeline, let current = currentSpan,
              let next = timeline.span(after: current) else {
            isPlaying = false
            return
        }
        play(span: next, at: next.start, autoplay: true)
        Logger.app.info("Auto-advanced to next segment: \(next.segment.lastPathComponent, privacy: .public)")
    }

    private func teardown() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    deinit {
        teardown()
    }
}
