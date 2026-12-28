// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Configuration governing the 3 hard allowlisted-group rules across all equal IM platforms.
public struct GroupPolicyConfig: Sendable, Equatable {
    public let allowlistedGroupIDs: Set<ChannelEntityID>
    public let alwaysRespondGroupIDs: Set<ChannelEntityID>
    public let botMentionAliases: Set<String>
    public let characterCallNames: [String]

    public init(
        allowlistedGroupIDs: Set<ChannelEntityID>,
        alwaysRespondGroupIDs: Set<ChannelEntityID> = [],
        botMentionAliases: Set<String> = [],
        characterCallNames: [String] = [],
    ) {
        self.allowlistedGroupIDs = allowlistedGroupIDs
        self.alwaysRespondGroupIDs = alwaysRespondGroupIDs
        self.botMentionAliases = botMentionAliases
        self.characterCallNames = characterCallNames
    }
}

/// Evaluation input combining the normalized message with adapter mention/reply signals
/// and optional debounced-batch owner purity (`batchAllFromOwner`).
public struct GroupEvaluationContext: Sendable, Equatable {
    public let message: ChannelMessage
    public let mentionsSelfExplicitly: Bool
    public let repliesToSelf: Bool
    public let batchAllFromOwner: Bool?

    public init(
        message: ChannelMessage,
        mentionsSelfExplicitly: Bool = false,
        repliesToSelf: Bool = false,
        batchAllFromOwner: Bool? = nil,
    ) {
        self.message = message
        self.mentionsSelfExplicitly = mentionsSelfExplicitly
        self.repliesToSelf = repliesToSelf
        self.batchAllFromOwner = batchAllFromOwner
    }
}

/// Reason an allowlisted group message was permitted to trigger a response.
public enum GroupTriggerKind: String, Sendable, Equatable {
    case mention
    case replyToBot
    case nameCall
    case explicitGroupOptIn
}

/// Access decision produced by `GroupAccessPolicy.evaluate(_:config:)`.
public enum GroupAccessDecision: Sendable, Equatable {
    case allowDirect(canWriteOwnerProfile: Bool)
    case allowGroup(trigger: GroupTriggerKind, canWriteOwnerProfile: Bool)
    case dropNotAllowlisted
    case dropNotTriggered
}

/// Enforces the 3 hard group-chat rules uniformly across all IM platforms:
/// 1. Fail-closed group allowlist (non-allowlisted groups drop silently with zero reply/memory/tools).
/// 2. Default strict `@`/reply-to-bot/character-name trigger (opt-in per group only).
/// 3. Non-owner messages (or mixed batches) strictly forfeit `canWriteOwnerProfile`.
public enum GroupAccessPolicy: Sendable {
    public static func evaluate(
        _ context: GroupEvaluationContext,
        config: GroupPolicyConfig,
    ) -> GroupAccessDecision {
        let effectiveAllFromOwner = context.message.isFromOwner && (context.batchAllFromOwner ?? true)
        let channelID = context.message.channelID

        if channelID.kind == .direct {
            return .allowDirect(canWriteOwnerProfile: effectiveAllFromOwner)
        }

        // Rule 1: Fail-closed allowlist (exact match or Telegram supergroup parent match for `#threadID`).
        guard matchesGroupSet(channelID, in: config.allowlistedGroupIDs) else {
            return .dropNotAllowlisted
        }

        // Rule 2: Default `@`/reply/name-call trigger; explicit per-group opt-in evaluated last.
        if context.mentionsSelfExplicitly || matchesMentionAlias(context.message.mentionedIDs, config: config) {
            return .allowGroup(trigger: .mention, canWriteOwnerProfile: effectiveAllFromOwner)
        }
        if context.repliesToSelf {
            return .allowGroup(trigger: .replyToBot, canWriteOwnerProfile: effectiveAllFromOwner)
        }
        if matchesCharacterCallName(in: context.message.text, callNames: config.characterCallNames) {
            return .allowGroup(trigger: .nameCall, canWriteOwnerProfile: effectiveAllFromOwner)
        }
        if matchesGroupSet(channelID, in: config.alwaysRespondGroupIDs) {
            return .allowGroup(trigger: .explicitGroupOptIn, canWriteOwnerProfile: effectiveAllFromOwner)
        }
        return .dropNotTriggered
    }

    // MARK: - Matching Helpers

    private static func matchesGroupSet(_ channelID: ChannelEntityID, in groupSet: Set<ChannelEntityID>) -> Bool {
        if groupSet.contains(channelID) {
            return true
        }
        guard channelID.platform == "telegram",
              channelID.kind == .group,
              let hashIndex = channelID.rawID.firstIndex(of: "#")
        else {
            return false
        }
        let parentRaw = String(channelID.rawID[..<hashIndex])
        guard !parentRaw.isEmpty else { return false }
        do {
            let parentID = try ChannelEntityID(platform: "telegram", kind: .group, rawID: parentRaw)
            return groupSet.contains(parentID)
        } catch {
            return false
        }
    }

    private static func matchesMentionAlias(_ mentionedIDs: [String], config: GroupPolicyConfig) -> Bool {
        guard !mentionedIDs.isEmpty, !config.botMentionAliases.isEmpty else { return false }
        let normalizedAliases = Set(config.botMentionAliases.compactMap(normalizeAlias))
        guard !normalizedAliases.isEmpty else { return false }
        return mentionedIDs.contains { raw in
            guard let normalized = normalizeAlias(raw) else { return false }
            return normalizedAliases.contains(normalized)
        }
    }

    private static func normalizeAlias(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        let lowered = trimmed.lowercased()
        return lowered.isEmpty ? nil : lowered
    }

    private static func matchesCharacterCallName(in text: String, callNames: [String]) -> Bool {
        guard !text.isEmpty, !callNames.isEmpty else { return false }
        let loweredText = text.lowercased()
        for rawName in callNames {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty, loweredText.contains(trimmed) {
                return true
            }
        }
        return false
    }
}
