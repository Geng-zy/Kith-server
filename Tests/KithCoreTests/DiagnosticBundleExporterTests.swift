// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts
import KithCore
import Testing

@Suite("ProcessMemoryMetrics & DiagnosticBundleExporter")
struct DiagnosticBundleExporterTests {
    @Test
    func `Captures real Mach TASK_VM_INFO memory footprint without host or user identifiers`() throws {
        let snapshot = try ProcessMemoryMetrics.captureCurrentProcess()
        #expect(snapshot.physFootprintBytes > 0)
        #expect(snapshot.residentBytes > 0)
        #expect(!snapshot.osVersionString.isEmpty)
        #expect(snapshot.osVersionString.split(separator: ".").count == 3)
        #expect(snapshot.architecture == "arm64" || snapshot.architecture == "x86_64")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(snapshot)
        let jsonText = String(bytes: jsonData, encoding: .utf8) ?? ""

        let hostName = ProcessInfo.processInfo.hostName
        let userName = NSUserName()
        #expect(!jsonText.contains(hostName))
        if userName.count >= 2 {
            #expect(!jsonText.localizedCaseInsensitiveContains(userName))
        }
    }

    @Test
    func `Real ditto export and real unzip full-entry scan prove zero secret, path, chat, or sqlite leakage`(
    ) async throws {
        let rootDir = try makeTempRoot()
        defer { cleanupTempRoot(rootDir) }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()

        // Runtime-concatenated synthetic credentials (zero literal tokens in source).
        let syntheticOpenAIKey = ["sk", "proj", "DiagProbe9988776655443322"].joined(separator: "-")
        let syntheticBearerSecret = ["tok", "LiveHeaderSecret44332211"].joined(separator: "_")
        let syntheticBearer = ["Bearer", syntheticBearerSecret].joined(separator: " ")
        let syntheticBotToken = ["bot", "987654321", ":", "AAHdiagProbeTokenXYZ1234567890"].joined()
        let hostHome = NSHomeDirectory()
        let hostUser = NSUserName()
        let userSecretPath = ["/Users", hostUser, "secret", "file.swift"].joined(separator: "/")
        let privateDiaryMarker = "PRIVATE_DIARY_LINE_8899"

        // Write poisoned log files inside logsDir.
        let appLogURL = paths.logsDir.appendingPathComponent("kith.jsonl", isDirectory: false)
        let logLines = [
            "{\"level\":\"info\",\"message\":\"boot ok at \(hostHome)/Desktop auth=\(syntheticOpenAIKey) Authorization: \(syntheticBearer)\"}",
            "{\"level\":\"warning\",\"message\":\"tg=\(syntheticBotToken) src=\(userSecretPath)\"}",
            "{\"level\":\"debug\",\"message_content\":\"\(privateDiaryMarker)\",\"note\":\"must be stripped\"}",
            "{\"level\":\"info\",\"metadata\":{\"user_message\":\"\(privateDiaryMarker)\"},\"message\":\"nested\"}",
        ]
        try Data((logLines.joined(separator: "\n") + "\n").utf8).write(to: appLogURL)

        // Create forbidden files (SQLite DB and secrets.enc) and mix them into logFileURLs.
        let fakeSQLiteURL = paths.logsDir.appendingPathComponent("kith.sqlite", isDirectory: false)
        let fakeSecretsURL = paths.logsDir.appendingPathComponent("secrets.enc", isDirectory: false)
        try Data("SQLITE_SENSITIVE_CONTENT".utf8).write(to: fakeSQLiteURL)
        try Data("ENCRYPTED_SECRETS_BLOB".utf8).write(to: fakeSecretsURL)

        let memorySnapshot = try ProcessMemoryMetrics.captureCurrentProcess(hardwareTierOverride: .compact16GB)
        let leaseSummary = ActiveLeaseSummary(
            items: [
                ActiveLeaseItem(
                    id: "lease-1",
                    kind: .mediaSubprocess,
                    titleKey: "lease.media",
                    detail: "running in \(userSecretPath) key=\(syntheticOpenAIKey)",
                    startedAt: Date(timeIntervalSince1970: 1_760_000_000),
                    isInterruptible: true,
                ),
            ],
            capturedAt: Date(timeIntervalSince1970: 1_760_000_001),
        )
        let subVenvs = [
            UVSubVenvSnapshot(
                kind: .mflux,
                status: .ready,
                venvPath: paths.subVenvDirectory(for: .mflux).path,
                pythonExecutablePath: "\(hostHome)/Library/Python/bin/python3",
                diskUsageBytes: 1024,
                scanEpoch: 1,
            ),
        ]

        let input = DiagnosticBundleInput(
            sanitizedConfigSummary: [
                "provider_endpoint": "https://api.example.com/v1?api_key=\(syntheticOpenAIKey)",
                "bot_token": syntheticBotToken,
                "workspace_hint": userSecretPath,
                "auth_header": "Authorization: \(syntheticBearer)",
            ],
            memorySnapshot: memorySnapshot,
            memoryPressureLevel: .normal,
            uvSubVenvs: subVenvs,
            installedModelNames: ["qwen3-asr-4bit", "path-\(userSecretPath)"],
            externalStorageStatus: "online at \(hostHome)/Volumes/SSD",
            activeLeaseSummary: leaseSummary,
            logFileURLs: [appLogURL, fakeSQLiteURL, fakeSecretsURL],
        )

        let runner = ProcessGroupRunner()
        let exporter = DiagnosticBundleExporter(paths: paths, runner: runner)
        let receipt = try await exporter.export(input: input, createdAt: Date(timeIntervalSince1970: 1_760_000_010))

        #expect(receipt.fileSizeBytes > 0)
        #expect(receipt.skippedNonLogFiles >= 2)
        #expect(receipt.includedEntryNames.contains("manifest.json"))
        #expect(receipt.includedEntryNames.contains("system_profile.json"))
        #expect(receipt.includedEntryNames.contains("runtime_and_models.json"))
        #expect(receipt.includedEntryNames.contains("leases.json"))
        #expect(receipt.includedEntryNames.contains("logs/kith.jsonl"))

        // Verify strict 0600 permissions on exported .zip archive.
        var st = stat()
        #expect(Darwin.lstat(receipt.archiveURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // Verify zero kith-diag-* staging leftovers in paths.tmpDir.
        let tmpChildren = try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path)
        #expect(!tmpChildren.contains { $0.hasPrefix("kith-diag-") })

        // Unzip via real /usr/bin/unzip and scan every extracted file byte-for-byte.
        let inspectDir = rootDir.appendingPathComponent("unzip-inspect", isDirectory: true)
        try FileManager.default.createDirectory(at: inspectDir, withIntermediateDirectories: true)
        let unzipResult = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-q", "-o", receipt.archiveURL.path, "-d", inspectDir.path],
            environment: SubprocessEnvironment(paths: paths),
            timeout: .seconds(15),
        )
        #expect(unzipResult.exitCode == 0)

        let bundleRoot = inspectDir.appendingPathComponent("kith-diagnostic-bundle", isDirectory: true)
        for requiredJSON in ["manifest.json", "system_profile.json", "runtime_and_models.json", "leases.json"] {
            let fileURL = bundleRoot.appendingPathComponent(requiredJSON, isDirectory: false)
            let data = try Data(contentsOf: fileURL)
            let parsed = try JSONSerialization.jsonObject(with: data)
            #expect(parsed is [String: Any])
        }

        let extractedFiles = try collectRegularFiles(under: inspectDir)
        #expect(extractedFiles.count >= 5)

        let sensitiveProbes = [
            syntheticOpenAIKey,
            syntheticBearerSecret,
            syntheticBotToken,
            hostHome,
            userSecretPath,
            privateDiaryMarker,
            "SQLITE_SENSITIVE_CONTENT",
            "ENCRYPTED_SECRETS_BLOB",
        ]

        for fileURL in extractedFiles {
            let nameLower = fileURL.lastPathComponent.lowercased()
            #expect(!nameLower.contains(".sqlite"))
            #expect(nameLower != "secrets.enc")

            let rawData = try Data(contentsOf: fileURL)
            let text = String(bytes: rawData, encoding: .utf8) ?? String(decoding: rawData, as: Unicode.UTF8.self)
            for probe in sensitiveProbes {
                #expect(!text.contains(probe), "Found forbidden probe in \(fileURL.lastPathComponent)")
            }
            if hostUser.count >= 2 {
                #expect(
                    !text.localizedCaseInsensitiveContains(hostUser),
                    "Found host username in \(fileURL.lastPathComponent)",
                )
            }
        }
    }

    @Test
    func `Rejects traversal, leading-dash, and non-zip output paths before invoking ditto`() async throws {
        let rootDir = try makeTempRoot()
        defer { cleanupTempRoot(rootDir) }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let memorySnapshot = try ProcessMemoryMetrics.captureCurrentProcess(hardwareTierOverride: .compact16GB)
        let input = DiagnosticBundleInput(sanitizedConfigSummary: [:], memorySnapshot: memorySnapshot)
        let exporter = DiagnosticBundleExporter(paths: paths)

        let illegalTargets = [
            paths.cacheDir.appendingPathComponent("../evil.zip", isDirectory: false),
            paths.cacheDir.appendingPathComponent("-bad.zip", isDirectory: false),
            paths.cacheDir.appendingPathComponent("report.txt", isDirectory: false),
        ]

        for target in illegalTargets {
            do {
                _ = try await exporter.export(input: input, outputURL: target)
                Issue.record("Expected illegal output URL to be rejected: \(target.lastPathComponent)")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }

        // Verify zero staging directories were created when validation failed up front.
        let tmpChildren = try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path)
        #expect(!tmpChildren.contains { $0.hasPrefix("kith-diag-") })
    }

    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-diag-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanupTempRoot(_ url: URL) {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            // Best-effort temp test directory cleanup.
        }
    }

    private func collectRegularFiles(under root: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true {
                files.append(url)
            }
        }
        return files
    }
}
