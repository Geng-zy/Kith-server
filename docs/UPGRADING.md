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

## 5. Rolling Backups & Encrypted Migration Bundles

`Kith-server v1.0.0` ships with an end-to-end backup, verification, and rollback workflow rooted under `<KITH_ROOT>/backups/`:

- **7-Day Rolling Local Snapshots (`RollingSnapshotManager`)**: Creates consistent online SQLite snapshots via `VACUUM INTO` (safe under active WAL traffic without stopping `KithDaemon`), automatically prunes snapshots older than the 7-day retention window, and captures dedicated `pre-restore` and `pre-fresh-start` safety baselines before destructive or restore operations.
- **Encrypted Migration Bundles (`EncryptedMigrationArchive`)**: Exports and restores portable `.kma` archives containing character databases, `owner_card.json`, configuration, and passphrase-encrypted secrets (AES-256-GCM + PBKDF2-HMAC-SHA256) with strict Zip-Slip path containment, read-only pre-import verification (`verifyArchive`) that rejects wrong passphrases or tampered archives before mutating local data, and automatic pre-restore safety backups.
- **Tombstone Anti-Resurrection**: Restoring or merging older snapshots respects the `memory_deletions` tombstone ledger so physically deleted messages, facts, or traits never reappear.

---

## 6. Upgrading `Kith-server` Releases (`v1.0.0+`)

- **Non-Intrusive Update Checks (`ReleaseUpdateChecker`)**: `Kith-server` checks GitHub Releases over HTTPS with hop-by-hop `SSRFGuard` validation, strictly ignores draft and prerelease tags, and only surfaces an in-app SemVer update notice when a newer stable release is available. It never executes silent self-updates or background binary downloads.
- **Channel A — GitHub Releases `.dmg`**:
  1. Quit **Kith.app** from the menu bar (which gracefully shuts down `KithDaemon`).
  2. Download the new `Kith-<version>-arm64.dmg` and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/Geng-zy/Kith-server/releases) and verify integrity with `shasum -a 256 -c SHA256SUMS.txt`.
  3. Mount the `.dmg` and replace `/Applications/Kith.app`. All user data and encrypted secrets stored under `<KITH_ROOT>` are preserved automatically and migrated forward on launch.
- **Channel B — Homebrew Tap Cask**:
  ```bash
  brew upgrade --cask kith
  ```
- **Source-Built Release Bundle Verification**: When building `.app` / `.dmg` bundles locally from source via `scripts/package_dmg.sh`, verify all 5 release gates before replacing an existing installation:
  ```bash
  bash scripts/verify_release_bundle.sh \
    --app dist/Kith.app \
    --dmg dist/Kith-<version>-arm64.dmg \
    --checksums dist/SHA256SUMS.txt
  ```
