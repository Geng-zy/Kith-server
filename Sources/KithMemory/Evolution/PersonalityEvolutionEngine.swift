// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB

/// Outcome returned by `PersonalityEvolutionEngine.runReviewIfDue(...)`.
public enum EvolutionRunOutcome: Sendable, Equatable {
    case disabled
    case notDue
    case busySkipped
    case deferredInsufficientBudget
    case providerFailedDeferred(String)
    case noEffectiveChanges
    case applied(EvolutionCommitResult)
    case awaitingUserApproval(PersonaEvolutionProposal)
}

/// Controlled periodic personality evolution engine structurally eliminating all 6 legacy failure modes:
/// SQLite-persistent turn/interval/pending state, decoupled review provider, amplitude-capped 5D updates,
/// full 1v1 owner visibility, single-actor serialization with reserved budget, and dual apply/approval modes.
public struct PersonalityEvolutionEngine: Sendable {
    public let maintenanceActor: MindMaintenanceActor
    public let reviewProvider: any PersonaReviewProvider
    public let budgetChecker: any EvolutionBudgetChecker
    public let applyMode: EvolutionApplyMode

    public init(
        maintenanceActor: MindMaintenanceActor = MindMaintenanceActor(),
        reviewProvider: any PersonaReviewProvider,
        budgetChecker: any EvolutionBudgetChecker,
        applyMode: EvolutionApplyMode = .autoApply,
    ) {
        self.maintenanceActor = maintenanceActor
        self.reviewProvider = reviewProvider
        self.budgetChecker = budgetChecker
        self.applyMode = applyMode
    }

    /// Persistently records one conversation turn; incognito turns never increment counters.
    public func recordConversationTurn(
        in store: CharacterDatabaseStore,
        characterID: String,
        messageID _: String?,
        isIncognito: Bool,
        pacing: EvolutionPacingPreset = .natural,
        now: Date = Date(),
    ) async throws -> EvolutionStateRecord {
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
        if isIncognito {
            return try await PersonaSnapshotStore.loadEvolutionState(in: store, characterID: characterID)
                ?? EvolutionStateRecord(
                    characterID: characterID, turnsSinceEvolution: 0, lastEvolvedAt: nil,
                    lastReviewedMessageID: nil, pendingReview: false, unreadGrowthDot: false, updatedAt: nowUnix,
                )
        }

        return try await store.write { db in
            let existing = try PersonaSnapshotSupport.fetchEvolutionState(in: db, characterID: characterID)
            let nextTurns = (existing?.turnsSinceEvolution ?? 0) + 1
            let becameDue = Self.isThresholdSatisfied(
                turns: nextTurns, lastEvolvedAt: existing?.lastEvolvedAt, pacing: pacing, nowUnix: nowUnix,
            )
            let nextPending = (existing?.pendingReview ?? false) || becameDue

            try db.execute(
                sql: """
                INSERT INTO evolution_state (
                    character_id, turns_since_evolution, last_evolved_at, last_reviewed_message_id,
                    pending_review, unread_growth_dot, updated_at
                ) VALUES (?, ?, NULL, NULL, ?, 0, ?)
                ON CONFLICT(character_id) DO UPDATE SET
                    turns_since_evolution = excluded.turns_since_evolution,
                    pending_review = excluded.pending_review,
                    updated_at = excluded.updated_at
                """,
                arguments: [characterID, nextTurns, nextPending ? 1 : 0, nowUnix],
            )
            return EvolutionStateRecord(
                characterID: characterID, turnsSinceEvolution: nextTurns,
                lastEvolvedAt: existing?.lastEvolvedAt, lastReviewedMessageID: existing?.lastReviewedMessageID,
                pendingReview: nextPending, unreadGrowthDot: existing?.unreadGrowthDot ?? false, updatedAt: nowUnix,
            )
        }
    }

    /// Runs a serialized periodic review if due or previously marked `pending_review = 1`.
    public func runReviewIfDue(
        in store: CharacterDatabaseStore,
        characterID: String,
        pacing: EvolutionPacingPreset = .natural,
        waitIfBusy: Bool = false,
        now: Date = Date(),
    ) async throws -> EvolutionRunOutcome {
        let work: @Sendable () async throws -> EvolutionRunOutcome = {
            try await executeReview(in: store, characterID: characterID, pacing: pacing, now: now)
        }
        if waitIfBusy {
            return try await maintenanceActor.runSerialized(characterID: characterID, operation: work)
        }
        return try await maintenanceActor.tryRunExclusive(characterID: characterID, operation: work) ?? .busySkipped
    }

    /// Commits a pending `.requireApproval` proposal and advances the evolution watermark.
    public func approveProposal(
        in store: CharacterDatabaseStore,
        characterID: String,
        proposal: PersonaEvolutionProposal,
        now: Date = Date(),
    ) async throws -> EvolutionCommitResult {
        try await maintenanceActor.runSerialized(characterID: characterID) {
            let commit = try await PersonaSnapshotStore.commitEvolutionProposal(
                in: store, characterID: characterID, proposal: proposal, now: now,
            )
            let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
            try await store.write { db in
                let latestID = try Self.fetchLatestEligibleMessageID(in: db, characterID: characterID)
                try Self.advanceWatermark(in: db, characterID: characterID, latestMessageID: latestID, nowUnix: nowUnix)
            }
            return commit
        }
    }

    /// Rejects a pending `.requireApproval` proposal without changing traits while advancing the watermark.
    public func rejectProposal(
        in store: CharacterDatabaseStore,
        characterID: String,
        now: Date = Date(),
    ) async throws {
        try await maintenanceActor.runSerialized(characterID: characterID) {
            let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))
            try await store.write { db in
                let latestID = try Self.fetchLatestEligibleMessageID(in: db, characterID: characterID)
                try Self.advanceWatermark(in: db, characterID: characterID, latestMessageID: latestID, nowUnix: nowUnix)
            }
        }
    }

    // MARK: - Internal Execution & SQL Helpers

    private func executeReview(
        in store: CharacterDatabaseStore,
        characterID: String,
        pacing: EvolutionPacingPreset,
        now: Date,
    ) async throws -> EvolutionRunOutcome {
        guard pacing != .off else { return .disabled }
        let nowUnix = Int64(now.timeIntervalSince1970.rounded(.down))

        guard let state = try await PersonaSnapshotStore.loadEvolutionState(in: store, characterID: characterID) else {
            return .notDue
        }
        let due = state.pendingReview || Self.isThresholdSatisfied(
            turns: state.turnsSinceEvolution, lastEvolvedAt: state.lastEvolvedAt, pacing: pacing, nowUnix: nowUnix,
        )
        guard due else { return .notDue }

        if !state.pendingReview {
            try await store.write { db in
                try db.execute(
                    sql: "UPDATE evolution_state SET pending_review = 1, updated_at = ? WHERE character_id = ?",
                    arguments: [nowUnix, characterID],
                )
            }
        }

        // Independent reserved budget gate: never advance watermark or clear pending_review on budget exhaustion.
        guard await budgetChecker.canSpendEvolutionBudget(characterID: characterID) else {
            return .deferredInsufficientBudget
        }

        let (traits, bodies, latestMessageID) = try await store.read { db in
            let currentTraits = try PersonaSnapshotSupport.fetchTraits(
                in: db, characterID: characterID, allowedScopes: PersonaSnapshotStore.defaultOwnerScopes,
            )
            let msgs = try Self.fetchUnreviewedMessages(
                in: db, characterID: characterID,
                afterMessageID: state.lastReviewedMessageID, fallbackSince: state.lastEvolvedAt,
            )
            return (currentTraits, msgs.map(\.body), msgs.last?.id ?? state.lastReviewedMessageID)
        }

        let context = PersonaReviewContext(
            characterID: characterID, currentTraits: traits, recentMessageBodies: bodies,
            turnsSinceEvolution: state.turnsSinceEvolution, reviewedAt: now,
        )
        let proposal: PersonaEvolutionProposal
        do {
            proposal = try await reviewProvider.reviewEvolution(context: context)
        } catch {
            return .providerFailedDeferred(String(describing: error))
        }

        if applyMode == .requireApproval {
            return .awaitingUserApproval(proposal)
        }

        let commit = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store, characterID: characterID, proposal: proposal, now: now,
        )
        try await store.write { db in
            try Self.advanceWatermark(
                in: db, characterID: characterID, latestMessageID: latestMessageID, nowUnix: nowUnix,
            )
        }
        return commit.appliedChangeCount > 0 ? .applied(commit) : .noEffectiveChanges
    }

    private static func isThresholdSatisfied(
        turns: Int, lastEvolvedAt: Int64?, pacing: EvolutionPacingPreset, nowUnix: Int64,
    ) -> Bool {
        guard let minTurns = pacing.minimumTurns, let minInterval = pacing.minimumIntervalSeconds,
              turns >= minTurns else { return false }
        guard let lastEvolvedAt else { return true }
        return Double(nowUnix - lastEvolvedAt) >= minInterval
    }

    private static func fetchUnreviewedMessages(
        in db: Database, characterID: String, afterMessageID: String?, fallbackSince: Int64?,
    ) throws -> [(id: String, body: String)] {
        if let afterMessageID,
           let anchorRowID = try Int64.fetchOne(
               db, sql: "SELECT rowid FROM messages WHERE id = ? AND character_id = ?",
               arguments: [afterMessageID, characterID],
           ) {
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, body FROM messages
                WHERE character_id = ? AND is_recalled = 0 AND is_incognito = 0 AND rowid > ?
                ORDER BY rowid ASC
                """,
                arguments: [characterID, anchorRowID],
            )
            return rows.map { ($0["id"] as String, $0["body"] as String) }
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, body FROM messages
            WHERE character_id = ? AND is_recalled = 0 AND is_incognito = 0 AND created_at >= ?
            ORDER BY rowid ASC
            """,
            arguments: [characterID, fallbackSince ?? 0],
        )
        return rows.map { ($0["id"] as String, $0["body"] as String) }
    }

    private static func fetchLatestEligibleMessageID(in db: Database, characterID: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
            SELECT id FROM messages
            WHERE character_id = ? AND is_recalled = 0 AND is_incognito = 0
            ORDER BY rowid DESC LIMIT 1
            """,
            arguments: [characterID],
        )
    }

    private static func advanceWatermark(
        in db: Database, characterID: String, latestMessageID: String?, nowUnix: Int64,
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO evolution_state (
                character_id, turns_since_evolution, last_evolved_at, last_reviewed_message_id,
                pending_review, unread_growth_dot, updated_at
            ) VALUES (?, 0, ?, ?, 0, 0, ?)
            ON CONFLICT(character_id) DO UPDATE SET
                turns_since_evolution = 0, last_evolved_at = excluded.last_evolved_at,
                last_reviewed_message_id = COALESCE(excluded.last_reviewed_message_id, evolution_state.last_reviewed_message_id),
                pending_review = 0, updated_at = excluded.updated_at
            """,
            arguments: [characterID, nowUnix, latestMessageID, nowUnix],
        )
    }
}
