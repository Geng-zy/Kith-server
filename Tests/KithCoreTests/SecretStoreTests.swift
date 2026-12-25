// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation
import KithContracts
import KithCore
import Security
import Testing

@Suite("SecretStore, AES-256-GCM & EndpointBoundSecretManager")
struct SecretStoreTests {
    private func makeSandbox() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step8a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary directory: \(error)")
            }
        }
    }

    // MARK: - EncryptedFileSecretStore (SymmetricKey Mode)

    @Test("EncryptedFileSecretStore supports full CRUD, reload, 0600 permissions, no plaintext on disk, and fresh nonces")
    func encryptedFileSecretStoreLifecycleAndPermissions() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let secretsURL = sandbox.appendingPathComponent("config/secrets.enc")
        let key = SymmetricKey(size: .bits256)
        let store = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))

        let secretValue = "sk-live-ultra-sensitive-token-99887766"
        try await store.set(secretValue, forKey: "llm.primary.apiKey")
        #expect(try await store.get(forKey: "llm.primary.apiKey") == secretValue)
        #expect(try await store.allKeys() == ["llm.primary.apiKey"])

        // Verify strict POSIX 0600 permissions.
        let attrs = try FileManager.default.attributesOfItem(atPath: secretsURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Verify zero plaintext secret leakage on disk.
        let rawDiskBytes = try Data(contentsOf: secretsURL)
        let rawDiskString = String(decoding: rawDiskBytes, as: UTF8.self)
        #expect(!rawDiskString.contains(secretValue))
        #expect(!rawDiskString.contains("ultra-sensitive-token"))

        let firstEnvelope = try JSONDecoder().decode(EncryptedSecretsEnvelope.self, from: rawDiskBytes)

        // Second write must generate a brand-new 96-bit nonce.
        try await store.set("tg-bot-token-xyz", forKey: "channel.telegram.token")
        let secondEnvelope = try JSONDecoder().decode(
            EncryptedSecretsEnvelope.self,
            from: try Data(contentsOf: secretsURL)
        )
        #expect(firstEnvelope.nonceBase64 != secondEnvelope.nonceBase64)

        // Re-instantiate fresh actor to verify real disk decryption and recovery.
        let reloadedStore = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))
        #expect(try await reloadedStore.get(forKey: "llm.primary.apiKey") == secretValue)
        #expect(try await reloadedStore.get(forKey: "channel.telegram.token") == "tg-bot-token-xyz")
        #expect(try await reloadedStore.allKeys() == ["llm.primary.apiKey", "channel.telegram.token"])

        // Delete key and verify persistence across reload.
        try await reloadedStore.remove(forKey: "llm.primary.apiKey")
        let afterDeleteStore = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))
        #expect(try await afterDeleteStore.get(forKey: "llm.primary.apiKey") == nil)
        #expect(try await afterDeleteStore.get(forKey: "channel.telegram.token") == "tg-bot-token-xyz")
    }

    @Test("EncryptedFileSecretStore rejects 1-byte ciphertext or tag tampering without overwriting the file")
    func encryptedFileSecretStoreTamperDetection() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let secretsURL = sandbox.appendingPathComponent("secrets.enc")
        let key = SymmetricKey(size: .bits256)
        let store = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))
        try await store.set("top-secret-value", forKey: "api.key")

        let originalData = try Data(contentsOf: secretsURL)
        let originalEnvelope = try JSONDecoder().decode(EncryptedSecretsEnvelope.self, from: originalData)

        // Helper to flip 1 byte in a base64 field.
        func flipFirstByte(_ base64: String) throws -> String {
            var bytes = try #require(Data(base64Encoded: base64))
            bytes[0] ^= 0xFF
            return bytes.base64EncodedString()
        }

        // 1. Tamper ciphertext by 1 byte.
        let tamperedCipherEnvelope = EncryptedSecretsEnvelope(
            version: originalEnvelope.version,
            kdf: originalEnvelope.kdf,
            iterations: originalEnvelope.iterations,
            saltBase64: originalEnvelope.saltBase64,
            nonceBase64: originalEnvelope.nonceBase64,
            ciphertextBase64: try flipFirstByte(originalEnvelope.ciphertextBase64),
            tagBase64: originalEnvelope.tagBase64
        )
        let tamperedCipherData = try JSONEncoder().encode(tamperedCipherEnvelope)
        try tamperedCipherData.write(to: secretsURL, options: [.atomic])

        let cipherReader = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))
        await #expect(throws: KithDomainError.self) {
            _ = try await cipherReader.get(forKey: "api.key")
        }
        // On-disk file must remain untouched (never silently overwritten on failure).
        #expect(try Data(contentsOf: secretsURL) == tamperedCipherData)

        // 2. Tamper GCM authentication tag by 1 byte.
        let tamperedTagEnvelope = EncryptedSecretsEnvelope(
            version: originalEnvelope.version,
            kdf: originalEnvelope.kdf,
            iterations: originalEnvelope.iterations,
            saltBase64: originalEnvelope.saltBase64,
            nonceBase64: originalEnvelope.nonceBase64,
            ciphertextBase64: originalEnvelope.ciphertextBase64,
            tagBase64: try flipFirstByte(originalEnvelope.tagBase64)
        )
        let tamperedTagData = try JSONEncoder().encode(tamperedTagEnvelope)
        try tamperedTagData.write(to: secretsURL, options: [.atomic])

        let tagReader = EncryptedFileSecretStore(fileURL: secretsURL, keySource: .symmetricKey(key))
        await #expect(throws: KithDomainError.self) {
            _ = try await tagReader.get(forKey: "api.key")
        }
        #expect(try Data(contentsOf: secretsURL) == tamperedTagData)
    }

    @Test("EncryptedFileSecretStore PBKDF2-HMAC-SHA256 passphrase mode decrypts with right passphrase and rejects wrong one")
    func encryptedFileSecretStorePassphraseMode() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let secretsURL = sandbox.appendingPathComponent("migration-secrets.enc")
        let writer = EncryptedFileSecretStore(
            fileURL: secretsURL,
            keySource: .passphrase("correct-horse-battery-staple", iterations: 210_000)
        )
        try await writer.set("migrated-secret-42", forKey: "backup.key")

        let goodReader = EncryptedFileSecretStore(
            fileURL: secretsURL,
            keySource: .passphrase("correct-horse-battery-staple", iterations: 210_000)
        )
        #expect(try await goodReader.get(forKey: "backup.key") == "migrated-secret-42")

        let wrongReader = EncryptedFileSecretStore(
            fileURL: secretsURL,
            keySource: .passphrase("wrong-passphrase", iterations: 210_000)
        )
        await #expect(throws: KithDomainError.self) {
            _ = try await wrongReader.get(forKey: "backup.key")
        }
    }

    // MARK: - EndpointBoundSecretManager

    @Test("EndpointBoundSecretManager clears old secret on provider/baseURL change and preserves on equivalent normalization")
    func endpointBoundSecretManagerPermutations() async throws {
        let sandbox = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = EncryptedFileSecretStore(
            fileURL: sandbox.appendingPathComponent("endpoint-secrets.enc"),
            keySource: .symmetricKey(SymmetricKey(size: .bits256))
        )
        let manager = EndpointBoundSecretManager(store: store)
        let key = "llm.chat.apiKey"

        let originalEndpoint = EndpointDescriptor(provider: "DeepSeek", baseURL: "https://api.deepseek.com/v1/")
        try await store.set("old-deepseek-key", forKey: key)

        // 1. Equivalent endpoint (casing, default :443 port, missing trailing '/') + .unchanged -> preserve key.
        let equivalentEndpoint = EndpointDescriptor(provider: "deepseek", baseURL: "HTTPS://API.DEEPSEEK.COM:443/v1")
        let preserveResult = try await manager.applyPatch(
            secretKey: key,
            previous: originalEndpoint,
            next: equivalentEndpoint,
            patch: .unchanged
        )
        #expect(preserveResult == .unchanged)
        #expect(try await store.get(forKey: key) == "old-deepseek-key")

        // 2. Changed baseURL + .unchanged -> MUST force-clear old key.
        let newBaseURL = EndpointDescriptor(provider: "deepseek", baseURL: "https://proxy.example.org/v1")
        let urlChangeResult = try await manager.applyPatch(
            secretKey: key,
            previous: equivalentEndpoint,
            next: newBaseURL,
            patch: .unchanged
        )
        #expect(urlChangeResult == .clearedDueToEndpointChange)
        #expect(try await store.get(forKey: key) == nil)

        // 3. Restore key, then change provider + .unchanged -> MUST force-clear old key.
        try await store.set("provider-a-key", forKey: key)
        let newProvider = EndpointDescriptor(provider: "openai-compatible", baseURL: "https://proxy.example.org/v1")
        let providerChangeResult = try await manager.applyPatch(
            secretKey: key,
            previous: newBaseURL,
            next: newProvider,
            patch: .unchanged
        )
        #expect(providerChangeResult == .clearedDueToEndpointChange)
        #expect(try await store.get(forKey: key) == nil)

        // 4. Change endpoint + .set("new-key") -> writes new secret cleanly.
        let thirdEndpoint = EndpointDescriptor(provider: "gemini", baseURL: "https://generativelanguage.googleapis.com")
        let setResult = try await manager.applyPatch(
            secretKey: key,
            previous: newProvider,
            next: thirdEndpoint,
            patch: .set("new-gemini-key")
        )
        #expect(setResult == .updated)
        #expect(try await store.get(forKey: key) == "new-gemini-key")

        // 5. Explicit .clear on same endpoint -> deletes secret.
        let clearResult = try await manager.applyPatch(
            secretKey: key,
            previous: thirdEndpoint,
            next: thirdEndpoint,
            patch: .clear
        )
        #expect(clearResult == .clearedExplicitly)
        #expect(try await store.get(forKey: key) == nil)
    }

    // MARK: - KeychainSecretStore Pure Query & OSStatus Mapping (No Host Keychain Mutation)

    @Test("KeychainSecretStore builds strict device-only queries and maps OSStatus deterministically")
    func keychainQueryBuilderAndStatusMapping() throws {
        let store = KeychainSecretStore(service: "com.kith.secrets.unit-test", accessGroup: "TEAM.kith")
        let addQuery = store.makeAddQuery(forKey: "llm.primary", valueData: Data("val".utf8))

        #expect(addQuery[kSecClass as String] as? String == (kSecClassGenericPassword as String))
        #expect(addQuery[kSecAttrService as String] as? String == "com.kith.secrets.unit-test")
        #expect(addQuery[kSecAttrAccount as String] as? String == "llm.primary")
        #expect(addQuery[kSecAttrAccessGroup as String] as? String == "TEAM.kith")
        #expect(
            addQuery[kSecAttrAccessible as String] as? String
                == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        )

        #expect(try KeychainSecretStore.classifyLookupStatus(errSecSuccess) == true)
        #expect(try KeychainSecretStore.classifyLookupStatus(errSecItemNotFound) == false)
        #expect(throws: KithDomainError.self) {
            _ = try KeychainSecretStore.classifyLookupStatus(errSecAuthFailed)
        }

        try KeychainSecretStore.validateWriteStatus(errSecSuccess, operation: "set")
        #expect(throws: KithDomainError.self) {
            try KeychainSecretStore.validateWriteStatus(errSecInteractionNotAllowed, operation: "set")
        }

        try KeychainSecretStore.validateDeleteStatus(errSecSuccess)
        try KeychainSecretStore.validateDeleteStatus(errSecItemNotFound)
        #expect(throws: KithDomainError.self) {
            try KeychainSecretStore.validateDeleteStatus(errSecIO)
        }
    }
}
