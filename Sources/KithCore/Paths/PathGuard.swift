// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Foundation
import KithContracts

/// Filesystem containment and deletion guard protecting against path traversal,
/// symlink escape, dangling symlink tricks, and macOS APFS case-insensitivity bypasses.
public enum PathGuard: Sendable {
    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private static let protectedPersonalSubdirectories = [
        "Desktop", "Documents", "Downloads", "Library",
        "Pictures", "Movies", "Music", "Public",
    ]

    /// Validates that `candidate` resolves strictly within `allowedRoot`.
    /// Rejects control characters, `..` components, symlink escapes, dangling symlinks,
    /// sibling prefix tricks (`/root_evil` vs `/root`), and APFS case-variant escapes.
    public static func validateContainedURL(
        _ candidate: URL,
        within allowedRoot: URL,
        allowNonexistentLeaf: Bool = true,
    ) throws -> URL {
        try assertNoControlScalars(candidate.path, label: "candidate")
        try assertNoControlScalars(allowedRoot.path, label: "allowedRoot")

        guard !hasParentTraversalComponent(candidate) else {
            throw pathError("Candidate path must not contain '..' traversal components.")
        }

        let canonicalRoot = try resolveRealPath(allowedRoot.path)
        let rootIdentity = try statIdentity(atPath: canonicalRoot, followSymlinks: true)
        let caseSensitive = isVolumeCaseSensitive(atPath: canonicalRoot)

        // Split candidate into deepest existing path (via lstat so dangling symlinks are caught)
        // and any trailing nonexistent path components.
        let (existingPath, trailingComponents) = try splitExistingPrefix(candidate.path)

        if !allowNonexistentLeaf, !trailingComponents.isEmpty {
            throw pathError("Target path does not exist and allowNonexistentLeaf is false.")
        }

        // If `existingPath` is a symlink whose target doesn't exist, `resolveRealPath` will fail cleanly.
        let canonicalExisting = try resolveRealPath(existingPath)
        let existingIdentity = try statIdentity(atPath: canonicalExisting, followSymlinks: true)

        guard isPathContained(canonicalExisting, within: canonicalRoot, caseSensitive: caseSensitive) else {
            throw pathError("Resolved path escapes allowed root boundary.")
        }

        guard isAncestor(rootIdentity, ofRealPath: canonicalExisting, leafIdentity: existingIdentity) else {
            throw pathError("Physical dev:ino ancestor chain does not pass through allowed root.")
        }

        var resultURL = URL(fileURLWithPath: canonicalExisting)
        for component in trailingComponents {
            try assertNoControlScalars(component, label: "path component")
            guard component != ".", component != "..", !component.contains("/"), !component.contains("\\") else {
                throw pathError("Trailing component contains forbidden traversal token.")
            }
            resultURL.appendPathComponent(component)
        }

        return resultURL
    }

    /// Ensures `target` is safe to delete: strictly inside `allowedRoot`, never `allowedRoot` itself,
    /// and never `/` or any macOS system or personal user directory.
    public static func assertSafeForDeletion(
        _ target: URL,
        within allowedRoot: URL,
        fileManager: FileManager = .default,
    ) throws -> URL {
        let validated = try validateContainedURL(
            target,
            within: allowedRoot,
            allowNonexistentLeaf: false,
        )

        let canonicalRoot = try resolveRealPath(allowedRoot.path)
        let rootIdentity = try statIdentity(atPath: canonicalRoot, followSymlinks: true)
        let targetIdentity = try statIdentity(atPath: validated.path, followSymlinks: false)

        guard targetIdentity != rootIdentity else {
            throw pathError("Refusing to delete the allowed root directory itself.")
        }

        let homeURL = fileManager.homeDirectoryForCurrentUser
        let protectedPaths = ["/", "/System", "/Library", "/Applications", "/Volumes", homeURL.path]
            + protectedPersonalSubdirectories.map { homeURL.appendingPathComponent($0, isDirectory: true).path }
        let caseSensitive = isVolumeCaseSensitive(atPath: canonicalRoot)

        for protected in protectedPaths {
            guard let canonicalProtected = resolveRealPathIfExists(protected) else { continue }
            if isSamePath(validated.path, canonicalProtected, caseSensitive: caseSensitive) {
                throw pathError("Refusing to delete protected system or personal directory.")
            }
            if let protectedID = statIdentityIfExists(atPath: canonicalProtected), protectedID == targetIdentity {
                throw pathError("Refusing to delete protected system or personal directory (inode match).")
            }
        }

        return validated
    }

    // MARK: - Helpers

    private static func splitExistingPrefix(_ path: String) throws -> (existing: String, trailing: [String]) {
        var current = (path as NSString).standardizingPath
        if current.isEmpty {
            throw pathError("Candidate path is empty.")
        }

        var trailing: [String] = []
        while true {
            var st = stat()
            if lstat(current, &st) == 0 {
                return (current, trailing.reversed())
            }
            let parent = (current as NSString).deletingLastPathComponent
            let leaf = (current as NSString).lastPathComponent
            if parent == current || parent.isEmpty {
                throw pathError("Unable to locate any existing ancestor for candidate path.")
            }
            trailing.append(leaf)
            current = parent
        }
    }

    private static func resolveRealPath(_ path: String) throws -> String {
        guard let resolvedPointer = Darwin.realpath(path, nil) else {
            let errCode = errno
            throw pathError("Failed to resolve canonical path (errno=\(errCode)).")
        }
        defer { free(resolvedPointer) }
        return String(cString: resolvedPointer)
    }

    private static func resolveRealPathIfExists(_ path: String) -> String? {
        guard let resolvedPointer = Darwin.realpath(path, nil) else {
            return nil
        }
        defer { free(resolvedPointer) }
        return String(cString: resolvedPointer)
    }

    private static func statIdentity(atPath path: String, followSymlinks: Bool) throws -> FileIdentity {
        var st = stat()
        let rc = followSymlinks ? stat(path, &st) : lstat(path, &st)
        guard rc == 0 else {
            throw pathError("Failed to stat path (errno=\(errno)).")
        }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
    }

    private static func statIdentityIfExists(atPath path: String) -> FileIdentity? {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return nil
        }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
    }

    private static func isAncestor(
        _ ancestor: FileIdentity,
        ofRealPath realPath: String,
        leafIdentity: FileIdentity,
    ) -> Bool {
        if leafIdentity == ancestor {
            return true
        }
        var current = realPath
        while true {
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty {
                return false
            }
            if let parentID = statIdentityIfExists(atPath: parent), parentID == ancestor {
                return true
            }
            current = parent
        }
    }

    private static func isVolumeCaseSensitive(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            let values = try url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            return values.volumeSupportsCaseSensitiveNames ?? false
        } catch {
            // Default to case-insensitive comparison on macOS if volume metadata is unavailable.
            return false
        }
    }

    private static func normalize(_ path: String, caseSensitive: Bool) -> String {
        var normalized = path.precomposedStringWithCanonicalMapping
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return caseSensitive ? normalized : normalized.lowercased()
    }

    private static func isSamePath(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Bool {
        normalize(lhs, caseSensitive: caseSensitive) == normalize(rhs, caseSensitive: caseSensitive)
    }

    private static func isPathContained(_ candidate: String, within root: String, caseSensitive: Bool) -> Bool {
        let normCandidate = normalize(candidate, caseSensitive: caseSensitive)
        let normRoot = normalize(root, caseSensitive: caseSensitive)
        if normCandidate == normRoot {
            return true
        }
        if normRoot == "/" {
            return normCandidate.hasPrefix("/")
        }
        return normCandidate.hasPrefix(normRoot + "/")
    }

    private static func hasParentTraversalComponent(_ url: URL) -> Bool {
        url.path.split(separator: "/").contains("..")
    }

    private static func assertNoControlScalars(_ text: String, label: String) throws {
        let hasControl = text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
        guard !hasControl else {
            throw pathError("\(label) contains forbidden control characters.")
        }
    }

    private static func pathError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securityPathTraversal,
            userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: detail,
        )
    }
}
