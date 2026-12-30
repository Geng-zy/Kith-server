// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CryptoKit
import Foundation
import KithAI
import KithChannels
import KithContracts
import KithCore
@testable import KithDaemon
import KithMemory
import os
import Testing

@Suite("Phase 8 Step 40b — Full 7-Layer Offline End-to-End Integration Suite")
struct EndToEndIntegrationTests {
    @Test
    func `Full 7-layer closure: UDS hot-config, SQLite-vec regret, firewall channel delivery, voice prefetch, 16GB mutex, and zero-leak zip`(
    ) async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let rootDir = URL(fileURLWithPath: "/tmp/kith-e2e-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { E2EHelpers.cleanupDirectory(rootDir) }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let charID = "char-e2e-kith"
        let channelID = try ChannelEntityID.parse("telegram:dm:owner-e2e")
        let fixedNow = Date(timeIntervalSince1970: 1_767_500_000)
        let syntheticAPIKey = ["sk", "proj", "E2EProbeKey112233445566"].joined(separator: "-")

        // Closure 1: Real LocalUDSServer/Client + three-state hot config + endpoint-change key wipe.
        let secretStore = EncryptedFileSecretStore(
            fileURL: paths.secretsFile,
            keySource: .symmetricKey(SymmetricKey(size: .bits256)),
        )
        let secretManager = EndpointBoundSecretManager(store: secretStore)
        let activeEndpointLock = OSAllocatedUnfairLock<EndpointDescriptor?>(initialState: nil)
        let compactGovernor = HardwareMemoryGovernor(probe: E2EFixedMemoryProbe(gigabytes: 16))
        let consentLedger = try MultimodalConsentLedger(paths: paths)
        let eventOrderLock = OSAllocatedUnfairLock<[String]>(initialState: [])
        let multimodalBridge = DaemonPhase7MultimodalBridge(
            memoryGovernor: compactGovernor,
            consentLedger: consentLedger,
            reclaimAllLocalMLXModels: {
                eventOrderLock.withLock { $0.append("reclaim_mlx") }
                return 2
            },
            clock: { fixedNow },
        )

        let daemonConfig = KithDaemonConfiguration(
            paths: paths,
            socketURL: rootDir.appendingPathComponent("e2e.sock"),
            pidFileURL: rootDir.appendingPathComponent("e2e.pid"),
            enableUnattendedKeepalive: false,
        )
        let runtime = KithDaemonRuntime(
            configuration: daemonConfig,
            memoryProbe: E2EFixedMemoryProbe(gigabytes: 16),
            sleepBackend: E2ENoopSleepBackend(),
            emitToOSLog: false,
            activeLeasesProvider: { await multimodalBridge.mergedActiveLeaseSummary() },
            onRuntimeConfigApplied: { patch, _ in
                if let credPatch = patch.providerCredentialPatch, let endpointURL = credPatch.endpointURL {
                    let prev = activeEndpointLock.withLock { $0 }
                    let next = EndpointDescriptor(provider: credPatch.providerID, baseURL: endpointURL)
                    _ = try await secretManager.applyPatch(
                        secretKey: "provider.\(credPatch.providerID).api_key",
                        previous: prev,
                        next: next,
                        patch: credPatch.secretPatch.secretPatchValue,
                    )
                    activeEndpointLock.withLock { $0 = next }
                }
            },
        )
        try await runtime.start()
        let client = LocalUDSClient(socketURL: daemonConfig.socketURL)
        try client.connect()

        try await verifyClosure1HotConfig(
            client: client,
            secretStore: secretStore,
            secretManager: secretManager,
            syntheticAPIKey: syntheticAPIKey,
        )

        // Closure 2: Real GRDB WAL + static sqlite-vec ingest -> hybrid recall -> regret cascade & tombstone.
        let store = try await CharacterDatabaseStore.open(characterID: charID, paths: paths)
        try await E2EHelpers.verifyMemoryRecallAndRegretCascade(
            store: store,
            charID: charID,
            channelID: channelID,
            fixedNow: fixedNow,
        )

        // Closure 3: Phase3BrainBridge 6-step OutboundLeakFirewall + Phase4ChannelBridge delivery.
        try await verifyClosure3FirewallAndChannel(
            store: store,
            compactGovernor: compactGovernor,
            charID: charID,
            channelID: channelID,
            syntheticAPIKey: syntheticAPIKey,
            fixedNow: fixedNow,
        )

        // Closure 4: Phase5VoiceBridge zero-network prefetch + Phase7MultimodalBridge 16GB mutex & live UDS leases.
        let liveLeases = try await verifyClosure4VoiceAndMultimodal(
            paths: paths,
            store: store,
            charID: charID,
            fixedNow: fixedNow,
            client: client,
            multimodalBridge: multimodalBridge,
            eventOrderLock: eventOrderLock,
        )

        // Closure 5: Real /usr/bin/ditto diagnostic zip + real /usr/bin/unzip zero-leakage scan + clean UDS stop.
        try await E2EHelpers.exportAndVerifyZeroLeakageZip(
            paths: paths,
            rootDir: rootDir,
            syntheticAPIKey: syntheticAPIKey,
            liveLeases: liveLeases,
            fixedNow: fixedNow,
        )

        try store.close()
        await client.disconnect()
        await runtime.stop(reason: "e2e_complete")
        #expect(!FileManager.default.fileExists(atPath: daemonConfig.socketURL.path))
    }

    private func verifyClosure1HotConfig(
        client: LocalUDSClient,
        secretStore: EncryptedFileSecretStore,
        secretManager: EndpointBoundSecretManager,
        syntheticAPIKey: String,
    ) async throws {
        let patch1 = RuntimeConfigPatch(
            expectedRevision: 0,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "deepseek",
                endpointURL: "https://api.deepseek.com/v1",
                endpointDidChange: false,
                secretPatch: .replace(syntheticAPIKey),
            ),
        )
        let resp1 = try await client.send(DaemonRequest(id: "cfg-1", payload: .applyRuntimeConfig(patch1)))
        guard case let .ok(.runtimeConfigApplied(applied1)) = resp1.result else {
            Issue.record("Expected runtimeConfigApplied for patch1, got \(resp1.result)")
            return
        }
        #expect(applied1.requiredRestart == false && applied1.revision == 1)
        #expect(try await secretStore.get(forKey: "provider.deepseek.api_key") == syntheticAPIKey)

        let patch2 = RuntimeConfigPatch(
            expectedRevision: 1,
            providerCredentialPatch: ProviderCredentialPatch(
                providerID: "deepseek",
                endpointURL: "https://alt-endpoint.example.com/v1",
                endpointDidChange: true,
                secretPatch: .clear,
            ),
        )
        let resp2 = try await client.send(DaemonRequest(id: "cfg-2", payload: .applyRuntimeConfig(patch2)))
        guard case let .ok(.runtimeConfigApplied(applied2)) = resp2.result else {
            Issue.record("Expected runtimeConfigApplied for patch2, got \(resp2.result)")
            return
        }
        #expect(applied2.requiredRestart == false && applied2.revision == 2)
        #expect(try await secretStore.get(forKey: "provider.deepseek.api_key") == nil)

        try await secretStore.set(syntheticAPIKey, forKey: "provider.alt.api_key")
        let wipeOutcome = try await secretManager.applyPatch(
            secretKey: "provider.alt.api_key",
            previous: EndpointDescriptor(provider: "alt", baseURL: "https://a.example.com/v1"),
            next: EndpointDescriptor(provider: "alt", baseURL: "https://b.example.com/v1"),
            patch: .unchanged,
        )
        #expect(wipeOutcome == .clearedDueToEndpointChange)
        #expect(try await secretStore.get(forKey: "provider.alt.api_key") == nil)
    }

    private func verifyClosure3FirewallAndChannel(
        store: CharacterDatabaseStore,
        compactGovernor: HardwareMemoryGovernor,
        charID: String,
        channelID: ChannelEntityID,
        syntheticAPIKey: String,
        fixedNow: Date,
    ) async throws {
        let budgetGuard = try BudgetGuard(
            config: BudgetGuardConfig(dailyMainLimitUSD: 1.0, dailyEvolutionReserveUSD: 0.5),
            ledgerFileURL: nil,
            now: fixedNow,
        )
        let llmStub = E2ELeakingStubLLMProvider(syntheticSecret: syntheticAPIKey)
        let modelRouter = ModelRouter(primary: ModelRouteTarget(role: .primary, provider: llmStub, modelID: "e2e-chat"))
        let turnPipeline = TurnPipeline(
            modelRouter: modelRouter,
            deliveryLock: DeliveryLockCoordinator(),
            budgetGuard: budgetGuard,
        )
        let coordinator = DaemonPhase3Coordinator(
            characterID: charID,
            incognitoController: IncognitoController(nowProvider: { fixedNow }),
            budgetGuard: budgetGuard,
            memoryGovernor: compactGovernor,
            modelRouter: modelRouter,
            turnPipeline: turnPipeline,
        )
        let adapter = E2EOutboxBackedChannelAdapter(id: "tg-e2e", caps: E2EHelpers.fullTelegramCaps)
        let bridge = DaemonPhase4ChannelBridge()
        _ = try await bridge.registerAdapter(
            adapter,
            platform: "telegram",
            accountID: "bot-e2e",
            characterID: charID,
            now: fixedNow,
        )
        await bridge.registerCharacterContext(
            CharacterChannelBindingContext(
                coordinator: coordinator,
                groupPolicy: GroupPolicyConfig(allowlistedGroupIDs: []),
                memoryStore: store,
                turnInputBuilder: { message, _ in
                    TurnPipelineInput(
                        request: LLMRequest(
                            requestID: "req-\(message.id)",
                            modelID: "e2e-chat",
                            messages: [LLMMessage(role: .user, parts: [.text(message.text)])],
                        ),
                        routeContext: ModelRouteContext(
                            sessionID: message.channelID.canonicalString,
                            isDesktopSession: false,
                            isGroupChat: false,
                        ),
                        channelKey: message.channelID.canonicalString,
                        firewallContext: OutboundFirewallContext(
                            channelKey: message.channelID.canonicalString,
                            systemPromptFingerprints: ["SYSTEM_PROMPT_LEAK_GUARD"],
                        ),
                    )
                },
            ),
            for: charID,
        )

        let cmdEvent = ChannelEvent.messageReceived(ChannelMessage(
            id: "im-cmd-1", channelID: channelID, senderID: "owner-1",
            senderDisplayName: "Owner", isFromOwner: true, text: "/状态", timestamp: fixedNow,
        ))
        let cmdOutcome = await bridge.handleEvent(cmdEvent, fromAdapterID: "tg-e2e", now: fixedNow)
        if case .emergencyCommandHandled(.status, _) = cmdOutcome {} else { Issue.record("Unexpected: \(cmdOutcome)") }
        #expect(await llmStub.callCount() == 0)

        let chatEvent = ChannelEvent.messageReceived(ChannelMessage(
            id: "im-msg-1", channelID: channelID, senderID: "owner-1",
            senderDisplayName: "Owner", isFromOwner: true, text: "今天好累呀", timestamp: fixedNow,
        ))
        let turnOutcome = await bridge.handleEvent(chatEvent, fromAdapterID: "tg-e2e", now: fixedNow)
        guard case let .turnDelivered(deliveredChar, replyAdapterID, _, bubbleOutcomes, _) = turnOutcome else {
            Issue.record("Expected .turnDelivered, got \(turnOutcome)")
            return
        }
        #expect(deliveredChar == charID && replyAdapterID == "tg-e2e" && !bubbleOutcomes.isEmpty)
        let delivered = await adapter.recordedMessages().map(\.text).joined(separator: "\n")
        #expect(delivered.contains("晚上记得早点休息呀"))
        #expect(!delivered.contains("<think>"))
        #expect(!delivered.contains("[本轮动态上下文]"))
        #expect(!delivered.contains(syntheticAPIKey))
    }

    private func verifyClosure4VoiceAndMultimodal(
        paths: KithPaths,
        store: CharacterDatabaseStore,
        charID: String,
        fixedNow: Date,
        client: LocalUDSClient,
        multimodalBridge: DaemonPhase7MultimodalBridge,
        eventOrderLock: OSAllocatedUnfairLock<[String]>,
    ) async throws -> ActiveLeaseSummary {
        let remoteProbe = E2ERemoteProbeEmbedder()
        let voiceResponder = E2EVoiceCloudResponder()
        let voiceBridge = DaemonPhase5VoiceBridge(paths: paths, clock: { fixedNow })
        let voiceBrain = DualLocalAuxiliaryBrain(
            primaryBackend: E2ELocalVoiceFallbackBrain(),
            fallbackBackend: E2ELocalVoiceFallbackBrain(),
        )
        let ttsRouter = DualTrackTTSRouter(
            localEngine: E2EDeterministicTTSEngine(),
            configuration: TTSRouteConfiguration(activeTrack: .localMLX),
        )
        _ = try await voiceBridge.startVoiceCall(VoiceCallLaunchRequest(
            sessionID: "e2e-call-1",
            characterID: charID,
            memoryStore: store,
            cloudResponder: voiceResponder,
            localFallbackBrain: voiceBrain,
            ttsRouter: ttsRouter,
            embeddingProvider: remoteProbe,
        ))
        let voiceTurn = try await voiceBridge.processVoiceTurn(sessionID: "e2e-call-1", transcript: "睡前喜欢喝什么")
        #expect(voiceTurn.memoryWriteQueued && remoteProbe.callCount() == 0)
        let telemetry = try #require(await voiceBridge.lastPrefetchTelemetry(for: "e2e-call-1"))
        #expect(telemetry.blockedRemoteProviders && telemetry.snippetCount >= 1)
        #expect(await voiceResponder.capturedMemoryBatches().flatMap { $0 }.contains { $0.contains("洋甘菊茶") })
        _ = try await voiceBridge.endVoiceCall(sessionID: "e2e-call-1")

        let gate = E2EAsyncGate()
        let heavyTask = Task {
            try await multimodalBridge.runHeavyTask(
                taskID: "e2e-mflux-job",
                kind: .localImageMflux,
                characterID: charID,
                origin: .desktopUI,
                isSubVenvInstalled: true,
            ) {
                eventOrderLock.withLock { $0.append("worker_start") }
                await gate.signalEnteredAndWaitForRelease()
                return "mflux-done"
            }
        }
        await gate.waitUntilEntered()
        let liveResp = try await client.send(DaemonRequest(id: "lease-live", payload: .getActiveLeases))
        guard case let .ok(.activeLeases(liveLeases)) = liveResp.result else {
            await gate.release()
            Issue.record("Expected live activeLeases, got \(liveResp.result)")
            return .empty(at: fixedNow)
        }
        #expect(liveLeases.totalCount == 1 && liveLeases.items.first?.kind == .mediaSubprocess)

        await gate.release()
        let heavyReceipt = try await heavyTask.value
        #expect(heavyReceipt.didReclaimLocalMLXModels)
        #expect(eventOrderLock.withLock { $0 } == ["reclaim_mlx", "worker_start"])

        let postResp = try await client.send(DaemonRequest(id: "lease-post", payload: .getActiveLeases))
        if case let .ok(.activeLeases(postLeases)) = postResp.result {
            #expect(postLeases.items.isEmpty)
        } else {
            Issue.record("Expected empty postLeases, got \(postResp.result)")
        }

        #expect(DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
            mediaKind: .image,
            fileSizeBytes: 2048,
            channelCaps: E2EHelpers.fullTelegramCaps,
        ) == .deliverMedia)
        if case .downgradeToDesktopNotice = DaemonPhase7MultimodalBridge.evaluateDeliveryCapability(
            mediaKind: .image,
            fileSizeBytes: 2048,
            channelCaps: E2EHelpers.textOnlyCaps,
        ) {} else {
            Issue.record("Expected downgradeToDesktopNotice for text-only channel")
        }
        return liveLeases
    }
}
