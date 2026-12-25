// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB

/// Sequential GRDB v7 schema migrations for per-character isolated SQLite stores.
/// Never mutate a previously shipped migration; append new versioned migrations only.
public enum DatabaseMigrations: Sendable {
    public static let currentSchemaVersion: Int32 = 1

    public static let coreTableNames: [String] = [
        "messages",
        "memory_facts",
        "memory_entities",
        "memory_edges",
        "memory_deletions",
        "persona_dynamic_traits",
        "persona_snapshots",
        "evolution_state",
        "scheduled_tasks",
    ]

    public static let ftsTableName = "memory_facts_fts"

    public static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial_schema") { db in
            // 1. Cross-channel unified message timeline
            try db.execute(sql: """
                CREATE TABLE messages (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    channel_entity_id TEXT NOT NULL,
                    sender_id TEXT NOT NULL,
                    is_from_owner INTEGER NOT NULL CHECK (is_from_owner IN (0, 1)),
                    direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),
                    body TEXT NOT NULL,
                    is_recalled INTEGER NOT NULL DEFAULT 0 CHECK (is_recalled IN (0, 1)),
                    is_incognito INTEGER NOT NULL DEFAULT 0 CHECK (is_incognito IN (0, 1)),
                    created_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_messages_char_time
                ON messages(character_id, created_at DESC)
                """)

            // 2. Four-layer timeline memory facts + same-table Float32 vector blob
            try db.execute(sql: """
                CREATE TABLE memory_facts (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    layer TEXT NOT NULL CHECK (layer IN ('episodic', 'semantic', 'seed', 'relation')),
                    subject_kind TEXT NOT NULL CHECK (subject_kind IN ('owner', 'self', 'third_party')),
                    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
                    gist TEXT NOT NULL,
                    public_summary TEXT,
                    segmented_text TEXT NOT NULL,
                    source_message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
                    valid_from INTEGER NOT NULL,
                    valid_until INTEGER,
                    importance REAL NOT NULL DEFAULT 0.5,
                    evidence_days INTEGER NOT NULL DEFAULT 1,
                    embedding BLOB,
                    embedding_space_hash TEXT,
                    embedding_dim INTEGER,
                    updated_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_facts_char_scope_valid
                ON memory_facts(character_id, audience_scope, valid_until)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_facts_source_msg
                ON memory_facts(source_message_id)
                WHERE source_message_id IS NOT NULL
                """)

            // 2b. NLTokenizer-backed FTS5 inverted index + cascade/update sync triggers
            try db.execute(sql: """
                CREATE VIRTUAL TABLE memory_facts_fts USING fts5(
                    fact_id UNINDEXED,
                    character_id UNINDEXED,
                    segmented_text,
                    tokenize = 'unicode61 remove_diacritics 2'
                )
                """)
            try db.execute(sql: """
                CREATE TRIGGER trg_memory_facts_ad
                AFTER DELETE ON memory_facts
                BEGIN
                    DELETE FROM memory_facts_fts WHERE fact_id = OLD.id;
                END
                """)
            try db.execute(sql: """
                CREATE TRIGGER trg_memory_facts_au
                AFTER UPDATE OF segmented_text ON memory_facts
                BEGIN
                    DELETE FROM memory_facts_fts WHERE fact_id = OLD.id;
                    INSERT INTO memory_facts_fts (fact_id, character_id, segmented_text)
                    VALUES (NEW.id, NEW.character_id, NEW.segmented_text);
                END
                """)

            // 3. Lightweight memory entity nodes
            try db.execute(sql: """
                CREATE TABLE memory_entities (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    canonical_name TEXT NOT NULL,
                    entity_type TEXT NOT NULL,
                    aliases_text TEXT NOT NULL DEFAULT '',
                    updated_at INTEGER NOT NULL,
                    UNIQUE(character_id, canonical_name)
                )
                """)

            // 4. 1-2 hop associative graph edges
            try db.execute(sql: """
                CREATE TABLE memory_edges (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    from_entity_id TEXT NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
                    to_entity_id TEXT NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
                    relation TEXT NOT NULL,
                    fact_id TEXT NOT NULL REFERENCES memory_facts(id) ON DELETE CASCADE,
                    source_message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
                    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
                    weight REAL NOT NULL DEFAULT 1.0
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_edges_from
                ON memory_edges(character_id, from_entity_id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_edges_fact
                ON memory_edges(fact_id)
                """)

            // 5. Physical deletion tombstone ledger (prevents backup/snapshot resurrection)
            try db.execute(sql: """
                CREATE TABLE memory_deletions (
                    tombstone_id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    target_kind TEXT NOT NULL CHECK (target_kind IN ('message', 'fact', 'trait')),
                    target_id TEXT NOT NULL,
                    deleted_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_deletions_target
                ON memory_deletions(character_id, target_kind, target_id)
                """)

            // 6. Evolvable structured relationship & interaction dynamics layer
            try db.execute(sql: """
                CREATE TABLE persona_dynamic_traits (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    dimension TEXT NOT NULL CHECK (dimension IN (
                        'addressing', 'speech_quirks', 'boundaries', 'shared_lore_moments', 'warmth_tone'
                    )),
                    content TEXT NOT NULL,
                    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
                    is_pinned INTEGER NOT NULL DEFAULT 0 CHECK (is_pinned IN (0, 1)),
                    source_message_id TEXT REFERENCES messages(id) ON DELETE SET NULL,
                    source_evolution_id TEXT,
                    updated_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_traits_char_dim
                ON persona_dynamic_traits(character_id, dimension)
                """)

            // 7. Full-version persona dynamic layer snapshots (for one-click rollback)
            try db.execute(sql: """
                CREATE TABLE persona_snapshots (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    version_number INTEGER NOT NULL,
                    traits_json TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    UNIQUE(character_id, version_number)
                )
                """)

            // 8. Persistent personality evolution state & independent watermark
            try db.execute(sql: """
                CREATE TABLE evolution_state (
                    character_id TEXT PRIMARY KEY NOT NULL,
                    turns_since_evolution INTEGER NOT NULL DEFAULT 0,
                    last_evolved_at INTEGER,
                    last_reviewed_message_id TEXT,
                    pending_review INTEGER NOT NULL DEFAULT 0 CHECK (pending_review IN (0, 1)),
                    unread_growth_dot INTEGER NOT NULL DEFAULT 0 CHECK (unread_growth_dot IN (0, 1)),
                    updated_at INTEGER NOT NULL
                )
                """)

            // 9. Unified SQLite alarms & natural-backoff proactive followups
            try db.execute(sql: """
                CREATE TABLE scheduled_tasks (
                    id TEXT PRIMARY KEY NOT NULL,
                    character_id TEXT NOT NULL,
                    channel_entity_id TEXT NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('alarm', 'followup')),
                    prompt_or_text TEXT NOT NULL,
                    fallback_text TEXT NOT NULL,
                    fire_at INTEGER NOT NULL,
                    status TEXT NOT NULL CHECK (status IN ('pending', 'sending', 'sent', 'uncertain', 'cancelled')),
                    backoff_level INTEGER NOT NULL DEFAULT 0,
                    created_by_owner INTEGER NOT NULL CHECK (created_by_owner IN (0, 1)),
                    updated_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX idx_tasks_due
                ON scheduled_tasks(character_id, status, fire_at)
                """)

            try db.execute(sql: "PRAGMA user_version = \(Self.currentSchemaVersion)")
        }

        return migrator
    }
}
