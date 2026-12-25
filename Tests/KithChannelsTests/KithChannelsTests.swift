// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithChannels
import Testing

@Suite("KithChannels Skeleton")
struct KithChannelsTests {
    @Test("Links KithCore cleanly")
    func channelsDependencyLink() {
        #expect(KithChannelsModule.moduleName == "KithChannels")
        #expect(KithChannelsModule.coreDependency == "KithCore")
    }
}
