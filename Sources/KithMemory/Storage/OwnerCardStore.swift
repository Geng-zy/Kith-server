// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import KithCore

/// Optional shared owner profile card accessible across characters (read-only during chat).
public struct OwnerCard: Sendable, Equatable, Codable {
    public let nickname: String?
    public let birthday: String?
    public let occupation: String?
    public let sleepScheduleNote: String?
    public let updatedAt: Date

    public init(
        nickname: String? = nil,
        birthday: String? = nil,
        occupation: String? = nil,
        sleepScheduleNote: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.nickname = nickname
        self.birthday = birthday
        self.occupation = occupation
        self.sleepScheduleNote = sleepScheduleNote
        self.updatedAt = updatedAt
    }
}

/// Atomic POSIX `0600` store for `<KITH_ROOT>/data/shared/owner_card.json`.
public struct OwnerCardStore: Sendable {
    public let fileURL: URL
    private let allowedParentDir: URL

    public init(paths: KithPaths) {
        self.fileURL = paths.ownerCardFile.standardizedFileURL
        self.allowedParentDir = paths.sharedDataDir.standardizedFileURL
    }

    public func load(fileManager: FileManager = .default) throws -> OwnerCard? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let validated = try PathGuard.validateContainedURL(
            fileURL, within: allowedParentDir, allowNonexistentLeaf: false
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(OwnerCard.self, from: Data(contentsOf: validated))
    }

    public func save(_ card: OwnerCard, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: allowedParentDir, withIntermediateDirectories: true)
        let validated = try PathGuard.validateContainedURL(
            fileURL, within: allowedParentDir, allowNonexistentLeaf: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = try encoder.encode(card)

        let tempURL = allowedParentDir.appendingPathComponent(".owner_card.tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw saveError("Failed to open temporary owner_card file (errno=\(errno)).")
        }

        var renamed = false
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tempURL.path) }
        }

        _ = Darwin.fchmod(fd, mode_t(0o600))
        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if n > 0 { offset += n } else if n == -1 && errno == EINTR { continue } else {
                    throw saveError("Failed writing owner_card file (errno=\(errno)).")
                }
            }
        }
        _ = Darwin.fsync(fd)
        _ = Darwin.close(fd)
        closed = true

        guard Darwin.rename(tempURL.path, validated.path) == 0 else {
            throw saveError("Atomic rename of owner_card.json failed (errno=\(errno)).")
        }
        renamed = true
    }

    private func saveError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.memory.owner_card_save_failed",
            diagnosticDetail: detail
        )
    }
}
