// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation
import SwiftUI

/// Headless-testable ViewModel for Memory Archive search/edit/tombstone-delete and Personality Evolution review.
@Observable
@MainActor
public final class MemoryEvolutionReviewViewModel {
    public private(set) var memories: [DesktopMemoryEntry]
    public var searchQuery = ""
    public var selectedLayerFilter: String?
    public private(set) var dynamicTraits: [DesktopDynamicTraitItem]
    public private(set) var snapshots: [DesktopPersonaSnapshotItem]
    public private(set) var hasUnreadGrowthDot: Bool
    public private(set) var lastNoticeKey: L10nKey?
    public private(set) var lastErrorMessage: String?

    private let onUpdateMemory: @Sendable (String, String, Bool) async throws -> Void
    private let onDeleteMemory: @Sendable (String) async throws -> Void
    private let onSaveDynamicTrait: @Sendable (DesktopDynamicTraitItem) async throws -> Void
    private let onRollbackSnapshot: @Sendable (Int) async throws -> Void
    private let onMarkGrowthDotRead: @Sendable () -> Void

    public init(
        memories: [DesktopMemoryEntry] = [],
        dynamicTraits: [DesktopDynamicTraitItem] = [],
        snapshots: [DesktopPersonaSnapshotItem] = [],
        hasUnreadGrowthDot: Bool = false,
        onUpdateMemory: @escaping @Sendable (String, String, Bool) async throws -> Void = { _, _, _ in },
        onDeleteMemory: @escaping @Sendable (String) async throws -> Void = { _ in },
        onSaveDynamicTrait: @escaping @Sendable (DesktopDynamicTraitItem) async throws -> Void = { _ in },
        onRollbackSnapshot: @escaping @Sendable (Int) async throws -> Void = { _ in },
        onMarkGrowthDotRead: @escaping @Sendable () -> Void = {},
    ) {
        self.memories = memories
        self.dynamicTraits = dynamicTraits
        self.snapshots = snapshots
        self.hasUnreadGrowthDot = hasUnreadGrowthDot
        self.onUpdateMemory = onUpdateMemory
        self.onDeleteMemory = onDeleteMemory
        self.onSaveDynamicTrait = onSaveDynamicTrait
        self.onRollbackSnapshot = onRollbackSnapshot
        self.onMarkGrowthDotRead = onMarkGrowthDotRead
    }

    public var filteredMemories: [DesktopMemoryEntry] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return memories.filter { entry in
            if let layer = selectedLayerFilter, entry.layerName != layer {
                return false
            }
            guard !needle.isEmpty else { return true }
            return entry.gist.lowercased().contains(needle)
                || entry.sourceLabel.lowercased().contains(needle)
        }
    }

    public func updateMemory(id: String, newGist: String, isOwnerPrivateOnly: Bool) async {
        guard let idx = memories.firstIndex(where: { $0.id == id }) else { return }
        lastErrorMessage = nil
        do {
            try await onUpdateMemory(id, newGist, isOwnerPrivateOnly)
            memories[idx] = memories[idx].updating(gist: newGist, isOwnerPrivateOnly: isOwnerPrivateOnly)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func deleteMemory(id: String) async {
        guard memories.contains(where: { $0.id == id }) else { return }
        lastErrorMessage = nil
        do {
            try await onDeleteMemory(id)
            memories.removeAll(where: { $0.id == id })
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Manual edits to any dynamic trait automatically pin (`isPinned = true`) to protect against future overwrite.
    public func editDynamicTrait(id: String, newValue: String) async {
        guard let idx = dynamicTraits.firstIndex(where: { $0.id == id }) else { return }
        let updated = dynamicTraits[idx].updating(valueText: newValue, isPinned: true)
        lastErrorMessage = nil
        do {
            try await onSaveDynamicTrait(updated)
            dynamicTraits[idx] = updated
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func togglePin(traitID: String) async {
        guard let idx = dynamicTraits.firstIndex(where: { $0.id == traitID }) else { return }
        let updated = dynamicTraits[idx].updating(isPinned: !dynamicTraits[idx].isPinned)
        lastErrorMessage = nil
        do {
            try await onSaveDynamicTrait(updated)
            dynamicTraits[idx] = updated
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func markGrowthDotRead() {
        hasUnreadGrowthDot = false
        onMarkGrowthDotRead()
    }

    /// Full-version rollback preserving baseline `v0` and delegating tombstone-filtered restore to backend.
    public func rollbackToSnapshot(version: Int) async {
        guard snapshots.contains(where: { $0.version == version }) else { return }
        lastErrorMessage = nil
        do {
            try await onRollbackSnapshot(version)
            snapshots = snapshots.map { $0.withCurrent($0.version == version) }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}

/// Thin Liquid Glass Memory Archive & Controlled Personality Evolution review view (100% `L10n`).
public struct MemoryEvolutionReviewView: View {
    private let viewModel: MemoryEvolutionReviewViewModel
    private let palette: ResolvedThemePalette

    public init(viewModel: MemoryEvolutionReviewViewModel, palette: ResolvedThemePalette) {
        self.viewModel = viewModel
        self.palette = palette
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if viewModel.hasUnreadGrowthDot {
                    growthDotBanner
                }
                memoryArchiveCard
                dynamicTraitsCard
                evolutionTimelineCard
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(palette.accent.swiftUIColor)
    }

    private var growthDotBanner: some View {
        HStack(spacing: 10) {
            Circle().fill(palette.accent.swiftUIColor).frame(width: 8, height: 8)
            Text(L10n.text(.evolutionGrowthDotBanner))
                .font(.callout.weight(.medium))
                .foregroundStyle(palette.primaryText.swiftUIColor)
            Spacer()
            Button {
                viewModel.markGrowthDotRead()
            } label: {
                Text(L10n.text(.evolutionGrowthDotMarkRead)).font(.caption)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .kithGlassSurface(palette: palette, role: .floatingCapsule, cornerRadius: 14)
    }

    private var memoryArchiveCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.navMemory))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            TextField(
                L10n.text(.memorySearchPlaceholder),
                text: Binding(get: { viewModel.searchQuery }, set: { viewModel.searchQuery = $0 }),
            )
            .textFieldStyle(.roundedBorder)

            ForEach(viewModel.filteredMemories) { entry in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.gist)
                            .font(.callout)
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        HStack(spacing: 6) {
                            Text(entry.sourceLabel)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText.swiftUIColor)
                            if entry.isOwnerPrivateOnly {
                                Text(L10n.text(.memoryOwnerPrivateLock))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(palette.accent.swiftUIColor)
                            }
                        }
                    }
                    Spacer()
                    Button(role: .destructive) {
                        Task { await viewModel.deleteMemory(id: entry.id) }
                    } label: {
                        Text(L10n.text(.memoryActionDelete)).font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var dynamicTraitsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.evolutionTraitsTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            ForEach(viewModel.dynamicTraits) { trait in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trait.valueText)
                            .font(.callout)
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        if trait.isPinned {
                            Text(L10n.text(.evolutionTraitPinned))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.accent.swiftUIColor)
                        }
                    }
                    Spacer()
                    Button {
                        Task { await viewModel.togglePin(traitID: trait.id) }
                    } label: {
                        Text(L10n.text(trait.isPinned ? .evolutionTraitUnpin : .evolutionTraitPin))
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }

    private var evolutionTimelineCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(.evolutionSnapshotsTitle))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)
            ForEach(viewModel.snapshots) { snap in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(snap.id)
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.primaryText.swiftUIColor)
                            if snap.isCurrent {
                                Text(L10n.text(.evolutionSnapshotCurrent))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(palette.accent.swiftUIColor)
                            }
                            if snap.isBaseline {
                                Text(L10n.text(.evolutionSnapshotBaseline))
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                            }
                        }
                        Text(snap.summary)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                    }
                    Spacer()
                    if !snap.isCurrent {
                        Button {
                            Task { await viewModel.rollbackToSnapshot(version: snap.version) }
                        } label: {
                            Text(L10n.text(.evolutionSnapshotRollback)).font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .kithGlassSurface(palette: palette, role: .card, cornerRadius: 16)
    }
}
