import CommonCrypto
import Foundation
import Security

/// Salted-hash storage for the camera passcode. The 4-digit code is never
/// written to disk — only `rounds:salt:hash` (PBKDF2-HMAC-SHA256), so a
/// person reading the app's data files learns nothing recoverable. Verify
/// cost (~50 ms at 100k rounds) also rate-limits offline guessing and stays
/// imperceptible for arm/disarm/alarm-cancel submits.
enum PasscodeHasher {
    static let defaultRounds: UInt32 = 100_000
    private static let derivedLength = 32
    private static let saltLength = 16

    // MARK: API

    /// Creates a fresh salted hash. Returns `rounds:saltHex:hashHex` or nil.
    static func hash(_ code: String) -> String? {
        var salt = Data(repeating: 0, count: saltLength)
        let saltStatus = salt.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, saltLength, base)
        }
        guard saltStatus == errSecSuccess else { return nil }
        guard let derived = derive(code, salt: salt, rounds: defaultRounds) else { return nil }
        return "\(defaultRounds):\(salt.hexEncoded):\(derived.hexEncoded)"
    }

    /// Constant-ish-time verify against a stored `rounds:saltHex:hashHex`.
    static func verify(_ code: String, stored: String) -> Bool {
        let parts = stored.split(separator: ":")
        guard parts.count == 3,
              let rounds = UInt32(parts[0]),
              let salt = Data(hexEncoded: String(parts[1])),
              let expected = Data(hexEncoded: String(parts[2])),
              let candidate = derive(code, salt: salt, rounds: rounds) else {
            return false
        }
        return timingSafeEqual(candidate, expected)
    }

    /// XOR-fold compare — no early exit on the first differing byte.
    static func timingSafeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    // MARK: PBKDF2

    private static func derive(_ code: String, salt: Data, rounds: UInt32) -> Data? {
        let passwordData = Data(code.utf8)
        guard !passwordData.isEmpty, !salt.isEmpty else { return nil }
        var derived = Data(repeating: 0, count: derivedLength)
        let status = derived.withUnsafeMutableBytes { derivedBuffer in
            salt.withUnsafeBytes { saltBuffer in
                passwordData.withUnsafeBytes { passwordBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        rounds,
                        derivedBuffer.bindMemory(to: UInt8.self).baseAddress,
                        derivedLength)
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }
}

extension Data {
    var hexEncoded: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexEncoded string: String) {
        guard string.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(string.count / 2)
        var index = string.startIndex
        while index < string.endIndex {
            let end = string.index(index, offsetBy: 2)
            guard let byte = UInt8(string[index..<end], radix: 16) else { return nil }
            bytes.append(byte)
            index = end
        }
        self.init(bytes)
    }
}
