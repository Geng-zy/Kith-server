// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import GRDB
import KithCore

/// Layer 2a persistence & memory engine module metadata.
public enum KithMemoryModule: Sendable {
    public static let moduleName = "KithMemory"
    public static let coreDependency = KithCoreModule.moduleName

    /// Opens an isolated in-memory GRDB database queue for smoke verification.
    public static func makeInMemoryProbeQueue() throws -> DatabaseQueue {
        try DatabaseQueue()
    }
}
