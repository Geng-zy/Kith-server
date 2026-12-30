// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 36a — Shared UV Runtime Manager, Zero-Preview Lock Validator & -pgid Grandchild Reap")
struct UVRuntimeManagerTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step36a-\(UUID().uuidString)", isDirectory: true)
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

    private func installFakeUVStub(at paths: KithPaths, invocationLog: URL) throws {
        let stubScript = """
        #!/bin/sh
        set -e
        {
          printf "CMD=%s\\n" "$*"
          printf "UV_CACHE_DIR=%s\\n" "$UV_CACHE_DIR"
          printf "UV_PYTHON_INSTALL_DIR=%s\\n" "$UV_PYTHON_INSTALL_DIR"
          printf "UV_PYTHON_PREFERENCE=%s\\n" "$UV_PYTHON_PREFERENCE"
          printf "UV_NO_CONFIG=%s\\n" "$UV_NO_CONFIG"
          printf "HF_HUB_DISABLE_XET=%s\\n" "$HF_HUB_DISABLE_XET"
          printf "HUGGINGFACE_HUB_CACHE=%s\\n" "$HUGGINGFACE_HUB_CACHE"
          printf "HOME=%s\\n" "$HOME"
          printf -- "---\\n"
        } >> "\(invocationLog.path)"
        if [ "$1" = "venv" ]; then
          TARGET=""
          for ARG in "$@"; do TARGET="$ARG"; done
          mkdir -p "$TARGET/bin"
          printf "home = %s\\ninclude-system-site-packages = false\\n" "$UV_PYTHON_INSTALL_DIR" > "$TARGET/pyvenv.cfg"
          printf "#!/bin/sh\\nprintf 'venv-python-ok:%s\\n' \\"$VIRTUAL_ENV\\"\\n" > "$TARGET/bin/python"
          chmod 0700 "$TARGET/bin/python"
          printf "Created isolated venv at %s\\n" "$TARGET"
          exit 0
        fi
        printf "Synced locked dependencies\\n"
        exit 0
        """
        try Data(stubScript.utf8).write(to: paths.managedUVFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: paths.managedUVFile.path,
        )
    }

    // MARK: - 1. UVLockValidator Zero-Preview & Strict Pinning

    @Test
    func `UVLockValidator allows stable uv.lock and exact pins while blocking preview versions and ranges before spawn`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }
        let logFile = paths.cacheDir.appendingPathComponent("uv_calls.log")
        try installFakeUVStub(at: paths, invocationLog: logFile)

        let validLock = """
        version = 1

        [[package]]
        name = "mflux"
        version = "0.25.0"
        source = { registry = "https://pypi.org/simple" }

        [[package]]
        name = "audio-separator"
        version = "0.49.2"
        source = { registry = "https://pypi.org/simple" }

        [[package]]
        name = "google-colab-cli"
        version = "0.8.1"
        source = { registry = "https://pypi.org/simple" }
        """
        #expect(try UVLockValidator.validateLockfileTOML(validLock) == 3)
        #expect(try UVLockValidator.validatePinnedRequirements(["mflux==0.25.0", "audio-separator==0.49.2"]) == 2)
        #expect(
            try UVLockValidator.validatePinnedRequirements([
                "soulx-singer @ git+https://github.com/Soul-AILab/SoulX-Singer.git@0123456789abcdef0123456789abcdef01234567",
            ]) == 1,
        )

        let manager = UVRuntimeManager(paths: paths)
        for badVersion in ["1.0.0rc1", "2.0.0b2", "0.1.0a1", "3.0.0.dev0", "1.2.3-nightly"] {
            let badLock = """
            version = 1
            [[package]]
            name = "mflux"
            version = "\(badVersion)"
            """
            do {
                _ = try await manager.provisionSubVenv(kind: .mflux, lockfileContent: badLock)
                Issue.record("Expected preview version '\(badVersion)' to be rejected.")
            } catch let error as KithDomainError {
                #expect(error.code == .invalidContractFormat)
            }
        }

        for badReq in ["mflux>=0.25.0", "mflux~=0.25", "mflux", "mflux==1.0.0rc1", "--index-url=https://evil.example"] {
            do {
                _ = try await manager.provisionSubVenv(kind: .mflux, requirements: [badReq])
                Issue.record("Expected unpinned/preview requirement '\(badReq)' to be rejected.")
            } catch let error as KithDomainError {
                #expect(error.code == .invalidContractFormat)
            }
        }

        // Stub uv executable must never have been spawned on any rejected validation.
        #expect(FileManager.default.fileExists(atPath: logFile.path) == false)
    }

    // MARK: - 2. SlidingLogWindow 4 KB Cap & tqdm \r Filtering

    @Test
    func `SlidingLogWindow caps output at 4KB valid UTF-8 and collapses tqdm carriage-return spam`() {
        var window = SlidingLogWindow(maxBytes: 4096)

        // Feed >64 KB of tqdm \r progress overwrites + multibyte CJK log lines split across chunks.
        for step in 0 ..< 800 {
            window.append("Downloading weights: \(step)/800 |██████████|\r")
        }
        window.append("Downloading weights: 800/800 |██████████| 完成\n")
        for idx in 0 ..< 600 {
            let line = "日志行-\(idx)：模型缓存同步正常，中文多字节边界测试\n"
            let raw = Data(line.utf8)
            // Split intentionally mid-UTF-8 sequence to prove boundary safety.
            window.append(raw.prefix(7))
            window.append(raw.dropFirst(7))
        }
        window.append("FINAL_TAIL_MARKER_完成")

        #expect(window.byteCount <= 4096)
        #expect(window.text.utf8.count == window.byteCount)
        #expect(String(bytes: Data(window.text.utf8), encoding: .utf8) == window.text)
        #expect(!window.text.contains("0/800"))
        #expect(!window.text.contains("400/800"))
        #expect(window.text.hasSuffix("FINAL_TAIL_MARKER_完成"))
    }

    // MARK: - 3. Five Isolated Sub-Venvs, Shared Cache & Zero Host Leak

    @Test
    func `UVRuntimeManager provisions 5 isolated sub-venvs sharing KithPaths cache and protected env vars`(
    ) async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }
        let logFile = paths.cacheDir.appendingPathComponent("uv_calls.log")
        try installFakeUVStub(at: paths, invocationLog: logFile)

        // Verify catalog baseline invariants (MatAnyone 2 requires S-Lab non-commercial consent, zero RVC).
        #expect(UVSubVenvKind.allCases.count == 5)
        let matSpec = UVSubVenvSpec.catalogSpec(for: .matAnyone2)
        #expect(matSpec.requiresNonCommercialConsent == true)
        #expect(matSpec.licenseName.contains("S-Lab"))
        #expect(UVSubVenvSpec.catalogSpec(for: .zeroShotSVC).pythonVersion == "3.12.16")
        #expect(UVSubVenvSpec.catalogSpec(for: .mflux).pythonVersion == "3.14.11")

        let manager = UVRuntimeManager(paths: paths, mirrors: .chinaDefault)
        var venvPaths: Set<String> = []
        var sharedCaches: Set<String> = []
        var sharedPythons: Set<String> = []

        for kind in UVSubVenvKind.allCases {
            let receipt = try await manager.provisionSubVenv(kind: kind)
            #expect(receipt.status == .ready)
            #expect(receipt.layout.venvDirectory.path.contains("/runtime/uv/venvs/\(kind.directoryName)"))
            venvPaths.insert(receipt.layout.venvDirectory.path)
            sharedCaches.insert(receipt.layout.uvCacheDir.path)
            sharedPythons.insert(receipt.layout.uvPythonInstallDir.path)
        }

        #expect(venvPaths.count == 5)
        #expect(sharedCaches == [paths.uvCacheDir.path])
        #expect(sharedPythons == [paths.uvPythonInstallDir.path])

        let recordedLog = try String(contentsOf: logFile, encoding: .utf8)
        #expect(recordedLog.contains("UV_CACHE_DIR=\(paths.uvCacheDir.path)"))
        #expect(recordedLog.contains("UV_PYTHON_INSTALL_DIR=\(paths.uvPythonInstallDir.path)"))
        #expect(recordedLog.contains("UV_PYTHON_PREFERENCE=only-managed"))
        #expect(recordedLog.contains("UV_NO_CONFIG=1"))
        #expect(recordedLog.contains("HF_HUB_DISABLE_XET=1"))
        #expect(recordedLog.contains("HUGGINGFACE_HUB_CACHE=\(paths.hfCacheDir.path)/hub"))
        #expect(recordedLog.contains("HOME=\(paths.sandboxHomeDir.path)"))
        #expect(!recordedLog.contains("\(FileManager.default.homeDirectoryForCurrentUser.path)/.cache"))

        // Read-only inspection reports all 5 ready, then marks corrupted if pyvenv.cfg is removed.
        let readySnapshots = await manager.inspectAllSubVenvs(scanEpoch: 11)
        #expect(readySnapshots.count == 5)
        #expect(readySnapshots.allSatisfy { $0.status == .ready && $0.scanEpoch == 11 })

        let colabCfg = paths.subVenvDirectory(for: .colab).appendingPathComponent("pyvenv.cfg")
        try FileManager.default.removeItem(at: colabCfg)
        let afterCorrupt = await manager.inspectAllSubVenvs(scanEpoch: 12)
        #expect(afterCorrupt.first { $0.kind == .colab }?.status == .corrupted)
        #expect(afterCorrupt.first { $0.kind == .mflux }?.status == .ready)
    }

    // MARK: - 4. Deterministic -pgid Grandchild Reaping (ESRCH, Zero Polling)

    @Test
    func `Cancelling runInSubVenv deterministically kills background grandchild via -pgid leaving ESRCH`() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let venvDir = paths.subVenvDirectory(for: .mflux)
        let binDir = venvDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try Data("home = /managed\n".utf8).write(to: venvDir.appendingPathComponent("pyvenv.cfg"))

        let mockPython = binDir.appendingPathComponent("python")
        let grandchildScript = """
        #!/bin/sh
        /bin/sleep 60 &
        GC_PID=$!
        printf "GRANDCHILD_PID=%s\\n" "$GC_PID"
        wait "$GC_PID"
        """
        try Data(grandchildScript.utf8).write(to: mockPython)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: mockPython.path,
        )

        let manager = UVRuntimeManager(paths: paths)
        struct PIDSignal: Sendable {
            var buffer = ""
            var pid: pid_t?
            var continuation: CheckedContinuation<pid_t, Never>?
        }
        let signalBox = OSAllocatedUnfairLock(initialState: PIDSignal())

        let runTask = Task {
            defer {
                let pending = signalBox.withLock { state -> CheckedContinuation<pid_t, Never>? in
                    let cont = state.continuation
                    state.continuation = nil
                    return cont
                }
                pending?.resume(returning: 0)
            }
            return try await manager.runInSubVenv(
                kind: .mflux,
                arguments: [],
                timeout: .seconds(30),
                onStdoutChunk: { chunk in
                    let piece = String(bytes: chunk, encoding: .utf8) ?? ""
                    let ready = signalBox.withLock { state -> (CheckedContinuation<pid_t, Never>, pid_t)? in
                        state.buffer += piece
                        guard state.pid == nil,
                              let range = state.buffer.range(of: "GRANDCHILD_PID=") else { return nil }
                        let tail = state.buffer[range.upperBound...]
                        guard let nl = tail.firstIndex(of: "\n"),
                              let parsed = Int32(tail[..<nl].trimmingCharacters(in: .whitespacesAndNewlines)),
                              parsed > 0
                        else { return nil }
                        state.pid = parsed
                        guard let cont = state.continuation else { return nil }
                        state.continuation = nil
                        return (cont, parsed)
                    }
                    ready?.0.resume(returning: ready?.1 ?? 0)
                },
            )
        }

        let grandchildPID: pid_t = await withCheckedContinuation { continuation in
            let immediate = signalBox.withLock { state -> pid_t? in
                if let pid = state.pid { return pid }
                state.continuation = continuation
                return nil
            }
            if let immediate { continuation.resume(returning: immediate) }
        }

        #expect(grandchildPID > 0)
        runTask.cancel()
        let outcome = try await runTask.value
        #expect(outcome.wasCancelled == true)

        let rc = Darwin.kill(grandchildPID, 0)
        let err = errno
        #expect(rc == -1)
        #expect(err == ESRCH)
    }
}
