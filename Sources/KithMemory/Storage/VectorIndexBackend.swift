// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CSQLiteVec
import Foundation
import GRDB
import KithContracts

/// Ranked cosine similarity hit returned by `VectorIndexBackend.searchCosine`.
public struct VectorSearchMatch: Sendable, Equatable {
    public let factID: String
    /// Cosine similarity in `[-1.0, 1.0]` (`1.0 - cosine_distance`).
    public let similarity: Double

    public init(factID: String, similarity: Double) {
        self.factID = factID
        self.similarity = similarity
    }
}

/// Pluggable SQLite vector search backend abstraction isolating `HybridRetriever` from engine details.
public protocol VectorIndexBackend: Sendable {
    var engineName: String { get }

    func prepareDatabase(_ db: Database) throws

    func upsertEmbedding(
        in db: Database,
        factID: String,
        vector: [Float],
        spaceHash: String,
    ) throws

    func deleteEmbedding(in db: Database, factID: String) throws

    func searchCosine(
        in db: Database,
        characterID: String,
        queryVector: [Float],
        spaceHash: String,
        allowedScopes: [String],
        limit: Int,
    ) throws -> [VectorSearchMatch]
}

/// Production vector backend powered by statically compiled C `asg017/sqlite-vec` (`v0.1.9`).
/// Uses native IEEE-754 Float32 `vec_distance_cosine` directly over `memory_facts.embedding`
/// (zero UINT8 quantization loss, zero external `.dylib` path dependencies, atomic `ON DELETE CASCADE`).
public struct SQLiteVecVectorBackend: VectorIndexBackend, Sendable {
    public let engineName = "sqlite-vec-0.1.9-float32"

    public init() {}

    public func prepareDatabase(_ db: Database) throws {
        guard let rawConnection = db.sqliteConnection else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.vector_engine_init_failed",
                diagnosticDetail: "GRDB database connection pointer is unavailable.",
            )
        }
        let rc = kith_init_sqlite_vec_connection(UnsafeMutableRawPointer(rawConnection))
        guard rc == 0 else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.vector_engine_init_failed",
                diagnosticDetail: "sqlite3_vec_init failed on connection with SQLite code \(rc).",
            )
        }

        let version = try extensionVersion(in: db)
        guard !version.isEmpty else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.vector_engine_init_failed",
                diagnosticDetail: "sqlite-vec extension did not report a valid vec_version().",
            )
        }
    }

    /// Queries the active C extension version string (`SELECT vec_version()`).
    public func extensionVersion(in db: Database) throws -> String {
        try String.fetchOne(db, sql: "SELECT vec_version()") ?? ""
    }

    public func upsertEmbedding(
        in db: Database,
        factID: String,
        vector: [Float],
        spaceHash: String,
    ) throws {
        guard !factID.isEmpty, !spaceHash.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_vector",
                diagnosticDetail: "factID and spaceHash must be non-empty when storing an embedding.",
            )
        }

        let blob = try VectorEncoding.encodeFloat32LE(vector, normalize: true)
        try db.execute(
            sql: """
            UPDATE memory_facts
            SET embedding = ?, embedding_space_hash = ?, embedding_dim = ?
            WHERE id = ?
            """,
            arguments: [blob, spaceHash, vector.count, factID],
        )

        guard db.changesCount > 0 else {
            throw KithDomainError(
                code: .storagePersistenceFailure,
                userFacingSummaryKey: "error.memory.fact_not_found",
                diagnosticDetail: "Cannot store embedding for nonexistent memory_facts.id '\(factID)'.",
            )
        }
    }

    public func deleteEmbedding(in db: Database, factID: String) throws {
        try db.execute(
            sql: """
            UPDATE memory_facts
            SET embedding = NULL, embedding_space_hash = NULL, embedding_dim = NULL
            WHERE id = ?
            """,
            arguments: [factID],
        )
    }

    public func searchCosine(
        in db: Database,
        characterID: String,
        queryVector: [Float],
        spaceHash: String,
        allowedScopes: [String],
        limit: Int,
    ) throws -> [VectorSearchMatch] {
        guard limit > 0, !allowedScopes.isEmpty else {
            return []
        }
        guard !characterID.isEmpty, !spaceHash.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_vector",
                diagnosticDetail: "characterID and spaceHash must be non-empty for cosine search.",
            )
        }

        let queryBlob = try VectorEncoding.encodeFloat32LE(queryVector, normalize: true)
        let scopesData = try JSONEncoder().encode(allowedScopes)
        guard let scopesJSON = String(bytes: scopesData, encoding: .utf8) else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "error.memory.invalid_vector",
                diagnosticDetail: "Failed to serialize allowedScopes to UTF-8 JSON.",
            )
        }

        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, vec_distance_cosine(embedding, ?) AS cosine_distance
            FROM memory_facts
            WHERE character_id = ?
              AND embedding_space_hash = ?
              AND embedding_dim = ?
              AND embedding IS NOT NULL
              AND audience_scope IN (SELECT value FROM json_each(?))
            ORDER BY cosine_distance ASC, id ASC
            LIMIT ?
            """,
            arguments: [queryBlob, characterID, spaceHash, queryVector.count, scopesJSON, limit],
        )

        return rows.compactMap { row in
            guard let factID: String = row["id"],
                  let distance: Double = row["cosine_distance"],
                  distance.isFinite
            else {
                return nil
            }
            let similarity = max(-1.0, min(1.0, 1.0 - distance))
            return VectorSearchMatch(factID: factID, similarity: similarity)
        }
    }
}
