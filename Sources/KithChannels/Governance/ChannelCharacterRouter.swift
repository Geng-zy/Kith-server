// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Canonical `(platform, accountID)` key uniquely bound 1:1 to a single character.
public struct ChannelAccountKey: Sendable, Hashable, Codable {
    public let platform: String
    public let accountID: String

    public init(platform: String, accountID: String) throws {
        let normalizedPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateToken(normalizedPlatform, fieldName: "platform", forbidWhitespace: true)
        try Self.validateToken(normalizedAccount, fieldName: "accountID", forbidWhitespace: false)
        self.platform = normalizedPlatform
        self.accountID = normalizedAccount
    }

    private static func validateToken(_ value: String, fieldName: String, forbidWhitespace: Bool) throws {
        guard !value.isEmpty else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.invalid_binding",
                diagnosticDetail: "ChannelAccountKey \(fieldName) must not be empty.",
            )
        }
        let hasControl = value.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.invalid_binding",
                diagnosticDetail: "ChannelAccountKey \(fieldName) must not contain control characters.",
            )
        }
        if forbidWhitespace,
           value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "channel.error.invalid_binding",
                diagnosticDetail: "ChannelAccountKey \(fieldName) must not contain whitespace.",
            )
        }
    }
}

/// Active binding mapping one channel adapter + platform account 1:1 to a character.
public struct ChannelBinding: Sendable, Equatable, Codable {
    public let adapterID: String
    public let accountKey: ChannelAccountKey
    public let characterID: String
    public let boundAt: Date

    public init(adapterID: String, accountKey: ChannelAccountKey, characterID: String, boundAt: Date) {
        self.adapterID = adapterID
        self.accountKey = accountKey
        self.characterID = characterID
        self.boundAt = boundAt
    }
}

/// Inbound routing decision preserving reply-to-origin channel semantics across equal adapters.
public struct InboundRouteDecision: Sendable, Equatable {
    public let characterID: String
    public let replyAdapterID: String
    public let originChannelID: ChannelEntityID

    public init(characterID: String, replyAdapterID: String, originChannelID: ChannelEntityID) {
        self.characterID = characterID
        self.replyAdapterID = replyAdapterID
        self.originChannelID = originChannelID
    }
}

/// Cross-channel 1:1 account-to-character router enforcing reply-to-origin routing and shared
/// per-character timeline memory across multiple distinct IM platforms.
public actor ChannelCharacterRouter {
    private var bindingsByAdapter: [String: ChannelBinding] = [:]
    private var adapterByAccountKey: [ChannelAccountKey: String] = [:]
    private var activeChannelsByAdapter: [String: Set<ChannelEntityID>] = [:]

    public init() {}

    /// Binds `(platform, accountID)` via `adapterID` strictly 1:1 to `characterID`.
    /// Multiple distinct `(platform, accountID)` accounts may bind to the same `characterID`,
    /// while rebinding an existing account or adapter to a different character is rejected.
    @discardableResult
    public func bind(
        adapterID: String,
        platform: String,
        accountID: String,
        characterID: String,
        now: Date = Date(),
    ) throws -> ChannelBinding {
        let trimmedAdapter = adapterID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCharacter = characterID.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateIdentifier(trimmedAdapter, fieldName: "adapterID")
        try Self.validateIdentifier(trimmedCharacter, fieldName: "characterID")
        let key = try ChannelAccountKey(platform: platform, accountID: accountID)

        if let existing = bindingsByAdapter[trimmedAdapter] {
            if existing.accountKey == key, existing.characterID == trimmedCharacter {
                return existing
            }
            throw Self.conflictError(
                "Adapter '\(trimmedAdapter)' is already bound to another account or character; remove it first.",
            )
        }

        if let ownerAdapter = adapterByAccountKey[key], let existing = bindingsByAdapter[ownerAdapter] {
            throw Self.conflictError(
                "Account \(key.platform):\(key.accountID) is already bound to character '\(existing.characterID)'.",
            )
        }

        let binding = ChannelBinding(
            adapterID: trimmedAdapter,
            accountKey: key,
            characterID: trimmedCharacter,
            boundAt: now,
        )
        bindingsByAdapter[trimmedAdapter] = binding
        adapterByAccountKey[key] = trimmedAdapter
        return binding
    }

    /// Resolves inbound traffic from `adapterID` to its bound character and records active channel state.
    public func resolveInbound(
        adapterID: String,
        originChannelID: ChannelEntityID,
    ) -> InboundRouteDecision? {
        guard let binding = bindingsByAdapter[adapterID] else { return nil }
        activeChannelsByAdapter[adapterID, default: []].insert(originChannelID)
        return InboundRouteDecision(
            characterID: binding.characterID,
            replyAdapterID: binding.adapterID,
            originChannelID: originChannelID,
        )
    }

    /// Atomically removes an adapter binding and clears its in-memory active channel state
    /// without touching persistent character memory.
    public func removeAdapter(adapterID: String) -> (removedBinding: ChannelBinding?, clearedChannelCount: Int) {
        let removed = bindingsByAdapter.removeValue(forKey: adapterID)
        if let removed {
            adapterByAccountKey.removeValue(forKey: removed.accountKey)
        }
        let clearedChannels = activeChannelsByAdapter.removeValue(forKey: adapterID) ?? []
        return (removed, clearedChannels.count)
    }

    public func binding(forAdapterID adapterID: String) -> ChannelBinding? {
        bindingsByAdapter[adapterID]
    }

    public func bindings(forCharacterID characterID: String) -> [ChannelBinding] {
        bindingsByAdapter.values
            .filter { $0.characterID == characterID }
            .sorted { $0.adapterID < $1.adapterID }
    }

    public func activeChannels(forAdapterID adapterID: String) -> Set<ChannelEntityID> {
        activeChannelsByAdapter[adapterID] ?? []
    }

    // MARK: - Validation Helpers

    private static func validateIdentifier(_ value: String, fieldName: String) throws {
        let invalid = value.isEmpty || value.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        guard !invalid else {
            throw conflictError("ChannelCharacterRouter \(fieldName) must be non-empty without whitespace or controls.")
        }
    }

    private static func conflictError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "channel.error.binding_conflict",
            diagnosticDetail: detail,
        )
    }
}
