// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts
import KithCore
import os
import Testing

@Suite("SubprocessEnvironment, ProcessGroupRunner & ManagedFFmpeg")
struct ProcessAndFFmpegTests {
    private func makeSandbox() throws -> (URL, KithPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step7b-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 1. Real Environment Hijacking

    @Test("SubprocessEnvironment hijacks all 9 isolated variables in real /usr/bin/env and strips host secrets")
    func realEnvironmentHijacking() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        // Protected keys must never be overridden via extraVariables.
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(paths: paths, extraVariables: ["HOME": "/tmp/evil"])
        }
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(paths: paths, extraVariables: ["uv_cache_dir": "/tmp/evil"])
        }
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(paths: paths, extraVariables: ["HUGGINGFACE_HUB_CACHE": "/tmp/evil"])
        }

        // Invalid proxy or mirror schemes and control characters must be explicitly rejected.
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(
                paths: paths,
                proxy: SubprocessProxyConfig(allProxy: "file:///etc/passwd")
            )
        }
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(
                paths: paths,
                mirrors: .custom(hfEndpoints: ["ftp://invalid.mirror.example"])
            )
        }
        #expect(throws: KithDomainError.self) {
            _ = try SubprocessEnvironment(
                paths: paths,
                mirrors: .custom(pypiIndexURLs: ["https://mirror.example/simple\nEVIL=1"])
            )
        }

        let env = try SubprocessEnvironment(
            paths: paths,
            proxy: SubprocessProxyConfig(
                httpsProxy: "http://127.0.0.1:7890",
                allProxy: "socks5h://127.0.0.1:7891",
                noProxy: "localhost"
            ),
            mirrors: .chinaDefault,
            extraVariables: ["HF_HUB_OFFLINE": "1"]
        )
        let runner = ProcessGroupRunner()
        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: [],
            environment: env,
            timeout: .seconds(10)
        )

        #expect(result.exitCode == 0)
        #expect(result.wasTimedOut == false)
        #expect(result.wasCancelled == false)

        var parsed: [String: String] = [:]
        for line in result.stdoutUTF8.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...])
            parsed[key] = value
        }

        #expect(parsed["HOME"] == paths.sandboxHomeDir.path)
        #expect(parsed["TMPDIR"] == paths.tmpDir.path)
        #expect(parsed["XDG_CONFIG_HOME"] == paths.sandboxConfigDir.path)
        #expect(parsed["XDG_CACHE_HOME"] == paths.xdgCacheDir.path)
        #expect(parsed["HF_HOME"] == paths.hfCacheDir.path)
        #expect(parsed["HUGGINGFACE_HUB_CACHE"] == paths.hfCacheDir.appendingPathComponent("hub", isDirectory: true).path)
        #expect(parsed["UV_CACHE_DIR"] == paths.uvCacheDir.path)
        #expect(parsed["UV_PYTHON_INSTALL_DIR"] == paths.uvPythonInstallDir.path)
        #expect(parsed["UV_PYTHON_PREFERENCE"] == "only-managed")
        #expect(parsed["PYTHONNOUSERSITE"] == "1")
        #expect(parsed["HF_HUB_OFFLINE"] == "1")
        #expect(parsed["HTTPS_PROXY"] == "http://127.0.0.1:7890")
        #expect(parsed["ALL_PROXY"] == "socks5h://127.0.0.1:7891")
        #expect(parsed["all_proxy"] == "socks5h://127.0.0.1:7891")
        #expect(parsed["NO_PROXY"] == "localhost")
        #expect(parsed["HF_ENDPOINT"] == "https://hf-mirror.com")
        #expect(parsed["UV_INDEX_URL"] == "https://mirrors.tuna.tsinghua.edu.cn/pypi/web/simple")
        #expect(parsed["PIP_INDEX_URL"] == "https://mirrors.tuna.tsinghua.edu.cn/pypi/web/simple")
        #expect(parsed["KITH_GITHUB_MIRROR"] == "https://ghfast.top/")
        #expect(SubprocessMirrorConfig.chinaDefault.hfEndpoints.count == 2)
        #expect(SubprocessMirrorConfig.chinaDefault.pypiIndexURLs.count == 3)
        #expect(SubprocessMirrorConfig.official.primaryHFEndpoint == "https://huggingface.co")

        // Unrelated host variables must not leak into the child process.
        #expect(parsed["SSH_AUTH_SOCK"] == nil)
        #expect(parsed["TERM_PROGRAM"] == nil)
        #expect(parsed["USER"] == nil)
    }

    // MARK: - 2. Real -pgid Grandchild Kill (Anti-Orphan)

    @Test("Cancelling ProcessGroupRunner deterministically kills both parent and background grandchild via -pgid")
    func realProcessGroupKillsGrandchildOnCancel() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let scriptURL = sandbox.appendingPathComponent("spawn_grandchild.sh")
        let scriptContent = """
        #!/bin/sh
        /bin/sleep 60 &
        GRANDCHILD_PID=$!
        printf "GRANDCHILD_PID=%s\\n" "$GRANDCHILD_PID"
        wait "$GRANDCHILD_PID"
        """
        try Data(scriptContent.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: scriptURL.path
        )

        let env = try SubprocessEnvironment(paths: paths)
        let runner = ProcessGroupRunner()

        struct SignalState: Sendable {
            var buffer = ""
            var grandchildPID: pid_t?
            var continuation: CheckedContinuation<pid_t, Never>?
        }
        let signalBox = OSAllocatedUnfairLock(initialState: SignalState())

        let runTask = Task {
            try await runner.run(
                executableURL: scriptURL,
                arguments: [],
                environment: env,
                timeout: .seconds(30),
                onStdoutChunk: { chunk in
                    let piece = String(decoding: chunk, as: UTF8.self)
                    let ready: (CheckedContinuation<pid_t, Never>, pid_t)? = signalBox.withLock { state in
                        state.buffer += piece
                        guard state.grandchildPID == nil,
                              let range = state.buffer.range(of: "GRANDCHILD_PID=")
                        else {
                            return nil
                        }
                        let afterPrefix = state.buffer[range.upperBound...]
                        guard let newlineIndex = afterPrefix.firstIndex(of: "\n") else {
                            return nil
                        }
                        let token = String(afterPrefix[..<newlineIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let pidValue = Int32(token), pidValue > 0 else {
                            return nil
                        }
                        state.grandchildPID = pidValue
                        if let cont = state.continuation {
                            state.continuation = nil
                            return (cont, pidValue)
                        }
                        return nil
                    }
                    if let (cont, pid) = ready {
                        cont.resume(returning: pid)
                    }
                }
            )
        }

        // Wait deterministically until stdout reports the real grandchild PID (zero polling / zero sleep).
        let grandchildPID: pid_t = await withCheckedContinuation { continuation in
            let immediate: pid_t? = signalBox.withLock { state in
                if let pid = state.grandchildPID {
                    return pid
                }
                state.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }

        #expect(grandchildPID > 0)

        // Immediately cancel the running task and await deterministic -pgid teardown.
        runTask.cancel()
        let result = try await runTask.value
        #expect(result.wasCancelled == true)

        // Verify the grandchild process no longer exists (ESRCH).
        let probeRC = Darwin.kill(grandchildPID, 0)
        let probeErrno = errno
        #expect(probeRC != 0)
        #expect(probeErrno == ESRCH)
    }

    // MARK: - 3. Output Truncation Anti-Deadlock

    @Test("ProcessGroupRunner drains oversized stdout without deadlocking and enforces byte cap")
    func outputTruncationAntiDeadlock() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let env = try SubprocessEnvironment(paths: paths)
        let runner = ProcessGroupRunner()
        let limits = SubprocessLimits(maxStdoutBytes: 4_096, maxStderrBytes: 1_024)

        // Produces 256 KiB on stdout (well above pipe buffer and 4 KiB capture limit).
        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/dd"),
            arguments: ["if=/dev/zero", "bs=4096", "count=64"],
            environment: env,
            timeout: .seconds(10),
            limits: limits
        )

        #expect(result.exitCode == 0)
        #expect(result.stdoutTruncated == true)
        #expect(result.stdout.count == 4_096)
        #expect(result.stderrTruncated == false)
    }

    // MARK: - 4. ManagedFFmpeg Closed-Loop Install & Safe Arguments

    @Test("ManagedFFmpeg enforces SHA-256 verification, -version self-test, atomic install, and argument safety")
    func managedFFmpegInstallAndSafeArguments() async throws {
        let (sandbox, paths) = try makeSandbox()
        defer { cleanup(sandbox) }

        let runner = ProcessGroupRunner()
        let fm = FileManager.default

        let mockScriptURL = sandbox.appendingPathComponent("mock-ffmpeg")
        let mockScript = """
        #!/bin/sh
        if [ "$1" = "-version" ]; then
            echo "ffmpeg version 9.1-kith-verified Copyright (c) FFmpeg developers"
            exit 0
        fi
        exit 1
        """
        try Data(mockScript.utf8).write(to: mockScriptURL)

        let validDigest = try ManagedFFmpeg.computeSHA256Hex(of: mockScriptURL)
        let wrongDigest = String(repeating: "0", count: 64)

        // 1. Wrong SHA-256 must be rejected before installation.
        await #expect(throws: KithDomainError.self) {
            _ = try await ManagedFFmpeg.installVerifiedBinary(
                from: mockScriptURL,
                expectedSHA256: wrongDigest,
                paths: paths,
                runner: runner
            )
        }
        #expect(fm.fileExists(atPath: paths.managedFFmpegFile.path) == false)

        // 2. Binary with matching SHA-256 but failing -version self-test must be rejected and staging cleaned up.
        let badSelfTestURL = sandbox.appendingPathComponent("bad-ffmpeg")
        try Data("#!/bin/sh\necho 'not valid'\nexit 1\n".utf8).write(to: badSelfTestURL)
        let badDigest = try ManagedFFmpeg.computeSHA256Hex(of: badSelfTestURL)
        await #expect(throws: KithDomainError.self) {
            _ = try await ManagedFFmpeg.installVerifiedBinary(
                from: badSelfTestURL,
                expectedSHA256: badDigest,
                paths: paths,
                runner: runner
            )
        }
        #expect(fm.fileExists(atPath: paths.managedFFmpegFile.path) == false)

        // 3. Valid SHA-256 + passing -version self-test promotes atomically to managedFFmpegFile.
        let installedURL = try await ManagedFFmpeg.installVerifiedBinary(
            from: mockScriptURL,
            expectedSHA256: validDigest.uppercased(),
            paths: paths,
            runner: runner
        )
        #expect(installedURL == paths.managedFFmpegFile)
        #expect(fm.isExecutableFile(atPath: installedURL.path) == true)

        // 4. buildSafeArguments enforces security prefix, PathGuard containment, and blocks protocol override.
        let inputFile = paths.cacheDir.appendingPathComponent("clip.mp4")
        try Data("fake-mp4".utf8).write(to: inputFile)
        let outputFile = paths.tmpDir.appendingPathComponent("frame.png")

        let args = try ManagedFFmpeg.buildSafeArguments(
            inputFiles: [inputFile],
            extraArguments: ["-frames:v", "1"],
            outputFile: outputFile,
            allowedRoots: [paths.cacheDir]
        )
        #expect(Array(args.prefix(4)) == ["-hide_banner", "-nostdin", "-protocol_whitelist", "file,pipe"])
        #expect(args.contains("-i"))
        #expect(args.contains("-frames:v"))
        #expect(args.last?.hasSuffix("/frame.png") == true)

        // Reject input outside allowed roots.
        let outsideInput = sandbox.appendingPathComponent("outside.mp4")
        try Data("outside".utf8).write(to: outsideInput)
        #expect(throws: KithDomainError.self) {
            _ = try ManagedFFmpeg.buildSafeArguments(
                inputFiles: [outsideInput],
                extraArguments: [],
                outputFile: outputFile,
                allowedRoots: [paths.cacheDir]
            )
        }

        // Reject extraArguments attempting to override -protocol_whitelist.
        #expect(throws: KithDomainError.self) {
            _ = try ManagedFFmpeg.buildSafeArguments(
                inputFiles: [inputFile],
                extraArguments: ["-protocol_whitelist", "file,http,https"],
                outputFile: outputFile,
                allowedRoots: [paths.cacheDir]
            )
        }
        #expect(throws: KithDomainError.self) {
            _ = try ManagedFFmpeg.buildSafeArguments(
                inputFiles: [inputFile],
                extraArguments: ["-protocol_whitelist=file,http"],
                outputFile: outputFile,
                allowedRoots: [paths.cacheDir]
            )
        }

        // Reject leading-dash output filename (option injection).
        let dashOutput = paths.tmpDir.appendingPathComponent("-evil.png")
        #expect(throws: KithDomainError.self) {
            _ = try ManagedFFmpeg.buildSafeArguments(
                inputFiles: [inputFile],
                extraArguments: [],
                outputFile: dashOutput,
                allowedRoots: [paths.cacheDir]
            )
        }
    }
}
