// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithAI
import KithChannels
import KithMemory

/// Headless local-UDS daemon bootstrap skeleton.
@main
public enum KithDaemonEntry {
    public static func wiredModules() -> [String] {
        [
            KithMemoryModule.moduleName,
            KithAIModule.moduleName,
            KithChannelsModule.moduleName,
        ]
    }

    public static func main() {
        let modules = wiredModules().joined(separator: ", ")
        print("KithDaemon skeleton ready: \(modules)")
    }
}
