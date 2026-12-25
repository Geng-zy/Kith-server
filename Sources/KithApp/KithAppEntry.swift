// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithContracts
import KithCore

/// Native macOS desktop app bootstrap skeleton (strictly isolated from daemon business layers).
@main
public enum KithAppEntry {
    public static func wiredModules() -> [String] {
        [
            KithContractsModule.moduleName,
            KithCoreModule.moduleName,
        ]
    }

    public static func main() {
        let modules = wiredModules().joined(separator: ", ")
        print("KithApp skeleton ready: \(modules)")
    }
}
