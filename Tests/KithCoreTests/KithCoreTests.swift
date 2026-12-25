// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithCore
import Testing

@Suite("KithCore Skeleton")
struct KithCoreTests {
    @Test
    func `Links upstream KithContracts cleanly`() {
        #expect(KithCoreModule.moduleName == "KithCore")
        #expect(KithCoreModule.upstreamContractsVersion == "1.0.0")
    }
}
