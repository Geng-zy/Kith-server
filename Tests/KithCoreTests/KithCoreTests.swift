// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithCore
import Testing

@Suite("KithCore Skeleton")
struct KithCoreTests {
    @Test("Links upstream KithContracts cleanly")
    func coreDependencyLink() {
        #expect(KithCoreModule.moduleName == "KithCore")
        #expect(KithCoreModule.upstreamContractsVersion == "1.0.0")
    }
}
