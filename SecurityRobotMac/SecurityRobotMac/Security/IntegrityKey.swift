import CryptoKit
import Foundation
import os

/// The signing key for tamper evidence. Prefers a Secure Enclave P-256 key
/// (the private key never leaves the chip, so footage cannot be re-signed
/// off this Mac); falls back to an Ed25519 key on machines without an
/// enclave (VMs, Intel Macs without T2).
///
/// Storage: a `0600` file under Application Support, NOT the login Keychain.
/// Keychain ACLs are keyed to the app's path/signature, so every re-download
/// of the app would otherwise trigger a "wants to access your keychain"
/// password prompt. The enclave seed blob is device-bound (useless off this
/// Mac's Secure Enclave), and the whole threat model assumes user-level
/// filesystem access anyway — see the Verify tab's limits note.
final class IntegrityKey {
    enum Backend: String {
        case secureEnclave = "Secure Enclave (P-256)"
        case keychainFallback = "Local file (Ed25519)"
    }

    enum KeyError: Error { case unavailable }

    static let shared = IntegrityKey()

    /// Test hook: redirect key storage (defaults to the app's real location).
    static var storageDirectoryOverride: URL?

    private static var storageDirectory: URL {
        let directory = storageDirectoryOverride
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SecurityRobotMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static var enclaveSeedURL: URL {
        storageDirectory.appendingPathComponent("integrity-key.seed")
    }

    private static var fallbackKeyURL: URL {
        storageDirectory.appendingPathComponent("integrity-key-ed25519.raw")
    }

    private let enclaveKey: SecureEnclave.P256.Signing.PrivateKey?
    private let fallbackKey: Curve25519.Signing.PrivateKey?

    private(set) var backend: Backend

    private init() {
        // 1. Try the Secure Enclave.
        if let key = Self.loadOrCreateEnclaveKey() {
            enclaveKey = key
            fallbackKey = nil
            backend = .secureEnclave
            Logger.integrity.info("Integrity key: Secure Enclave P-256")
            return
        }
        // 2. Fall back to Ed25519 stored on disk.
        enclaveKey = nil
        fallbackKey = Self.loadOrCreateFallbackKey()
        backend = .keychainFallback
        if fallbackKey != nil {
            Logger.integrity.warning("Integrity key: no Secure Enclave — using Ed25519 file fallback")
        } else {
            Logger.integrity.fault("Integrity key: creation failed entirely — signing unavailable")
        }
    }

    // MARK: Signing / verification

    /// Signs the data; returns the raw signature representation.
    func sign(_ data: Data) throws -> Data {
        if let enclaveKey {
            return try enclaveKey.signature(for: data).rawRepresentation
        }
        if let fallbackKey {
            return try fallbackKey.signature(for: data)
        }
        throw KeyError.unavailable
    }

    func verify(_ signature: Data, for data: Data) -> Bool {
        if let enclaveKey {
            do {
                let sig = try P256.Signing.ECDSASignature(rawRepresentation: signature)
                return enclaveKey.publicKey.isValidSignature(sig, for: data)
            } catch { return false }
        }
        if let fallbackKey {
            return fallbackKey.publicKey.isValidSignature(signature, for: data)
        }
        return false
    }

    // MARK: Public key export

    var algorithmName: String {
        switch backend {
        case .secureEnclave: return "P256"
        case .keychainFallback: return "Ed25519"
        }
    }

    var publicKeyRaw: Data {
        if let enclaveKey { return enclaveKey.publicKey.rawRepresentation }
        if let fallbackKey { return fallbackKey.publicKey.rawRepresentation }
        return Data()
    }

    /// SHA-256 fingerprint of the public key (hex), used in records/manifests.
    var publicKeyFingerprint: String {
        Self.hex(SHA256.hash(data: publicKeyRaw))
    }

    /// Human-readable export text: PEM (SPKI) for P-256, base64 raw for Ed25519.
    var publicKeyExportText: String {
        switch backend {
        case .secureEnclave:
            let der = enclaveKey!.publicKey.derRepresentation
            let body = der.base64EncodedString()
                .chunked(into: 64)
                .joined(separator: "\n")
            return "-----BEGIN PUBLIC KEY-----\n\(body)\n-----END PUBLIC KEY-----\n"
        case .keychainFallback:
            return "Ed25519 raw public key (base64): \(fallbackKey!.publicKey.rawRepresentation.base64EncodedString())\n"
        }
    }

    // MARK: Key loading / creation

    private static func loadOrCreateEnclaveKey() -> SecureEnclave.P256.Signing.PrivateKey? {
        if let data = try? Data(contentsOf: enclaveSeedURL), !data.isEmpty,
           let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data) {
            return key
        }
        do {
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error) else {
                return nil
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl)
            try writeSeedFile(key.dataRepresentation, to: enclaveSeedURL)
            return key
        } catch {
            return nil
        }
    }

    private static func loadOrCreateFallbackKey() -> Curve25519.Signing.PrivateKey? {
        if let raw = try? Data(contentsOf: fallbackKeyURL), !raw.isEmpty,
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let key = Curve25519.Signing.PrivateKey()
        do {
            try writeSeedFile(key.rawRepresentation, to: fallbackKeyURL)
        } catch {
            return nil
        }
        return key
    }

    /// Writes a key file with owner-only permissions (0600).
    private static func writeSeedFile(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Hash formatting

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    func chunked(into size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map {
            let start = index(startIndex, offsetBy: $0)
            let end = index(start, offsetBy: min(size, count - $0))
            return String(self[start..<end])
        }
    }
}
