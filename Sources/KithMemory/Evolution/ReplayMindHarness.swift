// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB

/// Deterministic event fed into `ReplayMindHarness.replayMind(...)` for multi-day offline regression.
public enum ReplayMindEvent: Sendable, Equatable {
    case turn(messageID: String, body: String, isIncognito: Bool = false)
    case advanceClock(seconds: TimeInterval)
    case simulateRestart
    case setBudgetAvailable(Bool)
    case triggerMaintenanceCheck
    case pinManualTrait(
        id: String,
        dimension: PersonaTraitDimension,
        content: String,
        audienceScope: String = "private_owner",
    )
    case deleteTrait(id: String)
    case rollback(version: Int)
}

/// Summary produced by `ReplayMindHarness.replayMind(...)` after replaying a scripted timeline.
public struct ReplayMindReport: Sendable, Equatable {
    public let outcomes: [EvolutionRunOutcome]
    public let rollbackResults: [SnapshotRollbackResult]
    public let finalTraits: [PersonaDynamicTrait]
    public let snapshotVersions: [Int]
    public let finalState: EvolutionStateRecord?
}

private actor ReplayBudgetController: EvolutionBudgetChecker {
    private var available: Bool

    init(available: Bool) {
        self.available = available
    }

    func setAvailable(_ newValue: Bool) {
        available = newValue
    }

    func canSpendEvolutionBudget(characterID _: String) async -> Bool {
        available
    }
}

/// Pure deterministic multi-day evolution replay harness (zero `Task.sleep`, real SQLite persistence).
public enum ReplayMindHarness: Sendable {
    public static func replayMind(
        in store: CharacterDatabaseStore,
        characterID: String,
        startDate: Date,
        pacing: EvolutionPacingPreset = .natural,
        applyMode: EvolutionApplyMode = .autoApply,
        reviewProvider: any PersonaReviewProvider,
        initialBudgetAvailable: Bool = true,
        events: [ReplayMindEvent],
    ) async throws -> ReplayMindReport {
        var clock = startDate
        let budget = ReplayBudgetController(available: initialBudgetAvailable)
        var engine = PersonalityEvolutionEngine(
            maintenanceActor: MindMaintenanceActor(),
            reviewProvider: reviewProvider,
            budgetChecker: budget,
            applyMode: applyMode,
        )
        var outcomes: [EvolutionRunOutcome] = []
        var rollbacks: [SnapshotRollbackResult] = []

        for event in events {
            switch event {
            case let .turn(messageID, body, isIncognito):
                let nowUnix = Int64(clock.timeIntervalSince1970.rounded(.down))
                try await store.write { db in
                    try db.execute(
                        sql: """
                        INSERT INTO messages (
                            id, character_id, channel_entity_id, sender_id,
                            is_from_owner, direction, body, is_recalled, is_incognito, created_at
                        ) VALUES (?, ?, 'telegram:dm:owner', 'owner', 1, 'in', ?, 0, ?, ?)
                        """,
                        arguments: [messageID, characterID, body, isIncognito ? 1 : 0, nowUnix],
                    )
                }
                _ = try await engine.recordConversationTurn(
                    in: store, characterID: characterID, messageID: messageID,
                    isIncognito: isIncognito, pacing: pacing, now: clock,
                )

            case let .advanceClock(seconds):
                clock = clock.addingTimeInterval(seconds)

            case .simulateRestart:
                engine = PersonalityEvolutionEngine(
                    maintenanceActor: MindMaintenanceActor(),
                    reviewProvider: reviewProvider,
                    budgetChecker: budget,
                    applyMode: applyMode,
                )

            case let .setBudgetAvailable(flag):
                await budget.setAvailable(flag)

            case .triggerMaintenanceCheck:
                let outcome = try await engine.runReviewIfDue(
                    in: store, characterID: characterID, pacing: pacing, now: clock,
                )
                outcomes.append(outcome)

            case let .pinManualTrait(id, dimension, content, audienceScope):
                _ = try await PersonaSnapshotStore.upsertManualTrait(
                    in: store, id: id, characterID: characterID, dimension: dimension,
                    content: content, audienceScope: audienceScope, now: clock,
                )

            case let .deleteTrait(id):
                _ = try await PersonaSnapshotStore.deleteTraitWithTombstone(
                    in: store, characterID: characterID, traitID: id, now: clock,
                )

            case let .rollback(version):
                let res = try await PersonaSnapshotStore.rollbackToSnapshot(
                    in: store, characterID: characterID, versionNumber: version, now: clock,
                )
                rollbacks.append(res)
            }
        }

        let finalTraits = try await PersonaSnapshotStore.listTraits(in: store, characterID: characterID)
        let snapshots = try await PersonaSnapshotStore.listSnapshots(in: store, characterID: characterID)
        let finalState = try await PersonaSnapshotStore.loadEvolutionState(in: store, characterID: characterID)
        return ReplayMindReport(
            outcomes: outcomes,
            rollbackResults: rollbacks,
            finalTraits: finalTraits,
            snapshotVersions: snapshots.map(\.versionNumber),
            finalState: finalState,
        )
    }
}
