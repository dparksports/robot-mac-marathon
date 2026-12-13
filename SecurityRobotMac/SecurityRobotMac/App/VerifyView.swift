import AppKit
import SwiftUI

/// Verify tab: re-checks signatures, the hash chain, file digests, and the
/// burned-in watermark; shows the signing key and its export.
struct VerifyView: View {
    @ObservedObject private var integrity = IntegrityManager.shared
    @StateObject private var keyBackend = LocalState("")
    @StateObject private var keyFingerprint = LocalState("")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                keyCard
                controlsRow
                if integrity.running {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Verifying signatures, hash chain, and file digests…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(integrity.results) { result in
                    sessionCard(result)
                }
                limitsFootnote
            }
            .padding(20)
        }
        .onAppear(perform: loadKeyInfo)
    }

    // MARK: Key card

    private var keyCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "key.fill")
                    Text("Signing key")
                        .font(.headline)
                    Spacer()
                    Text(keyBackend.value)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                Text("Fingerprint: \(keyFingerprint.value)")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Copy public key") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(IntegrityKey.shared.publicKeyExportText, forType: .string)
                    }
                    Button("Export public key…") { exportPublicKey() }
                    Spacer()
                }
                .controlSize(.small)
                Text("The private key never leaves the \(IntegrityKey.shared.backend == .secureEnclave ? "Secure Enclave" : "Keychain"). Keep a copy of the public key somewhere else — it is what proves footage on this Mac later.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(4)
        }
    }

    // MARK: Controls + results

    private var controlsRow: some View {
        HStack {
            Button {
                integrity.verifyAll(stampCheck: true)
            } label: {
                Label("Verify all recordings", systemImage: "checkmark.shield")
            }
            .disabled(integrity.running)
            if let at = integrity.lastVerifiedAt {
                Text("Last verified \(at.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func sessionCard(_ result: Verifier.SessionResult) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon(for: result.overall))
                        .foregroundStyle(color(for: result.overall))
                    Text(result.session.lastPathComponent)
                        .font(.headline)
                    Spacer()
                    Text(result.summary)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color(for: result.overall))
                }

                HStack(spacing: 12) {
                    Label(result.signatureVerified ? "signature ok" : "signature failed",
                          systemImage: result.signatureVerified ? "checkmark.seal" : "seal")
                    Label(result.chainVerified ? "chain intact" : "chain broken",
                          systemImage: result.chainVerified ? "link" : "link.badge.plus")
                }
                .font(.caption)
                .foregroundStyle(result.signatureVerified && result.chainVerified ? Color.secondary : Color.orange)

                if !result.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(result.issues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if !result.segments.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        ForEach(result.segments) { row in
                            GridRow {
                                Image(systemName: icon(for: row.status))
                                    .foregroundStyle(color(for: row.status))
                                    .gridColumnAlignment(.leading)
                                Text(row.file)
                                    .font(.caption.monospaced())
                                Text(RecordingStore.bytesDescription(row.bytes))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let stamp = row.stamp {
                                    Text(stamp)
                                        .font(.caption)
                                        .foregroundStyle(stamp == "stamp ok" ? Color.green : Color.orange)
                                }
                            }
                        }
                        ForEach(result.segments.filter { $0.issue != nil }) { row in
                            GridRow {
                                Color.clear.frame(width: 0, height: 0)
                                Text(row.issue ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .gridCellColumns(3)
                            }
                        }
                    }
                }
            }
            .padding(4)
        }
    }

    private var limitsFootnote: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Label("What this catches — and what it doesn't", systemImage: "info.circle")
                    .font(.caption.weight(.semibold))
                Text("""
This verifies recordings against the signing key that never left this Mac's Secure Enclave: any modified byte, deleted segment, reordered file, or inserted clip fails verification. The burned-in timestamp check additionally catches naive splices.

It cannot detect footage re-signed by someone running this app on this Mac after tampering with it, and it cannot prove recordings were never made by a modified recorder — for that, cross-check with the Python tools (detect_gaps.py --decode).
""")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(4)
        }
    }

    // MARK: Helpers

    private func loadKeyInfo() {
        keyBackend.value = IntegrityKey.shared.backend.rawValue
        keyFingerprint.value = IntegrityKey.shared.publicKeyFingerprint
    }

    private func exportPublicKey() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "security-robot-public-key.pem"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? IntegrityKey.shared.publicKeyExportText.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func icon(for status: Verifier.IntegrityStatus) -> String {
        switch status {
        case .verified: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .tampered: return "xmark.shield.fill"
        }
    }

    private func color(for status: Verifier.IntegrityStatus) -> Color {
        switch status {
        case .verified: return .green
        case .warning: return .orange
        case .tampered: return .red
        }
    }
}
