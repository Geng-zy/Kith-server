// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation

/// Character-centric dynamic sidebar ViewModel exposing only configured channel badges
/// and flushing unsent drafts synchronously before switching characters.
@Observable
@MainActor
public final class CharacterSidebarViewModel {
    public private(set) var characters: [CharacterSidebarItem]
    public private(set) var selectedCharacterID: String?
    public private(set) var selectedChannelFilter: ChannelBadgeKind?
    public private(set) var loadSeq: UInt64 = 0
    public private(set) var isRefreshing = false

    public init(
        characters: [CharacterSidebarItem] = [],
        selectedCharacterID: String? = nil,
        selectedChannelFilter: ChannelBadgeKind? = nil,
    ) {
        self.characters = characters
        self.selectedCharacterID = selectedCharacterID ?? characters.first?.id
        self.selectedChannelFilter = selectedChannelFilter
        reconcileChannelFilter()
    }

    public var selectedCharacter: CharacterSidebarItem? {
        guard let selectedCharacterID else { return nil }
        return characters.first(where: { $0.id == selectedCharacterID })
    }

    /// Exposes strictly the channels actually configured on the selected character (zero unconfigured placeholders).
    public var availableChannelFilters: [ChannelBadgeKind] {
        guard let selectedCharacter else { return [] }
        var seen: Set<ChannelBadgeKind> = []
        return selectedCharacter.configuredChannels.filter { seen.insert($0).inserted }
    }

    /// Flushes the departing character's draft synchronously before selecting `nextID`,
    /// resetting `selectedChannelFilter` to aggregated (`nil`) if unavailable on the target character.
    public func selectCharacter(
        _ nextID: String,
        onFlushDraft: @MainActor (String) -> Void = { _ in },
    ) {
        if let previousID = selectedCharacterID, previousID != nextID {
            onFlushDraft(previousID)
        }
        selectedCharacterID = nextID
        reconcileChannelFilter()
    }

    /// Switches channel filter (`nil` for cross-channel aggregated timeline), ignoring unconfigured platforms.
    public func selectChannelFilter(_ filter: ChannelBadgeKind?) {
        guard let filter else {
            selectedChannelFilter = nil
            return
        }
        if availableChannelFilters.contains(filter) {
            selectedChannelFilter = filter
        }
    }

    /// Refreshes the character list with monotonic `loadSeq` stale-response protection.
    public func refreshCharacters(
        using loader: @Sendable () async throws -> [CharacterSidebarItem],
    ) async throws {
        loadSeq &+= 1
        let ticket = loadSeq
        isRefreshing = true
        do {
            let loaded = try await loader()
            guard ticket == loadSeq else { return }
            characters = loaded
            isRefreshing = false
            if let currentID = selectedCharacterID, !loaded.contains(where: { $0.id == currentID }) {
                selectedCharacterID = loaded.first?.id
            } else if selectedCharacterID == nil {
                selectedCharacterID = loaded.first?.id
            }
            reconcileChannelFilter()
        } catch {
            if ticket == loadSeq {
                isRefreshing = false
            }
            throw error
        }
    }

    /// Marks the personality-evolution growth dot as read for a character.
    public func markGrowthDotRead(for characterID: String) {
        guard let idx = characters.firstIndex(where: { $0.id == characterID }) else { return }
        characters[idx] = characters[idx].withGrowthDotCleared()
    }

    private func reconcileChannelFilter() {
        guard let currentFilter = selectedChannelFilter else { return }
        if !availableChannelFilters.contains(currentFilter) {
            selectedChannelFilter = nil
        }
    }
}
