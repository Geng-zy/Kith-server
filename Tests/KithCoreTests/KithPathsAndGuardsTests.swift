// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import KithCore
import Testing

@Suite("KithPaths, PathGuard & ExternalVolumeGuard")
struct KithPathsAndGuardsTests {
    private func makeSandboxDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-core-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func cleanup(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Issue.record("Failed to clean up temporary test directory: \(error)")
            }
        }
    }

    // MARK: - KithPaths

    @Test("KithPaths creates core directory tree with 0700 permissions and does not create external models root")
    func kithPathsCoreDirectoriesAndPermissions() throws {
        let sandbox = try makeSandboxDirectory()
        defer { cleanup(sandbox) }

        let root = sandbox.appendingPathComponent("kith-root", isDirectory: true)
        let missingExternalModels = sandbox.appendingPathComponent("unmounted-ssd/models", isDirectory: true)
        let paths = KithPaths(rootURL: root, modelsRootURL: missingExternalModels)

        try paths.ensureCoreDirectories()

        let fm = FileManager.default
        let expectedLocalDirs = [
            paths.configDir,
            paths.dataDir,
            paths.sharedDataDir,
            paths.charactersDir,
            paths.runtimeDir,
            paths.managedBinDir,
            paths.uvRootDir,
            paths.uvCacheDir,
            paths.uvPythonInstallDir,
            paths.venvsDir,
            paths.sandboxHomeDir,
            paths.sandboxConfigDir,
            paths.cacheDir,
            paths.tmpDir,
            paths.xdgCacheDir,
            paths.logsDir,
            paths.backupsDir,
        ]
        for dir in expectedLocalDirs {
            var isDir: ObjCBool = false
            #expect(fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue)
        }

        // External models root must NOT be created blindly when usesExternalModelsRoot is true.
        #expect(paths.usesExternalModelsRoot == true)
        #expect(fm.fileExists(atPath: missingExternalModels.path) == false)

        // Sensitive directories must enforce POSIX 0700.
        for sensitiveDir in [paths.configDir, paths.runtimeDir, paths.dataDir] {
            let attrs = try fm.attributesOfItem(atPath: sensitiveDir.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            #expect(perms == 0o700)
        }

        // Valid identifiers resolve cleanly under characters/ and venvs/.
        let charDir = try paths.characterDirectory(for: "char_luna_01")
        #expect(charDir.lastPathComponent == "char_luna_01")
        let venvDir = try paths.venvDirectory(named: "venv-mflux")
        #expect(venvDir.lastPathComponent == "venv-mflux")
    }

    @Test("KithPaths rejects malformed characterID and venvName traversal payloads")
    func kithPathsRejectsMalformedIdentifiers() throws {
        let sandbox = try makeSandboxDirectory()
        defer { cleanup(sandbox) }

        let paths = KithPaths(rootURL: sandbox)
        let badIDs = [
            "",
            ".",
            "..",
            "../pwn",
            "a/b",
            "a\\b",
            "foo..bar",
            "name\nnewline",
            "name\u{0000}nul",
            "has space",
        ]

        for bad in badIDs {
            #expect(throws: KithDomainError.self) {
                _ = try paths.characterDirectory(for: bad)
            }
            #expect(throws: KithDomainError.self) {
                _ = try paths.venvDirectory(named: bad)
            }
        }
    }

    // MARK: - PathGuard

    @Test("PathGuard blocks symlink escapes, dangling symlinks, sibling prefix tricks, and '..' traversal")
    func pathGuardContainmentSecurity() throws {
        let sandbox = try makeSandboxDirectory()
        defer { cleanup(sandbox) }

        let fm = FileManager.default
        let allowedRoot = sandbox.appendingPathComponent("root", isDirectory: true)
        let siblingEvil = sandbox.appendingPathComponent("root_evil", isDirectory: true)
        let outsideDir = sandbox.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: allowedRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingEvil, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let outsideSecret = outsideDir.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideSecret)

        let siblingFile = siblingEvil.appendingPathComponent("payload.txt")
        try Data("evil".utf8).write(to: siblingFile)

        // Create a symlink inside allowedRoot pointing outside allowedRoot.
        let escapeSymlink = allowedRoot.appendingPathComponent("escape_link")
        try fm.createSymbolicLink(at: escapeSymlink, withDestinationURL: outsideSecret)

        // Create a dangling symlink inside allowedRoot pointing outside.
        let danglingSymlink = allowedRoot.appendingPathComponent("dangling_link")
        try fm.createSymbolicLink(
            at: danglingSymlink,
            withDestinationURL: outsideDir.appendingPathComponent("does_not_exist.txt")
        )

        // 1. Symlink escape must be rejected.
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.validateContainedURL(escapeSymlink, within: allowedRoot, allowNonexistentLeaf: false)
        }

        // 2. Dangling symlink must be rejected even when allowNonexistentLeaf is true.
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.validateContainedURL(danglingSymlink, within: allowedRoot, allowNonexistentLeaf: true)
        }

        // 3. Sibling prefix directory (/root_evil vs /root) must be rejected.
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.validateContainedURL(siblingFile, within: allowedRoot, allowNonexistentLeaf: false)
        }

        // 4. Explicit '..' traversal must be rejected.
        let dotDotEscape = URL(fileURLWithPath: allowedRoot.path + "/../outside/secret.txt")
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.validateContainedURL(dotDotEscape, within: allowedRoot, allowNonexistentLeaf: true)
        }

        // 5. Nonexistent leaf inside allowedRoot: allowed when allowNonexistentLeaf == true, rejected when false.
        let futureFile = allowedRoot.appendingPathComponent("subdir/new-note.json")
        let validatedFuture = try PathGuard.validateContainedURL(
            futureFile,
            within: allowedRoot,
            allowNonexistentLeaf: true
        )
        #expect(validatedFuture.lastPathComponent == "new-note.json")

        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.validateContainedURL(futureFile, within: allowedRoot, allowNonexistentLeaf: false)
        }
    }

    @Test("PathGuard assertSafeForDeletion blocks allowedRoot itself, system dirs, and personal directories")
    func pathGuardDeletionSafety() throws {
        let sandbox = try makeSandboxDirectory()
        defer { cleanup(sandbox) }

        let fm = FileManager.default
        let allowedRoot = sandbox.appendingPathComponent("deletable-root", isDirectory: true)
        try fm.createDirectory(at: allowedRoot, withIntermediateDirectories: true)

        let childFile = allowedRoot.appendingPathComponent("temp.bin")
        try Data("ok".utf8).write(to: childFile)

        // Deleting a real child inside allowedRoot succeeds.
        let safeChild = try PathGuard.assertSafeForDeletion(childFile, within: allowedRoot)
        #expect(safeChild.lastPathComponent == "temp.bin")

        // Deleting allowedRoot itself must be refused.
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.assertSafeForDeletion(allowedRoot, within: allowedRoot)
        }

        // Deleting '/' or '/System' must be refused even if allowedRoot is '/'.
        let fsRoot = URL(fileURLWithPath: "/")
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.assertSafeForDeletion(fsRoot, within: fsRoot)
        }
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.assertSafeForDeletion(URL(fileURLWithPath: "/System"), within: fsRoot)
        }

        // Deleting user home or personal Desktop directory must be refused.
        let home = fm.homeDirectoryForCurrentUser
        #expect(throws: KithDomainError.self) {
            _ = try PathGuard.assertSafeForDeletion(home, within: fsRoot)
        }
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        if fm.fileExists(atPath: desktop.path) {
            #expect(throws: KithDomainError.self) {
                _ = try PathGuard.assertSafeForDeletion(desktop, within: home)
            }
        }
    }

    // MARK: - ExternalVolumeGuard

    @Test("ExternalVolumeGuard handles full mount, unplug, tamper, and remount lifecycle without recreating missing root")
    func externalVolumeFullLifecycle() throws {
        let sandbox = try makeSandboxDirectory()
        defer { cleanup(sandbox) }

        let fm = FileManager.default
        let volumeRoot = sandbox.appendingPathComponent("external-ssd-models", isDirectory: true)

        // Initializing a nonexistent external directory must fail (never silently create).
        #expect(throws: KithDomainError.self) {
            _ = try ExternalVolumeGuard.initializeExternalVolume(at: volumeRoot)
        }
        #expect(fm.fileExists(atPath: volumeRoot.path) == false)

        // Local storage (no expected external UUID) evaluates to .localReady.
        let localState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: volumeRoot,
            expectedExternalSentinelUUID: nil
        )
        #expect(localState == .localReady(root: volumeRoot.standardizedFileURL))
        #expect(localState.ipcVolumeStatus == .internalStorage)

        // Mount directory and initialize sentinel.
        try fm.createDirectory(at: volumeRoot, withIntermediateDirectories: true)
        let sentinel = try ExternalVolumeGuard.initializeExternalVolume(at: volumeRoot)

        let readyState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: volumeRoot,
            expectedExternalSentinelUUID: sentinel.uuid
        )
        #expect(readyState == .externalReady(root: volumeRoot.standardizedFileURL, sentinelUUID: sentinel.uuid))
        #expect(readyState.ipcVolumeStatus == .mounted(volumeID: sentinel.uuid.uuidString))

        // Backup sentinel data, then remove volume directory to simulate physical SSD disconnect.
        let sentinelURL = volumeRoot.appendingPathComponent(ExternalVolumeGuard.sentinelFileName)
        let originalSentinelData = try Data(contentsOf: sentinelURL)
        try fm.removeItem(at: volumeRoot)

        let offlineMissingState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: volumeRoot,
            expectedExternalSentinelUUID: sentinel.uuid
        )
        #expect(
            offlineMissingState == .externalVolumeOffline(
                expectedRoot: volumeRoot.standardizedFileURL,
                expectedUUID: sentinel.uuid,
                reasonCode: "volume_root_missing"
            )
        )
        #expect(offlineMissingState.ipcVolumeStatus == .offlineReadOnly(expectedVolumeID: sentinel.uuid.uuidString))
        // Crucially: evaluating offline state must NEVER recreate the unmounted directory.
        #expect(fm.fileExists(atPath: volumeRoot.path) == false)

        // Remount with a tampered sentinel UUID -> must remain offline.
        try fm.createDirectory(at: volumeRoot, withIntermediateDirectories: true)
        _ = try ExternalVolumeGuard.initializeExternalVolume(at: volumeRoot)
        let tamperedState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: volumeRoot,
            expectedExternalSentinelUUID: sentinel.uuid
        )
        #expect(
            tamperedState == .externalVolumeOffline(
                expectedRoot: volumeRoot.standardizedFileURL,
                expectedUUID: sentinel.uuid,
                reasonCode: "sentinel_uuid_mismatch"
            )
        )

        // Restore original sentinel -> automatically recovers to .externalReady.
        try originalSentinelData.write(to: sentinelURL, options: [.atomic])
        let recoveredState = ExternalVolumeGuard.evaluateStorageState(
            modelsRoot: volumeRoot,
            expectedExternalSentinelUUID: sentinel.uuid
        )
        #expect(recoveredState == .externalReady(root: volumeRoot.standardizedFileURL, sentinelUUID: sentinel.uuid))
    }
}
