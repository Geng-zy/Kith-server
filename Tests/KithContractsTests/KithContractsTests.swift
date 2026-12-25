// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithContracts
import Testing

@Suite("KithContracts Skeleton")
struct KithContractsTests {
    @Test("Exports stable module identity and protocol version")
    func moduleIdentity() {
        #expect(KithContractsModule.moduleName == "KithContracts")
        #expect(KithContractsModule.protocolVersion == "1.0.0")
    }
}
