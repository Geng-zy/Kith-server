// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation
import KithContracts

/// Abstraction for encrypted credential persistence (macOS Keychain or AES-256-GCM `secrets.enc`).
public protocol SecretStore: Sendable {
    func get(forKey key: String) async throws -> String?
    func set(_ value: String, forKey key: String) async throws
    func remove(forKey key: String) async throws
    func allKeys() async throws -> Set<String>
}

/// Master key material for `EncryptedFileSecretStore` (`secrets.enc`).
public enum SecretKeySource: Sendable {
    /// Direct 32-byte symmetric key (for managed local key or deterministic tests).
    case symmetricKey(SymmetricKey)
    /// User passphrase derived via PBKDF2-HMAC-SHA256 with a fresh 32-byte random salt per write.
    case passphrase(String, iterations: UInt32 = 210_000)
}

/// Versioned on-disk container format for AES-256-GCM encrypted `secrets.enc`.
public struct EncryptedSecretsEnvelope: Sendable, Equatable, Codable {
    public static let currentVersion = 1
    public static let directKDFName = "direct-symmetric-256"
    public static let pbkdf2KDFName = "pbkdf2-hmac-sha256"

    public let version: Int
    public let kdf: String
    public let iterations: UInt32?
    public let saltBase64: String?
    public let nonceBase64: String
    public let ciphertextBase64: String
    public let tagBase64: String

    public init(
        version: Int,
        kdf: String,
        iterations: UInt32?,
        saltBase64: String?,
        nonceBase64: String,
        ciphertextBase64: String,
        tagBase64: String,
    ) {
        self.version = version
        self.kdf = kdf
        self.iterations = iterations
        self.saltBase64 = saltBase64
        self.nonceBase64 = nonceBase64
        self.ciphertextBase64 = ciphertextBase64
        self.tagBase64 = tagBase64
    }

    /// Canonical additional authenticated data binding header metadata into the GCM tag.
    func authenticatedHeaderData() -> Data {
        let iterStr = iterations.map(String.init) ?? "none"
        let saltStr = saltBase64 ?? "none"
        return Data("kith-secrets-v\(version)|\(kdf)|\(iterStr)|\(saltStr)".utf8)
    }
}

/// Validates secret lookup keys across all `SecretStore` implementations.
enum SecretKeyValidator: Sendable {
    static func validate(_ key: String) throws {
        guard !key.isEmpty else {
            throw KithDomainError(
                code: .secretStoreFailure,
                userFacingSummaryKey: "error.secret.invalid_key",
                diagnosticDetail: "Secret key must not be empty.",
            )
        }
        let hasControl = key.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw KithDomainError(
                code: .secretStoreFailure,
                userFacingSummaryKey: "error.secret.invalid_key",
                diagnosticDetail: "Secret key contains forbidden control characters.",
            )
        }
    }
}
