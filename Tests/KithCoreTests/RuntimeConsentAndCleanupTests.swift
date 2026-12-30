// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 36b — Multimodal Consent Ledger, IM Silent-Download Block & APFS Cleanup Guard")
struct RuntimeConsentAndCleanupTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step36b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()
        return (base, paths)
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary directory: \(error)")
            }
        }
    }

    // MARK: - 1. IM Zero-Silent-Download Gate & 0600 S-Lab Consent Persistence

    @Test
    func `MultimodalConsentLedger blocks silent IM downloads, persists 0600 S-Lab consent across reload, and supports revoke`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let ledger = try MultimodalConsentLedger(paths: paths)
        let matSpec = UVSubVenvSpec.catalogSpec(for: .matAnyone2)
        let mfluxSpec = UVSubVenvSpec.catalogSpec(for: .mflux)

        // Unsigned: desktop asks for consent, IM is strictly blocked from silent download.
        let desktopBefore = await ledger.evaluateDownloadGate(
            for: .matAnyone2,
            origin: .desktopUI,
            isInstalled: false,
        )
        #expect(desktopBefore == .requiresDesktopConsent(spec: matSpec))

        let imBefore = await ledger.evaluateDownloadGate(
            for: .matAnyone2,
            origin: .imGateway,
            isInstalled: false,
        )
        #expect(imBefore == .blockedSilentIMDownload(
            spec: matSpec,
            desktopGuideKey: MultimodalConsentLedger.imRedirectGuideKey,
        ))

        // Even for MIT mflux, IM must never silently trigger an unconfirmed download while not installed.
        let imUninstalledMflux = await ledger.evaluateDownloadGate(
            for: .mflux,
            origin: .imGateway,
            isInstalled: false,
        )
        #expect(imUninstalledMflux == .blockedSilentIMDownload(
            spec: mfluxSpec,
            desktopGuideKey: MultimodalConsentLedger.imRedirectGuideKey,
        ))

        // Record explicit S-Lab consent and verify 0600 file permissions + reload persistence.
        let acceptedAt = Date(timeIntervalSince1970: 1_767_000_000)
        let recorded = try await ledger.recordConsent(for: .matAnyone2, acceptedAt: acceptedAt)
        #expect(recorded.licenseName == matSpec.licenseName)
        #expect(recorded.licenseURL == matSpec.licenseURL)

        let ledgerURL = paths.stateDir.appendingPathComponent(MultimodalConsentLedger.fileName)
        let attrs = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        let posixMode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((posixMode & 0o777) == 0o600)

        // Reload in a brand-new ledger instance and verify allowed gate once installed.
        let reloaded = try MultimodalConsentLedger(paths: paths)
        let loadedRecord = await reloaded.consentRecord(for: .matAnyone2)
        #expect(loadedRecord == recorded)
        #expect(await reloaded
            .evaluateDownloadGate(for: .matAnyone2, origin: .desktopUI, isInstalled: false) == .allowed)
        #expect(await reloaded
            .evaluateDownloadGate(for: .matAnyone2, origin: .imGateway, isInstalled: true) == .allowed)
        // IM remains blocked if still uninstalled even after consent, until desktop completes install.
        #expect(
            await reloaded.evaluateDownloadGate(for: .matAnyone2, origin: .imGateway, isInstalled: false)
                == .blockedSilentIMDownload(spec: matSpec, desktopGuideKey: MultimodalConsentLedger.imRedirectGuideKey),
        )

        // Revoking consent immediately re-engages both desktop and IM S-Lab gates even if installed.
        try await reloaded.revokeConsent(for: .matAnyone2)
        #expect(await reloaded.consentRecord(for: .matAnyone2) == nil)
        #expect(
            await reloaded.evaluateDownloadGate(for: .matAnyone2, origin: .desktopUI, isInstalled: true)
                == .requiresDesktopConsent(spec: matSpec),
        )
        #expect(
            await reloaded.evaluateDownloadGate(for: .matAnyone2, origin: .imGateway, isInstalled: true)
                == .blockedSilentIMDownload(spec: matSpec, desktopGuideKey: MultimodalConsentLedger.imRedirectGuideKey),
        )
    }

    // MARK: - 2. pyvenv.cfg Secondary Verification & scanEpoch Anti-Stale-Overwrite

    @Test
    func `UVSubVenvCleanupGuard refuses blind deletion without pyvenv.cfg and rejects stale scanEpoch overwrites`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let manager = UVRuntimeManager(paths: paths)
        let guardActor = UVSubVenvCleanupGuard(paths: paths, runtimeManager: manager)

        // Create an empty directory lacking pyvenv.cfg: cleanup must refuse without deleting it.
        let sepDir = paths.subVenvDirectory(for: .audioSeparator)
        try FileManager.default.createDirectory(at: sepDir, withIntermediateDirectories: true)
        let strayMarker = sepDir.appendingPathComponent("important.txt")
        try Data("do-not-delete".utf8).write(to: strayMarker)

        do {
            _ = try await guardActor.safeDeleteSubVenv(kind: .audioSeparator)
            Issue.record("Expected invalidContractFormat when pyvenv.cfg is missing.")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
        #expect(FileManager.default.fileExists(atPath: strayMarker.path) == true)

        // Take a background scan snapshot before cleanup with staleEpoch.
        let staleEpoch = await guardActor.nextScanEpoch()
        let binDir = sepDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try Data("home = /managed\n".utf8).write(to: sepDir.appendingPathComponent("pyvenv.cfg"))
        let pyURL = binDir.appendingPathComponent("python")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: pyURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: pyURL.path)

        let preDeleteScan = await manager.inspectAllSubVenvs(scanEpoch: staleEpoch)
        #expect(preDeleteScan.first { $0.kind == .audioSeparator }?.status == .ready)

        // Now perform verified deletion; scanEpoch advances and state becomes .notInstalled.
        let receipt = try await guardActor.safeDeleteSubVenv(kind: .audioSeparator)
        #expect(receipt.kind == .audioSeparator)
        #expect(receipt.freedBytes > 0)
        #expect(receipt.newScanEpoch > staleEpoch)
        #expect(FileManager.default.fileExists(atPath: sepDir.path) == false)

        // Committing the older preDeleteScan must be rejected so .notInstalled is never overwritten.
        let committed = await guardActor.commitScanSnapshots(preDeleteScan)
        #expect(committed == false)
        #expect(await guardActor.snapshot(for: .audioSeparator)?.status == .notInstalled)
        #expect(await guardActor.snapshot(for: .audioSeparator)?.scanEpoch == receipt.newScanEpoch)
    }

    // MARK: - 3. Deterministic Busy-Mutex Blocking During Active Execution (Zero Polling)

    @Test
    func `Busy sub-venv blocks concurrent cleanup and reprovisioning until FIFO-gated run completes`() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let venvDir = paths.subVenvDirectory(for: .mflux)
        let binDir = venvDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try Data("home = /managed\n".utf8).write(to: venvDir.appendingPathComponent("pyvenv.cfg"))

        let gateFIFO = paths.tmpDir.appendingPathComponent("busy_gate.fifo")
        #expect(Darwin.mkfifo(gateFIFO.path, 0o600) == 0)

        let mockPython = binDir.appendingPathComponent("python")
        let script = """
        #!/bin/sh
        printf "RUN_STARTED\\n"
        cat "$1" > /dev/null
        printf "RUN_FINISHED\\n"
        """
        try Data(script.utf8).write(to: mockPython)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: mockPython.path,
        )

        let manager = UVRuntimeManager(paths: paths)
        let guardActor = UVSubVenvCleanupGuard(paths: paths, runtimeManager: manager)

        struct StartSignal: Sendable {
            var buffer = ""
            var started = false
            var continuation: CheckedContinuation<Bool, Never>?
        }
        let signalBox = OSAllocatedUnfairLock(initialState: StartSignal())

        let runTask = Task {
            defer {
                let pending = signalBox.withLock { state -> CheckedContinuation<Bool, Never>? in
                    let cont = state.continuation
                    state.continuation = nil
                    return cont
                }
                pending?.resume(returning: false)
            }
            return try await manager.runInSubVenv(
                kind: .mflux,
                arguments: [gateFIFO.path],
                timeout: .seconds(15),
                onStdoutChunk: { chunk in
                    let piece = String(bytes: chunk, encoding: .utf8) ?? ""
                    let ready = signalBox.withLock { state -> CheckedContinuation<Bool, Never>? in
                        state.buffer += piece
                        guard !state.started, state.buffer.contains("RUN_STARTED") else { return nil }
                        state.started = true
                        let cont = state.continuation
                        state.continuation = nil
                        return cont
                    }
                    ready?.resume(returning: true)
                },
            )
        }
        defer { runTask.cancel() }

        let didStart: Bool = await withCheckedContinuation { continuation in
            let immediate = signalBox.withLock { state -> Bool? in
                if state.started { return true }
                state.continuation = continuation
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }
        #expect(didStart == true)
        #expect(await manager.isBusy(kind: .mflux) == true)

        // While active, both safeDeleteSubVenv and provisionSubVenv must be blocked by the busy mutex.
        do {
            _ = try await guardActor.safeDeleteSubVenv(kind: .mflux)
            Issue.record("Expected safeDeleteSubVenv to fail while mflux is executing.")
        } catch let error as KithDomainError {
            #expect(error.code == .subprocessFailed)
            #expect(error.isRetryable == true)
        }
        #expect(FileManager.default.fileExists(atPath: venvDir.path) == true)

        do {
            _ = try await manager.provisionSubVenv(kind: .mflux)
            Issue.record("Expected provisionSubVenv to fail while mflux is executing.")
        } catch let error as KithDomainError {
            #expect(error.code == .subprocessFailed)
            #expect(error.isRetryable == true)
        }

        // Release the FIFO barrier deterministically so the run finishes cleanly.
        let writeFD = Darwin.open(gateFIFO.path, O_WRONLY)
        #expect(writeFD >= 0)
        if writeFD >= 0 {
            let payload = Data("release\n".utf8)
            _ = payload.withUnsafeBytes { ptr in
                Darwin.write(writeFD, ptr.baseAddress, payload.count)
            }
            Darwin.close(writeFD)
        }

        let outcome = try await runTask.value
        #expect(outcome.exitCode == 0)
        #expect(await manager.isBusy(kind: .mflux) == false)

        // Once idle, safeDeleteSubVenv succeeds and frees the directory.
        let receipt = try await guardActor.safeDeleteSubVenv(kind: .mflux)
        #expect(receipt.kind == .mflux)
        #expect(receipt.freedBytes > 0)
        #expect(FileManager.default.fileExists(atPath: venvDir.path) == false)
    }
}
