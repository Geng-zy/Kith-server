// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import os
import Testing

@Suite("Phase 7 Step 37a — Deterministic MediaRouter, Privacy Boundary, 3-Tier Budget & Serial Queue")
struct MediaRouterTests {
    // MARK: - 1. Three-Tier Cache Limit (4/8/16 GB), 32px Alignment, Ref-Edit Degrade & Blind-Vision Note

    @Test
    func `MediaRoutingEngine enforces 3-tier mflux cache limits, 32px alignment, non-edit ref degradation, and blind-vision note`() {
        let tierCases: [(HardwareMemoryTier, Int)] = [
            (.compact16GB, 4),
            (.balanced24To36GB, 8),
            (.abundant48GBPlus, 16),
        ]

        for (tier, expectedGB) in tierCases {
            #expect(MediaRoutingEngine.mfluxCacheLimitGB(for: tier) == expectedGB)

            let config = MediaRoutingPolicyConfig(
                defaultLocalModel: .flux2Klein4B,
                isLocalMfluxInstalled: true,
                isCloudConfigured: true,
                hardwareMemoryTier: tier,
            )
            let request = ImageGenerationRequest(
                requestID: "req-\(tier.rawValue)",
                characterID: "char-kith",
                prompt: "warm sunlit café window with steaming latte art",
                width: 500,
                height: 100,
                referenceImagePath: "cache/ref.png",
                hasVisionReviewCapability: false,
            )

            let outcome = MediaRoutingEngine.decideRoute(request: request, config: config)
            guard case let .routed(decision) = outcome else {
                Issue.record("Expected local_mflux route for tier \(tier).")
                return
            }

            #expect(decision.selectedTrack == .localMflux)
            #expect(decision.localModelPreset == .flux2Klein4B)
            #expect(decision.localMfluxCacheLimitGB == expectedGB)
            #expect(decision.alignedWidth == 512)
            #expect(decision.alignedHeight == 256)
            #expect(decision.requiresLowRAMFlag == true)
            #expect(decision.shouldDegradeReferenceImageToTextOnly == true)
            #expect(decision.blindVisionHallucinationGuardNote != nil)
            #expect(decision.fallbackReason == nil)
        }

        // Qwen-Image 2.1 supports reference-image editing and keeps vision note nil when vision review is enabled.
        let editConfig = MediaRoutingPolicyConfig(
            defaultLocalModel: .qwenImage21,
            isLocalMfluxInstalled: true,
            hardwareMemoryTier: .balanced24To36GB,
        )
        let editRequest = ImageGenerationRequest(
            requestID: "req-edit",
            characterID: "char-kith",
            prompt: "restyle portrait into watercolor",
            width: 3000,
            height: 495,
            referenceImagePath: "cache/ref.png",
            hasVisionReviewCapability: true,
        )
        if case let .routed(editDecision) = MediaRoutingEngine.decideRoute(request: editRequest, config: editConfig) {
            #expect(editDecision.alignedWidth == 2048)
            #expect(editDecision.alignedHeight == 480)
            #expect(editDecision.shouldDegradeReferenceImageToTextOnly == false)
            #expect(editDecision.blindVisionHallucinationGuardNote == nil)
        } else {
            Issue.record("Expected routed decision for Qwen-Image 2.1 edit preset.")
        }
    }

    // MARK: - 2. External SSD Offline Fallback vs Hard Privacy Block

    @Test
    func `External SSD offline degrades normal prompts to cloud while hard-blocking private prompts from leaving device`() {
        let offlineSSDConfig = MediaRoutingPolicyConfig(
            trackPriority: [.localMflux, .cloudAPI, .googleColab],
            isLocalMfluxInstalled: true,
            isCloudConfigured: true,
            isColabConfigured: true,
            externalStorageOffline: true,
            hardwareMemoryTier: .compact16GB,
        )

        // Normal prompt smoothly falls back to cloudAPI with non-empty fallbackReason.
        let normalReq = ImageGenerationRequest(
            requestID: "req-normal",
            characterID: "char-kith",
            prompt: "autumn maple forest path in golden hour",
        )
        if case let .routed(decision) = MediaRoutingEngine.decideRoute(request: normalReq, config: offlineSSDConfig) {
            #expect(decision.selectedTrack == .cloudAPI)
            #expect(decision.localMfluxCacheLimitGB == nil)
            #expect(decision.fallbackReason?.contains("external_storage_offline") == true)
        } else {
            Issue.record("Expected fallback to cloudAPI when external storage is offline for non-private prompt.")
        }

        // Explicitly flagged private context MUST be hard-blocked instead of leaking to cloud/Colab.
        let flaggedPrivateReq = ImageGenerationRequest(
            requestID: "req-private-flag",
            characterID: "char-kith",
            prompt: "cozy bedroom desk",
            containsProtectedPrivateContext: true,
        )
        if case let .blocked(reason, _) = MediaRoutingEngine.decideRoute(
            request: flaggedPrivateReq,
            config: offlineSSDConfig,
        ) {
            #expect(reason == .privacyProtectedFromCloud)
        } else {
            Issue.record("Expected privacyProtectedFromCloud block for containsProtectedPrivateContext == true.")
        }

        // Runtime-assembled synthetic secret & email must also trigger privacy block without leaking.
        let syntheticSecret = ["sk", "proj", "SyntheticMediaRouteCheck998877"].joined(separator: "-")
        let secretPromptReq = ImageGenerationRequest(
            requestID: "req-secret-text",
            characterID: "char-kith",
            prompt: "poster showing " + syntheticSecret,
        )
        let emailPromptReq = ImageGenerationRequest(
            requestID: "req-email",
            characterID: "char-kith",
            prompt: "name badge for user@example.org",
        )
        for req in [secretPromptReq, emailPromptReq] {
            if case let .blocked(reason, _) = MediaRoutingEngine.decideRoute(request: req, config: offlineSSDConfig) {
                #expect(reason == .privacyProtectedFromCloud)
            } else {
                Issue.record("Expected privacyProtectedFromCloud block for sensitive prompt \(req.requestID).")
            }
        }
    }

    // MARK: - 3. Multi-Speaker Group Chat L2 Interception

    @Test
    func `MediaRoutingEngine blocks multi-speaker group batches while allowing 1v1 and single-speaker chats`() {
        let config = MediaRoutingPolicyConfig(
            isLocalMfluxInstalled: true,
            isCloudConfigured: true,
            hardwareMemoryTier: .balanced24To36GB,
        )

        let multiSpeakerGroup = ImageGenerationRequest(
            requestID: "req-grp-multi",
            characterID: "char-kith",
            prompt: "cute cat wearing headphones",
            isGroupChat: true,
            groupUniqueSpeakerCount: 2,
        )
        if case let .blocked(reason, _) = MediaRoutingEngine.decideRoute(request: multiSpeakerGroup, config: config) {
            #expect(reason == .groupMultiSpeakerRequiresL2Blocked)
        } else {
            Issue.record("Expected groupMultiSpeakerRequiresL2Blocked for multi-speaker group request.")
        }

        let singleSpeakerDM = ImageGenerationRequest(
            requestID: "req-dm",
            characterID: "char-kith",
            prompt: "cute cat wearing headphones",
            isGroupChat: false,
            groupUniqueSpeakerCount: 2,
        )
        if case let .routed(decision) = MediaRoutingEngine.decideRoute(request: singleSpeakerDM, config: config) {
            #expect(decision.selectedTrack == .localMflux)
        } else {
            Issue.record("Expected non-group request to route normally.")
        }
    }

    // MARK: - 4. SerialLocalMediaQueue Cap-4, FIFO Order & Mid-Queue Cancellation (Zero Polling)

    @Test
    func `SerialLocalMediaQueue enforces cap 4 rateLimited rejection, mid-queue cancellation, and strict FIFO concurrency 1`(
    ) async throws {
        struct DepthTracker: Sendable {
            var currentDepth = 0
            var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
        }
        let depthBox = OSAllocatedUnfairLock(initialState: DepthTracker())

        let queue = SerialLocalMediaQueue(maxCapacity: 4) { newDepth in
            let toResume: [CheckedContinuation<Void, Never>] = depthBox.withLock { state in
                state.currentDepth = newDepth
                var matched: [CheckedContinuation<Void, Never>] = []
                state.waiters.removeAll { target, cont in
                    if newDepth == target {
                        matched.append(cont)
                        return true
                    }
                    return false
                }
                return matched
            }
            for cont in toResume { cont.resume() }
        }

        func waitForDepth(_ target: Int) async {
            await withCheckedContinuation { continuation in
                let satisfied: Bool = depthBox.withLock { state in
                    if state.currentDepth == target { return true }
                    state.waiters.append((target, continuation))
                    return false
                }
                if satisfied { continuation.resume() }
            }
        }

        struct ExecStats: Sendable {
            var active = 0
            var peak = 0
            var order: [Int] = []
            var task1Started = false
            var task1StartedCont: CheckedContinuation<Void, Never>?
            var task1ReleaseCont: CheckedContinuation<Void, Never>?
            var task1Released = false
        }
        let statsBox = OSAllocatedUnfairLock(initialState: ExecStats())

        let task1 = Task {
            try await queue.enqueue {
                let startCont = statsBox.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.active += 1
                    state.peak = max(state.peak, state.active)
                    state.order.append(1)
                    state.task1Started = true
                    let cont = state.task1StartedCont
                    state.task1StartedCont = nil
                    return cont
                }
                startCont?.resume()

                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let alreadyReleased = statsBox.withLock { state -> Bool in
                        if state.task1Released { return true }
                        state.task1ReleaseCont = cont
                        return false
                    }
                    if alreadyReleased { cont.resume() }
                }

                statsBox.withLock { $0.active -= 1 }
                return 1
            }
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyStarted = statsBox.withLock { state -> Bool in
                if state.task1Started { return true }
                state.task1StartedCont = cont
                return false
            }
            if alreadyStarted { cont.resume() }
        }

        func spawnQueuedTask(_ id: Int) -> Task<Int, Error> {
            Task {
                try await queue.enqueue {
                    statsBox.withLock { state in
                        state.active += 1
                        state.peak = max(state.peak, state.active)
                        state.order.append(id)
                        state.active -= 1
                    }
                    return id
                }
            }
        }

        let task2 = spawnQueuedTask(2)
        await waitForDepth(2)
        let task3 = spawnQueuedTask(3)
        await waitForDepth(3)
        let task4 = spawnQueuedTask(4)
        await waitForDepth(4)

        // Task #5 must be immediately rejected with .rateLimited once 4 slots are occupied.
        do {
            _ = try await queue.enqueue { 5 }
            Issue.record("Expected 5th task to be rejected with .rateLimited.")
        } catch let error as KithDomainError {
            #expect(error.code == .rateLimited)
            #expect(error.isRetryable == true)
        }

        // Cancel queued Task #3 before releasing Task #1; it must evict cleanly and throw CancellationError.
        task3.cancel()
        var task3Cancelled = false
        do {
            _ = try await task3.value
            Issue.record("Expected cancelled queued task #3 to throw CancellationError.")
        } catch is CancellationError {
            task3Cancelled = true
        }
        #expect(task3Cancelled == true)
        await waitForDepth(3)

        // Release Task #1 and verify strict FIFO execution [1, 2, 4] with peak concurrency == 1.
        let releaseCont = statsBox.withLock { state -> CheckedContinuation<Void, Never>? in
            state.task1Released = true
            let cont = state.task1ReleaseCont
            state.task1ReleaseCont = nil
            return cont
        }
        releaseCont?.resume()

        let r1 = try await task1.value
        let r2 = try await task2.value
        let r4 = try await task4.value
        let results: [Int] = [r1, r2, r4]
        #expect(results == [1, 2, 4])

        let finalStats = statsBox.withLock { ($0.order, $0.peak) }
        #expect(finalStats.0 == [1, 2, 4])
        #expect(finalStats.1 == 1)
        #expect(await queue.currentInFlightCount() == 0)
    }
}
