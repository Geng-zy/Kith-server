// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import os
import SwiftUI
import Testing

private final class ReviewActionRecorder: Sendable {
    private struct State {
        var deletedMemoryIDs: [String] = []
        var savedTraits: [DesktopDynamicTraitItem] = []
        var rolledBackVersions: [Int] = []
        var deletedStorageIDs: [String] = []
        var growthDotClearedCount = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func recordDeletedMemory(_ id: String) { lock.withLock { $0.deletedMemoryIDs.append(id) } }
    func recordSavedTrait(_ trait: DesktopDynamicTraitItem) { lock.withLock { $0.savedTraits.append(trait) } }
    func recordRollback(_ version: Int) { lock.withLock { $0.rolledBackVersions.append(version) } }
    func recordDeletedStorage(_ id: String) { lock.withLock { $0.deletedStorageIDs.append(id) } }
    func recordGrowthDotRead() { lock.withLock { $0.growthDotClearedCount += 1 } }

    var deletedMemoryIDs: [String] { lock.withLock(\.deletedMemoryIDs) }
    var savedTraits: [DesktopDynamicTraitItem] { lock.withLock(\.savedTraits) }
    var rolledBackVersions: [Int] { lock.withLock(\.rolledBackVersions) }
    var deletedStorageIDs: [String] { lock.withLock(\.deletedStorageIDs) }
    var growthDotClearedCount: Int { lock.withLock(\.growthDotClearedCount) }
}

@Suite("Phase 6 Step 33b — Memory/Evolution Review & Storage/Diagnostics Center Tests")
struct MemoryStorageReviewTests {
    @Test
    @MainActor
    func `MemoryEvolutionReviewViewModel filters, deletes, auto-pins edited traits, clears dot, and rolls back to v0`(
    ) async {
        let recorder = ReviewActionRecorder()
        let vm = MemoryEvolutionReviewViewModel(
            memories: [
                DesktopMemoryEntry(
                    id: "mem-1",
                    characterID: "char-a",
                    layerName: "semantic",
                    gist: "Loves pour-over coffee in the morning",
                    isOwnerPrivateOnly: true,
                    sourceLabel: "Desktop",
                ),
                DesktopMemoryEntry(
                    id: "mem-2",
                    characterID: "char-a",
                    layerName: "episodic",
                    gist: "Watched a sci-fi movie on Friday",
                    isOwnerPrivateOnly: false,
                    sourceLabel: "Telegram",
                ),
            ],
            dynamicTraits: [
                DesktopDynamicTraitItem(
                    id: "trait-1",
                    categoryKey: "nickname",
                    valueText: "Calls owner Captain",
                    isPinned: false,
                ),
            ],
            snapshots: [
                DesktopPersonaSnapshotItem(version: 0, summary: "Initial baseline", isCurrent: false, isBaseline: true),
                DesktopPersonaSnapshotItem(version: 1, summary: "Warmer cadence", isCurrent: true, isBaseline: false),
            ],
            hasUnreadGrowthDot: true,
            onDeleteMemory: { recorder.recordDeletedMemory($0) },
            onSaveDynamicTrait: { recorder.recordSavedTrait($0) },
            onRollbackSnapshot: { recorder.recordRollback($0) },
            onMarkGrowthDotRead: { recorder.recordGrowthDotRead() },
        )

        // Search filtering + tombstone delete
        vm.searchQuery = "coffee"
        #expect(vm.filteredMemories.map(\.id) == ["mem-1"])
        await vm.deleteMemory(id: "mem-1")
        #expect(recorder.deletedMemoryIDs == ["mem-1"])
        #expect(vm.memories.map(\.id) == ["mem-2"])

        // Manual trait edit auto-pins; togglePin unpins cleanly
        await vm.editDynamicTrait(id: "trait-1", newValue: "Calls owner Stargazer")
        #expect(vm.dynamicTraits[0].valueText == "Calls owner Stargazer")
        #expect(vm.dynamicTraits[0].isPinned)
        await vm.togglePin(traitID: "trait-1")
        #expect(!vm.dynamicTraits[0].isPinned)
        #expect(recorder.savedTraits.count == 2)

        // Growth dot clear + v0 baseline rollback
        vm.markGrowthDotRead()
        #expect(!vm.hasUnreadGrowthDot)
        #expect(recorder.growthDotClearedCount == 1)

        await vm.rollbackToSnapshot(version: 0)
        #expect(recorder.rolledBackVersions == [0])
        #expect(vm.snapshots.first(where: { $0.version == 0 })?.isCurrent == true)
        #expect(vm.snapshots.first(where: { $0.version == 1 })?.isCurrent == false)
    }

    @Test
    @MainActor
    func `StorageAndDiagnosticsViewModel enforces above-hardware warning, SSD read-only, busy delete block, credential reset, and hot patch`(
    ) async throws {
        let recorder = ReviewActionRecorder()
        let vm = StorageAndDiagnosticsViewModel(
            detectedTier: .compact16GB,
            volumeStatus: .offlineReadOnly(expectedVolumeID: "ext-ssd"),
            storageItems: [
                ManagedStorageItem(
                    id: "m-busy",
                    name: "Qwen3-TTS",
                    kind: .mlxModel,
                    sizeBytes: 1_200_000_000,
                    isBusyInUse: true,
                ),
                ManagedStorageItem(
                    id: "m-idle",
                    name: "Old Voice Cache",
                    kind: .voiceCache,
                    sizeBytes: 42_000_000,
                    isBusyInUse: false,
                ),
            ],
            credentialIssue: .corruptedContainer(fileName: "secrets.enc"),
            onDeleteStorageItem: { recorder.recordDeletedStorage($0) },
            onResetCredentials: {
                CredentialResetReceipt(archivedBrokenPath: "secrets.enc.broken-1767000000", resetSucceeded: true)
            },
        )

        // Above-hardware override warning
        #expect(!vm.isOverridingAboveHardware)
        vm.setManualMemoryTierOverride(.abundant48GBPlus)
        #expect(vm.isOverridingAboveHardware)

        // External SSD offline read-only disables downloads
        #expect(vm.isExternalVolumeOfflineReadOnly)
        #expect(!vm.canStartDownloads)

        // Busy storage asset is protected from deletion; idle asset cleans cleanly
        let deletedBusy = await vm.deleteStorageItem(id: "m-busy")
        #expect(!deletedBusy)
        #expect(vm.lastNoticeKey == .storageBusyCannotDelete)
        #expect(vm.storageItems.contains(where: { $0.id == "m-busy" }))

        let deletedIdle = await vm.deleteStorageItem(id: "m-idle")
        #expect(deletedIdle)
        #expect(recorder.deletedStorageIDs == ["m-idle"])
        #expect(!vm.storageItems.contains(where: { $0.id == "m-idle" }))

        // Broken credential reset preserves .broken-* archive path and clears issue
        let receipt = await vm.resetBrokenCredentials()
        #expect(receipt?.resetSucceeded == true)
        #expect(receipt?.archivedBrokenPath.contains(".broken-") == true)
        #expect(vm.credentialIssue == .none)

        // Hot settings patch blocks endpoint change with .unchanged secret and passes explicit .clear
        do {
            _ = try await vm.applyHotSettingsPatch(
                expectedRevision: 1,
                providerPatch: ProviderCredentialPatch(
                    providerID: "primary",
                    endpointURL: "https://new.example.test/v1",
                    endpointDidChange: true,
                    secretPatch: .unchanged,
                ),
            )
            Issue.record("Expected invalidContractFormat for endpoint change with .unchanged secret")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }

        let applied = try await vm.applyHotSettingsPatch(
            expectedRevision: 1,
            quietHoursEnabled: true,
            providerPatch: ProviderCredentialPatch(
                providerID: "primary",
                endpointURL: "https://new.example.test/v1",
                endpointDidChange: true,
                secretPatch: .clear,
            ),
            memoryTierOverride: .balanced24To36GB,
        )
        #expect(!applied.requiredRestart)
        #expect(applied.revision == 2)
        #expect(vm.manualOverride == .balanced24To36GB)
    }

    @Test
    @MainActor
    func `MemoryEvolutionReviewView and StorageAndDiagnosticsView instantiate cleanly in Light and Dark`() {
        let lightPalette = ThemeConfiguration(preset: .auroraMist).resolvedPalette(for: false)
        let darkPalette = ThemeConfiguration(preset: .midnightVelvet).resolvedPalette(for: true)
        let reviewVM = MemoryEvolutionReviewViewModel(hasUnreadGrowthDot: true)
        let storageVM = StorageAndDiagnosticsViewModel(
            detectedTier: .balanced24To36GB,
            volumeStatus: .offlineReadOnly(expectedVolumeID: "ssd-1"),
            workers: [ResourceWorkerItem(
                id: "w1",
                plainNameKey: "KithCoreDaemon",
                memoryMB: 180,
                isActive: true,
                isReclaimable: true,
            )],
            rollingSnapshots: [RollingSnapshotSummary(
                id: "s1",
                createdAt: Date(),
                sizeBytes: 1024,
                triggerReason: "daily",
            )],
            credentialIssue: .wrongPassphrase,
        )

        let lightReview = MemoryEvolutionReviewView(viewModel: reviewVM, palette: lightPalette)
        let darkReview = MemoryEvolutionReviewView(viewModel: reviewVM, palette: darkPalette)
        let lightStorage = StorageAndDiagnosticsView(viewModel: storageVM, palette: lightPalette)
        let darkStorage = StorageAndDiagnosticsView(viewModel: storageVM, palette: darkPalette)

        #expect(type(of: lightReview) != EmptyView.self)
        #expect(type(of: darkReview) != EmptyView.self)
        #expect(type(of: lightStorage) != EmptyView.self)
        #expect(type(of: darkStorage) != EmptyView.self)
    }
}
