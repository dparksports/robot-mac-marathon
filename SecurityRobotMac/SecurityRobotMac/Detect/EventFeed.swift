import CoreVideo
import Foundation

/// One detection event. Persisted as a JSONL line by `EventRecorder`; the
/// `segment`/`offset` fields let the Recordings browser seek the player to
/// the moment the event happened.
struct SecurityEvent: Identifiable, Codable {
    enum Kind: String, Codable, CaseIterable {
        case person
        case motion
        case sound

        var label: String {
            switch self {
            case .person: return "Person"
            case .motion: return "Motion"
            case .sound: return "Sound"
            }
        }
    }

    let id: UUID
    let kind: Kind
    /// Motion: percent changed pixels. Person: detection confidence. Sound: dBFS.
    let score: Double
    let timestamp: Date
    /// Segment file covering the event ("rec-….mov"), nil when not recording.
    let segment: String?
    /// Seconds into that segment, for playback seek.
    let offsetSeconds: Double?
    /// Thumbnail filename inside the session's thumbnails/ dir, nil for sound.
    let thumbnail: String?

    init(kind: Kind, score: Double, timestamp: Date = Date(),
         segment: String? = nil, offsetSeconds: Double? = nil, thumbnail: String? = nil) {
        id = UUID()
        self.kind = kind
        self.score = score
        self.timestamp = timestamp
        self.segment = segment
        self.offsetSeconds = offsetSeconds
        self.thumbnail = thumbnail
    }
}

/// Live in-memory feed of recent events (newest first) for the GUI. Also
/// forwards events to `EventRecorder` for persistence.
final class EventFeed: ObservableObject {
    static let shared = EventFeed()

    static let maxRecent = 200

    @Published private(set) var recent: [SecurityEvent] = []

    /// Per-kind cooldown so a sustained trigger doesn't spam the feed.
    private var lastEventAt: [SecurityEvent.Kind: Date] = [:]
    private static let cooldown: TimeInterval = 5

    /// Publishes an event unless the same kind fired within the cooldown.
    /// `pixelBuffer` (may be nil, e.g. sound events) is used for the thumbnail.
    /// Returns the published event, or nil when suppressed by the cooldown.
    @discardableResult
    func publish(_ event: SecurityEvent, pixelBuffer: CVPixelBuffer? = nil) -> SecurityEvent? {
        if let last = lastEventAt[event.kind],
           event.timestamp.timeIntervalSince(last) < Self.cooldown {
            return nil
        }
        lastEventAt[event.kind] = event.timestamp

        DispatchQueue.main.async { [weak self] in
            self?.recent.insert(event, at: 0)
            if let recent = self?.recent, recent.count > Self.maxRecent {
                self?.recent.removeLast(recent.count - Self.maxRecent)
            }
        }
        EventRecorder.shared.record(event, pixelBuffer: pixelBuffer)
        return event
    }

    /// Clears the live feed (new arm session).
    func reset() {
        DispatchQueue.main.async { [weak self] in
            self?.recent = []
        }
        lastEventAt = [:]
    }
}
