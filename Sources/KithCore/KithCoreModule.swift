// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithContracts

/// Layer 1 runtime foundation module metadata.
public enum KithCoreModule: Sendable {
    public static let moduleName = "KithCore"
    public static let upstreamContractsVersion = KithContractsModule.protocolVersion
}
