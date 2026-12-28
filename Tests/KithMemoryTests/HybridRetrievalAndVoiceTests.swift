// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import KithCore
import KithMemory
import os
import Testing

private final class StubEmbeddingProvider: EmbeddingProvider, Sendable {
    enum Mode: Sendable {
        case fixed([[Float]])
        case fail(EmbeddingProviderFailureKind)
    }

    let providerID: String
    let endpoint: String
    let modelName: String
    let isLocal: Bool
    private let lock: OSAllocatedUnfairLock<(mode: Mode, calls: Int)>

    init(providerID: String, endpoint: String, modelName: String, isLocal: Bool, mode: Mode) {
        self.providerID = providerID
        self.endpoint = endpoint
        self.modelName = modelName
        self.isLocal = isLocal
        lock = OSAllocatedUnfairLock(initialState: (mode: mode, calls: 0))
    }

    func callCount() -> Int { lock.withLock { $0.calls } }

    func embed(texts: [String]) async throws -> [[Float]] {
        let mode = lock.withLock { state -> Mode in
            state.calls += 1
            return state.mode
        }
        switch mode {
        case let .fixed(vecs): return vecs
        case let .fail(kind): throw EmbeddingProviderError(kind)
        }
    }
}

private final class StubRerankerProvider: RerankerProvider, Sendable {
    let providerID: String
    let isLocal: Bool
    private let scores: [Double]
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    init(providerID: String = "remote-rerank", isLocal: Bool = false, scores: [Double]) {
        self.providerID = providerID
        self.isLocal = isLocal
        self.scores = scores
    }

    func callCount() -> Int { calls.withLock { $0 } }

    func rerank(query: String, candidates: [String]) async throws -> [Double] {
        calls.withLock { $0 += 1 }
        return scores
    }
}

@Suite("HybridRetriever Four-Channel RRF & VoicePrefetcher Zero-Network Hot Path")
struct HybridRetrievalAndVoiceTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(
            "kith-12b-\(UUID().uuidString)",
            isDirectory: true,
        )
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    private func seedFact(
        in db: Database, id: String, characterID: String, scope: String = "private_owner",
        gist: String, validFrom: Int64, validUntil: Int64? = nil, importance: Double = 0.5,
        evidenceDays: Int = 1, vector: [Float]? = nil, spaceHash: String? = nil,
    ) throws {
        let seg = try NLTokenizerSegmenter.indexFact(in: db, factID: id, characterID: characterID, rawText: gist)
        try db.execute(
            sql: """
            INSERT INTO memory_facts (
                id, character_id, layer, subject_kind, audience_scope,
                gist, segmented_text, valid_from, valid_until,
                importance, evidence_days, updated_at
            ) VALUES (?, ?, 'episodic', 'owner', ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [id, characterID, scope, gist, seg, validFrom, validUntil, importance, evidenceDays, validFrom],
        )
        if let vector, let spaceHash {
            try SQLiteVecVectorBackend().upsertEmbedding(in: db, factID: id, vector: vector, spaceHash: spaceHash)
        }
    }

    // MARK: - 1. Step 12a Regression: Compound Chinese Numerals & Guard Output Shape Validation

    @Test
    func `TimelineParser parses compound Chinese numerals (最近十五天 / 过去三十天) and EmbeddingProviderGuard rejects mismatched output`(
    ) async throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let now = try #require(cal.date(from: DateComponents(
            timeZone: shanghai,
            year: 2026,
            month: 6,
            day: 20,
            hour: 15,
        )))

        let fifteen = try #require(TimelineParser.parse("最近十五天去过哪里", now: now, timeZone: shanghai))
        #expect(fifteen.matchedExpression == "最近十五天")
        #expect((fifteen.endTimestamp - fifteen.startTimestamp) == 15 * 86400)

        let thirty = try #require(TimelineParser.parse("过去三十天记录", now: now, timeZone: shanghai))
        #expect(thirty.matchedExpression == "过去三十天")
        #expect((thirty.endTimestamp - thirty.startTimestamp) == 30 * 86400)

        let guardActor = EmbeddingProviderGuard()
        let mismatchedEmbed = StubEmbeddingProvider(
            providerID: "bad-shape", endpoint: "https://api.example", modelName: "m",
            isLocal: false, mode: .fixed([[0.1, 0.2], [0.3, 0.4]]), // 2 vectors for 1 text
        )
        let embedOutcome = await guardActor.embed(texts: ["only-one"], using: mismatchedEmbed)
        if case .degraded(.transientFailure) = embedOutcome {} else {
            Issue.record("Expected transientFailure degradation on vector count mismatch, got \(embedOutcome)")
        }

        let nanRerank = StubRerankerProvider(scores: [0.5, .nan])
        let rerankOutcome = await guardActor.rerank(query: "q", candidates: ["a", "b"], using: nanRerank)
        if case .degraded(.transientFailure) = rerankOutcome {} else {
            Issue.record("Expected transientFailure degradation on NaN reranker score, got \(rerankOutcome)")
        }
    }

    // MARK: - 2. Four-Channel Parallel HybridRetriever (Real WAL + Real sqlite-vec)

    @Test
    func `HybridRetriever fuses FTS5, sqlite-vec, 2-hop graph, and timeline with 0.6x expiry, salience, contextCue, degradation, and 0 private leakage`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-hybrid", paths: paths)
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let now = try #require(cal.date(from: DateComponents(
            timeZone: shanghai,
            year: 2026,
            month: 6,
            day: 15,
            hour: 16,
        )))
        let nowUnix = Int64(now.timeIntervalSince1970)
        let yesterdayUnix = nowUnix - 86400

        let localEmbed = StubEmbeddingProvider(
            providerID: "local-mlx", endpoint: "local://mlx", modelName: "qwen3-embed",
            isLocal: true, mode: .fixed([[0.9, 0.2, 0.1, 0.05]]),
        )
        let spaceHash = try VectorSpaceFingerprint.make(endpoint: localEmbed.endpoint, model: localEmbed.modelName)

        try await store.write { db in
            // Active vs expired facts with identical lexical & vector match -> active must beat expired (0.6x).
            try seedFact(
                in: db, id: "f-active-coffee", characterID: "char-hybrid", scope: "shared_group",
                gist: "现在喜欢喝耶加雪菲手冲咖啡", validFrom: nowUnix - 3600, validUntil: nil,
                importance: 0.6, evidenceDays: 2, vector: [0.9, 0.2, 0.1, 0.05], spaceHash: spaceHash,
            )
            try seedFact(
                in: db, id: "f-expired-coffee", characterID: "char-hybrid", scope: "shared_group",
                gist: "以前喜欢喝耶加雪菲手冲咖啡", validFrom: nowUnix - 86400 * 10, validUntil: nowUnix - 100,
                importance: 0.6, evidenceDays: 2, vector: [0.9, 0.2, 0.1, 0.05], spaceHash: spaceHash,
            )
            // High-importance multi-day fact vs low-importance trivia (same text token "露营").
            try seedFact(
                in: db, id: "f-high-salience", characterID: "char-hybrid", scope: "shared_group",
                gist: "露营看银河是最难忘的约定", validFrom: nowUnix - 7200,
                importance: 0.95, evidenceDays: 6, vector: [0.1, 0.9, 0.1, 0.05], spaceHash: spaceHash,
            )
            try seedFact(
                in: db, id: "f-low-trivia", characterID: "char-hybrid", scope: "shared_group",
                gist: "露营买了一瓶矿泉水", validFrom: nowUnix - 7200,
                importance: 0.1, evidenceDays: 1, vector: [0.1, 0.9, 0.1, 0.05], spaceHash: spaceHash,
            )
            // Pure timeline fact from yesterday (no topical keywords matching "昨天聊了啥").
            try seedFact(
                in: db, id: "f-yesterday-only", characterID: "char-hybrid", scope: "shared_group",
                gist: "西湖边散步听雨声", validFrom: yesterdayUnix, importance: 0.7,
            )
            // Private owner secret matching coffee + vector + graph -> MUST NEVER leak in shared_group!
            try seedFact(
                in: db, id: "f-private-secret", characterID: "char-hybrid", scope: "private_owner",
                gist: "私密日记关于耶加雪菲手冲咖啡密码", validFrom: nowUnix - 600,
                importance: 1.0, evidenceDays: 10, vector: [0.9, 0.2, 0.1, 0.05], spaceHash: spaceHash,
            )
            // 2-hop graph fact reachable via entity "咖啡" -> "烘焙店" -> f-graph-hop2.
            try seedFact(
                in: db, id: "f-graph-hop2", characterID: "char-hybrid", scope: "shared_group",
                gist: "老城区有一家独立豆子工坊", validFrom: nowUnix - 5000,
            )
            for (eid, name) in [("e1", "咖啡"), ("e2", "烘焙店"), ("e3", "豆子工坊")] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_entities (id, character_id, canonical_name, entity_type, aliases_text, updated_at)
                    VALUES (?, 'char-hybrid', ?, 'place', '', 100)
                    """,
                    arguments: [eid, name],
                )
            }
            for (gid, fromID, toID, factID) in [
                ("g1", "e1", "e2", "f-active-coffee"),
                ("g2", "e2", "e3", "f-graph-hop2"),
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO memory_edges (
                        id, character_id, from_entity_id, to_entity_id, relation, fact_id, audience_scope, weight
                    ) VALUES (?, 'char-hybrid', ?, ?, 'related', ?, 'shared_group', 1.0)
                    """,
                    arguments: [gid, fromID, toID, factID],
                )
            }
        }

        let retriever = HybridRetriever(embeddingProvider: localEmbed)

        // A. Shared group query: active > expired (0.6x), hits 2-hop graph + vector + FTS, ZERO private_owner leak.
        let groupRes = try await retriever.retrieve(
            from: store,
            query: RetrievalQuery(
                characterID: "char-hybrid", queryText: "耶加雪菲手冲咖啡",
                allowedScopes: ["shared_group"], timeZone: shanghai, now: now, limit: 10,
            ),
        )
        let groupIDs = groupRes.facts.map(\.factID)
        #expect(!groupIDs.contains("f-private-secret"))
        #expect(groupIDs.contains("f-graph-hop2"))
        let activeIdx = try #require(groupIDs.firstIndex(of: "f-active-coffee"))
        let expiredIdx = try #require(groupIDs.firstIndex(of: "f-expired-coffee"))
        #expect(activeIdx < expiredIdx)
        #expect(groupRes.facts[activeIdx].matchedChannels.contains(.fts))
        #expect(groupRes.facts[activeIdx].matchedChannels.contains(.vector))

        // B. Importance + evidence_days salience ranking ("露营").
        let campRes = try await retriever.retrieve(
            from: store,
            query: RetrievalQuery(
                characterID: "char-hybrid", queryText: "露营",
                allowedScopes: ["shared_group"], timeZone: shanghai, now: now, limit: 5,
            ),
        )
        let highIdx = try #require(campRes.facts.map(\.factID).firstIndex(of: "f-high-salience"))
        let lowIdx = try #require(campRes.facts.map(\.factID).firstIndex(of: "f-low-trivia"))
        #expect(highIdx < lowIdx)

        // C. Pure colloquial time query ("昨天聊了啥") recalls yesterday fact via timeline channel.
        let timeRes = try await retriever.retrieve(
            from: store,
            query: RetrievalQuery(
                characterID: "char-hybrid", queryText: "昨天聊了啥",
                allowedScopes: ["shared_group"], timeZone: shanghai, now: now, limit: 5,
            ),
        )
        #expect(timeRes.temporalWindow?.matchedExpression == "昨天")
        #expect(timeRes.facts.contains { $0.factID == "f-yesterday-only" && $0.matchedChannels.contains(.timeline) })

        // D. Short follow-up "后来呢" expands via recentContextTurns (last 2 turns) to recall coffee fact.
        let followUpRes = try await retriever.retrieve(
            from: store,
            query: RetrievalQuery(
                characterID: "char-hybrid", queryText: "后来呢",
                recentContextTurns: ["无关的旧话题", "刚才聊到耶加雪菲手冲咖啡"],
                allowedScopes: ["shared_group"], timeZone: shanghai, now: now, limit: 5,
            ),
        )
        #expect(followUpRes.effectiveQueryText.contains("耶加雪菲手冲咖啡"))
        #expect(followUpRes.facts.contains { $0.factID == "f-active-coffee" })

        // E. Remote embedding HTTP 401 degrades smoothly without throwing; FTS + graph + timeline still return hits.
        let failingRemote = StubEmbeddingProvider(
            providerID: "cloud-401", endpoint: "https://api.example", modelName: "m",
            isLocal: false, mode: .fail(.authOrBillingHTTPStatus(401)),
        )
        let degradedRetriever = HybridRetriever(embeddingProvider: failingRemote)
        let degradedRes = try await degradedRetriever.retrieve(
            from: store,
            query: RetrievalQuery(
                characterID: "char-hybrid", queryText: "昨天喝的耶加雪菲手冲咖啡",
                allowedScopes: ["shared_group"], timeZone: shanghai, now: now, limit: 10,
            ),
        )
        #expect(degradedRes.vectorDegradedReason == .authOrBillingFailure(statusCode: 401))
        #expect(degradedRes.facts.contains { $0.factID == "f-active-coffee" })
        #expect(degradedRes.facts.contains { $0.factID == "f-yesterday-only" })
    }

    // MARK: - 3. VoicePrefetcher Zero-External-Network Iron Gate & FIFO Async Write Queue

    @Test
    func `VoicePrefetcher blocks all remote providers (0 network calls), recalls from hot cache + local FTS/vector, and drains FIFO post-turn queue`(
    ) async throws {
        let store = try CharacterDatabaseStore.openInMemory(characterID: "char-voice")
        let localEmbed = StubEmbeddingProvider(
            providerID: "local-voice-mlx", endpoint: "local://mlx", modelName: "qwen3-embed",
            isLocal: true, mode: .fixed([[0.8, 0.4, 0.2, 0.1]]),
        )
        let spaceHash = try VectorSpaceFingerprint.make(endpoint: localEmbed.endpoint, model: localEmbed.modelName)

        try store.writeSync { db in
            try seedFact(
                in: db, id: "v-1", characterID: "char-voice", scope: "private_owner",
                gist: "明天早上八点一起吃小笼包", validFrom: 1000,
                importance: 0.9, vector: [0.8, 0.4, 0.2, 0.1], spaceHash: spaceHash,
            )
        }

        let prefetcher = VoicePrefetcher()
        let warmed = try await prefetcher.warmCache(characterID: "char-voice", from: store, maxEntries: 32)
        #expect(warmed == 1)
        #expect(await prefetcher.cachedEntryCount(for: "char-voice") == 1)

        // 1. Passing remote (isLocal == false) embedding + reranker probes MUST result in STRICTLY 0 calls!
        let remoteEmbedProbe = StubEmbeddingProvider(
            providerID: "forbidden-remote-embed", endpoint: "https://remote.example", modelName: "m",
            isLocal: false, mode: .fail(.transient("Must never be called")),
        )
        let remoteRerankProbe = StubRerankerProvider(
            providerID: "forbidden-remote-rerank",
            isLocal: false,
            scores: [1.0],
        )

        let remoteBlocked = try await prefetcher.prefetchForVoiceTurn(
            characterID: "char-voice", queryText: "小笼包", from: store,
            embeddingProvider: remoteEmbedProbe, rerankerProvider: remoteRerankProbe,
        )
        #expect(remoteEmbedProbe.callCount() == 0)
        #expect(remoteRerankProbe.callCount() == 0)
        #expect(remoteBlocked.blockedRemoteProviders == true)
        #expect(remoteBlocked.usedHotCacheCount >= 1)
        #expect(remoteBlocked.usedLocalFTSCount >= 1)
        #expect(remoteBlocked.facts.first?.factID == "v-1")
        #expect(remoteBlocked.latencyMilliseconds >= 0)

        // 2. Passing local (isLocal == true) embedding provider runs local vector search smoothly.
        let localRun = try await prefetcher.prefetchForVoiceTurn(
            characterID: "char-voice", queryText: "早餐计划", from: store, embeddingProvider: localEmbed,
        )
        #expect(localEmbed.callCount() == 1)
        #expect(localRun.blockedRemoteProviders == false)
        #expect(localRun.usedLocalVectorCount >= 1)
        #expect(localRun.facts.first?.factID == "v-1")

        // 3. Post-turn writes enqueue non-blockingly and drain in strict FIFO order.
        let r1 = PostTurnMemoryRecord(
            id: "pt-1", characterID: "char-voice", channelEntityID: "desktop:dm:voice",
            userTranscript: "一会去买咖啡", assistantReply: "好呀带杯拿铁",
        )
        let r2 = PostTurnMemoryRecord(
            id: "pt-2", characterID: "char-voice", channelEntityID: "desktop:dm:voice",
            userTranscript: "晚上看电影", assistantReply: "我想看科幻片",
        )
        #expect(await prefetcher.enqueuePostTurnRecord(r1) == true)
        #expect(await prefetcher.enqueuePostTurnRecord(r2) == true)
        #expect(await prefetcher.pendingWriteCount() == 2)

        let drainedIDs = OSAllocatedUnfairLock(initialState: [String]())
        let count = try await prefetcher.drainPendingWrites { record in
            drainedIDs.withLock { $0.append(record.id) }
        }
        #expect(count == 2)
        #expect(drainedIDs.withLock { $0 } == ["pt-1", "pt-2"])
        #expect(await prefetcher.pendingWriteCount() == 0)
    }
}
