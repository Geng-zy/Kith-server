// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithAI
import KithContracts
import KithCore
import Testing

private actor StubLocalBackend: LocalTextInferenceBackend {
    nonisolated let backendKind: LocalAuxiliaryBackendKind
    private var availability: LocalBackendAvailability
    private var outcome: Result<String, Error>
    private(set) var generateCallCount: Int = 0
    private(set) var unloadReasons: [String] = []

    init(
        kind: LocalAuxiliaryBackendKind,
        availability: LocalBackendAvailability,
        outcome: Result<String, Error>,
    ) {
        backendKind = kind
        self.availability = availability
        self.outcome = outcome
    }

    func checkAvailability() async -> LocalBackendAvailability {
        availability
    }

    func generate(prompt: String, systemPrompt _: String?, maxTokens _: Int) async throws -> String {
        generateCallCount += 1
        return try outcome.get() + ":\(prompt)"
    }

    func unloadWeights(reason: String) async {
        unloadReasons.append(reason)
    }
}

private actor RecordedRemoteCalls {
    private(set) var calls: [(providerID: String, modelID: String, prompt: String)] = []

    func record(providerID: String, modelID: String, prompt: String) -> String {
        calls.append((providerID: providerID, modelID: modelID, prompt: prompt))
        return "remote:\(providerID)/\(modelID):\(prompt)"
    }
}

private struct FixedMemoryProbe: HardwareMemoryProbe {
    let bytes: UInt64
    func sample() -> HardwareMemoryProbeResult { HardwareMemoryProbeResult(physicalMemoryBytes: bytes) }
}

@Suite("DualLocalAuxiliaryBrain, AuxiliaryModelRouting & RuntimeConfigStore Hot-Reload Suite")
struct LocalBrainAndHotConfigTests {
    // MARK: - 1. DualLocalAuxiliaryBrain Priority, Seamless Fallback & Memory Pressure Eviction

    @Test
    func `DualLocalAuxiliaryBrain prefers Apple FoundationModels, falls back to MLX on error, and unloads on pressure`(
    ) async throws {
        // Case A: Primary available -> returns Apple FoundationModels with didFallback == false.
        let primaryOK = StubLocalBackend(
            kind: .appleFoundationModels, availability: .available, outcome: .success("apple-ok"),
        )
        let mlxUnused = StubLocalBackend(
            kind: .mlxSwiftLM, availability: .available, outcome: .success("mlx-ok"),
        )
        let brainPrimary = DualLocalAuxiliaryBrain(primaryBackend: primaryOK, fallbackBackend: mlxUnused)
        let primaryRes = try await brainPrimary.generate(prompt: "summarize", maxTokens: 128)
        #expect(primaryRes.backendUsed == .appleFoundationModels)
        #expect(primaryRes.didFallback == false && primaryRes.fallbackReason == nil)
        #expect(primaryRes.text == "apple-ok:summarize")
        #expect(await mlxUnused.generateCallCount == 0)

        // Case B: Primary throws context-exceeded error -> seamlessly falls back to MLX.
        let contextErr = KithDomainError(
            code: .providerUnavailable, userFacingSummaryKey: "ai.error.context_overflow",
            diagnosticDetail: "FoundationModels context window exceeded.",
        )
        let primaryFails = StubLocalBackend(
            kind: .appleFoundationModels, availability: .available, outcome: .failure(contextErr),
        )
        let mlxFallback = StubLocalBackend(
            kind: .mlxSwiftLM, availability: .available, outcome: .success("mlx-rescue"),
        )
        let governor = HardwareMemoryGovernor(probe: FixedMemoryProbe(bytes: 16 * 1024 * 1024 * 1024))
        let brainFallback = DualLocalAuxiliaryBrain(
            primaryBackend: primaryFails, fallbackBackend: mlxFallback, memoryGovernor: governor,
        )
        await brainFallback.attachMemoryReclaim(to: governor)

        let fbRes = try await brainFallback.generate(prompt: "extract-memory", maxTokens: 256)
        #expect(fbRes.backendUsed == .mlxSwiftLM)
        #expect(fbRes.didFallback == true)
        #expect(fbRes.fallbackReason?.contains("primary_failed:") == true)
        #expect(fbRes.text == "mlx-rescue:extract-memory")

        // Case C: Primary unavailable -> directly routes to MLX with unavailable reason.
        let primaryUnavailable = StubLocalBackend(
            kind: .appleFoundationModels, availability: .unavailable(reason: "apple_intelligence_disabled"),
            outcome: .success("unused"),
        )
        let brainUnavailable = DualLocalAuxiliaryBrain(primaryBackend: primaryUnavailable, fallbackBackend: mlxFallback)
        let unavailRes = try await brainUnavailable.generate(prompt: "compress", maxTokens: 128)
        #expect(unavailRes.backendUsed == .mlxSwiftLM && unavailRes.didFallback == true)
        #expect(unavailRes.fallbackReason == "primary_unavailable:apple_intelligence_disabled")

        // Memory pressure warning on real HardwareMemoryGovernor immediately broadcasts unloadWeights.
        let report = await governor.handlePressureEvent(.warning)
        #expect(report?.succeededHandlerIDs.contains("kith.ai.dual_local_auxiliary_brain") == true)
        let mlxUnloads = await mlxFallback.unloadReasons
        let primaryUnloads = await primaryFails.unloadReasons
        #expect(mlxUnloads == ["memory_pressure_warning"])
        #expect(primaryUnloads == ["memory_pressure_warning"])
    }

    // MARK: - 2. AuxiliaryModelRouting Default Zero-Cost & Per-Slot Override

    @Test
    func `AuxiliaryModelRouting defaults all four slots to local zero-cost and isolates single-slot cloud override`(
    ) async throws {
        let localPrimary = StubLocalBackend(
            kind: .appleFoundationModels, availability: .available, outcome: .success("local-zero"),
        )
        let localFallback = StubLocalBackend(
            kind: .mlxSwiftLM, availability: .available, outcome: .success("mlx-zero"),
        )
        let brain = DualLocalAuxiliaryBrain(primaryBackend: localPrimary, fallbackBackend: localFallback)
        let remoteRecorder = RecordedRemoteCalls()
        let dispatcher = AuxiliaryTaskDispatcher(localBrain: brain) { providerID, modelID, prompt, _, _ in
            await remoteRecorder.record(providerID: providerID, modelID: modelID, prompt: prompt)
        }

        // Default allLocalZeroCost: every slot runs locally with zero remote invocations.
        for slot in AuxiliaryTaskSlot.allCases {
            let res = try await dispatcher.dispatch(
                slot: slot, routing: .allLocalZeroCost, prompt: slot.rawValue,
            )
            #expect(res.targetUsed == .localZeroCost)
            #expect(res.localResult?.backendUsed == .appleFoundationModels)
        }
        #expect(await remoteRecorder.calls.isEmpty)

        // Override ONLY .personaEvolution -> other 3 slots stay 100% local zero-cost.
        let customRouting = AuxiliaryModelRouting.allLocalZeroCost.withOverride(
            .cloudOrCustom(providerID: "deepseek", modelID: "deepseek-reasoner"),
            for: .personaEvolution,
        )
        for slot in AuxiliaryTaskSlot.allCases {
            let res = try await dispatcher.dispatch(slot: slot, routing: customRouting, prompt: "task-\(slot.rawValue)")
            if slot == .personaEvolution {
                #expect(res.targetUsed == .cloudOrCustom(providerID: "deepseek", modelID: "deepseek-reasoner"))
                #expect(res.localResult == nil)
                #expect(res.text == "remote:deepseek/deepseek-reasoner:task-personaEvolution")
            } else {
                #expect(res.targetUsed == .localZeroCost)
                #expect(res.localResult?.backendUsed == .appleFoundationModels)
            }
        }
        let recorded = await remoteRecorder.calls
        #expect(recorded.count == 1 && recorded[0].providerID == "deepseek" && recorded[0]
            .modelID == "deepseek-reasoner")
    }

    // MARK: - 3. RuntimeConfigStore Zero-Restart Hot Reload & Owner Authorization Revision

    @Test
    func `RuntimeConfigStore broadcasts hot updates, canonicalizes tool names for cache stability, and bumps owner revision`(
    ) async throws {
        let initial = RuntimeConfigSnapshot(
            staticPrefix: StaticPromptPrefix(corePersonaPrompt: "初始人设", systemInvariants: "零泄密"),
            injectDynamicPersonaLayer: true,
            allowedToolNames: ["set_reminder"],
            auxiliaryRouting: .allLocalZeroCost,
            budgetConfig: BudgetGuardConfig(dailyMainLimitUSD: 1.0, dailyEvolutionReserveUSD: 0.2),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        )
        let store = RuntimeConfigStore(initialSnapshot: initial)
        let initialHash = initial.staticPrefixHash

        let stream = await store.updates()
        var iterator = stream.makeAsyncIterator()

        // Normal hot update: unsorted duplicate tools + updated persona -> revision 1 -> 2, ownerAuthRev stays 1.
        let updatedPrefix = StaticPromptPrefix(corePersonaPrompt: "热更新后的细腻人设", systemInvariants: "零泄密")
        let snap2 = await store.applyUpdate(
            staticPrefix: updatedPrefix,
            allowedToolNames: ["set_reminder", "close_reminder", "set_reminder"],
            bumpOwnerAuthorization: false,
            now: Date(timeIntervalSince1970: 1_700_000_060),
        )
        let streamed2 = try #require(await iterator.next())
        #expect(streamed2 == snap2)
        #expect(snap2.revision == 2)
        #expect(snap2.ownerAuthorizationRevision == 1)
        #expect(snap2.sortedAllowedToolNames == ["close_reminder", "set_reminder"])
        #expect(snap2.staticPrefixHash != initialHash)

        // Permuted tool order produces byte-identical staticPrefixHash (Prompt Cache preserved).
        let reordered = RuntimeConfigSnapshot(
            staticPrefix: updatedPrefix,
            allowedToolNames: ["close_reminder", "set_reminder", "close_reminder"],
            budgetConfig: initial.budgetConfig,
        )
        #expect(reordered.staticPrefixHash == snap2.staticPrefixHash)

        // Owner authorization change -> revision 2 -> 3 AND ownerAuthorizationRevision 1 -> 2.
        let snap3 = await store.applyUpdate(
            bumpOwnerAuthorization: true,
            now: Date(timeIntervalSince1970: 1_700_000_120),
        )
        let streamed3 = try #require(await iterator.next())
        #expect(streamed3 == snap3)
        #expect(snap3.revision == 3)
        #expect(snap3.ownerAuthorizationRevision == 2)
        #expect(await store.current() == snap3)
    }
}
