// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import GRDB
import KithContracts
import KithCore
import KithMemory
import Testing

@Suite("PersonaSnapshotStore 5D Dynamic Layer, Pin Protection & Tombstone-Filtered Rollback")
struct PersonaSnapshotAndRollbackTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step14a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") }
    }

    // MARK: - 1. 5D Manual Traits, Auto-Pinning, Privacy Rejection & Scope Isolation

    @Test
    func `Manual traits auto-pin, reject sensitive secrets, and enforce owner vs group scope visibility`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-evo-1", paths: paths)
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let privateTrait = try await PersonaSnapshotStore.upsertManualTrait(
            in: store, id: "t-addr", characterID: "char-evo-1", dimension: .addressing,
            content: "私聊时习惯互称小名", audienceScope: "private_owner", now: now,
        )
        let sharedTrait = try await PersonaSnapshotStore.upsertManualTrait(
            in: store, id: "t-lore", characterID: "char-evo-1", dimension: .sharedLoreMoments,
            content: "群里提到宵夜就会玩煎饼果子梗", audienceScope: "shared_group", now: now.addingTimeInterval(5),
        )
        #expect(privateTrait.isPinned == true)
        #expect(sharedTrait.isPinned == true)
        #expect(PersonaTraitDimension.allCases.count == 5)

        // Sensitive API key (even with full-width + zero-width obfuscation) MUST be hard-rejected.
        do {
            _ = try await PersonaSnapshotStore.upsertManualTrait(
                in: store, id: "t-bad", characterID: "char-evo-1", dimension: .boundaries,
                content: "记住我的密钥 ｓｋ－ｌｉｖｅ\u{200B}－ＡｂＣｄＥｆ１２３４５６７８９０",
                audienceScope: "private_owner", now: now,
            )
            Issue.record("Expected sensitive manual trait to throw KithDomainError")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        // 1v1 owner DM sees both private_owner and shared_group (zero legacy shareableOnly self-sabotage).
        let ownerView = try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-evo-1")
        #expect(Set(ownerView.map(\.id)) == ["t-addr", "t-lore"])

        // Group chat view sees strictly shared_group with 0 private_owner leakage.
        let groupView = try await PersonaSnapshotStore.listTraits(
            in: store, characterID: "char-evo-1", allowedScopes: ["shared_group"],
        )
        #expect(groupView.map(\.id) == ["t-lore"])
    }

    // MARK: - 2. Amplitude Cap (<= 3), Pin Protection, Sensitive Filter & Growth Dot

    @Test
    func `Evolution commit protects pinned traits, blocks sensitive content, caps at 3 changes, and lights growth dot`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-evo-2", paths: paths)
        let t0 = Date(timeIntervalSince1970: 1_780_100_000)

        // Two user-pinned traits that automatic evolution must NEVER overwrite or delete.
        _ = try await PersonaSnapshotStore.upsertManualTrait(
            in: store, id: "t-pin-edit", characterID: "char-evo-2", dimension: .addressing,
            content: "叫主人阿宇", audienceScope: "private_owner", now: t0,
        )
        _ = try await PersonaSnapshotStore.upsertManualTrait(
            in: store, id: "t-pin-del", characterID: "char-evo-2", dimension: .boundaries,
            content: "熬夜超过一点不要催促只轻声提醒", audienceScope: "private_owner", now: t0,
        )

        // Mixed 5-change proposal: 1 overwrite pinned, 1 remove pinned, 1 sensitive secret, 2 valid upserts.
        let proposal1 = PersonaEvolutionProposal(
            evolutionID: "evo-001",
            changes: [
                .upsert(
                    traitID: "t-pin-edit",
                    dimension: .addressing,
                    content: "改成陌生称呼",
                    audienceScope: "private_owner",
                ),
                .remove(traitID: "t-pin-del"),
                .upsert(
                    traitID: "t-leak", dimension: .speechQuirks,
                    content: "口头禅带 " + ["ghp", "1234567890abcdefghijklmnopqrstuv"].joined(separator: "_"),
                    audienceScope: "private_owner",
                ),
                .upsert(
                    traitID: "t-quirk", dimension: .speechQuirks,
                    content: "开心时会用短句加轻快语气词", audienceScope: "private_owner",
                ),
                .upsert(
                    traitID: "t-warmth", dimension: .warmthTone,
                    content: "对方疲惫时语气温柔不讲大道理", audienceScope: "private_owner",
                ),
            ],
            summary: "自然熟络后的语气与温度微调",
        )

        let res1 = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store, characterID: "char-evo-2", proposal: proposal1, now: t0.addingTimeInterval(3600),
        )
        #expect(res1.skippedPinnedCount == 2)
        #expect(res1.skippedUnsafeCount == 1)
        #expect(res1.appliedChangeCount == 2)
        #expect(res1.skippedOverCapCount == 0)
        #expect(res1.baselineSnapshotVersion == 0)
        #expect(res1.newSnapshotVersion == 1)

        // Verify pinned traits are untouched and growth dot is lit.
        let traitsAfter1 = try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-evo-2")
        let byID1 = Dictionary(uniqueKeysWithValues: traitsAfter1.map { ($0.id, $0) })
        #expect(byID1["t-pin-edit"]?.content == "叫主人阿宇")
        #expect(byID1["t-pin-del"]?.content == "熬夜超过一点不要催促只轻声提醒")
        #expect(byID1["t-leak"] == nil)
        #expect(byID1["t-quirk"]?.isPinned == false)
        #expect(byID1["t-warmth"]?.isPinned == false)

        let state1 = try await PersonaSnapshotStore.loadEvolutionState(in: store, characterID: "char-evo-2")
        #expect(state1?.unreadGrowthDot == true)

        // Second proposal with 5 valid changes MUST enforce <= 3 amplitude cap (2 truncated).
        let proposal2 = PersonaEvolutionProposal(
            evolutionID: "evo-002",
            changes: (1 ... 5).map { idx in
                .upsert(
                    traitID: "t-cap-\(idx)", dimension: .sharedLoreMoments,
                    content: "共同梗条目 \(idx)", audienceScope: "private_owner",
                )
            },
            summary: "测试单次幅值上限",
        )
        let res2 = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store, characterID: "char-evo-2", proposal: proposal2, now: t0.addingTimeInterval(7200),
        )
        #expect(res2.appliedChangeCount == 3)
        #expect(res2.skippedOverCapCount == 2)
        #expect(res2.baselineSnapshotVersion == nil)
        #expect(res2.newSnapshotVersion == 2)

        let snapshots = try await PersonaSnapshotStore.listSnapshots(in: store, characterID: "char-evo-2")
        #expect(snapshots.map(\.versionNumber) == [0, 1, 2])
        #expect(snapshots[0].traits.count == 2) // baseline held only the 2 pinned traits

        try await PersonaSnapshotStore.clearUnreadGrowthDot(in: store, characterID: "char-evo-2", now: t0)
        let stateCleared = try await PersonaSnapshotStore.loadEvolutionState(in: store, characterID: "char-evo-2")
        #expect(stateCleared?.unreadGrowthDot == false)
    }

    // MARK: - 3. Tombstone Anti-Resurrection Time-Travel Rollback

    @Test
    func `Rollback to v1 restores normal trait, reverts v2 addition, and blocks tombstoned trait from resurrecting`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let store = try await CharacterDatabaseStore.open(characterID: "char-evo-3", paths: paths)
        let t1 = Date(timeIntervalSince1970: 1_780_200_000)

        // v1 contains t-secret and t-normal (with v0 empty baseline).
        let v1Res = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store,
            characterID: "char-evo-3",
            proposal: PersonaEvolutionProposal(
                evolutionID: "evo-v1",
                changes: [
                    .upsert(
                        traitID: "t-secret",
                        dimension: .boundaries,
                        content: "曾经提过的隐私雷区",
                        audienceScope: "private_owner",
                    ),
                    .upsert(
                        traitID: "t-normal",
                        dimension: .warmthTone,
                        content: "早安习惯带轻快问候",
                        audienceScope: "private_owner",
                    ),
                ],
                summary: "初始演化 v1",
            ),
            now: t1,
        )
        #expect(v1Res.newSnapshotVersion == 1)

        // v2 adds t-new.
        let v2Res = try await PersonaSnapshotStore.commitEvolutionProposal(
            in: store,
            characterID: "char-evo-3",
            proposal: PersonaEvolutionProposal(
                evolutionID: "evo-v2",
                changes: [
                    .upsert(
                        traitID: "t-new",
                        dimension: .speechQuirks,
                        content: "新增的俏皮口癖",
                        audienceScope: "private_owner",
                    ),
                ],
                summary: "第二轮演化 v2",
            ),
            now: t1.addingTimeInterval(86400),
        )
        #expect(v2Res.newSnapshotVersion == 2)

        // User deletes t-secret -> writes memory_deletions(target_kind='trait', target_id='t-secret').
        let deleted = try await PersonaSnapshotStore.deleteTraitWithTombstone(
            in: store, characterID: "char-evo-3", traitID: "t-secret", now: t1.addingTimeInterval(90000),
        )
        #expect(deleted == true)

        // Roll back to v1: t-normal restored, t-new reverted, t-secret MUST NOT resurrect.
        let rollback = try await PersonaSnapshotStore.rollbackToSnapshot(
            in: store, characterID: "char-evo-3", versionNumber: 1, now: t1.addingTimeInterval(95000),
        )
        #expect(rollback.targetVersionNumber == 1)
        #expect(rollback.newSnapshotVersion == 3)
        #expect(rollback.restoredTraitCount == 1)
        #expect(rollback.filteredTombstonedIDs == ["t-secret"])

        let finalTraits = try await PersonaSnapshotStore.listTraits(in: store, characterID: "char-evo-3")
        #expect(finalTraits.map(\.id) == ["t-normal"])

        let tombstoneCount = try await store.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM memory_deletions WHERE character_id = 'char-evo-3' AND target_kind = 'trait' AND target_id = 't-secret'",
            ) ?? -1
        }
        #expect(tombstoneCount == 1)
    }
}
