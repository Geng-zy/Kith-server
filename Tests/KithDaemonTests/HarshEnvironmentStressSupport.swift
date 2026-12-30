// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithAI
import KithContracts
import KithCore
import os

final class StressVirtualClock: Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) { lock = OSAllocatedUnfairLock(initialState: initial) }
    func now() -> Date { lock.withLock { $0 } }
    func advance(by seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

struct StressFailingCloudLLM: LLMProvider, Sendable {
    let id = "stress-offline-cloud"
    let capabilities = LLMCapabilities(supportsVision: false, maxContextTokens: 16384, maxOutputTokens: 1024)

    func streamCompletion(_: LLMRequest) -> AsyncThrowingStream<LLMChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "error.net.timeout",
                diagnosticDetail: "Simulated offline socket timeout at 0xdeadbeef",
                isRetryable: true,
            ))
        }
    }
}

struct StressLocalAuxBackend: LocalTextInferenceBackend, Sendable {
    let backendKind: LocalAuxiliaryBackendKind = .appleFoundationModels
    func checkAvailability() async -> LocalBackendAvailability { .available }
    func generate(prompt _: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String {
        "网络有点不稳定，但我还在本地安静陪着你。"
    }

    func unloadWeights(reason _: String) async {}
}

final class StressPowerBackend: SleepAssertionBackend, Sendable {
    private struct State: Sendable {
        var nextID: UInt32 = 100
        var activeIDs: Set<UInt32> = []
        var source = PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 85)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func createPreventIdleSleepAssertion(name _: String) throws -> UInt32 {
        lock.withLock { st in
            st.nextID += 1
            st.activeIDs.insert(st.nextID)
            return st.nextID
        }
    }

    func releaseAssertion(id: UInt32) throws {
        lock.withLock { _ = $0.activeIDs.remove(id) }
    }

    func currentPowerSource() -> PowerSourceSnapshot { lock.withLock { $0.source } }
    func setPowerSource(_ next: PowerSourceSnapshot) { lock.withLock { $0.source = next } }
    func activeAssertionCount() -> Int { lock.withLock { $0.activeIDs.count } }
}

actor StressAppNapBackend: AppNapActivityBackend {
    private var tokens: Set<UUID> = []

    func beginPreventAppNap(reason _: String) -> UUID {
        let token = UUID()
        tokens.insert(token)
        return token
    }

    func endPreventAppNap(token: UUID) { tokens.remove(token) }
    func activeTokenCount() -> Int { tokens.count }
}

enum StressTestHelpers {
    static func waitForRunningPID(
        _ iterator: inout AsyncStream<DaemonSupervisorState>.AsyncIterator,
    ) async throws -> pid_t {
        while let state = await iterator.next() {
            if case let .running(pid) = state { return pid }
            if case let .diagnosticSafeMode(count) = state {
                throw KithDomainError(
                    code: .subprocessFailed,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Unexpected diagnosticSafeMode (count=\(count)).",
                )
            }
        }
        throw KithDomainError(
            code: .subprocessFailed,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: "Supervisor stream ended before .running.",
        )
    }

    static func waitForRestartAttempt(
        _ iterator: inout AsyncStream<DaemonSupervisorState>.AsyncIterator,
    ) async throws -> Int {
        while let state = await iterator.next() {
            if case let .restarting(attempt) = state { return attempt }
            if case let .diagnosticSafeMode(count) = state {
                throw KithDomainError(
                    code: .subprocessFailed,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Unexpected diagnosticSafeMode (count=\(count)).",
                )
            }
        }
        throw KithDomainError(
            code: .subprocessFailed,
            userFacingSummaryKey: "error.gentle.title",
            diagnosticDetail: "Supervisor stream ended before .restarting.",
        )
    }

    static func makeSandboxDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-stress-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cleanupDir(_ url: URL) {
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } catch {
            // Best-effort temp cleanup.
        }
    }
}
