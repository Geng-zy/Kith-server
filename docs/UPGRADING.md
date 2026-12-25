# Upgrading, Migrations & Recovery Guide

This document explains version compatibility, GRDB SQLite schema migrations, downgrade protection, corruption self-healing, and backup/rollback procedures for `Kith-server`.

---

## 1. Versioning & Compatibility Policy

- **Semantic Versioning (`MAJOR.MINOR.PATCH`)**:
  - `PATCH`: Bug fixes and security hardening with zero breaking schema or IPC changes.
  - `MINOR`: Backward-compatible feature additions, forward-only database migrations, and additive optional IPC fields.
  - `MAJOR`: Breaking wire protocol or storage layout changes accompanied by explicit migration tooling.
- **IPC Protocol & Signaling Versions**:
  - Local UDS frames carry `DaemonProtocolVersion` (currently `1.0`).
  - WebRTC signaling envelopes carry `WebRTCSignalingSchemaVersion` (currently `v1 = 1`); unknown optional keys are ignored safely, while incompatible schema versions fail decoding explicitly.

---

## 2. Forward-Only SQLite Schema Migrations (`DatabaseMigrations`)

Each character database at `<KITH_ROOT>/data/characters/<character_id>/kith.sqlite` is managed by GRDB v7's sequential `DatabaseMigrator`:

1. Shipped migrations (starting with `v1_initial_schema`, `PRAGMA user_version = 1`) are **never** mutated retroactively.
2. Upgrades append new named migrations (`v2_...`, `v3_...`) that execute inside SQLite transactions and advance `PRAGMA user_version` atomically.
3. On every connection open, `CharacterDatabaseStore` enforces:
   - `PRAGMA journal_mode = WAL;`
   - `PRAGMA synchronous = NORMAL;`
   - `PRAGMA foreign_keys = ON;`
   - `PRAGMA busy_timeout = 5000;`

---

## 3. Downgrade Refusal Protection

Opening a database written by a newer version of `Kith-server` with an older binary could silently corrupt or misinterpret newer columns/tables.

- Before executing any migration, `CharacterDatabaseStore.open` inspects `PRAGMA user_version`.
- If `existingVersion > DatabaseMigrations.currentSchemaVersion`, opening **fails immediately** with `KithDomainError(code: .storagePersistenceFailure, userFacingSummaryKey: "error.memory.schema_downgrade_refused")`.
- The database file is **never modified, migrated, or quarantined** when a downgrade is refused.

To recover from an accidental downgrade, either reinstall the newer `Kith-server` release or restore a backup created by the target older version.

---

## 4. Automatic Corruption Self-Healing & Forensic Preservation

On database open, `CharacterDatabaseStore` runs `PRAGMA quick_check`:

- If SQLite reports `SQLITE_CORRUPT (11)` or `SQLITE_NOTADB (26)` (or `quick_check` returns anything other than `"ok"`):
  1. `CharacterDatabaseStore` atomically renames the entire WAL triplet into forensic quarantine files in the same character directory:
     - `kith.sqlite` → `kith.sqlite.broken-<unix_ts>`
     - `kith.sqlite-wal` → `kith.sqlite-wal.broken-<unix_ts>` (if present)
     - `kith.sqlite-shm` → `kith.sqlite-shm.broken-<unix_ts>` (if present)
  2. A fresh clean SQLite database is created and migrated to `currentSchemaVersion`.
  3. A redacted `.warning` entry is recorded via `KithLogger`, and `recoveredFromCorruption == true` plus `quarantinedEvidencePaths` are surfaced for diagnostics.

> **Never discard `.broken-*` files automatically** until you have verified whether manual SQLite `.recover` extraction or backup restoration is needed.

---

## 5. Rolling Backups & Encrypted Migration Bundles (Planned — Phase 2 Step 16)

Planned Phase 2 Step 16 will complete the end-to-end backup and rollback workflow under `<KITH_ROOT>/backups/`:

- **7-Day Rolling Local Snapshots**: Consistent online snapshots created via SQLite `VACUUM INTO` (safe under active WAL traffic) without stopping `KithDaemon`.
- **Encrypted Migration Bundles**: Portable archive containing character databases, `owner_card.json`, settings, and passphrase-encrypted `secrets.enc` (AES-256-GCM + PBKDF2-HMAC-SHA256) with read-only pre-import verification and automatic pre-restore safety backup.
- **Tombstone Anti-Resurrection**: Restoring or merging older snapshots respects the `memory_deletions` tombstone ledger so physically deleted messages, facts, or traits never reappear.
