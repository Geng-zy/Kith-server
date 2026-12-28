# Changelog

All notable changes to `Kith-server` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Phase 0 — Repository Governance & Stable Dependency Lock**:
  - Established public repository governance (`AGENTS.md`, `LICENSE` under `LicenseRef-MITNC-1.0`, `THIRD_PARTY_NOTICES.md`), completed 127/127 legacy audit batches, froze the slimmed v1.0 architecture blueprint (`kith_build_blueprint.md`), and locked exact stable dependencies (`mlx-swift 0.33.1`, `mlx-swift-lm 3.33.0`, `mlx-audio-swift 0.2.2`, `GRDB.swift 7.12.1`).
- **Phase 1 — 7-Module Core Foundation (`KithContracts`, `KithCore`, `KithDaemon`, `KithApp`)**:
  - 7-module acyclic SwiftPM layout (`swift-tools-version: 6.3`, Swift 6 strict concurrency) with strict `KithApp` isolation and mandatory `scripts/ci_guard.sh` + `scripts/xcode_test_gate.sh` (verifying `mlx-swift_Cmlx.bundle` & compiled `default.metallib`).
  - `KithContracts`: pure `Sendable` DTOs (`ChannelEntityID`, `ChannelCaps`, `DeliveryOutcome`, `SecretPatchValue` / `@SecretPatchField`, `HardwareMemoryTier`, `HardwareMemoryBudget`, `ToolSecurityTier`, `DaemonIPCFrame`, `KithDomainError`), 3 internal protocols (`ChannelAdapter`, `LLMProvider`, `AvatarRenderer`), and forward-compatible WebRTC audio-track signaling contracts (`WebRTCAudioTrackSignal`, `WebRTCSessionDescription`, `WebRTCICECandidate`).
  - `KithCore/Paths`: single-root `KithPaths`, APFS-aware `PathGuard` (symlink/traversal & safe-deletion protection), and `ExternalVolumeGuard` (`.kith-volume-sentinel.json` offline read-only fallback).
  - `KithCore/Process`: `SubprocessEnvironment` (10 protected env vars including `HUGGINGFACE_HUB_CACHE`, `SubprocessProxyConfig` with `ALL_PROXY`, and `SubprocessMirrorConfig` ordered fallback presets), `ProcessGroupRunner` (`posix_spawn` + `POSIX_SPAWN_SETPGROUP` + `-pgid` grandchild reaping), and `ManagedFFmpeg` (SHA-256 atomic installer & `-protocol_whitelist file,pipe` argument builder).
  - `KithCore/Security & Logging`: dual-track `SecretStore` (`KeychainSecretStore` + `0600` AES-256-GCM / PBKDF2 `EncryptedFileSecretStore`), `EndpointBoundSecretManager` endpoint-change key wipe, 4-priority `LogRedactor`, rotating `0600` `KithLogger`, and full IPv4/IPv6 `SSRFGuard` (with proxy Fake-IP `198.18.0.0/15` allowlist & cross-origin redirect header stripping).
  - `KithCore/System & IPC`: 3-tier `HardwareMemoryGovernor`, `PowerKeepaliveController` (IOKit `IOPMAssertion` + `ProcessInfoAppNapBackend` App Nap suppression + low-battery deferral with voice exemption), `LoginItemController` (`SMAppService.mainApp`), `UDSFrameCodec` / `DaemonPIDLock` (`flock`) / `LocalUDSServer` / `LocalUDSClient`, `DaemonSupervisor` crash auto-recovery & circuit breaker, `KithDaemonRuntime`, and `AppActivationCoordinator`.
  - macOS distribution templates & engineering docs: `Config/Info.plist`, `Config/Entitlements/*.entitlements`, `scripts/setup_dev_signing.sh`, and 7 living engineering documents (`README.md`, `ARCHITECTURE.md`, `docs/API.md`, `docs/CONFIG.md`, `CHANGELOG.md`, `docs/UPGRADING.md`, `docs/DEV_SIGNING.md`).
- **Phase 2 (Step 11) — Isolated Per-Character GRDB v7 Memory Store, FTS5 & Static C Vector Engine**:
  - `DatabaseMigrations` (`v1_initial_schema` with 9 normalized tables, `memory_facts_fts` FTS5 virtual table, and `trg_memory_facts_ad`/`trg_memory_facts_au` sync triggers), `CharacterDatabaseStore` (per-character physical isolation, WAL, `user_version` downgrade refusal, `.broken-*` triplet corruption recovery), `OwnerCardStore` (`0600` atomic JSON), and `NLTokenizerSegmenter` (CJK/multilingual word segmentation & safe `OR`/`AND` FTS5 query builder).
  - `CSQLiteVec` & `VectorIndexBackend`: statically compiled pure C `asg017/sqlite-vec v0.1.9` (per-connection `sqlite3_vec_init` via GRDB `Configuration.prepareDatabase` + native Float32 `vec_distance_cosine`), `VectorEncoding` (L2 normalization, Float32 LE codec, NaN/Infinity/zero-norm rejection, exact `Double` cosine reference), `VectorSpaceFingerprint` (`SHA256(endpoint + "\0" + model)` isolation), and nonnegative cosine precision gate (`< 1e-3`).
- **Phase 2 (Step 12a) — Colloquial Timeline Parser, Privacy-Safe Entity Graph & Embedding Guard**:
  - `TimelineParser`: deterministic Chinese colloquial relative time window resolver supporting per-character IANA time zones, `04:00` late-night logical day rollover, and noon-anchored DST-safe calendar arithmetic.
  - `EntityGraphTraverser`: 500-item chunked 1–2 hop bidirectional entity graph traversal with SQL-level `audience_scope` double-enforcement on both `memory_edges` and `memory_facts` at every hop.
  - `EmbeddingProvider` / `RerankerProvider` pure `Sendable` injection protocols and `EmbeddingProviderGuard` actor (4s remote hard timeout with cancellation, 30min HTTP `401`/`402`/`403` cooldown, credential-change cooldown reset, and `factsNeedingReindex` batch scanner).
- **Phase 2 (Step 12b) — Four-Channel Hybrid Retriever & Zero-Network Voice Prefetcher**:
  - `HybridRetriever`: four-channel parallel recall (FTS5 with `0.25` stopword downweight + Float32 `sqlite-vec` cosine + 1–2 hop privacy-safe graph + DST-safe colloquial timeline), short follow-up `contextCue` expansion, RRF fusion (`k = 60`), `0.6x` expired-fact downweighting, importance/evidence-day salience scaling, optional guarded reranking, and 500-chunk SQL privacy-checked hydration.
  - `VoicePrefetcher`: bounded in-memory hot cache, strict zero-external-network voice read path (hard-blocking any `isLocal == false` provider), and non-blocking FIFO post-turn memory write queue.
- **Phase 2 (Step 13a) — Privacy Firewall, 2h Auto-Exit Incognito & Transactional Regret Cleanup**:
  - `MemoryPrivacyGuard`: Unicode NFKC + `\p{Cf}` zero-width normalized sensitive blocking (API keys, private keys, passwords/OTPs, 18-digit IDs, Luhn-verified bank cards), bidirectional prompt-tag sanitization, non-owner group write & rule-injection guardrails, and cross-session `publicSummary` redaction.
  - `IncognitoController`: per-character incognito session actor with deterministic 2-hour idle auto-exit (`.autoExitedAfterIdle`).
  - `RegretCascadeCleaner`: single-transaction `.physicalDelete` / `.softRecall` cascade purger across `memory_facts`, `memory_facts_fts`, `sqlite-vec` embeddings, and `memory_edges` with idempotent `memory_deletions` tombstone recording, plus single-fact undo.
- **Phase 2 (Step 13b) — `MemoryIngestor` Write Governance & Anti-Hallucination Pipeline**:
  - `MemoryIngestor`: transactional write pipeline combining sensitive/authority pre-checks, recall/incognito/tombstone `unchanged()` guard, timeline-preserving `valid_until` corrections, `sim >= 0.90` vector deduplication with `04:00` logical-day dual-day semantic promotion (`seed` exempt), and `updateFactGist` automatic embedding invalidation + FTS5 trigger sync.
- **Phase 2 (Step 14a) — 5D Dynamic Persona Layer, Auto-Pinning & Tombstone-Filtered Snapshot Rollback**:
  - `EvolutionModels`: `PersonaTraitDimension` (5 structured relationship/interaction dimensions), `EvolutionPacingPreset` (`off`/`slow`/`natural`/`fast`), `EvolutionApplyMode` (`autoApply`/`requireApproval`), `PersonaDynamicTrait`, `PersonaSnapshotRecord`, `EvolutionStateRecord`, `PersonaEvolutionProposal`, plus decoupled `PersonaReviewProvider` and `EvolutionBudgetChecker` protocols.
  - `PersonaSnapshotStore`: transactional CRUD with manual-edit auto-pinning (`is_pinned = 1`), `MemoryPrivacyGuard` filtering, single-cycle amplitude cap (`<= 3` changes) + pin protection + baseline/versioned snapshots (`persona_snapshots`) + `unread_growth_dot` management, `'trait'` deletion tombstones, and tombstone-filtered one-click `rollbackToSnapshot`.
- **Phase 2 (Step 14b) — Serialized Evolution Engine & Deterministic `replayMind` Harness**:
  - `MindMaintenanceActor`: per-character FIFO serialization (`runSerialized` with cancellation-safe queueing, non-blocking `tryRunExclusive`, `isBusy`).
  - `PersonalityEvolutionEngine`: SQLite-persistent turn/interval/pending evolution scheduler eliminating all 6 legacy failure modes (incognito skip, restart catch-up, independent `EvolutionBudgetChecker` preserving watermarks on budget exhaustion, full 1v1 owner visibility, `.autoApply`/`.requireApproval` + `approveProposal`/`rejectProposal`).
  - `ReplayMindHarness`: zero-`Task.sleep` deterministic multi-day replay runner verifying real WAL persistence, restart recovery, pin protection, amplitude caps, and tombstone-filtered rollback.
- **Phase 2 (Step 15) — Unified SQLite Alarms, DST-Safe Quiet Hours & Natural-Backoff Followup Scheduler**:
  - `ReminderTimeParser`: DST-safe parser for relative (`+15m`, `30分钟后`, `半小时后`, `1小时30分钟后`, `3天后`) and absolute (`今天/明天/后天 HH:mm`, `YYYY-MM-DD HH:mm`, `M月D日 HH:mm`, next-day rollover `HH:mm`) schedules with strict `[10s, 365d]` bounds.
  - `ScheduledTaskStore`: unified SQLite repository enforcing non-owner cross-chat blocking, per-channel (`10`) and per-character (`50`) pending quotas, disambiguated keyword cancellation, atomic `claimDueTasks` (`pending -> sending`), `requeueSendingTask`/`cancelSendingTask`/`cancelPendingFollowups`, `markSent`/`markUncertain`, and crash-recovery `recoverStaleSendingOnStartup` (`sending -> uncertain`, never auto-resent).
  - `QuietHoursWindow` & `FollowupScheduler`: cross-midnight DST-safe quiet hours (`allowsUserInitiatedChat` always `true`), 3s speech-generation timeout falling back to `fallback_text`, `[沉默]` abstention without backoff penalty, `1x -> 2x -> 4x -> 8x` capped anti-nag backoff, and reconnect-safe `resetMisses`.
- **Phase 2 (Step 16) — Rolling `VACUUM INTO` Snapshots, Fresh Start & Encrypted Migration Archives**:
  - `CharacterDatabaseStore`: added `writeWithoutTransaction` (for non-transactional `PRAGMA wal_checkpoint` / `VACUUM INTO`) and `close()`.
  - `RollingSnapshotManager`: `PRAGMA wal_checkpoint(TRUNCATE)` + parameterized `VACUUM INTO ?` single-file `0600` snapshots verified via read-only `PRAGMA quick_check`, with 7-day `.daily` pruning that strictly exempts `pre-restore-*` and `pre-fresh-start-*` safety baselines.
  - `FreshStartService`: mandates a `pre-fresh-start` safety snapshot before atomically wiping 8 runtime tables + verifying `memory_facts_fts` zeroing + WAL truncation, while preserving `memory_deletions` tombstones, character profile/IM binding files, and `owner_card.json`.
  - `EncryptedMigrationArchive`: pure-Swift streaming Darwin ZLIB (`compression_stream` with mid-stream `maxExpandedBytes` Zip Bomb cutoffs) + AAD-bound PBKDF2-HMAC-SHA256 / AES-256-GCM migration archives (`exportArchive`, read-only `verifyArchive`, `importArchive`), strict whitelist anti-Zip-Slip staging, mandatory `pre-restore` safety snapshots, and post-restore `memory_deletions` tombstone replay.
- **Phase 3 (Step 17a) — Three-Protocol Native Streaming `LLMProvider` Implementations (`KithAI`)**:
  - `LLMProviderSupport`: `LLMHTTPTransport` + `SSRFGuard`-protected `URLSessionLLMHTTPTransport`, scoped `PathGuard` image loader, mid-UTF-8 safe `IncrementalLineBuffer`, and structured `LLMProviderFailureKind` HTTP classifier.
  - `OpenAICompatibleProvider`, `GeminiNativeProvider`, and `OllamaProvider`: native Swift 6 streaming SSE/NDJSON providers covering OpenAI/DeepSeek/OpenRouter (with 400 strip-parameter single retry & `/models` probe), Google Gemini (strictly `x-goog-api-key` header, zero `?key=` query leakage), and local loopback-only Ollama.
- **Phase 3 (Step 17b) — Redirect SSRF Hardening, Four-Role `ModelRouter` & Native `ImageIO` Vision Preprocessor**:
  - `URLSessionLLMHTTPTransport`: upgraded redirect guard to async `willPerformHTTPRedirection` performing full DNS `SSRFGuard.validateResolvedEndpoint` on redirects alongside cross-origin `x-goog-api-key` stripping.
  - `ModelRouter`: four-role deterministic routing (`desktopSessionOverride` / `groupEconomy` / `primary` / `fallback`), ephemeral desktop capsule isolation, sensitive-image strip retry, and whole-turn text refusal (`forbidMemoryIngestion = true`).
  - `NativeVisionImagePreprocessor`: native `ImageIO`/`CoreGraphics` pixel-budget scaling (zero unnecessary shrink for small images), 12%-overlap tall screenshot tiling, animated GIF frame detection, corrupt-image fallback, and visual token estimation.
- **Phase 3 (Step 17c) — Prompt Cache Locking & High-Watermark Delayed Direct Compaction (`ContextCompactor`)**:
  - `ContextCompactionModels`: `StaticPromptPrefix` (immutable index-0 prefix + SHA-256 `staticPrefixHash`), tail-only `DynamicTurnSuffix`, `ContextCompactionPolicy` (`80%` watermark, 6 preserved turns, active tool protection), `CompactionCheckpoint`, and decoupled `ContextSummaryGenerator` protocol.
  - `ContextCompactor`: deterministic CJK+Latin token estimator, single-shot delayed direct compaction strictly inheriting `sessionReasoningEffort` and `StaticPromptPrefix` to preserve DeepSeek/cloud Prompt Cache hit rates, adaptive batch-halving retry on context overflow, and deterministic zero-crash fallback.
- **Phase 3 (Step 18a) — Daily Hard Circuit-Breaker Budget Ledger & DeepSeek Off-Peak Scheduler (`KithAI/Budget`)**:
  - `BudgetModels`: fixed-point `Int64` micro-USD currency conversion (`BudgetCurrency`, 4-decimal formatting), `BudgetModule`, `ModelPricingRate` (cached/uncached input + off-peak multiplier), `BudgetGuardConfig`, `BudgetReservation`, `BudgetUsageTotals`, `BudgetDailySnapshot`, and `BudgetAuthorizationDecision`.
  - `BudgetGuard`: actor with atomic `0600` `fsync`/`rename` persistent ledger, automatic timezone day rollover, concurrent reservation & idempotent release, hard main-pool circuit breaker requiring explicit `unlockForToday(additionalLimitUSD:)`, and an isolated `.personaEvolution` reserve pool with `canSpendEvolutionBudget` bridge.
  - `OffPeakScheduler`: pure-UTC deterministic scheduler for DeepSeek's 50% off-peak window (`[16:30 UTC, 00:30 UTC)` = Beijing `00:30–08:30`) that defers only `.deferrableBackground` work while never blocking `.interactive` or `.urgent` tasks.

### Changed
- Upgraded GitHub Actions CI (`.github/workflows/ci.yml`) into a dual-job pipeline: fast `ubuntu-latest` static guard + plist/shell validation + pinned stable `SwiftLint 0.65.1` / `SwiftFormat 0.64.8` checks in parallel with Apple Silicon `xcode-27` MLX/Metal `xcodebuild` gate.
- Upgraded `NLTokenizerSegmenter.buildSafeFTSQuery` and `searchFacts` to default to `OR` disjunction (`matchAll: Bool = false`) ranked by `bm25()` for natural conversational query recall.

### Fixed
- Offloaded blocking `Darwin.getaddrinfo` in `SystemDNSResolver.resolveIPAddresses` to `DispatchQueue.global(qos: .utility)` so slow DNS cannot starve the Swift 6 cooperative thread pool.
- Checked `Task.isCancelled` in `LocalUDSClient.send(_:)` before acquiring the lock or writing to the socket so pre-cancelled tasks immediately throw `CancellationError`.
- Added explicit per-line `do/catch` recovery in `KithLogger.recentEntries(limit:)` so a single power-loss truncated JSONL trailing line does not break log retrieval.
- Switched `HardwareMemoryGovernor` active heavy compute slot tracking from caller `taskID` strings to internal unique `UUID` slot tokens so duplicate `taskID`s cannot bypass 16 GB mutual exclusion.
- Reset `DaemonSupervisor.restartAttempt` to `0` when all prior crash timestamps have aged out of `rapidCrashWindowSeconds`, preventing stale maximum backoff after long healthy uptime.
- Added `trg_memory_facts_ad` and `trg_memory_facts_au` SQLite triggers so cascading message deletions and `segmented_text` updates leave zero stale/orphaned rows in `memory_facts_fts`.

### Security
- Hardened `scripts/ci_guard.sh` to enforce generic public-repo sanitization, zero empty `catch {}` error swallowing, zero SQL DML string interpolation, and zero `/bin/sh`/`/bin/zsh`/`bash -c` shell injection patterns in `Sources/`.
- Added strict URL scheme (`http`/`https`/`socks5`/`socks5h`) and control-character/newline validation across all `SubprocessProxyConfig` and `SubprocessMirrorConfig` entries.
