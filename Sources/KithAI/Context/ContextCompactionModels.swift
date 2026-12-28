// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import CryptoKit
import Foundation
import KithContracts

/// Immutable static system prefix locked at message index 0 to maximize server-side Prompt Cache hit rates.
/// Never place current wall-clock time, random nonces, or per-turn recalled memories inside this prefix.
public struct StaticPromptPrefix: Sendable, Equatable, Codable {
    public let corePersonaPrompt: String
    public let sortedToolManifestText: String
    public let systemInvariants: String

    public init(corePersonaPrompt: String, sortedToolManifestText: String = "", systemInvariants: String = "") {
        self.corePersonaPrompt = corePersonaPrompt
        self.sortedToolManifestText = sortedToolManifestText
        self.systemInvariants = systemInvariants
    }

    /// Deterministic rendered prompt text assembled exclusively from immutable static sections.
    public var renderedText: String {
        [corePersonaPrompt, sortedToolManifestText, systemInvariants]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n---\n\n")
    }

    /// Lowercase SHA-256 hex digest of `renderedText` verifying byte-identical prefix stability across turns.
    public var staticPrefixHash: String {
        SHA256.hash(data: Data(renderedText.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// Per-turn dynamic context appended strictly at the prompt tail so earlier turns remain Prompt Cache hot.
public struct DynamicTurnSuffix: Sendable, Equatable, Codable {
    public let recalledMemoriesBlock: String?
    public let currentTimeContext: String?
    public let additionalTurnNotes: String?

    public init(
        recalledMemoriesBlock: String? = nil,
        currentTimeContext: String? = nil,
        additionalTurnNotes: String? = nil,
    ) {
        self.recalledMemoriesBlock = recalledMemoriesBlock
        self.currentTimeContext = currentTimeContext
        self.additionalTurnNotes = additionalTurnNotes
    }

    public var renderedText: String? {
        let blocks = [recalledMemoriesBlock, currentTimeContext, additionalTurnNotes]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
    }
}

/// Policy controlling high-watermark delayed compaction, preserved recent turns, and adaptive shrink retries.
public struct ContextCompactionPolicy: Sendable, Equatable, Codable {
    public let maxContextTokens: Int
    public let highWatermarkRatio: Double
    public let recentTurnsToPreserve: Int
    public let preserveActiveToolResults: Bool
    public let maxAdaptiveShrinkAttempts: Int

    public init(
        maxContextTokens: Int,
        highWatermarkRatio: Double = 0.80,
        recentTurnsToPreserve: Int = 6,
        preserveActiveToolResults: Bool = true,
        maxAdaptiveShrinkAttempts: Int = 3,
    ) {
        self.maxContextTokens = max(512, maxContextTokens)
        self.highWatermarkRatio = min(0.99, max(0.10, highWatermarkRatio))
        self.recentTurnsToPreserve = max(1, recentTurnsToPreserve)
        self.preserveActiveToolResults = preserveActiveToolResults
        self.maxAdaptiveShrinkAttempts = max(1, maxAdaptiveShrinkAttempts)
    }

    public var highWatermarkTokens: Int {
        Int(Double(maxContextTokens) * highWatermarkRatio)
    }
}

/// Immutable checkpoint summarizing compacted earlier history while recording inherited cache invariants.
public struct CompactionCheckpoint: Sendable, Equatable, Codable {
    public let checkpointID: String
    public let summaryText: String
    public let coveredMessageCount: Int
    public let staticPrefixHash: String
    public let inheritedReasoningEffort: LLMReasoningEffort?
    public let createdAt: Date

    public init(
        checkpointID: String = UUID().uuidString,
        summaryText: String,
        coveredMessageCount: Int,
        staticPrefixHash: String,
        inheritedReasoningEffort: LLMReasoningEffort?,
        createdAt: Date = Date(),
    ) {
        self.checkpointID = checkpointID
        self.summaryText = summaryText
        self.coveredMessageCount = coveredMessageCount
        self.staticPrefixHash = staticPrefixHash
        self.inheritedReasoningEffort = inheritedReasoningEffort
        self.createdAt = createdAt
    }
}

/// Assembled prompt ready for inference, carrying compaction state and token estimate.
public struct CompactedPromptAssembly: Sendable, Equatable {
    public let messages: [LLMMessage]
    public let staticPrefixHash: String
    public let checkpoint: CompactionCheckpoint?
    public let didCompact: Bool
    public let usedAdaptiveFallback: Bool
    public let estimatedTokens: Int
}

/// Pure `Sendable` injection protocol for generating direct compaction summaries.
public protocol ContextSummaryGenerator: Sendable {
    func generateSummary(using request: LLMRequest) async throws -> String
}
