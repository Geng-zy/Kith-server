// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithDaemon
import Testing

@Suite("KithDaemon Skeleton")
struct KithDaemonTests {
    @Test("Wires memory, AI, and channels layers in DAG order")
    func daemonWiredModules() {
        let modules = KithDaemonEntry.wiredModules()
        #expect(modules == ["KithMemory", "KithAI", "KithChannels"])
    }
}
