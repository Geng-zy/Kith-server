// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import KithChannels
import Testing

@Suite("KithChannels Skeleton")
struct KithChannelsTests {
    @Test
    func `Links KithCore cleanly`() {
        #expect(KithChannelsModule.moduleName == "KithChannels")
        #expect(KithChannelsModule.coreDependency == "KithCore")
    }
}
