// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import GRDB
import KithMemory
import Testing

@Suite("KithMemory Skeleton")
struct KithMemoryTests {
    @Test("Executes real in-memory GRDB parameterized SQLite write and read")
    func inMemoryGRDBRoundTrip() throws {
        let dbQueue = try KithMemoryModule.makeInMemoryProbeQueue()

        try dbQueue.write { db in
            try db.execute(
                sql: """
                CREATE TABLE kith_smoke_kv (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                )
                """
            )
            try db.execute(
                sql: "INSERT INTO kith_smoke_kv (key, value) VALUES (?, ?)",
                arguments: ["phase", "phase1-step5"]
            )
        }

        let fetched = try dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM kith_smoke_kv WHERE key = ?",
                arguments: ["phase"]
            )
        }

        #expect(KithMemoryModule.coreDependency == "KithCore")
        #expect(fetched == "phase1-step5")
    }
}
