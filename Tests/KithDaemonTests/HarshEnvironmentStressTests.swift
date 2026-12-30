// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import GRDB
import KithAI
import KithChannels
import KithContracts
import KithCore
@testable import KithDaemon
import KithMemory
import os
import Testing

@Suite("Phase 8 Step 41b — 16GB Harsh-Environment 6-Scenario Fault Injection & Concurrency Stress Suite")
struct HarshEnvironmentStressTests {
    @Test
    func `Scenarios 1-2: Zero-data cold start diagnostic export and hard-offline local auxiliary brain fallback`(
    ) async throws {
        let rootDir = try StressTestHelpers.makeSandboxDir("s12")
        defer { StressTestHelpers.cleanupDir(rootDir) }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        // Scenario 1: Empty DB cold-start retrieval + ProcessMemoryMetrics + 0600 diagnostic zip.
        let store = try await CharacterDatabaseStore.open(characterID: "char-cold-zero", paths: paths)
        defer { do { try store.close() } catch { /* Best-effort DB close. */ } }

        let emptyRecall = try await HybridRetriever().retrieve(
            from: store,
            query: RetrievalQuery(characterID: "char-cold-zero", queryText: "你好"),
        )
        #expect(emptyRecall.facts.isEmpty)

        let memSnap = try ProcessMemoryMetrics.captureCurrentProcess(hardwareTierOverride: .compact16GB)
        let exporter = DiagnosticBundleExporter(paths: paths, runner: ProcessGroupRunner())
        let receipt = try await exporter.export(
            input: DiagnosticBundleInput(sanitizedConfigSummary: ["mode": "cold_start"], memorySnapshot: memSnap),
        )
        var st = stat()
        #expect(Darwin.lstat(receipt.archiveURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600)
        #expect(receipt.fileSizeBytes > 0)

        // Scenario 2: Hard cloud outage/timeout seamlessly degrades to DualLocalAuxiliaryBrain (zero stack leak).
        let router = ModelRouter(primary: ModelRouteTarget(
            role: .primary,
            provider: StressFailingCloudLLM(),
            modelID: "offline-model",
        ))
        let localBrain = DualLocalAuxiliaryBrain(
            primaryBackend: StressLocalAuxBackend(),
            fallbackBackend: StressLocalAuxBackend(),
        )
        let pipeline = TurnPipeline(
            modelRouter: router,
            deliveryLock: DeliveryLockCoordinator(),
            localOfflineBrain: localBrain,
        )
        let collected = OSAllocatedUnfairLock<[String]>(initialState: [])
        let input = TurnPipelineInput(
            request: LLMRequest(
                requestID: "req-offline",
                modelID: "offline-model",
                messages: [LLMMessage(role: .user, parts: [.text("在吗？")])],
            ),
            routeContext: ModelRouteContext(sessionID: "desktop:dm:owner", isDesktopSession: true, isGroupChat: false),
            channelKey: "desktop:dm:owner",
            firewallContext: OutboundFirewallContext(channelKey: "desktop:dm:owner"),
        )
        let result = await pipeline.executeTurn(input) { _, bubble in
            collected.withLock { $0.append(bubble) }
        }
        #expect(result.healingTierUsed == .onDeviceLocalBrain)
        let text = collected.withLock { $0.joined(separator: "\n") }
        #expect(text.contains("本地安静陪着你") && !text.contains("0xdeadbeef"))
    }

    @Test
    func `Scenarios 3-4: External SSD unplug offlineReadOnly + replug recovery and low-battery IOPMAssertion release`(
    ) async throws {
        let rootDir = try StressTestHelpers.makeSandboxDir("s34")
        defer { StressTestHelpers.cleanupDir(rootDir) }

        // Scenario 3: External SSD sentinel online -> sudden unplug -> MediaRouter safety -> replug heal.
        let extVolume = rootDir.appendingPathComponent("ExtSSD", isDirectory: true)
        try FileManager.default.createDirectory(at: extVolume, withIntermediateDirectories: true)
        let sentinel = try ExternalVolumeGuard.initializeExternalVolume(at: extVolume)
        let sentinelURL = extVolume.appendingPathComponent(ExternalVolumeGuard.sentinelFileName, isDirectory: false)
        let sentinelBackup = try Data(contentsOf: sentinelURL)

        let onlineState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: extVolume,
            expectedExternalSentinelUUID: sentinel.uuid,
        )
        #expect(onlineState == .externalReady(root: extVolume.standardizedFileURL, sentinelUUID: sentinel.uuid))

        try FileManager.default.removeItem(at: sentinelURL)
        let offlineState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: extVolume,
            expectedExternalSentinelUUID: sentinel.uuid,
        )
        #expect(offlineState.ipcVolumeStatus == .offlineReadOnly(expectedVolumeID: sentinel.uuid.uuidString))

        let offlinePolicy = MediaRoutingPolicyConfig(
            trackPriority: [.localMflux, .cloudAPI],
            isLocalMfluxInstalled: true,
            isCloudConfigured: true,
            externalStorageOffline: true,
            hardwareMemoryTier: .compact16GB,
        )
        let normalOutcome = MediaRoutingEngine.decideRoute(
            request: ImageGenerationRequest(requestID: "img-1", characterID: "c1", prompt: "a sunny park"),
            config: offlinePolicy,
        )
        if case let .routed(decision) = normalOutcome {
            #expect(decision.selectedTrack == .cloudAPI)
        } else {
            Issue.record("Expected smooth cloud fallback when SSD offline, got \(normalOutcome)")
        }

        let privateOutcome = MediaRoutingEngine.decideRoute(
            request: ImageGenerationRequest(
                requestID: "img-2",
                characterID: "c1",
                prompt: "draw private photo",
                containsProtectedPrivateContext: true,
            ),
            config: offlinePolicy,
        )
        if case .blocked(.privacyProtectedFromCloud, _) = privateOutcome {} else {
            Issue.record("Expected .blocked(.privacyProtectedFromCloud), got \(privateOutcome)")
        }

        try sentinelBackup.write(to: sentinelURL, options: [.atomic])
        let healedState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: extVolume,
            expectedExternalSentinelUUID: sentinel.uuid,
        )
        #expect(healedState == .externalReady(root: extVolume.standardizedFileURL, sentinelUUID: sentinel.uuid))

        // Scenario 4: AC power -> low battery releases IOPMAssertion + App Nap -> AC replug re-acquires.
        let powerBackend = StressPowerBackend()
        let appNapBackend = StressAppNapBackend()
        let keepalive = PowerKeepaliveController(
            backend: powerBackend,
            appNapBackend: appNapBackend,
            lowBatteryThreshold: 20,
        )

        let acSnap = try await keepalive.begin(reason: .unattendedDaemon)
        #expect(acSnap.state == .active && acSnap.isHoldingAssertion && acSnap.isAppNapDisabled)
        #expect(powerBackend.activeAssertionCount() == 1)
        #expect(await appNapBackend.activeTokenCount() == 1)

        let lowBattery = PowerSourceSnapshot(isOnACPower: false, batteryPercentage: 15)
        powerBackend.setPowerSource(lowBattery)
        let lowSnap = try await keepalive.refreshPowerState(overrideSnapshot: lowBattery)
        #expect(lowSnap.state == .deferredLowBattery && !lowSnap.isHoldingAssertion && !lowSnap.isAppNapDisabled)
        #expect(powerBackend.activeAssertionCount() == 0)
        #expect(await appNapBackend.activeTokenCount() == 0)

        let repluggedAC = PowerSourceSnapshot(isOnACPower: true, batteryPercentage: 25)
        powerBackend.setPowerSource(repluggedAC)
        let restoredSnap = try await keepalive.refreshPowerState(overrideSnapshot: repluggedAC)
        #expect(restoredSnap.state == .active && restoredSnap.isHoldingAssertion)
        #expect(powerBackend.activeAssertionCount() == 1)
        #expect(await appNapBackend.activeTokenCount() == 1)

        _ = try await keepalive.releaseAll()
        #expect(powerBackend.activeAssertionCount() == 0)
        #expect(await appNapBackend.activeTokenCount() == 0)
    }

    @Test
    func `Scenario 5: Real -pgid grandchild ESRCH reaping and DaemonSupervisor SIGKILL recovery with healthy-window reset`(
    ) async throws {
        let rootDir = try StressTestHelpers.makeSandboxDir("s5")
        defer { StressTestHelpers.cleanupDir(rootDir) }
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let env = try SubprocessEnvironment(paths: paths)

        // 5a: Real grandchild process group reaping via deterministic CheckedContinuation on stdout PID.
        let orphanScript = rootDir.appendingPathComponent("spawn-grandchild.sh")
        try Data("#!/bin/sh\n/bin/sleep 60 &\nprintf '%s\\n' \"$!\"\nwait\n".utf8).write(to: orphanScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: orphanScript.path,
        )

        let runner = ProcessGroupRunner()
        let pidBox = OSAllocatedUnfairLock<(pid: pid_t?, cont: CheckedContinuation<pid_t, Never>?)>(initialState: (
            nil,
            nil,
        ))
        let runTask = Task {
            try await runner.run(
                executableURL: orphanScript,
                arguments: [],
                environment: env,
                timeout: .seconds(15),
                onStdoutChunk: { data in
                    let raw = String(bytes: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard let parsed = pid_t(raw), parsed > 0 else { return }
                    let resumeCont = pidBox.withLock { state -> CheckedContinuation<pid_t, Never>? in
                        guard state.pid == nil else { return nil }
                        state.pid = parsed
                        let c = state.cont
                        state.cont = nil
                        return c
                    }
                    resumeCont?.resume(returning: parsed)
                },
            )
        }
        let grandchildPID: pid_t = await withCheckedContinuation { continuation in
            let immediate = pidBox.withLock { state -> pid_t? in
                if let existing = state.pid { return existing }
                state.cont = continuation
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
        runTask.cancel()
        _ = try await runTask.value
        #expect(Darwin.kill(grandchildPID, 0) == -1 && errno == ESRCH)

        // 5b: Real DaemonSupervisor SIGKILL auto-recovery + virtual clock healthy-window backoff reset.
        let daemonScript = rootDir.appendingPathComponent("mock-daemon.sh")
        try Data("#!/bin/sh\nprintf 'KITH_READY\\n'\n/bin/sleep 60\n".utf8).write(to: daemonScript)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: daemonScript.path,
        )

        let clock = StressVirtualClock(Date(timeIntervalSince1970: 1_767_700_000))
        let policy = DaemonSupervisorPolicy(
            maxRapidCrashes: 3,
            rapidCrashWindowSeconds: 10,
            backoffIntervalsNanoseconds: [0, 0, 0],
            stopGracePeriod: .milliseconds(150),
        )
        let supervisor = DaemonSupervisor(
            executableURL: daemonScript,
            environment: env,
            policy: policy,
            readinessMarker: "KITH_READY",
            nowProvider: { clock.now() },
        )
        var iterator = supervisor.states.makeAsyncIterator()
        try await supervisor.start()

        let pid1 = try await StressTestHelpers.waitForRunningPID(&iterator)
        #expect(Darwin.kill(pid1, SIGKILL) == 0)
        #expect(try await StressTestHelpers.waitForRestartAttempt(&iterator) == 1)
        let pid2 = try await StressTestHelpers.waitForRunningPID(&iterator)
        #expect(pid2 != pid1)

        clock.advance(by: 60)
        #expect(Darwin.kill(pid2, SIGKILL) == 0)
        #expect(try await StressTestHelpers.waitForRestartAttempt(&iterator) == 1)
        let pid3 = try await StressTestHelpers.waitForRunningPID(&iterator)
        #expect(pid3 != pid2)

        await supervisor.stop()
        #expect(await supervisor.state() == .stopped)
        #expect(Darwin.kill(pid3, 0) == -1 && errno == ESRCH)
    }

    @Test
    func `Scenario 6: 24-way concurrent WAL read/write, BudgetGuard hard-trip evolution isolation, and anti-self-loop guards`(
    ) async throws {
        let rootDir = try StressTestHelpers.makeSandboxDir("s6")
        defer { StressTestHelpers.cleanupDir(rootDir) }
        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let charID = "char-stress-wal"
        let store = try await CharacterDatabaseStore.open(characterID: charID, paths: paths)
        defer { do { try store.close() } catch { /* Best-effort DB close. */ } }

        let ingestor = MemoryIngestor()
        let retriever = HybridRetriever()
        let fixedNow = Date(timeIntervalSince1970: 1_767_700_000)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0 ..< 12 {
                group.addTask {
                    let outcome = try await ingestor.ingest(
                        MemoryFactCandidate(
                            id: "stress-fact-\(idx)",
                            characterID: charID,
                            layer: .semantic,
                            subjectKind: "owner",
                            audienceScope: "private_owner",
                            gist: "并发记忆测试第\(idx)条：喜欢热可可",
                            importance: 0.7,
                            observedAt: fixedNow,
                        ),
                        into: store,
                    )
                    if case .inserted = outcome {} else { Issue.record("Unexpected WAL ingest outcome: \(outcome)") }
                }
                group.addTask {
                    _ = try await retriever.retrieve(
                        from: store,
                        query: RetrievalQuery(characterID: charID, queryText: "热可可", now: fixedNow),
                    )
                }
            }
            try await group.waitForAll()
        }
        let persistedCount = try await store.read { db in
            try Int
                .fetchOne(db, sql: "SELECT COUNT(*) FROM memory_facts WHERE character_id = ?", arguments: [charID]) ?? 0
        }
        #expect(persistedCount == 12)

        let budgetGuard = try BudgetGuard(
            config: BudgetGuardConfig(dailyMainLimitUSD: 0.05, dailyEvolutionReserveUSD: 0.25),
            ledgerFileURL: nil,
            now: fixedNow,
        )
        let deniedCount = try await withThrowingTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0 ..< 10 {
                group.addTask {
                    let decision = try await budgetGuard.reserve(
                        module: .mainChat,
                        estimatedMicroUSD: 10000,
                        now: fixedNow,
                    )
                    if case .tripped = decision { return true }
                    return false
                }
            }
            var denied = 0
            for try await wasDenied in group where wasDenied { denied += 1 }
            return denied
        }
        #expect(deniedCount >= 5)
        #expect(await budgetGuard.canSpendEvolutionBudget(minimumEstimatedMicroUSD: 100_000, now: fixedNow))

        let allowedGroup = try ChannelEntityID.parse("telegram:group:1001")
        let blockedGroup = try ChannelEntityID.parse("telegram:group:9999")
        let policy = GroupPolicyConfig(allowlistedGroupIDs: [allowedGroup], botMentionAliases: ["kith_bot"])

        let unallowlistedMsg = ChannelMessage(
            id: "g-1", channelID: blockedGroup, senderID: "user-1", senderDisplayName: "User",
            isFromOwner: true, text: "@kith_bot hello", timestamp: fixedNow,
        )
        #expect(GroupAccessPolicy.evaluate(
            GroupEvaluationContext(message: unallowlistedMsg, mentionsSelfExplicitly: true),
            config: policy,
        ) == .dropNotAllowlisted)

        let botEchoMsg = ChannelMessage(
            id: "g-2", channelID: allowedGroup, senderID: "kith_bot", senderDisplayName: "Kith",
            isFromOwner: false, text: "unmentioned bot echo", timestamp: fixedNow,
        )
        #expect(GroupAccessPolicy
            .evaluate(GroupEvaluationContext(message: botEchoMsg), config: policy) == .dropNotTriggered)

        let dedup = InboundEventDeduplicator()
        #expect(await dedup.checkAndRecord(adapterID: "tg-1", platformMessageID: "echo-42", now: fixedNow) == .unique)
        #expect(await dedup
            .checkAndRecord(adapterID: "tg-1", platformMessageID: "echo-42", now: fixedNow) == .duplicate)
    }
}
