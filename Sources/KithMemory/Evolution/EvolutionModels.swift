// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Five structured dimensions of the evolvable relationship & interaction dynamics layer.
public enum PersonaTraitDimension: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case addressing
    case speechQuirks = "speech_quirks"
    case boundaries
    case sharedLoreMoments = "shared_lore_moments"
    case warmthTone = "warmth_tone"
}

/// Configurable pacing presets governing minimum turn and elapsed-time thresholds for automatic evolution.
public enum EvolutionPacingPreset: String, Sendable, Equatable, Codable {
    case off, slow, natural, fast

    /// Minimum eligible conversation turns required before scheduling a review (`nil` when `.off`).
    public var minimumTurns: Int? {
        switch self {
        case .off: nil
        case .slow: 50
        case .natural: 40
        case .fast: 30
        }
    }

    /// Minimum elapsed seconds between completed evolutions (`nil` when `.off`).
    public var minimumIntervalSeconds: TimeInterval? {
        switch self {
        case .off: nil
        case .slow: 48 * 3600
        case .natural, .fast: 24 * 3600
        }
    }
}

/// Policy controlling whether evolution proposals apply automatically or wait for explicit user approval.
public enum EvolutionApplyMode: String, Sendable, Equatable, Codable {
    case autoApply = "auto_apply"
    case requireApproval = "require_approval"
}

/// Single persisted entry in `persona_dynamic_traits`.
public struct PersonaDynamicTrait: Sendable, Equatable, Codable {
    public let id: String
    public let characterID: String
    public let dimension: PersonaTraitDimension
    public let content: String
    public let audienceScope: String
    public let isPinned: Bool
    public let sourceEvolutionID: String?
    public let updatedAt: Int64

    public init(
        id: String, characterID: String, dimension: PersonaTraitDimension, content: String,
        audienceScope: String, isPinned: Bool, sourceEvolutionID: String?, updatedAt: Int64,
    ) {
        self.id = id
        self.characterID = characterID
        self.dimension = dimension
        self.content = content
        self.audienceScope = audienceScope
        self.isPinned = isPinned
        self.sourceEvolutionID = sourceEvolutionID
        self.updatedAt = updatedAt
    }
}

/// Full-version snapshot of a character's dynamic layer persisted in `persona_snapshots`.
public struct PersonaSnapshotRecord: Sendable, Equatable, Codable {
    public let id: String
    public let characterID: String
    public let versionNumber: Int
    public let traits: [PersonaDynamicTrait]
    public let summary: String
    public let createdAt: Int64

    public init(
        id: String, characterID: String, versionNumber: Int,
        traits: [PersonaDynamicTrait], summary: String, createdAt: Int64,
    ) {
        self.id = id
        self.characterID = characterID
        self.versionNumber = versionNumber
        self.traits = traits
        self.summary = summary
        self.createdAt = createdAt
    }
}

/// Persistent evolution watermark and review scheduling state stored in `evolution_state`.
public struct EvolutionStateRecord: Sendable, Equatable, Codable {
    public let characterID: String
    public let turnsSinceEvolution: Int
    public let lastEvolvedAt: Int64?
    public let lastReviewedMessageID: String?
    public let pendingReview: Bool
    public let unreadGrowthDot: Bool
    public let updatedAt: Int64

    public init(
        characterID: String, turnsSinceEvolution: Int, lastEvolvedAt: Int64?,
        lastReviewedMessageID: String?, pendingReview: Bool, unreadGrowthDot: Bool, updatedAt: Int64,
    ) {
        self.characterID = characterID
        self.turnsSinceEvolution = turnsSinceEvolution
        self.lastEvolvedAt = lastEvolvedAt
        self.lastReviewedMessageID = lastReviewedMessageID
        self.pendingReview = pendingReview
        self.unreadGrowthDot = unreadGrowthDot
        self.updatedAt = updatedAt
    }
}

/// Structured mutation proposed by an evolution review.
public enum TraitChangeProposal: Sendable, Equatable, Codable {
    case upsert(traitID: String, dimension: PersonaTraitDimension, content: String, audienceScope: String)
    case remove(traitID: String)
}

/// Structured output emitted by `PersonaReviewProvider` for one periodic evolution cycle.
public struct PersonaEvolutionProposal: Sendable, Equatable, Codable {
    public let evolutionID: String
    public let changes: [TraitChangeProposal]
    public let summary: String

    public init(evolutionID: String, changes: [TraitChangeProposal], summary: String) {
        self.evolutionID = evolutionID
        self.changes = changes
        self.summary = summary
    }
}

/// Input context supplied to `PersonaReviewProvider` without coupling `KithMemory` to `KithAI`.
public struct PersonaReviewContext: Sendable, Equatable {
    public let characterID: String
    public let currentTraits: [PersonaDynamicTrait]
    public let recentMessageBodies: [String]
    public let turnsSinceEvolution: Int
    public let reviewedAt: Date

    public init(
        characterID: String, currentTraits: [PersonaDynamicTrait],
        recentMessageBodies: [String], turnsSinceEvolution: Int, reviewedAt: Date,
    ) {
        self.characterID = characterID
        self.currentTraits = currentTraits
        self.recentMessageBodies = recentMessageBodies
        self.turnsSinceEvolution = turnsSinceEvolution
        self.reviewedAt = reviewedAt
    }
}

/// Pure `Sendable` injection protocol for decoupled LLM-driven periodic persona review.
public protocol PersonaReviewProvider: Sendable {
    func reviewEvolution(context: PersonaReviewContext) async throws -> PersonaEvolutionProposal
}

/// Pure `Sendable` injection protocol for independent evolution budget verification.
public protocol EvolutionBudgetChecker: Sendable {
    func canSpendEvolutionBudget(characterID: String) async -> Bool
}

/// Outcome returned by `PersonaSnapshotStore.commitEvolutionProposal(...)`.
public struct EvolutionCommitResult: Sendable, Equatable {
    public let appliedChangeCount, skippedOverCapCount, skippedPinnedCount, skippedUnsafeCount: Int
    public let baselineSnapshotVersion, newSnapshotVersion: Int?
}

/// Outcome returned by `PersonaSnapshotStore.rollbackToSnapshot(...)`.
public struct SnapshotRollbackResult: Sendable, Equatable {
    public let targetVersionNumber, newSnapshotVersion, restoredTraitCount: Int
    public let filteredTombstonedIDs: [String]
}
