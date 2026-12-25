// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import os

/// Actor-isolated rotating JSONL + OSLog logger that unconditionally redacts all messages and metadata
/// via `LogRedactor` before emitting to OSLog or writing to `0600` log files.
public actor KithLogger {
    public let logsDirectory: URL
    public let activeLogFileURL: URL
    public let subsystem: String
    public let maxFileBytes: Int
    public let maxArchivedFiles: Int
    public let minimumLevel: KithLogLevel
    private let emitToOSLog: Bool
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        logsDirectory: URL,
        fileName: String = "kith.jsonl",
        subsystem: String = "com.kith.server",
        maxFileBytes: Int = 5 * 1024 * 1024,
        maxArchivedFiles: Int = 5,
        minimumLevel: KithLogLevel = .debug,
        emitToOSLog: Bool = true
    ) {
        self.logsDirectory = logsDirectory.standardizedFileURL
        self.activeLogFileURL = logsDirectory.standardizedFileURL
            .appendingPathComponent(fileName, isDirectory: false)
        self.subsystem = subsystem
        self.maxFileBytes = max(256, maxFileBytes)
        self.maxArchivedFiles = max(1, maxArchivedFiles)
        self.minimumLevel = minimumLevel
        self.emitToOSLog = emitToOSLog

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    /// Redacts and logs a structured entry to both OSLog (when enabled) and the rotating `0600` JSONL file.
    public func log(
        level: KithLogLevel,
        category: String,
        message: String,
        metadata: [String: String] = [:],
        timestamp: Date = Date()
    ) throws {
        guard level >= minimumLevel else { return }

        let redactedMessage = LogRedactor.redact(message)
        let redactedMetadata = LogRedactor.redactMetadata(metadata)

        if emitToOSLog {
            emitToSystemLog(
                level: level,
                category: category,
                message: redactedMessage,
                metadata: redactedMetadata
            )
        }

        let entry = KithLogEntry(
            timestamp: timestamp,
            level: level,
            subsystem: subsystem,
            category: category,
            message: redactedMessage,
            metadata: redactedMetadata
        )

        var lineData = try encoder.encode(entry)
        lineData.append(0x0A) // '\n'

        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        try rotateIfNeeded(incomingBytes: lineData.count)
        try appendMode0600(data: lineData, to: activeLogFileURL)
    }

    /// Forces an `fsync` on the active JSONL log file if it exists.
    public func flush() throws {
        guard FileManager.default.fileExists(atPath: activeLogFileURL.path) else { return }
        let fd = Darwin.open(activeLogFileURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw logError("Failed to open active log file for flush (errno=\(errno)).")
        }
        defer { _ = Darwin.close(fd) }
        guard Darwin.fsync(fd) == 0 else {
            throw logError("Failed to fsync active log file (errno=\(errno)).")
        }
    }

    /// Reads up to `limit` most recent redacted entries in chronological order across active and archived logs.
    public func recentEntries(limit: Int) throws -> [KithLogEntry] {
        guard limit > 0 else { return [] }
        var candidateURLs: [URL] = []
        for idx in stride(from: maxArchivedFiles, through: 1, by: -1) {
            let archived = archivedFileURL(index: idx)
            if FileManager.default.fileExists(atPath: archived.path) {
                candidateURLs.append(archived)
            }
        }
        if FileManager.default.fileExists(atPath: activeLogFileURL.path) {
            candidateURLs.append(activeLogFileURL)
        }

        var entries: [KithLogEntry] = []
        for fileURL in candidateURLs {
            let data = try Data(contentsOf: fileURL)
            for lineData in data.split(separator: 0x0A) where !lineData.isEmpty {
                do {
                    let entry = try decoder.decode(KithLogEntry.self, from: Data(lineData))
                    entries.append(entry)
                } catch {
                    // Recover from a single truncated JSONL fragment (e.g. abrupt crash/power loss)
                    // so all intact log entries remain accessible for diagnostics.
                    continue
                }
            }
        }

        if entries.count > limit {
            return Array(entries.suffix(limit))
        }
        return entries
    }

    /// Returns archived rotated log file URL for 1-based archive index.
    public func archivedFileURL(index: Int) -> URL {
        URL(fileURLWithPath: "\(activeLogFileURL.path).\(index)")
    }

    // MARK: - Helpers

    private func emitToSystemLog(
        level: KithLogLevel,
        category: String,
        message: String,
        metadata: [String: String]
    ) {
        let osLogger = os.Logger(subsystem: subsystem, category: category)
        let suffix: String
        if metadata.isEmpty {
            suffix = ""
        } else {
            let pairs = metadata.keys.sorted().map { "\($0)=\(metadata[$0] ?? "")" }.joined(separator: " ")
            suffix = " {\(pairs)}"
        }
        let line = "\(message)\(suffix)"
        switch level {
        case .debug:
            osLogger.debug("\(line, privacy: .public)")
        case .info:
            osLogger.info("\(line, privacy: .public)")
        case .warning:
            osLogger.warning("\(line, privacy: .public)")
        case .error:
            osLogger.error("\(line, privacy: .public)")
        }
    }

    private func rotateIfNeeded(incomingBytes: Int) throws {
        var st = stat()
        guard lstat(activeLogFileURL.path, &st) == 0 else {
            return
        }
        let currentSize = Int(st.st_size)
        guard currentSize > 0, currentSize + incomingBytes > maxFileBytes else {
            return
        }

        let fm = FileManager.default
        let oldest = archivedFileURL(index: maxArchivedFiles)
        if fm.fileExists(atPath: oldest.path) {
            try fm.removeItem(at: oldest)
        }

        if maxArchivedFiles > 1 {
            for idx in stride(from: maxArchivedFiles - 1, through: 1, by: -1) {
                let src = archivedFileURL(index: idx)
                let dst = archivedFileURL(index: idx + 1)
                if fm.fileExists(atPath: src.path) {
                    _ = Darwin.rename(src.path, dst.path)
                }
            }
        }

        let firstArchive = archivedFileURL(index: 1)
        guard Darwin.rename(activeLogFileURL.path, firstArchive.path) == 0 else {
            throw logError("Failed to rotate active log file (errno=\(errno)).")
        }
    }

    private func appendMode0600(data: Data, to fileURL: URL) throws {
        let fd = Darwin.open(
            fileURL.path,
            O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard fd >= 0 else {
            throw logError("Failed to open log file for append (errno=\(errno)).")
        }
        defer { _ = Darwin.close(fd) }

        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            throw logError("Failed to enforce 0600 permissions on log file (errno=\(errno)).")
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    throw logError("Failed writing to log file (errno=\(errno)).")
                }
            }
        }
    }

    private func logError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.logging.io_failure",
            diagnosticDetail: detail
        )
    }
}
