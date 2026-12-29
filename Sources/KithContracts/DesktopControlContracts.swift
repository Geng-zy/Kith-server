// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Active runtime workload categories inspected before graceful daemon exit or restart.
public enum ActiveLeaseKind: String, Sendable, Equatable, Codable, CaseIterable {
    case voiceCall
    case mediaSubprocess
    case imDelivery
    case backupOrMigration
}

/// Single active workload lease reported by `KithDaemon` to `KithApp`.
public struct ActiveLeaseItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let kind: ActiveLeaseKind
    public let titleKey: String
    public let detail: String
    public let startedAt: Date
    public let isInterruptible: Bool

    public init(
        id: String, kind: ActiveLeaseKind, titleKey: String,
        detail: String, startedAt: Date, isInterruptible: Bool,
    ) {
        self.id = id
        self.kind = kind
        self.titleKey = titleKey
        self.detail = detail
        self.startedAt = startedAt
        self.isInterruptible = isInterruptible
    }
}

/// Snapshot of all active in-flight leases held by `KithDaemon`.
public struct ActiveLeaseSummary: Sendable, Equatable, Codable {
    public let items: [ActiveLeaseItem]
    public let capturedAt: Date

    public init(items: [ActiveLeaseItem], capturedAt: Date = Date()) {
        self.items = items
        self.capturedAt = capturedAt
    }

    public static func empty(at date: Date = Date()) -> ActiveLeaseSummary {
        ActiveLeaseSummary(items: [], capturedAt: date)
    }

    public var hasActiveLeases: Bool { !items.isEmpty }
    public var totalCount: Int { items.count }
    public var nonInterruptibleCount: Int { items.count(where: { !$0.isInterruptible }) }
}

/// Explicit three-state secret patch over UDS IPC (never uses empty string to mean keep or clear).
public enum SecretPatchState: Sendable, Equatable, Codable {
    case unchanged
    case replace(String)
    case clear

    private enum CodingKeys: String, CodingKey { case state, value }
    private enum WireState: String, Codable { case unchanged, replace, clear }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(WireState.self, forKey: .state) {
        case .unchanged: self = .unchanged
        case .clear: self = .clear
        case .replace: self = try .replace(container.decode(String.self, forKey: .value))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unchanged:
            try container.encode(WireState.unchanged, forKey: .state)
        case .clear:
            try container.encode(WireState.clear, forKey: .state)
        case let .replace(value):
            try container.encode(WireState.replace, forKey: .state)
            try container.encode(value, forKey: .value)
        }
    }

    /// Maps to `SecretPatchValue` used by `EndpointBoundSecretManager`.
    public var secretPatchValue: SecretPatchValue {
        switch self {
        case .unchanged: .unchanged
        case let .replace(value): .set(value)
        case .clear: .clear
        }
    }
}

/// Endpoint-bound provider credential update forbidding secret reuse across endpoint changes.
public struct ProviderCredentialPatch: Sendable, Equatable, Codable {
    public let providerID: String
    public let endpointURL: String?
    public let endpointDidChange: Bool
    public let secretPatch: SecretPatchState

    public init(
        providerID: String,
        endpointURL: String? = nil,
        endpointDidChange: Bool = false,
        secretPatch: SecretPatchState = .unchanged,
    ) {
        self.providerID = providerID
        self.endpointURL = endpointURL
        self.endpointDidChange = endpointDidChange
        self.secretPatch = secretPatch
    }

    public func validate() throws {
        let trimmedProvider = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProvider.isEmpty, trimmedProvider.count <= 128 else {
            throw Self.invalid("providerID must be non-empty and <= 128 characters.")
        }
        if endpointDidChange, secretPatch == .unchanged {
            throw Self.invalid("Switching endpoint requires .replace or .clear secretPatch; never reuse old key.")
        }
        if case let .replace(secret) = secretPatch, secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw Self.invalid("SecretPatchState.replace must not contain an empty or whitespace-only secret.")
        }
        if let endpointURL {
            let trimmedURL = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty,
                  !trimmedURL.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else {
                throw Self.invalid("endpointURL must be non-empty and free of control characters.")
            }
        }
    }

    private static func invalid(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.config.invalid_credential_patch",
            diagnosticDetail: detail,
        )
    }
}

/// Zero-restart hot-reload configuration patch sent from `KithApp` to `KithDaemon` over local UDS.
public struct RuntimeConfigPatch: Sendable, Equatable, Codable {
    public static let maxThemeJSONBytes = 256 * 1024
    public static let maxPersonaOverrideCount = 64

    public let expectedRevision: UInt64
    public let personaOverrides: [String: String]?
    public let quietHoursEnabled: Bool?
    public let themeJSON: String?
    public let providerCredentialPatch: ProviderCredentialPatch?
    public let memoryTierOverride: HardwareMemoryTier?

    public init(
        expectedRevision: UInt64,
        personaOverrides: [String: String]? = nil,
        quietHoursEnabled: Bool? = nil,
        themeJSON: String? = nil,
        providerCredentialPatch: ProviderCredentialPatch? = nil,
        memoryTierOverride: HardwareMemoryTier? = nil,
    ) {
        self.expectedRevision = expectedRevision
        self.personaOverrides = personaOverrides
        self.quietHoursEnabled = quietHoursEnabled
        self.themeJSON = themeJSON
        self.providerCredentialPatch = providerCredentialPatch
        self.memoryTierOverride = memoryTierOverride
    }

    public var changedFieldNames: [String] {
        var fields: [String] = []
        if memoryTierOverride != nil { fields.append("memoryTierOverride") }
        if personaOverrides != nil { fields.append("personaOverrides") }
        if providerCredentialPatch != nil { fields.append("providerCredentialPatch") }
        if quietHoursEnabled != nil { fields.append("quietHoursEnabled") }
        if themeJSON != nil { fields.append("themeJSON") }
        return fields
    }

    public func validate() throws {
        if let providerCredentialPatch { try providerCredentialPatch.validate() }
        if let themeJSON, themeJSON.utf8.count > Self.maxThemeJSONBytes {
            throw Self.invalid("themeJSON exceeds maximum allowed size of \(Self.maxThemeJSONBytes) bytes.")
        }
        if let personaOverrides {
            guard personaOverrides.count <= Self.maxPersonaOverrideCount else {
                throw Self.invalid("personaOverrides exceeds maximum of \(Self.maxPersonaOverrideCount) entries.")
            }
            for key in personaOverrides.keys {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= 128 else {
                    throw Self.invalid("personaOverrides contains an empty or overlong key.")
                }
            }
        }
    }

    private static func invalid(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat,
            userFacingSummaryKey: "error.config.invalid_patch",
            diagnosticDetail: detail,
        )
    }
}

/// Receipt emitted by `KithDaemon` confirming a zero-restart hot configuration update.
public struct RuntimeConfigAppliedSnapshot: Sendable, Equatable, Codable {
    public let revision: UInt64
    public let appliedAt: Date
    public let requiredRestart: Bool
    public let changedFields: [String]

    public init(revision: UInt64, appliedAt: Date = Date(), requiredRestart: Bool = false, changedFields: [String]) {
        self.revision = revision
        self.appliedAt = appliedAt
        self.requiredRestart = requiredRestart
        self.changedFields = changedFields
    }
}
