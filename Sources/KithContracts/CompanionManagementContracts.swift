// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Single memory fact entry displayed in the desktop Memory Archive view.
public struct DesktopMemoryEntry: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let characterID: String
    public let layerName: String
    public let gist: String
    public let isOwnerPrivateOnly: Bool
    public let sourceLabel: String
    public let updatedAt: Date

    public init(
        id: String,
        characterID: String,
        layerName: String,
        gist: String,
        isOwnerPrivateOnly: Bool,
        sourceLabel: String,
        updatedAt: Date = Date(),
    ) {
        self.id = id
        self.characterID = characterID
        self.layerName = layerName
        self.gist = gist
        self.isOwnerPrivateOnly = isOwnerPrivateOnly
        self.sourceLabel = sourceLabel
        self.updatedAt = updatedAt
    }

    public func updating(gist: String, isOwnerPrivateOnly: Bool, at date: Date = Date()) -> DesktopMemoryEntry {
        DesktopMemoryEntry(
            id: id,
            characterID: characterID,
            layerName: layerName,
            gist: gist,
            isOwnerPrivateOnly: isOwnerPrivateOnly,
            sourceLabel: sourceLabel,
            updatedAt: date,
        )
    }
}

/// Structured shared dynamic-layer trait item supporting owner manual edits and pin protection.
public struct DesktopDynamicTraitItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let categoryKey: String
    public let valueText: String
    public let isPinned: Bool
    public let updatedAt: Date

    public init(
        id: String,
        categoryKey: String,
        valueText: String,
        isPinned: Bool,
        updatedAt: Date = Date(),
    ) {
        self.id = id
        self.categoryKey = categoryKey
        self.valueText = valueText
        self.isPinned = isPinned
        self.updatedAt = updatedAt
    }

    public func updating(
        valueText: String? = nil,
        isPinned: Bool? = nil,
        at date: Date = Date(),
    ) -> DesktopDynamicTraitItem {
        DesktopDynamicTraitItem(
            id: id,
            categoryKey: categoryKey,
            valueText: valueText ?? self.valueText,
            isPinned: isPinned ?? self.isPinned,
            updatedAt: date,
        )
    }
}

/// Versioned personality evolution snapshot item for timeline inspection and full-version rollback.
public struct DesktopPersonaSnapshotItem: Sendable, Equatable, Codable, Identifiable {
    public var id: String { "v\(version)" }
    public let version: Int
    public let summary: String
    public let createdAt: Date
    public let isCurrent: Bool
    public let isBaseline: Bool

    public init(
        version: Int,
        summary: String,
        createdAt: Date = Date(),
        isCurrent: Bool,
        isBaseline: Bool,
    ) {
        self.version = max(0, version)
        self.summary = summary
        self.createdAt = createdAt
        self.isCurrent = isCurrent
        self.isBaseline = isBaseline
    }

    public func withCurrent(_ current: Bool) -> DesktopPersonaSnapshotItem {
        DesktopPersonaSnapshotItem(
            version: version,
            summary: summary,
            createdAt: createdAt,
            isCurrent: current,
            isBaseline: isBaseline,
        )
    }
}

/// Storage asset category tracked inside the unified Model & External SSD Storage Center.
public enum StorageAssetKind: String, CaseIterable, Sendable, Equatable, Codable {
    case mlxModel
    case voiceCache
    case mediaCache
    case managedTools
    case snapshots
}

/// Managed on-disk model weight, cache, or tool entry with busy-in-use deletion protection.
public struct ManagedStorageItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let kind: StorageAssetKind
    public let sizeBytes: Int64
    public let downloadFraction: Double?
    public let isBusyInUse: Bool

    public init(
        id: String,
        name: String,
        kind: StorageAssetKind,
        sizeBytes: Int64,
        downloadFraction: Double? = nil,
        isBusyInUse: Bool = false,
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.sizeBytes = max(0, sizeBytes)
        if let frac = downloadFraction, frac.isFinite {
            self.downloadFraction = min(1.0, max(0.0, frac))
        } else {
            self.downloadFraction = nil
        }
        self.isBusyInUse = isBusyInUse
    }
}

/// Plain-language active runtime worker entry shown in System Resource Monitor cards.
public struct ResourceWorkerItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let plainNameKey: String
    public let memoryMB: Int
    public let isActive: Bool
    public let isReclaimable: Bool

    public init(id: String, plainNameKey: String, memoryMB: Int, isActive: Bool, isReclaimable: Bool) {
        self.id = id
        self.plainNameKey = plainNameKey
        self.memoryMB = max(0, memoryMB)
        self.isActive = isActive
        self.isReclaimable = isReclaimable
    }
}

/// Summary of an automatically maintained 7-day rolling `VACUUM INTO` snapshot.
public struct RollingSnapshotSummary: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let sizeBytes: Int64
    public let triggerReason: String

    public init(id: String, createdAt: Date, sizeBytes: Int64, triggerReason: String) {
        self.id = id
        self.createdAt = createdAt
        self.sizeBytes = max(0, sizeBytes)
        self.triggerReason = triggerReason
    }
}

/// Detected credential store or archive integrity issue surfaced for guided self-healing reset.
public enum CredentialDiagnosticIssue: Sendable, Equatable, Codable {
    case none
    case wrongPassphrase
    case corruptedContainer(fileName: String)
    case tamperedSignature(fileName: String)
    case unsupportedSchemaVersion(Int)

    public var hasIssue: Bool {
        self != .none
    }
}

/// Receipt proving the broken file was preserved (`.broken-<ts>`) prior to clean reset.
public struct CredentialResetReceipt: Sendable, Equatable, Codable {
    public let archivedBrokenPath: String
    public let resetSucceeded: Bool

    public init(archivedBrokenPath: String, resetSucceeded: Bool) {
        self.archivedBrokenPath = archivedBrokenPath
        self.resetSucceeded = resetSucceeded
    }
}
