// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore

/// Persistent cursor abstraction for Telegram Long-Polling (`offset = lastUpdateID + 1`).
public protocol TelegramOffsetStore: Sendable {
    func loadOffset(for adapterID: String) async throws -> Int64?
    func saveOffset(_ offset: Int64, for adapterID: String) async throws
}

/// Pure in-memory monotonic offset store for deterministic offline unit tests.
public actor InMemoryTelegramOffsetStore: TelegramOffsetStore {
    private var offsets: [String: Int64] = [:]

    public init(initialOffsets: [String: Int64] = [:]) {
        offsets = initialOffsets
    }

    public func loadOffset(for adapterID: String) async throws -> Int64? {
        offsets[adapterID]
    }

    public func saveOffset(_ offset: Int64, for adapterID: String) async throws {
        if let existing = offsets[adapterID], offset <= existing {
            return
        }
        offsets[adapterID] = offset
    }
}

/// File-backed monotonic offset store confined to `paths.stateDir/telegram-offsets/<adapterID>.offset`
/// using `PathGuard` containment, `0700` directory permissions, and `0600` atomic `fsync`/`rename`.
public actor FileTelegramOffsetStore: TelegramOffsetStore {
    private let paths: KithPaths

    public init(paths: KithPaths) {
        self.paths = paths
    }

    public func loadOffset(for adapterID: String) async throws -> Int64? {
        let fileURL = try resolvedOffsetFileURL(for: adapterID)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        guard let text = String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let value = Int64(text)
        else {
            return nil
        }
        return value
    }

    public func saveOffset(_ offset: Int64, for adapterID: String) async throws {
        if let current = try await loadOffset(for: adapterID), offset <= current {
            return
        }
        let fileURL = try resolvedOffsetFileURL(for: adapterID)
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: dirURL.path,
        )
        let data = Data("\(offset)\n".utf8)
        try Self.atomicWriteMode0600(data: data, to: fileURL)
    }

    private func resolvedOffsetFileURL(for adapterID: String) throws -> URL {
        try Self.validateAdapterID(adapterID)
        try FileManager.default.createDirectory(at: paths.stateDir, withIntermediateDirectories: true)
        let dir = paths.stateDir.appendingPathComponent("telegram-offsets", isDirectory: true)
        let validatedDir = try PathGuard.validateContainedURL(dir, within: paths.stateDir)
        let file = validatedDir.appendingPathComponent("\(adapterID).offset", isDirectory: false)
        return try PathGuard.validateContainedURL(file, within: paths.stateDir)
    }

    private static func validateAdapterID(_ id: String) throws {
        let badScalar = id.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        guard !id.isEmpty, id != ".", id != "..", !id.contains(".."), !id.contains("/"), !id.contains("\\"),
              !badScalar
        else {
            throw KithDomainError(
                code: .securityPathTraversal,
                userFacingSummaryKey: "error.security.path_traversal",
                diagnosticDetail: "Invalid Telegram adapterID for offset store path.",
            )
        }
    }

    private static func atomicWriteMode0600(data: Data, to dest: URL) throws {
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".offset.tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw ioError("open temp offset file failed (errno=\(errno)).")
        }
        var renamed = false
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmp.path) }
        }
        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            throw ioError("fchmod 0600 failed on offset file (errno=\(errno)).")
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n } else if n == -1, errno == EINTR { continue } else {
                    throw ioError("write offset file failed (errno=\(errno)).")
                }
            }
        }
        guard Darwin.fsync(fd) == 0 else { throw ioError("fsync offset file failed (errno=\(errno)).") }
        guard Darwin.close(fd) == 0 else { closed = true; throw ioError("close offset file failed (errno=\(errno)).") }
        closed = true
        guard Darwin.rename(tmp.path, dest.path) == 0
        else { throw ioError("rename offset file failed (errno=\(errno)).") }
        renamed = true
    }

    private static func ioError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.storage.persistence_failure",
            diagnosticDetail: detail,
        )
    }
}

/// Deterministic exponential backoff policy for Telegram Long-Polling retries.
public struct TelegramBackoffPolicy: Sendable, Equatable {
    public let initialDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval
    public let maxPollErrorCount: Int?

    public init(
        initialDelaySeconds: TimeInterval = 1.0,
        maxDelaySeconds: TimeInterval = 60.0,
        maxPollErrorCount: Int? = nil,
    ) {
        self.initialDelaySeconds = max(0, initialDelaySeconds)
        self.maxDelaySeconds = max(self.initialDelaySeconds, maxDelaySeconds)
        self.maxPollErrorCount = maxPollErrorCount.map { max(1, $0) }
    }

    public func delay(forAttempt attempt: Int) -> TimeInterval {
        let exponent = min(max(1, attempt) - 1, 20)
        return min(maxDelaySeconds, initialDelaySeconds * pow(2.0, Double(exponent)))
    }
}

/// Configuration for an equal Long-Polling `TelegramChannelAdapter` instance.
public struct TelegramAdapterConfig: Sendable {
    public static let defaultAPIBaseURL: URL = {
        guard let url = URL(string: "https://api.telegram.org") else {
            preconditionFailure("Invalid static Telegram default API base URL.")
        }
        return url
    }()

    public let adapterID: String
    public let apiBaseURL: URL
    public let allowLoopback: Bool
    public let expectedAccountID: String
    public let botTokenProvider: @Sendable () async throws -> String
    public let ownerUserIDs: Set<String>
    public let longPollTimeoutSeconds: Int
    public let skipInitialBacklogOnColdStart: Bool
    public let backoff: TelegramBackoffPolicy
    public let timeZone: TimeZone
    public let mediaPaths: KithPaths?

    public init(
        adapterID: String,
        apiBaseURL: URL = TelegramAdapterConfig.defaultAPIBaseURL,
        allowLoopback: Bool = false,
        expectedAccountID: String,
        botTokenProvider: @escaping @Sendable () async throws -> String,
        ownerUserIDs: Set<String> = [],
        longPollTimeoutSeconds: Int = 25,
        skipInitialBacklogOnColdStart: Bool = false,
        backoff: TelegramBackoffPolicy = TelegramBackoffPolicy(),
        timeZone: TimeZone = .gmt,
        mediaPaths: KithPaths? = nil,
    ) {
        self.adapterID = adapterID
        self.apiBaseURL = apiBaseURL
        self.allowLoopback = allowLoopback
        self.expectedAccountID = expectedAccountID
        self.botTokenProvider = botTokenProvider
        self.ownerUserIDs = ownerUserIDs
        self.longPollTimeoutSeconds = max(0, longPollTimeoutSeconds)
        self.skipInitialBacklogOnColdStart = skipInitialBacklogOnColdStart
        self.backoff = backoff
        self.timeZone = timeZone
        self.mediaPaths = mediaPaths
    }
}
