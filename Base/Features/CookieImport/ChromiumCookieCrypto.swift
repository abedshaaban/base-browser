import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Chromium's cookie encryption on macOS (components/os_crypt/sync/os_crypt_mac.mm):
/// - The password is a random string stored in the login keychain as the generic password
///   "<Browser> Safe Storage".
/// - key = PBKDF2-HMAC-SHA1(password, salt "saltysalt", 1003 iterations, 16 bytes).
/// - `encrypted_value` = "v10" + AES-128-CBC(key, IV = 16 × 0x20, PKCS7).
/// - Since cookie DB schema version 24 the plaintext is prefixed with SHA256(host_key) (32 bytes).
/// - Values without the "v10" prefix are legacy plaintext.
nonisolated enum ChromiumCookieCrypto {
    static let versionPrefix = Data("v10".utf8)
    static let salt = Data("saltysalt".utf8)
    static let iterations = 1003
    static let keyLength = kCCKeySizeAES128
    static let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    static let hostHashLength = 32
    static let hostHashSchemaVersion = 24

    static func deriveKey(password: Data) -> Data {
        pbkdf2SHA1(password: password, salt: salt, iterations: iterations, length: keyLength)
    }

    static func pbkdf2SHA1(password: Data, salt: Data, iterations: Int, length: Int) -> Data {
        var key = Data(count: length)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), UInt32(iterations),
                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), length
                    )
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed: \(status)")
        return key
    }

    static func isEncrypted(_ value: Data) -> Bool { value.starts(with: versionPrefix) }

    /// Decrypts an `encrypted_value` blob. Returns nil if it can't be decrypted with `key`.
    static func decrypt(_ value: Data, key: Data, host: String, schemaVersion: Int) -> Data? {
        guard isEncrypted(value) else { return value }
        guard var plain = crypt(CCOperation(kCCDecrypt), Data(value.dropFirst(versionPrefix.count)), key: key) else {
            return nil
        }
        if schemaVersion >= hostHashSchemaVersion {
            guard plain.count >= hostHashLength else { return nil }
            let expected = Data(SHA256.hash(data: Data(host.utf8)))
            guard plain.prefix(hostHashLength) == expected else { return nil }
            plain = Data(plain.dropFirst(hostHashLength))
        }
        return plain
    }

    /// Inverse of `decrypt`; used to build test fixtures.
    static func encrypt(_ plaintext: Data, key: Data, host: String, schemaVersion: Int) -> Data {
        var input = plaintext
        if schemaVersion >= hostHashSchemaVersion { input = Data(SHA256.hash(data: Data(host.utf8))) + input }
        // Test-fixture helper: encryption with a valid 16-byte key cannot fail.
        // swiftlint:disable:next force_unwrapping
        return versionPrefix + crypt(CCOperation(kCCEncrypt), input, key: key)!
    }

    private static func crypt(_ operation: CCOperation, _ input: Data, key: Data) -> Data? {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inp in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation, CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, ivBytes.baseAddress,
                            inp.baseAddress, input.count, out.baseAddress, out.count, &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
    }
}

/// Reads "<Browser> Safe Storage" from the login keychain. macOS shows an "allow access" prompt.
nonisolated enum KeychainPassword {
    static func read(service: String) throws -> Data {
        // Asking would fail silently; say what the real problem is instead.
        guard CodeIntegrity.isIntact else { throw CookieImportError.appChangedWhileRunning }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw CookieImportError.keychainFailure(service: service, status: status) }
            return data
        case errSecItemNotFound:
            throw CookieImportError.keychainItemNotFound(service: service)
        case errSecUserCanceled:
            // The user saw the question and said no.
            throw CookieImportError.keychainDenied(service: service)
        case errSecAuthFailed, errSecInteractionNotAllowed:
            throw CookieImportError.keychainRefused(service: service)
        default:
            throw CookieImportError.keychainFailure(service: service, status: status)
        }
    }
}
