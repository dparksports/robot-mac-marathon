import CryptoKit
import Foundation
import Security
import os

/// The signing key for tamper evidence. Prefers a Secure Enclave P-256 key
/// (the private key never leaves the chip, so footage cannot be re-signed
/// off this Mac); falls back to an Ed25519 key stored in the Keychain on
/// machines without an enclave (VMs, Intel Macs without T2).
///
/// Either way the key is created once and persisted; the public key is
/// exportable so recordings can be verified on another machine.
final class IntegrityKey {
    enum Backend: String {
        case secureEnclave = "Secure Enclave (P-256)"
        case keychainFallback = "Keychain (Ed25519)"
    }

    enum KeyError: Error { case keychain(OSStatus) }

    static let shared = IntegrityKey()

    private static let service = "com.dparksports.SecurityRobotMac.integrity"
    private static let enclaveAccount = "enclave-seed"
    private static let fallbackAccount = "ed25519-key"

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
        // 2. Fall back to Ed25519 in the Keychain.
        enclaveKey = nil
        fallbackKey = Self.loadOrCreateFallbackKey()
        backend = .keychainFallback
        if fallbackKey != nil {
            Logger.integrity.warning("Integrity key: no Secure Enclave — using Keychain Ed25519 fallback")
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
        throw KeyError.keychain(errSecItemNotFound)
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
        if let blob = keychainRead(account: enclaveAccount) {
            return try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        }
        do {
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error) else {
                return nil
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl)
            try keychainWrite(key.dataRepresentation, account: enclaveAccount)
            return key
        } catch {
            return nil
        }
    }

    private static func loadOrCreateFallbackKey() -> Curve25519.Signing.PrivateKey? {
        if let raw = keychainRead(account: fallbackAccount),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let key = Curve25519.Signing.PrivateKey()
        do {
            try keychainWrite(key.rawRepresentation, account: fallbackAccount)
        } catch {
            return nil
        }
        return key
    }

    // MARK: Keychain helpers

    private static func keychainRead(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func keychainWrite(_ data: Data, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary,
                                         [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(addQuery as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeyError.keychain(status) }
        } else if updateStatus != errSecSuccess {
            throw KeyError.keychain(updateStatus)
        }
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
