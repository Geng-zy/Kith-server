// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts

/// Persistent identity marker written to an external storage volume root.
public struct VolumeSentinel: Sendable, Equatable, Codable {
    public let uuid: UUID
    public let createdAt: Date

    public init(uuid: UUID = UUID(), createdAt: Date = Date()) {
        self.uuid = uuid
        self.createdAt = createdAt
    }
}

/// Evaluated runtime availability of the configured models storage root.
public enum ModelsStorageState: Sendable, Equatable {
    case localReady(root: URL)
    case externalReady(root: URL, sentinelUUID: UUID)
    case externalVolumeOffline(expectedRoot: URL, expectedUUID: UUID, reasonCode: String)

    /// Converts to the wire-level `ExternalVolumeStatus` shared over local UDS IPC.
    public var ipcVolumeStatus: ExternalVolumeStatus {
        switch self {
        case .localReady:
            return .internalStorage
        case .externalReady(_, let sentinelUUID):
            return .mounted(volumeID: sentinelUUID.uuidString)
        case .externalVolumeOffline(_, let expectedUUID, _):
            return .offlineReadOnly(expectedVolumeID: expectedUUID.uuidString)
        }
    }
}

/// Guards external SSD model storage against accidental re-downloads or writes when unmounted.
public enum ExternalVolumeGuard: Sendable {
    public static let sentinelFileName = ".kith-volume-sentinel"

    /// Initializes and atomically writes `.kith-volume-sentinel` into an existing, writable external directory.
    /// Never silently creates a missing mount root directory.
    public static func initializeExternalVolume(
        at rootURL: URL,
        fileManager: FileManager = .default
    ) throws -> VolumeSentinel {
        let normalizedRoot = rootURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: normalizedRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw KithDomainError(
                code: .storageExternalVolumeOffline,
                userFacingSummaryKey: "error.storage.external_volume_offline",
                diagnosticDetail: "External volume directory does not exist and will not be silently created."
            )
        }

        guard fileManager.isWritableFile(atPath: normalizedRoot.path) else {
            throw KithDomainError(
                code: .storageExternalVolumeOffline,
                userFacingSummaryKey: "error.storage.external_volume_readonly",
                diagnosticDetail: "External volume directory is not writable."
            )
        }

        let sentinel = VolumeSentinel()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = try encoder.encode(sentinel)

        let sentinelURL = normalizedRoot.appendingPathComponent(sentinelFileName, isDirectory: false)
        try payload.write(to: sentinelURL, options: [.atomic])
        return sentinel
    }

    /// Evaluates whether the models root is ready for use.
    /// When an external sentinel UUID is expected, any missing root, missing/symlinked/corrupted sentinel,
    /// or mismatched UUID switches to `.externalVolumeOffline` without mutating the filesystem.
    public static func evaluateStorageState(
        modelsRoot: URL,
        expectedExternalSentinelUUID: UUID?,
        fileManager: FileManager = .default
    ) -> ModelsStorageState {
        let normalizedRoot = modelsRoot.standardizedFileURL
        guard let expectedUUID = expectedExternalSentinelUUID else {
            return .localReady(root: normalizedRoot)
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: normalizedRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return .externalVolumeOffline(
                expectedRoot: normalizedRoot,
                expectedUUID: expectedUUID,
                reasonCode: "volume_root_missing"
            )
        }

        let sentinelURL = normalizedRoot.appendingPathComponent(sentinelFileName, isDirectory: false)
        var st = stat()
        guard lstat(sentinelURL.path, &st) == 0 else {
            return .externalVolumeOffline(
                expectedRoot: normalizedRoot,
                expectedUUID: expectedUUID,
                reasonCode: "sentinel_missing"
            )
        }

        let isRegularFile = (st.st_mode & S_IFMT) == S_IFREG
        guard isRegularFile else {
            return .externalVolumeOffline(
                expectedRoot: normalizedRoot,
                expectedUUID: expectedUUID,
                reasonCode: "sentinel_not_regular_file"
            )
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sentinel: VolumeSentinel
        do {
            let data = try Data(contentsOf: sentinelURL)
            sentinel = try decoder.decode(VolumeSentinel.self, from: data)
        } catch {
            return .externalVolumeOffline(
                expectedRoot: normalizedRoot,
                expectedUUID: expectedUUID,
                reasonCode: "sentinel_corrupted"
            )
        }

        guard sentinel.uuid == expectedUUID else {
            return .externalVolumeOffline(
                expectedRoot: normalizedRoot,
                expectedUUID: expectedUUID,
                reasonCode: "sentinel_uuid_mismatch"
            )
        }

        return .externalReady(root: normalizedRoot, sentinelUUID: sentinel.uuid)
    }
}
