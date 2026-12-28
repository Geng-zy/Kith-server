// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Recall channel contributing to a fused hybrid retrieval hit.
public enum RetrievalChannel: String, Sendable, Hashable, Codable {
    case fts
    case vector
    case graph
    case timeline
}

/// Input parameters for four-channel hybrid memory retrieval.
public struct RetrievalQuery: Sendable, Equatable {
    public let characterID: String
    public let queryText: String
    public let recentContextTurns: [String]
    public let allowedScopes: [String]
    public let timeZone: TimeZone
    public let now: Date
    public let limit: Int

    public init(
        characterID: String,
        queryText: String,
        recentContextTurns: [String] = [],
        allowedScopes: [String] = ["private_owner", "shared_group"],
        timeZone: TimeZone = .current,
        now: Date = Date(),
        limit: Int = 12,
    ) {
        self.characterID = characterID
        self.queryText = queryText
        self.recentContextTurns = recentContextTurns
        self.allowedScopes = allowedScopes
        self.timeZone = timeZone
        self.now = now
        self.limit = limit
    }
}

/// Hydrated, privacy-checked memory fact ranked by four-channel RRF fusion.
public struct RetrievedFact: Sendable, Equatable {
    public let factID: String
    public let layer: String
    public let subjectKind: String
    public let audienceScope: String
    public let gist: String
    public let publicSummary: String?
    public let validFrom: Int64
    public let validUntil: Int64?
    public let importance: Double
    public let evidenceDays: Int
    public let fusedScore: Double
    public let matchedChannels: Set<RetrievalChannel>

    public init(
        factID: String,
        layer: String,
        subjectKind: String,
        audienceScope: String,
        gist: String,
        publicSummary: String?,
        validFrom: Int64,
        validUntil: Int64?,
        importance: Double,
        evidenceDays: Int,
        fusedScore: Double,
        matchedChannels: Set<RetrievalChannel>,
    ) {
        self.factID = factID
        self.layer = layer
        self.subjectKind = subjectKind
        self.audienceScope = audienceScope
        self.gist = gist
        self.publicSummary = publicSummary
        self.validFrom = validFrom
        self.validUntil = validUntil
        self.importance = importance
        self.evidenceDays = evidenceDays
        self.fusedScore = fusedScore
        self.matchedChannels = matchedChannels
    }

    func withFusedScore(_ newScore: Double) -> RetrievedFact {
        RetrievedFact(
            factID: factID, layer: layer, subjectKind: subjectKind, audienceScope: audienceScope,
            gist: gist, publicSummary: publicSummary, validFrom: validFrom, validUntil: validUntil,
            importance: importance, evidenceDays: evidenceDays, fusedScore: newScore, matchedChannels: matchedChannels,
        )
    }
}

/// Full result envelope returned by `HybridRetriever.retrieve(from:query:)`.
public struct HybridRetrievalResult: Sendable, Equatable {
    public let facts: [RetrievedFact]
    public let temporalWindow: TemporalWindow?
    public let vectorDegradedReason: EmbeddingDegradeReason?
    public let rerankerDegradedReason: EmbeddingDegradeReason?
    public let effectiveQueryText: String
}

/// In-memory hot-cache entry preloaded ahead of real-time voice calls for zero-I/O lexical matching.
public struct WarmMemoryEntry: Sendable, Equatable {
    public let factID: String
    public let layer: String
    public let subjectKind: String
    public let audienceScope: String
    public let gist: String
    public let publicSummary: String?
    public let segmentedTokens: Set<String>
    public let validFrom: Int64
    public let validUntil: Int64?
    public let importance: Double
    public let evidenceDays: Int
}

/// Deferred voice-turn memory payload queued asynchronously after each voice turn (never blocking read hot path).
public struct PostTurnMemoryRecord: Sendable, Equatable {
    public let id: String
    public let characterID: String
    public let channelEntityID: String
    public let userTranscript: String
    public let assistantReply: String
    public let recordedAt: Date

    public init(
        id: String,
        characterID: String,
        channelEntityID: String,
        userTranscript: String,
        assistantReply: String,
        recordedAt: Date = Date(),
    ) {
        self.id = id
        self.characterID = characterID
        self.channelEntityID = channelEntityID
        self.userTranscript = userTranscript
        self.assistantReply = assistantReply
        self.recordedAt = recordedAt
    }
}

/// Result returned by `VoicePrefetcher.prefetchForVoiceTurn(...)` including latency and remote-block telemetry.
public struct VoicePrefetchResult: Sendable, Equatable {
    public let facts: [RetrievedFact]
    public let blockedRemoteProviders: Bool
    public let usedHotCacheCount: Int
    public let usedLocalFTSCount: Int
    public let usedLocalVectorCount: Int
    public let latencyMilliseconds: Double
}
