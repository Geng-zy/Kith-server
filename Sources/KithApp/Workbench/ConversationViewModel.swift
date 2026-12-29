// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation

/// Long-session conversation workbench ViewModel supporting cursor pagination, 60fps streaming coalescing,
/// monotonic `requestSeq` anti-crosstalk, draft write-locking, CJK composition guards, resume queue, and regret sync.
@Observable
@MainActor
public final class ConversationViewModel {
    public static let streamCoalesceIntervalSeconds: TimeInterval = 0.016
    public static let maxQueuedResumeDrafts = 20

    public private(set) var activeCharacterID: String?
    public private(set) var activeChannelFilter: ChannelBadgeKind?
    public private(set) var messages: [TimelineMessageItem] = []
    public private(set) var hasMore = false
    public private(set) var nextCursor: String?
    public private(set) var isLoadingInitial = false
    public private(set) var isLoadingOlder = false
    public private(set) var requestSeq: UInt64 = 0

    public var draftText = ""
    public private(set) var draftRevision: UInt64 = 0
    public private(set) var draftsByCharacter: [String: String] = [:]
    public private(set) var pendingResumeQueue: [String] = []
    public private(set) var streamFlushCount = 0
    public private(set) var lastRegretNoticeKey: String?
    public private(set) var lastErrorMessage: String?

    private let loadPage: @Sendable (TimelineCursorPageRequest) async throws -> TimelineCursorPage
    private let performRegretAction: @Sendable (String, RegretActionKind) async throws -> RegretActionReceipt
    private let clock: @Sendable () -> TimeInterval

    private var pendingStreamDeltas: [String: String] = [:]
    private var lastStreamFlushTimestamp: TimeInterval?

    public init(
        loadPage: @escaping @Sendable (TimelineCursorPageRequest) async throws -> TimelineCursorPage,
        performRegretAction: (@Sendable (String, RegretActionKind) async throws -> RegretActionReceipt)? = nil,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    ) {
        self.loadPage = loadPage
        self.performRegretAction = performRegretAction ?? Self.defaultRegretAction
        self.clock = clock
    }

    private nonisolated static func defaultRegretAction(
        messageID: String,
        action _: RegretActionKind,
    ) async throws -> RegretActionReceipt {
        RegretActionReceipt(
            messageID: messageID,
            localDirtyMemoryCleaned: true,
            tombstoneRecorded: true,
            remoteRecallSucceeded: true,
        )
    }

    // MARK: - Context Switching & Monotonic requestSeq Pagination

    /// Persists the active character's draft immediately before switching contexts.
    public func flushCurrentDraft() {
        guard let activeCharacterID else { return }
        draftsByCharacter[activeCharacterID] = draftText
    }

    /// Switches character/channel context, discarding any in-flight responses from superseded `requestSeq` tickets.
    public func switchContext(characterID: String, channelFilter: ChannelBadgeKind? = nil) async {
        flushCurrentDraft()
        activeCharacterID = characterID
        activeChannelFilter = channelFilter
        draftText = draftsByCharacter[characterID] ?? ""
        draftRevision &+= 1
        pendingStreamDeltas.removeAll()
        lastStreamFlushTimestamp = nil
        messages = []
        hasMore = false
        nextCursor = nil
        lastErrorMessage = nil

        requestSeq &+= 1
        let ticket = requestSeq
        isLoadingInitial = true
        isLoadingOlder = false

        let request = TimelineCursorPageRequest(
            characterID: characterID,
            channelFilter: channelFilter,
            beforeCursor: nil,
            limit: TimelineCursorPageRequest.defaultLimit,
        )
        do {
            let page = try await loadPage(request)
            guard ticket == requestSeq else { return }
            messages = page.items
            hasMore = page.hasMore
            nextCursor = page.nextCursor
            isLoadingInitial = false
        } catch {
            guard ticket == requestSeq else { return }
            isLoadingInitial = false
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Loads an older timeline slice using `nextCursor`, prepending deduplicated items.
    public func loadOlderPage() async {
        guard let activeCharacterID, hasMore, !isLoadingOlder, !isLoadingInitial else { return }
        let ticket = requestSeq
        isLoadingOlder = true
        let request = TimelineCursorPageRequest(
            characterID: activeCharacterID,
            channelFilter: activeChannelFilter,
            beforeCursor: nextCursor,
            limit: TimelineCursorPageRequest.defaultLimit,
        )
        do {
            let page = try await loadPage(request)
            guard ticket == requestSeq else { return }
            let existingIDs = Set(messages.map(\.id))
            let freshOlder = page.items.filter { !existingIDs.contains($0.id) }
            messages = freshOlder + messages
            hasMore = page.hasMore
            nextCursor = page.nextCursor
            isLoadingOlder = false
        } catch {
            guard ticket == requestSeq else { return }
            isLoadingOlder = false
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 60fps Streaming Token Coalescing

    /// Appends a streaming delta, coalescing updates within a 16ms frame window to sustain 60fps.
    public func appendStreamingDelta(messageID: String, delta: String) {
        guard !delta.isEmpty else { return }
        pendingStreamDeltas[messageID, default: ""] += delta
        let now = clock()
        if let lastFlush = lastStreamFlushTimestamp {
            if now - lastFlush >= Self.streamCoalesceIntervalSeconds {
                flushAllPendingDeltas(at: now)
            }
        } else {
            flushAllPendingDeltas(at: now)
        }
    }

    /// Unconditionally flushes buffered tokens for `messageID` and finalizes its status and optional cost.
    public func finishStreaming(
        messageID: String,
        finalStatus: TimelineMessageStatus = .delivered,
        costUSD: Double? = nil,
    ) {
        if let buffered = pendingStreamDeltas.removeValue(forKey: messageID), !buffered.isEmpty {
            applyDeltaText(buffered, to: messageID)
            lastStreamFlushTimestamp = clock()
            streamFlushCount += 1
        }
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[idx] = messages[idx].updating(status: finalStatus, estimatedCostUSD: costUSD)
    }

    private func flushAllPendingDeltas(at timestamp: TimeInterval) {
        guard !pendingStreamDeltas.isEmpty else { return }
        let batch = pendingStreamDeltas
        pendingStreamDeltas.removeAll()
        for (messageID, delta) in batch {
            applyDeltaText(delta, to: messageID)
        }
        lastStreamFlushTimestamp = timestamp
        streamFlushCount += 1
    }

    private func applyDeltaText(_ delta: String, to messageID: String) {
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let updatedText = messages[idx].text + delta
        messages[idx] = messages[idx].updating(text: updatedText, status: .streaming)
    }

    // MARK: - CJK Composition Guard, Draft Write Lock & Interrupted Resume Queue

    /// Blocks accidental submission while a CJK IME is composing, Shift+Return is held, or draft is blank.
    public static func shouldSubmitOnReturnKey(
        draftText: String,
        isComposing: Bool,
        hasShiftModifier: Bool,
    ) -> Bool {
        guard !isComposing, !hasShiftModifier else { return false }
        return !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Saves current draft under a monotonic write-lock revision (`⌘S`) so stale polls cannot overwrite user edits.
    @discardableResult
    public func saveDraftWithWriteLock() -> UInt64 {
        draftRevision &+= 1
        flushCurrentDraft()
        return draftRevision
    }

    /// Applies an externally polled draft only when `expectedRevision` still matches `draftRevision`.
    @discardableResult
    public func applyPolledDraftIfUnchanged(expectedRevision: UInt64, text: String) -> Bool {
        guard expectedRevision == draftRevision else { return false }
        draftText = text
        flushCurrentDraft()
        return true
    }

    public func enqueueInterruptedDraft(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if pendingResumeQueue.count >= Self.maxQueuedResumeDrafts {
            pendingResumeQueue.removeFirst()
        }
        pendingResumeQueue.append(text)
    }

    @discardableResult
    public func resumeQueuedDraft(at index: Int) -> Bool {
        guard pendingResumeQueue.indices.contains(index) else { return false }
        let restored = pendingResumeQueue.remove(at: index)
        if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftText = restored
        } else {
            draftText += "\n" + restored
        }
        _ = saveDraftWithWriteLock()
        return true
    }

    @discardableResult
    public func discardQueuedDraft(at index: Int) -> Bool {
        guard pendingResumeQueue.indices.contains(index) else { return false }
        pendingResumeQueue.remove(at: index)
        return true
    }

    // MARK: - Single-Message Regret Sync

    @discardableResult
    public func performRegret(
        messageID: String,
        action: RegretActionKind,
    ) async throws -> RegretActionReceipt {
        let ticket = requestSeq
        let receipt = try await performRegretAction(messageID, action)
        guard ticket == requestSeq else { return receipt }

        switch action {
        case .deleteAndForget:
            messages.removeAll(where: { $0.id == messageID })
            pendingStreamDeltas.removeValue(forKey: messageID)
            if receipt.remoteRecallSucceeded {
                lastRegretNoticeKey = nil
            } else {
                lastRegretNoticeKey = receipt.degradedNoticeKey ?? "regret.degraded_local_only"
            }
        case let .editAndResend(newText):
            if let idx = messages.firstIndex(where: { $0.id == messageID }) {
                messages[idx] = messages[idx].updating(text: newText, status: .sending, wasEdited: true)
            }
        case .regenerate:
            if let idx = messages.firstIndex(where: { $0.id == messageID }) {
                messages[idx] = messages[idx].updating(status: .streaming)
            }
        }
        return receipt
    }
}
