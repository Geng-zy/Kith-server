// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import KithContracts
import Security

/// Open-source distribution & migration secret store backed by AES-256-GCM encrypted `secrets.enc`.
/// Enforces fresh 96-bit nonces per save, atomic 0600 POSIX replacement with fsync, and fail-closed decryption.
public actor EncryptedFileSecretStore: SecretStore {
    public let fileURL: URL
    private let keySource: SecretKeySource
    private var cachedSecrets: [String: String]?

    public init(fileURL: URL, keySource: SecretKeySource) {
        self.fileURL = fileURL.standardizedFileURL
        self.keySource = keySource
    }

    public func get(forKey key: String) async throws -> String? {
        try SecretKeyValidator.validate(key)
        let secrets = try loadSecretsIfNeeded()
        return secrets[key]
    }

    public func set(_ value: String, forKey key: String) async throws {
        try SecretKeyValidator.validate(key)
        var secrets = try loadSecretsIfNeeded()
        secrets[key] = value
        try persist(secrets)
        cachedSecrets = secrets
    }

    public func remove(forKey key: String) async throws {
        try SecretKeyValidator.validate(key)
        var secrets = try loadSecretsIfNeeded()
        guard secrets.removeValue(forKey: key) != nil else {
            return
        }
        try persist(secrets)
        cachedSecrets = secrets
    }

    public func allKeys() async throws -> Set<String> {
        let secrets = try loadSecretsIfNeeded()
        return Set(secrets.keys)
    }

    // MARK: - Persistence & Cryptography

    private func loadSecretsIfNeeded() throws -> [String: String] {
        if let cachedSecrets {
            return cachedSecrets
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            let empty: [String: String] = [:]
            cachedSecrets = empty
            return empty
        }

        let rawData: Data
        do {
            rawData = try Data(contentsOf: fileURL)
        } catch {
            throw storeError("Failed to read encrypted secrets container.")
        }

        let envelope: EncryptedSecretsEnvelope
        do {
            envelope = try JSONDecoder().decode(EncryptedSecretsEnvelope.self, from: rawData)
        } catch {
            throw storeError("Encrypted secrets container JSON is corrupted or invalid.")
        }

        guard envelope.version == EncryptedSecretsEnvelope.currentVersion else {
            throw storeError("Unsupported encrypted secrets container version: \(envelope.version).")
        }

        guard let nonceData = Data(base64Encoded: envelope.nonceBase64),
              let ciphertextData = Data(base64Encoded: envelope.ciphertextBase64),
              let tagData = Data(base64Encoded: envelope.tagBase64)
        else {
            throw storeError("Encrypted secrets container contains malformed base64 fields.")
        }

        let symmetricKey = try resolveDecryptionKey(for: envelope)
        let plaintext: Data
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertextData, tag: tagData)
            plaintext = try AES.GCM.open(
                sealedBox,
                using: symmetricKey,
                authenticating: envelope.authenticatedHeaderData(),
            )
        } catch {
            throw storeError("AES-256-GCM authentication or decryption failed (wrong key or tampered data).")
        }

        let decoded: [String: String]
        do {
            decoded = try JSONDecoder().decode([String: String].self, from: plaintext)
        } catch {
            throw storeError("Decrypted secrets payload is not a valid key-value map.")
        }

        cachedSecrets = decoded
        return decoded
    }

    private func persist(_ secrets: [String: String]) throws {
        let parentDir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plaintext = try encoder.encode(secrets)

        let (kdfName, iterations, saltBase64, symmetricKey) = try resolveEncryptionKey()
        let nonce = AES.GCM.Nonce()
        let headerEnvelope = EncryptedSecretsEnvelope(
            version: EncryptedSecretsEnvelope.currentVersion,
            kdf: kdfName,
            iterations: iterations,
            saltBase64: saltBase64,
            nonceBase64: Data(nonce).base64EncodedString(),
            ciphertextBase64: "",
            tagBase64: "",
        )

        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(
                plaintext,
                using: symmetricKey,
                nonce: nonce,
                authenticating: headerEnvelope.authenticatedHeaderData(),
            )
        } catch {
            throw storeError("AES-256-GCM encryption failed.")
        }

        let finalEnvelope = EncryptedSecretsEnvelope(
            version: EncryptedSecretsEnvelope.currentVersion,
            kdf: kdfName,
            iterations: iterations,
            saltBase64: saltBase64,
            nonceBase64: Data(nonce).base64EncodedString(),
            ciphertextBase64: sealed.ciphertext.base64EncodedString(),
            tagBase64: sealed.tag.base64EncodedString(),
        )

        let diskEncoder = JSONEncoder()
        diskEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let serialized = try diskEncoder.encode(finalEnvelope)

        try atomicWriteMode0600(data: serialized, destination: fileURL)
    }

    private func resolveEncryptionKey() throws -> (String, UInt32?, String?, SymmetricKey) {
        switch keySource {
        case let .symmetricKey(key):
            guard key.bitCount == 256 else {
                throw storeError("SymmetricKey must be exactly 256 bits (32 bytes).")
            }
            return (EncryptedSecretsEnvelope.directKDFName, nil, nil, key)
        case let .passphrase(passphrase, iterations):
            guard !passphrase.isEmpty else {
                throw storeError("Passphrase must not be empty.")
            }
            guard iterations >= 100_000 else {
                throw storeError("PBKDF2 iteration count must be at least 100,000.")
            }
            let salt = try generateRandomBytes(count: 32)
            let key = try derivePBKDF2Key(passphrase: passphrase, salt: salt, iterations: iterations)
            return (EncryptedSecretsEnvelope.pbkdf2KDFName, iterations, salt.base64EncodedString(), key)
        }
    }

    private func resolveDecryptionKey(for envelope: EncryptedSecretsEnvelope) throws -> SymmetricKey {
        switch (keySource, envelope.kdf) {
        case (.symmetricKey(let key), EncryptedSecretsEnvelope.directKDFName):
            guard key.bitCount == 256 else {
                throw storeError("SymmetricKey must be exactly 256 bits (32 bytes).")
            }
            return key
        case (.passphrase(let passphrase, _), EncryptedSecretsEnvelope.pbkdf2KDFName):
            guard let saltBase64 = envelope.saltBase64,
                  let salt = Data(base64Encoded: saltBase64),
                  salt.count >= 16,
                  let iterations = envelope.iterations,
                  iterations >= 100_000
            else {
                throw storeError("PBKDF2 parameters in encrypted container are missing or weak.")
            }
            return try derivePBKDF2Key(passphrase: passphrase, salt: salt, iterations: iterations)
        default:
            throw storeError("Configured key source does not match container KDF '\(envelope.kdf)'.")
        }
    }

    private func derivePBKDF2Key(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passwordBytes = Array(passphrase.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: 32)

        let status: CCCryptorStatus = salt.withUnsafeBytes { saltBuffer in
            let saltPointer = saltBuffer.bindMemory(to: UInt8.self).baseAddress
            return passwordBytes.withUnsafeBufferPointer { passBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passBuffer.baseAddress,
                    passBuffer.count,
                    saltPointer,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derivedBytes,
                    derivedBytes.count,
                )
            }
        }

        guard status == kCCSuccess else {
            throw storeError("PBKDF2-HMAC-SHA256 key derivation failed (status=\(status)).")
        }
        return SymmetricKey(data: derivedBytes)
    }

    private func generateRandomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw storeError("SecRandomCopyBytes failed (status=\(status)).")
        }
        return Data(bytes)
    }

    private func atomicWriteMode0600(data: Data, destination: URL) throws {
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".secrets.tmp.\(UUID().uuidString)", isDirectory: false)
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw storeError("Failed to create 0600 temporary secrets file (errno=\(errno)).")
        }

        var renamed = false
        var fdClosed = false
        defer {
            if !fdClosed {
                _ = Darwin.close(fd)
            }
            if !renamed {
                _ = Darwin.unlink(tempURL.path)
            }
        }

        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            throw storeError("Failed to enforce 0600 permissions on temporary secrets file (errno=\(errno)).")
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var writtenTotal = 0
            while writtenTotal < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: writtenTotal), rawBuffer.count - writtenTotal)
                if n > 0 {
                    writtenTotal += n
                } else if n == -1, errno == EINTR {
                    continue
                } else {
                    throw storeError("Failed writing encrypted secrets file (errno=\(errno)).")
                }
            }
        }

        guard Darwin.fsync(fd) == 0 else {
            throw storeError("Failed to fsync encrypted secrets file (errno=\(errno)).")
        }

        guard Darwin.close(fd) == 0 else {
            fdClosed = true
            throw storeError("Failed to close encrypted secrets file (errno=\(errno)).")
        }
        fdClosed = true

        guard Darwin.rename(tempURL.path, destination.path) == 0 else {
            throw storeError("Atomic rename to secrets.enc failed (errno=\(errno)).")
        }
        renamed = true
    }

    private func storeError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .secretStoreFailure,
            userFacingSummaryKey: "error.secret.store_failure",
            diagnosticDetail: detail,
        )
    }
}
