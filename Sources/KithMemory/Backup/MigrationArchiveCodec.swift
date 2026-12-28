// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CommonCrypto
import Compression
import CryptoKit
import Foundation
import KithContracts
import Security

/// Internal streaming Darwin ZLIB codec (anti-Zip-Bomb) and AAD-authenticated
/// PBKDF2-HMAC-SHA256 / AES-256-GCM envelope encoder/decoder for `EncryptedMigrationArchive`.
enum MigrationArchiveCodec: Sendable {
    static let magicBytes: [UInt8] = [0x4B, 0x4D, 0x41, 0x31] // "KMA1"
    private static let streamChunkSize = 64 * 1024
    private static let gcmTagLength = 16

    struct EnvelopeHeader: Codable, Sendable {
        let formatVersion: Int
        let isEncrypted: Bool
        let kdf: String
        let iterations: UInt32?
        let saltBase64: String?
        let nonceBase64: String?
    }

    // MARK: - Frame Pack & Unpack

    static func packFrame(manifest: MigrationArchiveManifest, entryPayloads: [Data]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let manifestData = try encoder.encode(manifest)
        guard manifestData.count <= Int(UInt32.max) else {
            throw formatError("Archive manifest exceeds 4-byte length prefix.")
        }
        var frame = Data()
        frame.reserveCapacity(4 + manifestData.count + entryPayloads.reduce(0) { $0 + $1.count })
        var lenBE = UInt32(manifestData.count).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        frame.append(manifestData)
        for payload in entryPayloads {
            frame.append(payload)
        }
        return frame
    }

    static func unpackFrame(
        _ frame: Data,
        limits: MigrationArchiveLimits,
    ) throws -> (manifest: MigrationArchiveManifest, payloads: [(
        descriptor: MigrationArchiveEntryDescriptor,
        data: Data,
    )]) {
        guard frame.count >= 4 else {
            throw formatError("Expanded archive frame is truncated before manifest length.")
        }
        let manifestLen = frame.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard manifestLen > 0, 4 + manifestLen <= frame.count else {
            throw formatError("Expanded archive manifest length is invalid or truncated.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: MigrationArchiveManifest
        do {
            manifest = try decoder.decode(
                MigrationArchiveManifest.self,
                from: frame.subdata(in: 4 ..< (4 + manifestLen)),
            )
        } catch {
            throw formatError("Archive manifest JSON is invalid: \(error).")
        }
        guard manifest.formatVersion == MigrationArchiveManifest.currentFormatVersion else {
            throw formatError("Unsupported archive formatVersion=\(manifest.formatVersion).")
        }
        guard manifest.entries.count <= limits.maxEntryCount else {
            throw formatError("Archive entry count \(manifest.entries.count) exceeds limit \(limits.maxEntryCount).")
        }

        var cursor = 4 + manifestLen
        var items: [(MigrationArchiveEntryDescriptor, Data)] = []
        items.reserveCapacity(manifest.entries.count)
        for entry in manifest.entries {
            guard entry.byteCount >= 0, cursor + entry.byteCount <= frame.count else {
                throw formatError("Archive entry '\(entry.relativePath)' exceeds expanded frame bounds.")
            }
            let slice = frame.subdata(in: cursor ..< (cursor + entry.byteCount))
            cursor += entry.byteCount
            guard sha256Hex(slice) == entry.sha256Hex.lowercased() else {
                throw formatError("SHA-256 mismatch for archive entry '\(entry.relativePath)'.")
            }
            items.append((entry, slice))
        }
        guard cursor == frame.count else {
            throw formatError("Archive frame contains unexpected trailing bytes.")
        }
        return (manifest, items)
    }

    // MARK: - Streaming ZLIB (Anti-Zip-Bomb)

    static func compressZlib(_ input: Data) throws -> Data {
        try runZlibStream(input, operation: COMPRESSION_STREAM_ENCODE, maxOutputBytes: nil)
    }

    static func decompressZlib(_ input: Data, maxExpandedBytes: Int) throws -> Data {
        try runZlibStream(input, operation: COMPRESSION_STREAM_DECODE, maxOutputBytes: maxExpandedBytes)
    }

    private static func runZlibStream(
        _ input: Data,
        operation: compression_stream_operation,
        maxOutputBytes: Int?,
    ) throws -> Data {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, operation, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
            throw formatError("Failed to initialize streaming ZLIB codec.")
        }
        defer { compression_stream_destroy(streamPtr) }

        var dstBuffer = [UInt8](repeating: 0, count: streamChunkSize)
        var emptySentinel: UInt8 = 0
        var output = Data()
        let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)

        try withUnsafePointer(to: &emptySentinel) { sentinelPtr in
            try input.withUnsafeBytes { rawSrc in
                let srcPtr = rawSrc.bindMemory(to: UInt8.self).baseAddress ?? sentinelPtr
                streamPtr.pointee.src_ptr = srcPtr
                streamPtr.pointee.src_size = rawSrc.count

                while true {
                    let status: compression_status = try dstBuffer.withUnsafeMutableBufferPointer { rawDst in
                        guard let dstBase = rawDst.baseAddress else {
                            throw formatError("Failed to allocate streaming decompression buffer.")
                        }
                        streamPtr.pointee.dst_ptr = dstBase
                        streamPtr.pointee.dst_size = streamChunkSize
                        return compression_stream_process(streamPtr, flags)
                    }
                    let produced = streamChunkSize - streamPtr.pointee.dst_size
                    if produced > 0 {
                        if let limit = maxOutputBytes, output.count + produced > limit {
                            throw formatError("Archive expanded size exceeds safety ceiling (\(limit) bytes).")
                        }
                        output.append(contentsOf: dstBuffer.prefix(produced))
                    }
                    if status == COMPRESSION_STATUS_END { break }
                    if status == COMPRESSION_STATUS_ERROR {
                        throw formatError("Streaming ZLIB codec encountered corrupted stream.")
                    }
                    if produced == 0, streamPtr.pointee.src_size == 0 {
                        throw formatError("Streaming ZLIB stream ended prematurely without completion.")
                    }
                }
            }
        }
        return output
    }

    // MARK: - Envelope Encryption & Decryption (AAD-Protected AES-256-GCM)

    static func sealEnvelope(compressedPayload: Data, encryption: MigrationArchiveEncryption) throws -> Data {
        let header: EnvelopeHeader
        let key: SymmetricKey?
        let nonce: AES.GCM.Nonce?

        switch encryption {
        case .unencrypted:
            header = EnvelopeHeader(
                formatVersion: MigrationArchiveManifest.currentFormatVersion,
                isEncrypted: false, kdf: "none", iterations: nil, saltBase64: nil, nonceBase64: nil,
            )
            key = nil; nonce = nil
        case let .symmetricKey(symKey):
            guard symKey.bitCount == 256 else { throw secretError("SymmetricKey must be 256 bits.") }
            let gcmNonce = AES.GCM.Nonce()
            header = EnvelopeHeader(
                formatVersion: MigrationArchiveManifest.currentFormatVersion, isEncrypted: true,
                kdf: "direct-256", iterations: nil, saltBase64: nil,
                nonceBase64: Data(gcmNonce).base64EncodedString(),
            )
            key = symKey; nonce = gcmNonce
        case let .passphrase(passphrase, iterations):
            guard !passphrase.isEmpty else { throw secretError("Archive passphrase must not be empty.") }
            guard iterations >= MigrationArchiveEncryption.minimumPBKDF2Iterations else {
                throw secretError("PBKDF2 iterations must be >= \(MigrationArchiveEncryption.minimumPBKDF2Iterations).")
            }
            let salt = try randomBytes(count: 32)
            let derived = try derivePBKDF2(passphrase: passphrase, salt: salt, iterations: iterations)
            let gcmNonce = AES.GCM.Nonce()
            header = EnvelopeHeader(
                formatVersion: MigrationArchiveManifest.currentFormatVersion, isEncrypted: true,
                kdf: "pbkdf2-hmac-sha256", iterations: iterations,
                saltBase64: salt.base64EncodedString(), nonceBase64: Data(gcmNonce).base64EncodedString(),
            )
            key = derived; nonce = gcmNonce
        }

        let headerEncoder = JSONEncoder()
        headerEncoder.outputFormatting = [.sortedKeys]
        let headerData = try headerEncoder.encode(header)
        let body: Data
        if let key, let nonce {
            let sealed = try AES.GCM.seal(compressedPayload, using: key, nonce: nonce, authenticating: headerData)
            var combined = Data()
            combined.reserveCapacity(sealed.ciphertext.count + gcmTagLength)
            combined.append(sealed.ciphertext)
            combined.append(sealed.tag)
            body = combined
        } else {
            body = compressedPayload
        }

        var out = Data()
        out.reserveCapacity(8 + headerData.count + body.count)
        out.append(contentsOf: magicBytes)
        var headerLenBE = UInt32(headerData.count).bigEndian
        withUnsafeBytes(of: &headerLenBE) { out.append(contentsOf: $0) }
        out.append(headerData)
        out.append(body)
        return out
    }

    static func openEnvelope(
        _ rawArchive: Data,
        encryption: MigrationArchiveEncryption,
    ) throws -> (compressedPayload: Data, isEncrypted: Bool) {
        guard rawArchive.count >= 8, Array(rawArchive.prefix(4)) == magicBytes else {
            throw formatError("Invalid migration archive magic header.")
        }
        let headerLen = rawArchive.subdata(in: 4 ..< 8).reduce(0) { ($0 << 8) | Int($1) }
        guard headerLen > 0, 8 + headerLen <= rawArchive.count else {
            throw formatError("Migration archive envelope header length is invalid.")
        }
        let headerData = rawArchive.subdata(in: 8 ..< (8 + headerLen))
        let payload = rawArchive.subdata(in: (8 + headerLen) ..< rawArchive.count)
        let header: EnvelopeHeader
        do {
            header = try JSONDecoder().decode(EnvelopeHeader.self, from: headerData)
        } catch {
            throw formatError("Migration archive envelope header JSON is corrupted.")
        }
        guard header.formatVersion == MigrationArchiveManifest.currentFormatVersion else {
            throw formatError("Unsupported migration archive envelope version=\(header.formatVersion).")
        }

        if !header.isEncrypted {
            guard header.kdf == "none" else { throw formatError("Unencrypted envelope declared unexpected KDF.") }
            return (payload, false)
        }

        let key = try resolveDecryptionKey(header: header, encryption: encryption)
        guard payload.count >= gcmTagLength,
              let nonceB64 = header.nonceBase64,
              let nonceData = Data(base64Encoded: nonceB64) else {
            throw secretError("Encrypted migration archive is truncated or missing nonce.")
        }
        let ciphertext = payload.prefix(payload.count - gcmTagLength)
        let tag = payload.suffix(gcmTagLength)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData), ciphertext: ciphertext, tag: tag)
            let decrypted = try AES.GCM.open(box, using: key, authenticating: headerData)
            return (decrypted, true)
        } catch {
            throw secretError("Archive authentication/decryption failed (wrong passphrase/key or tampered archive).")
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private Crypto Helpers

    private static func resolveDecryptionKey(
        header: EnvelopeHeader, encryption: MigrationArchiveEncryption,
    ) throws -> SymmetricKey {
        switch (encryption, header.kdf) {
        case (.unencrypted, _):
            throw secretError("Archive is encrypted; a passphrase or symmetric key is required.")
        case let (.symmetricKey(key), "direct-256"):
            guard key.bitCount == 256 else { throw secretError("SymmetricKey must be 256 bits.") }
            return key
        case let (.passphrase(passphrase, _), "pbkdf2-hmac-sha256"):
            guard !passphrase.isEmpty else { throw secretError("Archive passphrase must not be empty.") }
            guard let saltB64 = header.saltBase64, let salt = Data(base64Encoded: saltB64), salt.count >= 16,
                  let iters = header.iterations, iters >= MigrationArchiveEncryption.minimumPBKDF2Iterations else {
                throw secretError("Encrypted archive PBKDF2 header parameters are invalid or weak.")
            }
            return try derivePBKDF2(passphrase: passphrase, salt: salt, iterations: iters)
        default:
            throw secretError("Provided encryption mode does not match archive KDF '\(header.kdf)'.")
        }
    }

    private static func derivePBKDF2(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passBytes = Array(passphrase.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status: CCCryptorStatus = salt.withUnsafeBytes { saltBuf in
            let saltPtr = saltBuf.bindMemory(to: UInt8.self).baseAddress
            return passBytes.withUnsafeBufferPointer { passBuf in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), passBuf.baseAddress, passBuf.count,
                    saltPtr, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations, &derived, derived.count,
                )
            }
        }
        guard status == kCCSuccess else { throw secretError("PBKDF2 derivation failed (status=\(status)).") }
        return SymmetricKey(data: derived)
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw secretError("SecRandomCopyBytes failed.")
        }
        return Data(bytes)
    }

    private static func formatError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat, userFacingSummaryKey: "backup.error.invalid_archive",
            diagnosticDetail: detail,
        )
    }

    private static func secretError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .secretStoreFailure, userFacingSummaryKey: "backup.error.archive_auth_failed",
            diagnosticDetail: detail,
        )
    }
}
