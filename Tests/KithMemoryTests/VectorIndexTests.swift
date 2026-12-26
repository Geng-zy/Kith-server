// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithContracts
import KithCore
import KithMemory
import Testing

@Suite("SQLiteVecVectorBackend & VectorMathSupport")
struct VectorIndexTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step11b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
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

    private func insertFact(
        in db: Database,
        factID: String,
        characterID: String,
        scope: String = "private_owner",
        sourceMessageID: String? = nil,
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO memory_facts (
                id, character_id, layer, subject_kind, audience_scope,
                gist, segmented_text, source_message_id, valid_from, updated_at
            ) VALUES (?, ?, 'episodic', 'owner', ?, ?, ?, ?, 100, 100)
            """,
            arguments: [factID, characterID, scope, "fact-\(factID)", "fact \(factID)", sourceMessageID],
        )
    }

    // MARK: - 1. Nonnegative Vector Cosine Precision Iron Gate (Anti-UINT8 Collapse)

    @Test
    func `SQLiteVecVectorBackend achieves < 1e-3 cosine error on 12 strictly nonnegative vectors across WAL DatabasePool`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-vec", paths: paths)
        let backend = SQLiteVecVectorBackend()
        let spaceHash = try VectorSpaceFingerprint.make(
            endpoint: "local://mlx",
            model: "Qwen3-Embedding-0.6B-4bit-DWQ",
        )

        // Confirm real C sqlite-vec v0.1.9 extension is active on WAL DatabasePool connections.
        let version = try await store.read { db in
            try backend.extensionVersion(in: db)
        }
        #expect(version == "v0.1.9")

        // 12 strictly nonnegative 16-D vectors with subtle fine-angle separation in the positive orthant
        // (the exact regime where UINT8 quantization collapses cosine recall).
        let targetVector: [Float] = [
            0.82, 0.31, 0.24, 0.19, 0.15, 0.12, 0.09, 0.07,
            0.06, 0.05, 0.04, 0.03, 0.02, 0.02, 0.01, 0.01,
        ]
        let queryVector: [Float] = [
            0.80, 0.33, 0.25, 0.18, 0.16, 0.11, 0.10, 0.07,
            0.06, 0.05, 0.04, 0.03, 0.02, 0.02, 0.01, 0.01,
        ]

        var corpus: [(id: String, vector: [Float])] = [
            ("fact-target", targetVector),
        ]
        for idx in 1 ... 11 {
            // Shift energy progressively across higher coordinates while keeping every component > 0.
            var vec = [Float](repeating: 0.02, count: 16)
            vec[0] = max(0.05, 0.72 - Float(idx) * 0.055)
            vec[1] = 0.26 + Float(idx) * 0.02
            vec[(idx % 13) + 2] = 0.35 + Float(idx) * 0.03
            vec[((idx + 4) % 13) + 2] = 0.18 + Float(idx) * 0.015
            #expect(vec.allSatisfy { $0 >= 0 })
            corpus.append(("fact-neighbor-\(idx)", vec))
        }

        let frozenCorpus = corpus
        try await store.write { db in
            try backend.prepareDatabase(db)
            for item in frozenCorpus {
                try insertFact(in: db, factID: item.id, characterID: "char-vec")
                try backend.upsertEmbedding(
                    in: db,
                    factID: item.id,
                    vector: item.vector,
                    spaceHash: spaceHash,
                )
            }
        }

        let matches = try await store.read { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-vec",
                queryVector: queryVector,
                spaceHash: spaceHash,
                allowedScopes: ["private_owner", "shared_group"],
                limit: 12,
            )
        }

        #expect(matches.count == 12)
        #expect(matches.first?.factID == "fact-target")

        let byID = Dictionary(uniqueKeysWithValues: frozenCorpus.map { ($0.id, $0.vector) })
        var maxAbsoluteError = 0.0
        for match in matches {
            let stored = try #require(byID[match.factID])
            let exact = try VectorEncoding.exactCosineSimilarity(queryVector, stored)
            let err = abs(match.similarity - exact)
            maxAbsoluteError = max(maxAbsoluteError, err)
            #expect(err < 1e-3, "Cosine error \(err) exceeded 1e-3 for \(match.factID)")
        }
        #expect(maxAbsoluteError < 1e-5)

        // Verify strict descending similarity order.
        for idx in 1 ..< matches.count {
            #expect(matches[idx - 1].similarity >= matches[idx].similarity - 1e-6)
        }
    }

    // MARK: - 2. Vector Space Isolation & Audience Scope Privacy Filtering

    @Test
    func `SQLiteVecVectorBackend enforces embedding_space_hash isolation and audience_scope privacy barriers`() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-iso")
        let backend = SQLiteVecVectorBackend()

        let spaceA = try VectorSpaceFingerprint.make(
            endpoint: "local://mlx",
            model: "Qwen3-Embedding-0.6B-4bit-DWQ",
        )
        let spaceB = try VectorSpaceFingerprint.make(
            endpoint: "https://api.example.com/v1",
            model: "text-embedding-3-small",
        )
        #expect(spaceA != spaceB)
        #expect(spaceA.count == 64)

        // NUL separator prevents prefix-concatenation collisions ("ab"+"c" != "a"+"bc").
        let fp1 = try VectorSpaceFingerprint.make(endpoint: "ab", model: "c")
        let fp2 = try VectorSpaceFingerprint.make(endpoint: "a", model: "bc")
        #expect(fp1 != fp2)

        let query: [Float] = [0.6, 0.5, 0.4, 0.3]

        try store.writeSync { db in
            try insertFact(in: db, factID: "f-private-a", characterID: "char-iso", scope: "private_owner")
            try insertFact(in: db, factID: "f-shared-a", characterID: "char-iso", scope: "shared_group")
            try insertFact(in: db, factID: "f-shared-b", characterID: "char-iso", scope: "shared_group")

            // Private fact in Space A is an exact 1.0 match, while shared fact is slightly rotated.
            try backend.upsertEmbedding(in: db, factID: "f-private-a", vector: query, spaceHash: spaceA)
            try backend.upsertEmbedding(
                in: db,
                factID: "f-shared-a",
                vector: [0.55, 0.52, 0.42, 0.31],
                spaceHash: spaceA,
            )
            // Space B fact is also an exact 1.0 match but belongs to a different model space.
            try backend.upsertEmbedding(in: db, factID: "f-shared-b", vector: query, spaceHash: spaceB)
        }

        // Group query in Space A MUST NEVER leak private_owner facts or Space B facts.
        let groupMatchesA = try store.readSync { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-iso",
                queryVector: query,
                spaceHash: spaceA,
                allowedScopes: ["shared_group"],
                limit: 10,
            )
        }
        #expect(groupMatchesA.map(\.factID) == ["f-shared-a"])

        // Owner DM query in Space A sees both Space A scopes, still zero leakage from Space B.
        let ownerMatchesA = try store.readSync { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-iso",
                queryVector: query,
                spaceHash: spaceA,
                allowedScopes: ["private_owner", "shared_group"],
                limit: 10,
            )
        }
        #expect(ownerMatchesA.map(\.factID) == ["f-private-a", "f-shared-a"])

        // Query in Space B sees ONLY Space B.
        let matchesB = try store.readSync { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-iso",
                queryVector: query,
                spaceHash: spaceB,
                allowedScopes: ["private_owner", "shared_group"],
                limit: 10,
            )
        }
        #expect(matchesB.map(\.factID) == ["f-shared-b"])
    }

    // MARK: - 3. Malformed Vector Rejection & Encoding Round-Trip

    @Test
    func `VectorEncoding and SQLiteVecVectorBackend reject NaN, Infinity, empty, and zero-norm vectors`() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-bad")
        let backend = SQLiteVecVectorBackend()
        let space = try VectorSpaceFingerprint.make(endpoint: "local://mlx", model: "qwen3-embed")

        try store.writeSync { db in
            try insertFact(in: db, factID: "f-1", characterID: "char-bad")
        }

        let invalidVectors: [[Float]] = [
            [],
            [0, 0, 0, 0],
            [1.0, Float.nan, 0.5],
            [1.0, Float.infinity, 0.5],
            [1.0, -Float.infinity, 0.5],
        ]

        for bad in invalidVectors {
            #expect(throws: KithDomainError.self) {
                _ = try VectorEncoding.encodeFloat32LE(bad)
            }
            #expect(throws: KithDomainError.self) {
                try store.writeSync { db in
                    try backend.upsertEmbedding(in: db, factID: "f-1", vector: bad, spaceHash: space)
                }
            }
            #expect(throws: KithDomainError.self) {
                _ = try store.readSync { db in
                    try backend.searchCosine(
                        in: db,
                        characterID: "char-bad",
                        queryVector: bad,
                        spaceHash: space,
                        allowedScopes: ["private_owner"],
                        limit: 5,
                    )
                }
            }
        }

        // Valid vector round-trips cleanly through Float32 LE encoding with unit L2 norm.
        let encoded = try VectorEncoding.encodeFloat32LE([3.0, 4.0], normalize: true)
        let decoded = try VectorEncoding.decodeFloat32LE(encoded)
        #expect(decoded.count == 2)
        #expect(abs(decoded[0] - 0.6) < 1e-6)
        #expect(abs(decoded[1] - 0.8) < 1e-6)

        // Malformed non-4-byte-aligned blob is rejected.
        #expect(throws: KithDomainError.self) {
            _ = try VectorEncoding.decodeFloat32LE(Data([0x01, 0x02, 0x03]))
        }
    }

    // MARK: - 4. Regret Cascade Delete & Explicit Delete Embedding

    @Test
    func `Deleting source message cascades to memory_facts leaving zero vector hits or orphan embeddings`() throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-cascade")
        let backend = SQLiteVecVectorBackend()
        let space = try VectorSpaceFingerprint.make(endpoint: "local://mlx", model: "qwen3-embed")
        let vec: [Float] = [0.4, 0.5, 0.6, 0.7]

        try store.writeSync { db in
            try db.execute(
                sql: """
                INSERT INTO messages (
                    id, character_id, channel_entity_id, sender_id,
                    is_from_owner, direction, body, created_at
                ) VALUES ('msg-del', 'char-cascade', 'telegram:dm:1', 'owner', 1, 'in', 'secret', 100)
                """,
            )
            try insertFact(
                in: db,
                factID: "fact-cascade",
                characterID: "char-cascade",
                sourceMessageID: "msg-del",
            )
            try insertFact(in: db, factID: "fact-manual-clear", characterID: "char-cascade")
            try backend.upsertEmbedding(in: db, factID: "fact-cascade", vector: vec, spaceHash: space)
            try backend.upsertEmbedding(
                in: db,
                factID: "fact-manual-clear",
                vector: [0.1, 0.2, 0.3, 0.9],
                spaceHash: space,
            )
        }

        let beforeDelete = try store.readSync { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-cascade",
                queryVector: vec,
                spaceHash: space,
                allowedScopes: ["private_owner"],
                limit: 10,
            )
        }
        #expect(beforeDelete.map(\.factID) == ["fact-cascade", "fact-manual-clear"])

        // Delete message -> ON DELETE CASCADE wipes memory_facts row and its embedding atomically.
        try store.writeSync { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = 'msg-del'")
        }
        let afterCascade = try store.readSync { db in
            try backend.searchCosine(
                in: db,
                characterID: "char-cascade",
                queryVector: vec,
                spaceHash: space,
                allowedScopes: ["private_owner"],
                limit: 10,
            )
        }
        #expect(afterCascade.map(\.factID) == ["fact-manual-clear"])

        // Explicit deleteEmbedding clears the remaining embedding without removing the fact row.
        try store.writeSync { db in
            try backend.deleteEmbedding(in: db, factID: "fact-manual-clear")
        }
        let (remainingHits, remainingEmbeddings, remainingFacts) = try store.readSync { db in
            let hits = try backend.searchCosine(
                in: db,
                characterID: "char-cascade",
                queryVector: vec,
                spaceHash: space,
                allowedScopes: ["private_owner"],
                limit: 10,
            )
            let embCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_facts WHERE embedding IS NOT NULL",
            ) ?? -1
            let factCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts") ?? -1
            return (hits, embCount, factCount)
        }
        #expect(remainingHits.isEmpty)
        #expect(remainingEmbeddings == 0)
        #expect(remainingFacts == 1)
    }
}
