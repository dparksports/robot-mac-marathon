import AVKit
import SwiftUI

/// Recordings browser: every retained session with its segments, integrity
/// badges, persisted events, and playback (event click seeks the player).
struct RecordingsView: View {
    @ObservedObject private var integrity = IntegrityManager.shared
    @StateObject private var sessions = LocalState<[URL]>([])
    @StateObject private var selectedSession = LocalState<URL?>(nil)
    @StateObject private var selectedSegment = LocalState<URL?>(nil)
    @StateObject private var sessionEvents = LocalState<[SecurityEvent]>([])
    @StateObject private var player = LocalState<AVPlayer?>(nil)

    var body: some View {
        HStack(spacing: 0) {
            sessionList
                .frame(width: 230)
            Divider()
            if let session = selectedSession.value {
                detail(for: session)
            } else {
                emptyState
            }
        }
        .onAppear(perform: reload)
        .onChange(of: selectedSession.value) { _, _ in reloadSessionDetail() }
    }

    // MARK: Session list

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sessions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(12)
            if sessions.value.isEmpty {
                Text("No sessions yet.\nArm the app to record.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            } else {
                List(sessions.value, id: \.self, selection: selectedSession.binding) { session in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.lastPathComponent)
                            .font(.callout.weight(.medium))
                        Text("\(RecordingStore.shared.segments(in: session).count) segments · "
                             + RecordingStore.bytesDescription(RecordingStore.recursiveSize(of: session)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(session)
                }
                .listStyle(.sidebar)
            }
        }
    }

    // MARK: Session detail (segments + player + events)

    private func detail(for session: URL) -> some View {
        HSplitView {
            VStack(spacing: 0) {
                segmentList(in: session)
                Divider()
                eventList(in: session)
            }
            .frame(minWidth: 360, idealWidth: 420)

            playerPane
                .frame(minWidth: 420, idealWidth: 520)
        }
    }

    private func segmentList(in session: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Segments")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            List(RecordingStore.shared.segments(in: session), id: \.self,
                 selection: selectedSegment.binding) { segment in
                segmentRow(segment)
                    .tag(segment)
            }
            .listStyle(.inset)
        }
        .onChange(of: selectedSegment.value) { _, newValue in
            guard let segment = newValue else { return }
            player.value = AVPlayer(url: segment)
        }
    }

    private func segmentRow(_ segment: URL) -> some View {
        HStack(spacing: 8) {
            integrityBadge(for: segment)
            VStack(alignment: .leading, spacing: 1) {
                Text(segment.lastPathComponent)
                    .font(.callout)
                Text(RecordingStore.bytesDescription(fileSize(of: segment)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .help(integrity.issue(for: segment) ?? "")
    }

    private func integrityBadge(for segment: URL) -> some View {
        Group {
            switch integrity.status(for: segment) {
            case .verified: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .tampered: Image(systemName: "xmark.shield.fill").foregroundStyle(.red)
            case nil: Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    private var playerPane: some View {
        VStack(spacing: 0) {
            if let player = player.value {
                VideoPlayer(player: player)
                if let segment = selectedSegment.value {
                    HStack {
                        Text(segment.lastPathComponent)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([segment])
                        }
                        .font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text("Select a segment to play")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func eventList(in session: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Events (\(sessionEvents.value.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            if sessionEvents.value.isEmpty {
                Text("No events recorded in this session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else {
                List(sessionEvents.value.reversed()) { event in
                    Button {
                        seek(to: event)
                    } label: {
                        EventRow(event: event)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
        }
        .frame(minHeight: 160)
    }

    // MARK: Helpers

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "film.stack")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Select a session")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reload() {
        sessions.value = RecordingStore.shared.sessions()
        if selectedSession.value == nil {
            selectedSession.value = sessions.value.first
        }
        reloadSessionDetail()
    }

    private func reloadSessionDetail() {
        guard let session = selectedSession.value else {
            sessionEvents.value = []
            return
        }
        sessionEvents.value = EventRecorder.events(in: session)
        selectedSegment.value = RecordingStore.shared.segments(in: session).first
        if let segment = selectedSegment.value {
            player.value = AVPlayer(url: segment)
        }
    }

    private func seek(to event: SecurityEvent) {
        // Select the segment the event points at, then seek to the offset.
        if let segmentName = event.segment {
            let segmentURL = selectedSession.value?.appendingPathComponent(segmentName)
            if segmentURL != selectedSegment.value, let segmentURL {
                selectedSegment.value = segmentURL
                player.value = AVPlayer(url: segmentURL)
            }
        }
        guard let player = player.value else { return }
        let seconds = event.offsetSeconds.map { max($0 - 1, 0) } ?? 0
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        player.play()
    }

    private func fileSize(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}
