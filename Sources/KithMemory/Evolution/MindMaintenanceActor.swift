// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation

/// Single-lane per-character maintenance serializer preventing concurrent background
/// mind jobs (evolution review, reflection, vector rebuild) from racing on the same store.
public actor MindMaintenanceActor {
    private var activeCharacters: Set<String> = []
    private var waiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)]] = [:]

    public init() {}

    /// Returns whether a maintenance job is currently executing for `characterID`.
    public func isBusy(characterID: String) -> Bool {
        activeCharacters.contains(characterID)
    }

    /// Runs `operation` strictly serialized per `characterID`, queueing callers FIFO with cancellation support.
    public func runSerialized<T: Sendable>(
        characterID: String,
        operation: @Sendable () async throws -> T,
    ) async throws -> T {
        try await acquireLock(for: characterID)
        defer { releaseLock(for: characterID) }
        try Task.checkCancellation()
        return try await operation()
    }

    /// Non-blocking exclusive attempt: runs `operation` immediately if idle, or returns `nil` when busy.
    public func tryRunExclusive<T: Sendable>(
        characterID: String,
        operation: @Sendable () async throws -> T,
    ) async throws -> T? {
        guard !activeCharacters.contains(characterID) else { return nil }
        activeCharacters.insert(characterID)
        defer { releaseLock(for: characterID) }
        return try await operation()
    }

    // MARK: - Queue Primitives

    private func acquireLock(for characterID: String) async throws {
        try Task.checkCancellation()
        if !activeCharacters.contains(characterID) {
            activeCharacters.insert(characterID)
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !activeCharacters.contains(characterID) {
                    activeCharacters.insert(characterID)
                    cont.resume()
                    return
                }
                waiters[characterID, default: []].append((waiterID, cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(characterID: characterID, waiterID: waiterID) }
        }
    }

    private func releaseLock(for characterID: String) {
        guard var queue = waiters[characterID], !queue.isEmpty else {
            activeCharacters.remove(characterID)
            return
        }
        let next = queue.removeFirst()
        waiters[characterID] = queue.isEmpty ? nil : queue
        next.continuation.resume()
    }

    private func cancelWaiter(characterID: String, waiterID: UUID) {
        guard var queue = waiters[characterID],
              let idx = queue.firstIndex(where: { $0.id == waiterID }) else { return }
        let removed = queue.remove(at: idx)
        waiters[characterID] = queue.isEmpty ? nil : queue
        removed.continuation.resume(throwing: CancellationError())
    }
}
