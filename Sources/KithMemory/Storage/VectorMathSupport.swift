// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation
import KithContracts

/// Deterministic IEEE-754 Float32 vector validation, L2 normalization, little-endian BLOB encoding,
/// and exact `Double`-precision cosine similarity reference math.
public enum VectorEncoding: Sendable {
    /// Validates that `vector` is non-empty, contains only finite components (no `NaN`/`Infinity`),
    /// and has a strictly positive finite L2 norm. Returns the exact `Double` L2 norm.
    @discardableResult
    public static func validate(_ vector: [Float]) throws -> Double {
        guard !vector.isEmpty else {
            throw vectorError("Embedding vector must not be empty.")
        }

        var sumSquares = 0.0
        for value in vector {
            guard value.isFinite else {
                throw vectorError("Embedding vector contains non-finite value (NaN or Infinity).")
            }
            let widened = Double(value)
            sumSquares += widened * widened
        }

        let norm = sumSquares.squareRoot()
        guard norm.isFinite, norm > 0.0 else {
            throw vectorError("Embedding vector must have a strictly positive finite L2 norm.")
        }
        return norm
    }

    /// Returns an L2-normalized Float32 unit vector using `Double` intermediate precision.
    public static func l2Normalize(_ vector: [Float]) throws -> [Float] {
        let norm = try validate(vector)
        var normalized: [Float] = []
        normalized.reserveCapacity(vector.count)
        for value in vector {
            let scaled = Float(Double(value) / norm)
            guard scaled.isFinite else {
                throw vectorError("L2 normalization produced a non-finite Float32 component.")
            }
            normalized.append(scaled)
        }
        return normalized
    }

    /// Encodes a validated (and by default L2-normalized) Float32 vector into compact little-endian bytes.
    public static func encodeFloat32LE(_ vector: [Float], normalize: Bool = true) throws -> Data {
        let prepared: [Float]
        if normalize {
            prepared = try l2Normalize(vector)
        } else {
            _ = try validate(vector)
            prepared = vector
        }

        var bytes = Data()
        bytes.reserveCapacity(prepared.count * MemoryLayout<UInt32>.size)
        for value in prepared {
            var leBits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &leBits) { raw in
                bytes.append(contentsOf: raw)
            }
        }
        return bytes
    }

    /// Decodes IEEE-754 little-endian Float32 bytes and validates that every component is finite.
    public static func decodeFloat32LE(_ data: Data) throws -> [Float] {
        let stride = MemoryLayout<UInt32>.size
        guard !data.isEmpty, data.count % stride == 0 else {
            throw vectorError("Float32 vector blob byte length (\(data.count)) must be a non-zero multiple of 4.")
        }

        let count = data.count / stride
        var result: [Float] = []
        result.reserveCapacity(count)

        data.withUnsafeBytes { raw in
            for idx in 0 ..< count {
                let offset = idx * stride
                let b0 = UInt32(raw[offset])
                let b1 = UInt32(raw[offset + 1]) << 8
                let b2 = UInt32(raw[offset + 2]) << 16
                let b3 = UInt32(raw[offset + 3]) << 24
                let bits = b0 | b1 | b2 | b3
                result.append(Float(bitPattern: bits))
            }
        }

        _ = try validate(result)
        return result
    }

    /// Computes exact `Double`-precision cosine similarity in `[-1.0, 1.0]` as a ground-truth reference.
    public static func exactCosineSimilarity(_ lhs: [Float], _ rhs: [Float]) throws -> Double {
        guard lhs.count == rhs.count else {
            throw vectorError("Vector dimensions mismatch (\(lhs.count) vs \(rhs.count)).")
        }
        let normLHS = try validate(lhs)
        let normRHS = try validate(rhs)

        var dot = 0.0
        for idx in 0 ..< lhs.count {
            dot += Double(lhs[idx]) * Double(rhs[idx])
        }
        let cosine = dot / (normLHS * normRHS)
        return max(-1.0, min(1.0, cosine))
    }

    private static func vectorError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.memory.invalid_vector",
            diagnosticDetail: detail,
        )
    }
}

/// Computes deterministic embedding-space isolation fingerprints (`SHA256(endpoint + "\0" + model)`).
/// Prevents mixing vectors produced by incompatible models or endpoints in the same SQLite table.
public enum VectorSpaceFingerprint: Sendable {
    public static func make(endpoint: String, model: String) throws -> String {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanEndpoint.isEmpty, !cleanModel.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_vector_space",
                diagnosticDetail: "Embedding endpoint and model name must both be non-empty.",
            )
        }
        guard !cleanEndpoint.utf8.contains(0), !cleanModel.utf8.contains(0) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_vector_space",
                diagnosticDetail: "Embedding endpoint and model name must not contain NUL bytes.",
            )
        }

        var payload = Data(cleanEndpoint.utf8)
        payload.append(0)
        payload.append(contentsOf: cleanModel.utf8)

        let digest = SHA256.hash(data: payload)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
