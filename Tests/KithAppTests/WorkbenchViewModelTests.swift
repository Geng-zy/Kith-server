// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
@testable import KithApp
import KithContracts
import os
import Testing

private actor SlowPageGate {
    private var entered = false
    private var released = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func suspendUntilReleased() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        guard !released else { return }
        await withCheckedContinuation { cont in
            if released { cont.resume() } else { releaseWaiter = cont }
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { cont in
            if entered { cont.resume() } else { enteredWaiter = cont }
        }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private final class VirtualClock: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: TimeInterval(0))
    func now() -> TimeInterval { lock.withLock { $0 } }
    func set(_ value: TimeInterval) { lock.withLock { $0 = value } }
}

@Suite("Phase 6 Step 32a — Workbench Sidebar & Conversation ViewModel Tests")
struct WorkbenchViewModelTests {
    private func sampleMessage(
        id: String,
        characterID: String,
        text: String,
        status: TimelineMessageStatus = .delivered,
    ) -> TimelineMessageItem {
        TimelineMessageItem(
            id: id,
            characterID: characterID,
            channelKind: .desktop,
            channelEntityID: "desktop:dm:\(characterID)",
            isFromOwner: false,
            text: text,
            timestamp: Date(timeIntervalSince1970: 1_767_000_000),
            status: status,
        )
    }

    @Test
    @MainActor
    func `Monotonic requestSeq drops stale out-of-order character page responses cleanly`() async {
        let gateA = SlowPageGate()
        let msgA = sampleMessage(id: "m-a1", characterID: "char-a", text: "From Character A")
        let msgB = sampleMessage(id: "m-b1", characterID: "char-b", text: "From Character B")

        let vm = ConversationViewModel(
            loadPage: { req in
                if req.characterID == "char-a" {
                    await gateA.suspendUntilReleased()
                    return TimelineCursorPage(items: [msgA], hasMore: false, nextCursor: nil)
                }
                return TimelineCursorPage(items: [msgB], hasMore: false, nextCursor: nil)
            },
        )

        let taskA = Task { @MainActor in
            await vm.switchContext(characterID: "char-a")
        }
        await gateA.waitUntilEntered()

        // User switches to Character B before Character A returns
        await vm.switchContext(characterID: "char-b")
        #expect(vm.activeCharacterID == "char-b")
        #expect(vm.messages == [msgB])

        // Now release slow Character A response — it must be silently discarded
        await gateA.release()
        await taskA.value

        #expect(vm.activeCharacterID == "char-b")
        #expect(vm.messages == [msgB])
        #expect(!vm.isLoadingInitial)
    }

    @Test
    @MainActor
    func `Sidebar exposes only configured channels, flushes drafts on switch, and clears growth dot`() async {
        let charA = CharacterSidebarItem(
            id: "char-a",
            displayName: "Aria",
            configuredChannels: [.desktop, .telegram, .desktop],
            hasUnreadGrowthDot: true,
        )
        let charB = CharacterSidebarItem(
            id: "char-b",
            displayName: "Sora",
            configuredChannels: [.desktop],
            hasUnreadGrowthDot: false,
        )
        let sidebar = CharacterSidebarViewModel(characters: [charA, charB], selectedCharacterID: "char-a")

        // Configured channels exclude unconfigured .oneBot and deduplicate .desktop
        #expect(sidebar.availableChannelFilters == [.desktop, .telegram])
        sidebar.selectChannelFilter(.oneBot)
        #expect(sidebar.selectedChannelFilter == nil)
        sidebar.selectChannelFilter(.telegram)
        #expect(sidebar.selectedChannelFilter == .telegram)

        let conversation = ConversationViewModel(loadPage: { _ in .empty })
        await conversation.switchContext(characterID: "char-a")
        conversation.draftText = "Draft for Aria"

        // Switching to char-b flushes char-a draft and resets unsupported .telegram filter
        var flushedIDs: [String] = []
        sidebar.selectCharacter("char-b") { departedID in
            flushedIDs.append(departedID)
            conversation.flushCurrentDraft()
        }
        await conversation.switchContext(characterID: "char-b")
        #expect(flushedIDs == ["char-a"])
        #expect(sidebar.selectedChannelFilter == nil)
        #expect(conversation.draftText.isEmpty)

        // Switching back to char-a restores saved draft
        await conversation.switchContext(characterID: "char-a")
        #expect(conversation.draftText == "Draft for Aria")

        // Growth dot clears cleanly
        #expect(sidebar.characters[0].hasUnreadGrowthDot)
        sidebar.markGrowthDotRead(for: "char-a")
        #expect(!sidebar.characters[0].hasUnreadGrowthDot)
    }

    @Test
    @MainActor
    func `CJK composition blocks Return, Cmd+S write-lock blocks stale poll overwrite, and resume queue restores`(
    ) async {
        #expect(!ConversationViewModel.shouldSubmitOnReturnKey(
            draftText: "你好",
            isComposing: true,
            hasShiftModifier: false,
        ))
        #expect(!ConversationViewModel.shouldSubmitOnReturnKey(
            draftText: "你好",
            isComposing: false,
            hasShiftModifier: true,
        ))
        #expect(!ConversationViewModel.shouldSubmitOnReturnKey(
            draftText: "   \n ",
            isComposing: false,
            hasShiftModifier: false,
        ))
        #expect(ConversationViewModel.shouldSubmitOnReturnKey(
            draftText: "你好",
            isComposing: false,
            hasShiftModifier: false,
        ))

        let vm = ConversationViewModel(loadPage: { _ in .empty })
        await vm.switchContext(characterID: "char-a")
        let revBeforeSave = vm.draftRevision

        vm.draftText = "User edited text"
        let savedRev = vm.saveDraftWithWriteLock()
        #expect(savedRev > revBeforeSave)

        // Stale poll carrying old revision must not overwrite user draft
        #expect(!vm.applyPolledDraftIfUnchanged(expectedRevision: revBeforeSave, text: "Stale poll text"))
        #expect(vm.draftText == "User edited text")

        // Matching revision updates cleanly
        #expect(vm.applyPolledDraftIfUnchanged(expectedRevision: savedRev, text: "Synced text"))
        #expect(vm.draftText == "Synced text")

        // Interrupted resume queue
        vm.draftText = ""
        vm.enqueueInterruptedDraft("First interrupted thought")
        vm.enqueueInterruptedDraft("Second thought")
        #expect(vm.pendingResumeQueue.count == 2)
        #expect(vm.discardQueuedDraft(at: 1))
        #expect(vm.resumeQueuedDraft(at: 0))
        #expect(vm.draftText == "First interrupted thought")
        #expect(vm.pendingResumeQueue.isEmpty)
    }

    @Test
    @MainActor
    func `60fps 16ms virtual clock coalesces rapid streaming deltas and flushes completely on finish`() async {
        let clock = VirtualClock()
        let seedMsg = sampleMessage(id: "stream-1", characterID: "char-a", text: "", status: .streaming)
        let vm = ConversationViewModel(
            loadPage: { _ in TimelineCursorPage(items: [seedMsg], hasMore: false, nextCursor: nil) },
            clock: { clock.now() },
        )
        await vm.switchContext(characterID: "char-a")

        clock.set(0.000)
        vm.appendStreamingDelta(messageID: "stream-1", delta: "Hello")
        #expect(vm.streamFlushCount == 1)

        // Sub-16ms deltas coalesce without triggering extra UI mutations
        clock.set(0.004)
        vm.appendStreamingDelta(messageID: "stream-1", delta: ", ")
        clock.set(0.009)
        vm.appendStreamingDelta(messageID: "stream-1", delta: "Kith")
        #expect(vm.streamFlushCount == 1)
        #expect(vm.messages.first?.text == "Hello")

        // Crossing 16ms flushes coalesced batch together
        clock.set(0.020)
        vm.appendStreamingDelta(messageID: "stream-1", delta: "!")
        #expect(vm.streamFlushCount == 2)
        #expect(vm.messages.first?.text == "Hello, Kith!")

        // Final trailing delta flushed unconditionally on finishStreaming
        clock.set(0.025)
        vm.appendStreamingDelta(messageID: "stream-1", delta: " Done.")
        vm.finishStreaming(messageID: "stream-1", finalStatus: .delivered, costUSD: 0.0004)
        #expect(vm.messages.first?.text == "Hello, Kith! Done.")
        #expect(vm.messages.first?.status == .delivered)
        #expect(vm.messages.first?.estimatedCostUSD == 0.0004)
        #expect(vm.streamFlushCount < 5)
    }

    @Test
    @MainActor
    func `Regret deleteAndForget removes local message with remote degradation notice and MicroCostFormatter keeps 4 decimals`(
    ) async throws {
        let target = sampleMessage(id: "msg-regret", characterID: "char-a", text: "Oops")
        let vm = ConversationViewModel(
            loadPage: { _ in TimelineCursorPage(items: [target], hasMore: false, nextCursor: nil) },
            performRegretAction: { id, _ in
                RegretActionReceipt(
                    messageID: id,
                    localDirtyMemoryCleaned: true,
                    tombstoneRecorded: true,
                    remoteRecallSucceeded: false,
                    degradedNoticeKey: "regret.remote_48h_expired",
                )
            },
        )
        await vm.switchContext(characterID: "char-a")
        #expect(vm.messages.count == 1)

        let receipt = try await vm.performRegret(messageID: "msg-regret", action: .deleteAndForget)
        #expect(receipt.localDirtyMemoryCleaned)
        #expect(receipt.tombstoneRecorded)
        #expect(!receipt.remoteRecallSucceeded)
        #expect(vm.messages.isEmpty)
        #expect(vm.lastRegretNoticeKey == "regret.remote_48h_expired")

        #expect(MicroCostFormatter.formatUSD(0.0004) == "$0.0004")
        #expect(MicroCostFormatter.formatUSD(0.0012) == "$0.0012")
        #expect(MicroCostFormatter.formatUSD(0.15) == "$0.15")
        #expect(MicroCostFormatter.formatUSD(0.0) == "$0.00")
        #expect(MicroCostFormatter.formatUSD(-1.0) == "$0.00")
        #expect(MicroCostFormatter.formatUSD(.nan) == "$0.00")
    }
}
