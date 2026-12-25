// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithDaemon
import Testing

@Suite("KithDaemon Skeleton")
struct KithDaemonTests {
    @Test
    func `Wires memory, AI, and channels layers in DAG order`() {
        let modules = KithDaemonEntry.wiredModules()
        #expect(modules == ["KithMemory", "KithAI", "KithChannels"])
    }
}
