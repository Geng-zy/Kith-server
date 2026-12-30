# Architecture

This document describes the module boundaries, runtime topology, resource governance, and storage architecture of `Kith-server`.

---

## 1. Seven-Module SwiftPM DAG

`Kith-server` enforces a strict directed acyclic graph (DAG) across 7 SwiftPM targets under Swift 6 strict concurrency (`swiftLanguageModes: [.v6]`):

```mermaid
flowchart TD
    KithContracts["KithContracts (Library · Zero 3rd-party deps)"]
    KithCore["KithCore (Library · Paths, Security, IPC, Governor)"]
    KithMemory["KithMemory (Library · GRDB v7, FTS5, Evolution)"]
    KithAI["KithAI (Library · mlx-swift, mlx-swift-lm, mlx-audio)"]
    KithChannels["KithChannels (Library · Equal IM Gateways)"]
    KithDaemon["KithDaemon (Executable · Headless Local-UDS Runtime)"]
    KithApp["KithApp (Executable · Native SwiftUI Desktop Host)"]

    KithCore --> KithContracts
    KithMemory --> KithCore
    KithAI --> KithCore
    KithChannels --> KithCore
    KithDaemon --> KithMemory
    KithDaemon --> KithAI
    KithDaemon --> KithChannels
    KithApp --> KithContracts
    KithApp --> KithCore
```

### Strict `KithApp` Isolation Boundary

- `KithApp` **only** depends on `KithContracts` and `KithCore`.
- `KithApp` **never** links `KithMemory`, `KithAI`, `KithChannels`, or `KithDaemon` (verified continuously by `scripts/ci_guard.sh`).
- All desktop-to-daemon control, status queries, task progress streams, and signaling travel over the versioned local UDS protocol (`LocalUDSClient` ↔ `LocalUDSServer`).
- Internal extensibility uses three minimal Swift protocols in `KithContracts` (`ChannelAdapter`, `LLMProvider`, `AvatarRenderer`) rather than a third-party dynamic plugin loader.

---

## 2. Pure Swift Resident Core vs On-Demand Python `uv` Boundary

To keep idle RAM low and avoid brittle runtime coupling, workloads are split cleanly across two execution planes:

| Execution Plane | Components | Lifecycle & Isolation |
| :--- | :--- | :--- |
| **Pure Swift Resident Core** | `KithDaemon`, `LocalUDSServer`, `GRDB.swift` SQLite + `NLTokenizer` FTS5 + statically compiled C `sqlite-vec v0.1.9` (`CSQLiteVec`), `mlx-swift` / `mlx-swift-lm` / `mlx-audio-swift`, IM transports, `AVFoundation` video fast path, `IOKit` power & `ProcessInfo` App Nap | Runs natively in `KithDaemon` with Swift 6 actor isolation; zero Python dependency and zero external `.dylib` path coupling for daily chat, memory, IM, or voice calls. |
| **On-Demand Python `uv` & `ffmpeg` Workers** | `mflux` local image generation, `audio-separator` + `SoulX-Singer` / `YingMusic-SVC` singing cover, `MatAnyone 2` alpha matting, managed `ffmpeg` | Launched on demand via `ProcessGroupRunner` (`posix_spawn` + `POSIX_SPAWN_SETPGROUP`) with `SubprocessEnvironment` hijacking all 10 root/cache variables into `KithPaths`. Single-task crash or cancellation terminates the entire `-pgid` group without affecting `KithDaemon`. |

---

## 3. Zero-XPC Headless Daemon & Launch Topology

`Kith-server` intentionally eliminates XPC and `SMAppService.daemon` so unnotarized open-source builds work reliably on macOS without developer-signed launchd privilege friction:

```mermaid
flowchart LR
    Login["macOS Login Session"] -->|"SMAppService.mainApp"| App["KithApp (Menu-Bar Host)"]
    App -->|"AppActivationCoordinator"| Dock["LSUIElement Accessory / Regular Window"]
    App -->|"DaemonSupervisor (posix_spawn + setpgid)"| Daemon["KithCoreDaemon (Headless Process)"]
    App <-->|"LocalUDSClient <-> LocalUDSServer (0600 AF_UNIX)"| Daemon
    Daemon -->|"Reserved WebRTCAudioTrackSignal Slot"| FutureRTC["Future Audio WebRTC Transport"]
```

- **Login Item (`LoginItemController`)**: Uses `ServiceManagement.SMAppService.mainApp` exclusively.
- **Process Supervision (`DaemonSupervisor`)**: Launches `KithDaemon` in its own process group, monitors stdout readiness marker, auto-recovers from unexpected `SIGKILL`/crashes with configurable exponential backoff, resets `restartAttempt` after running healthily past `rapidCrashWindowSeconds`, and trips `.diagnosticSafeMode` on rapid crash loops (`≥ 3` crashes in `10 s`).
- **Single-Instance Locking (`DaemonPIDLock`)**: Uses non-blocking exclusive `flock` on `<KITH_ROOT>/runtime/kithd.pid` before cleaning stale `.sock` files, guaranteeing an active daemon socket is never unlinked by a second invocation.
- **Zero Exposed Ports**: In v1.0, `KithCoreDaemon` binds exclusively to `<KITH_ROOT>/runtime/kithd.sock` (`0600`, `SO_NOSIGPIPE`, `< 104`-byte `sun_path` enforcement).

---

## 4. Adaptive Memory Governance & 24/7 Power Keepalive

- **`HardwareMemoryGovernor` (Actor)**:
  - Samples `ProcessInfo.physicalMemory` and Metal `recommendedMaxWorkingSetSize` to classify `.compact16GB`, `.balanced24To36GB`, or `.abundant48GBPlus`.
  - Subscribes to `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])` and broadcasts eviction across registered handlers with per-handler fault isolation.
  - Enforces `maxConcurrentHeavySubprocesses` using internal unique `UUID` slot tokens (preventing duplicate caller `taskID`s from bypassing 16 GB mutual exclusion) and instant cancellation unblocking.
- **`PowerKeepaliveController` (Actor)**:
  - Reference-counts keepalive reasons (`.activeVoiceCall`, `.heavyMultimodalTask`, `.unattendedDaemon`).
  - Synchronously coordinates both macOS IOKit `IOPMAssertion` (`kIOPMAssertionTypePreventUserIdleSystemSleep`) and App Nap suppression (`ProcessInfoAppNapBackend` actor using `.idleSystemSleepDisabled`, `.suddenTerminationDisabled`, `.automaticTerminationDisabled`).
  - Automatically releases both on battery `≤ 20%` (`.deferredLowBattery`) unless `.activeVoiceCall` is active; releases everything idempotently during daemon shutdown.

---

## 5. Multi-Character Isolated Storage Architecture (`KithMemory`)

- **Physical Isolation**: Each character owns an independent SQLite database at `<KITH_ROOT>/data/characters/<character_id>/kith.sqlite` opened via GRDB v7 `DatabasePool` (`WAL`, `synchronous = NORMAL`, `foreign_keys = ON`, `busy_timeout = 5000`). Shared optional owner profile metadata resides separately at `<KITH_ROOT>/data/shared/owner_card.json` (`0600`).
- **9 Normalized Core Tables + FTS5 + Sync Triggers (`v1_initial_schema`)**:
  - `messages`, `memory_facts`, `memory_entities`, `memory_edges`, `memory_deletions`, `persona_dynamic_traits`, `persona_snapshots`, `evolution_state`, `scheduled_tasks`.
  - Virtual table `memory_facts_fts` (`unicode61 remove_diacritics 2`) fed by `NLTokenizerSegmenter` (`OR`-disjunction default ranked by `bm25()`).
  - SQLite triggers `trg_memory_facts_ad` (`AFTER DELETE`) and `trg_memory_facts_au` (`AFTER UPDATE OF segmented_text`) keep `memory_facts_fts` strictly synchronized on cascade deletes and edits so deleted private messages leave zero FTS5 orphans.
- **Vector Search Engine (`SQLiteVecVectorBackend` via `CSQLiteVec`)**:
  - Uses statically compiled pure C `asg017/sqlite-vec v0.1.9` (`-DSQLITE_CORE -DSQLITE_VEC_STATIC`, MIT/Apache-2.0) initialized per-connection via GRDB `Configuration.prepareDatabase` (`sqlite3_vec_init`) across every reader/writer connection (avoiding macOS `libsqlite3`'s disabled `sqlite3_load_extension` / deprecated `sqlite3_auto_extension` and `.app/Contents/Frameworks` dynamic-loading friction for headless `KithDaemon` and Hardened Runtime).
  - Computes native IEEE-754 Float32 `vec_distance_cosine` directly against `memory_facts.embedding` (zero `UINT8` quantization collapse on nonnegative embeddings), isolates incompatible models via `SHA256(endpoint + "\0" + model)` (`embedding_space_hash`), enforces `audience_scope` filtering in SQL, and inherits atomic `ON DELETE CASCADE` with zero orphan vectors.
- **Four-Channel Hybrid Retrieval & Zero-Network Voice Prefetch**:
  - `HybridRetriever` fans out in parallel across FTS5 (`NLTokenizerSegmenter` + `0.25` stopword downweight), Float32 vector cosine (`EmbeddingProviderGuard` 4s timeout + 30min HTTP 401/402/403 cooldown), 1–2 hop privacy-safe `EntityGraphTraverser`, and DST-safe `TimelineParser` (`04:00` logical day), fuses candidates via RRF (`k = 60`), applies `0.6x` expired-fact downweighting and importance/evidence-day salience scaling, and hydrates in 500-ID chunks with SQL `audience_scope` verification.
  - `VoicePrefetcher` serves real-time voice turns strictly from in-memory hot cache + local SQLite FTS5 + local-only (`isLocal == true`) embeddings (hard-blocking all remote providers with zero network calls) while deferring post-turn memory writes to a bounded FIFO async queue.
- **Write Governance, Anti-Hallucination & Regret Cleanup (`KithMemory/Ingestion`)**:
  - `MemoryIngestor` enforces `MemoryPrivacyGuard` (NFKC + `\p{Cf}` sensitive blocking, Luhn bank-card verification, bidirectional tag sanitization, non-owner group guardrails), transactional `unchanged()` checks against recalled/incognito/tombstoned source messages, timeline-preserving `valid_until` corrections, `sim >= 0.90` vector deduplication with `04:00` logical-day dual-day anti-hallucination promotion (`seed` exempt), and automatic stale-embedding invalidation on gist edits.
  - `IncognitoController` enforces deterministic 2-hour idle auto-exit, and `RegretCascadeCleaner` atomically purges derived facts, FTS5 rows, vectors, and graph edges while recording idempotent `memory_deletions` tombstones.
- **Controlled Personality Evolution (`KithMemory/Evolution`)**:
  - Eliminates all 6 legacy failure modes structurally: `MindMaintenanceActor` serializes per-character background jobs; `PersonalityEvolutionEngine` persists `turns_since_evolution` / `last_evolved_at` / `pending_review` in SQLite (skipping incognito turns, surviving daemon restarts, and gating on an independent `EvolutionBudgetChecker` without advancing watermarks when deferred); `PersonaSnapshotStore` enforces 5 structured interaction dimensions, manual-edit auto-pinning (`is_pinned = 1`), `<= 3` per-cycle amplitude capping, full-version snapshots (`persona_snapshots`), and tombstone-filtered one-click rollback.
  - `ReplayMindHarness` (`replayMind`) provides deterministic multi-day offline regression without `Task.sleep`.
- **Unified Alarms & Natural-Backoff Followups (`KithMemory/Schedule`)**:
  - `ReminderTimeParser` parses explicit relative/absolute expressions DST-safely within `[10s, 365d]`; `ScheduledTaskStore` enforces non-owner cross-chat blocking, 10/50 pending quotas, disambiguated keyword cancellation, and atomic 4-state (`pending -> sending -> sent / uncertain`) delivery with crash recovery (`sending -> uncertain`, never auto-resent).
  - `QuietHoursWindow` defers proactive followups across daytime or cross-midnight DST windows without blocking user-initiated chats; `FollowupScheduler` races in-character reminder generation against a 3s timeout falling back to `fallback_text`, supports `[沉默]` abstention without backoff penalty, scales unacknowledged followups `1x -> 2x -> 4x -> 8x`, and resets misses on fresh owner messages while ignoring stale reconnected history and preserving alarms.
- **Rolling Snapshots, Fresh Start & Encrypted Migration Archives (`KithMemory/Backup`)**:
  - `RollingSnapshotManager` generates consistent single-file `0600` snapshots via `PRAGMA wal_checkpoint(TRUNCATE)` + parameterized `VACUUM INTO ?` verified by read-only `PRAGMA quick_check`, rolling `.daily` backups after 7 days while exempting `pre-restore-*` and `pre-fresh-start-*` safety baselines.
  - `FreshStartService` mandates a `pre-fresh-start` safety snapshot before atomically wiping 8 runtime tables + verifying `memory_facts_fts` zeroing + WAL truncation while preserving `memory_deletions` tombstones, core profile/IM bindings, and `owner_card.json`.
  - `EncryptedMigrationArchive` packages `VACUUM INTO` snapshots and whitelisted configs using native streaming Darwin ZLIB (`compression_stream` with mid-stream `maxExpandedBytes` Zip Bomb cutoffs), AAD-authenticated PBKDF2-HMAC-SHA256 + AES-256-GCM envelopes (`0600` + `fsync` + atomic rename), strict whitelist anti-Zip-Slip staging, read-only `verifyArchive`, mandatory `pre-restore` snapshots, and post-restore `memory_deletions` tombstone replay preventing erased privacy from resurrecting.
- **Safety Guarantees**:
  - Refuses to open databases whose `PRAGMA user_version` exceeds the runtime `DatabaseMigrations.currentSchemaVersion` without mutating the file.
  - Detects `SQLITE_CORRUPT (11)` / `SQLITE_NOTADB (26)` via `PRAGMA quick_check`, atomically quarantines the `.sqlite`, `-wal`, and `-shm` triplet as `*.broken-<unix_ts>`, and rebuilds a clean store.

---

## 6. Inference Gateway, Native Vision & Prompt Cache Compaction (`KithAI`)

- **Three-Protocol Native Streaming Providers (`KithAI/Providers`)**:
  - `OpenAICompatibleProvider` (DeepSeek / OpenRouter / custom OpenAI-compatible SSE with `reasoning_content`/`reasoning`, incremental tool calls, cache usage, single HTTP 400 optional-parameter strip retry, and `/models` probe), `GeminiNativeProvider` (`x-goog-api-key` header only, zero `?key=` URL query keys), and `OllamaProvider` (local loopback-only `127.0.0.1`/`localhost`/`::1` NDJSON).
  - `URLSessionLLMHTTPTransport` enforces full DNS `SSRFGuard.validateResolvedEndpoint` both pre-flight and across async `willPerformHTTPRedirection` redirects while stripping cross-origin credential headers.
- **Four-Role Model Routing (`ModelRouter`)**:
  - Deterministic priority `desktopSessionOverride` (ephemeral per-session capsule) > `groupEconomy` > `primary`, with single-shot pre-output `fallback` on retryable errors, single sensitive-image strip retry, and strict whole-turn text refusal isolation (`ModelRouteRefusalError(forbidMemoryIngestion: true)`).
- **Native `ImageIO` Vision Preprocessing (`NativeVisionImagePreprocessor`)**:
  - Zero-full-decode pixel-budget scaling (`CGImageSourceCreateThumbnailAtIndex` with EXIF transform) preserving in-budget images verbatim, slicing tall screenshots (`aspect > 2.5`) with 12% overlap bands, detecting animated frames, and estimating visual tokens.
- **Prompt Cache Locking & Delayed Direct Compaction (`ContextCompactor`)**:
  - Locks `StaticPromptPrefix` (SHA-256 `staticPrefixHash`) at message index 0 and places per-turn dynamic memory/time strictly at the tail; triggers single-shot `CompactionCheckpoint` compaction only at high watermark (`80%`), inheriting exact `sessionReasoningEffort` and static prefix to protect server-side Prompt Cache, preserving recent 6 turns and active tool chains, with adaptive halving shrink retry and zero-crash fallback.
- **Budget Circuit Breaker, DeepSeek Off-Peak & Zero-Cost Local Auxiliary Brain (`KithAI/Budget` & `KithAI/LocalBrain`)**:
  - `BudgetGuard` tracks fixed-point `Int64` micro-USD spend per module/model in an atomic `0600` ledger with timezone rollover, hard main-pool circuit breaking (`unlockForToday`), and an isolated `.personaEvolution` reserve pool (`canSpendEvolutionBudget`); `OffPeakScheduler` schedules deferrable background tasks into DeepSeek's pure-UTC `[16:30 UTC, 00:30 UTC)` 50% off-peak window without delaying interactive or urgent turns.
  - `DualLocalAuxiliaryBrain` prioritizes Apple `FoundationModels` (`#if canImport(FoundationModels)` + `@available(macOS 26.0, *)`) with seamless fallback to `HardwareMemoryGovernor`-gated `mlx-swift-lm` (`MLX.Memory.clearCache()` on memory-pressure eviction); `AuxiliaryModelRouting` defaults all 4 auxiliary slots (`memoryExtraction`, `compactionSummary`, `personaEvolution`, `reminderSpeech`) to `.localZeroCost` with per-slot overrides.
  - `RuntimeConfigStore` publishes copy-on-write `RuntimeConfigSnapshot` updates (`revision`, `ownerAuthorizationRevision`, canonicalized `sortedAllowedToolNames` & `staticPrefixHash`) over `AsyncStream` for zero-restart hot reload without disconnecting active IM or voice sessions.
- **Conversational Orchestration Pipeline & 6-Step Outbound Firewall (`KithAI/Orchestrator`)**:
  - `TurnDebouncer` coalesces fragmented inbound bursts with a deterministic `2.5s` sliding window, typing extension, `8.0s` hard cap, mid-wait recall removal, and group `allFromOwner` privilege purity; `DeliveryLockCoordinator` enforces per-channel cancellation-safe FIFO send locks (`withChannelSendLock`) and monotonic delivery epochs (`interruptDelivery` immediately aborting remaining bubbles on `.ownerBargeIn` / `.userRecall`).
  - `TurnPipeline` integrates recall blocking + burn-after-read in-memory recall tease, `BudgetGuard` hard-trip gating, routed inference with `ThinkingGuard` pure-thinking rescue & empty-reply retry, three-tier deterministic self-healing (`ModelRouter` → `DualLocalAuxiliaryBrain` → gentle stack-trace-free offline copy, never falling back on policy refusals), mandatory 6-step `OutboundLeakFirewall` sanitization (thinking tags, pseudo tool/system tags, prompt/audience leaks, `LogRedactor` + Luhn/ID/PEM credentials, grapheme/code-fence-safe UTF-16 truncation, redacted `KithLogger` audit), and code-block-preserving `ReplySegmenter` bubble splitting.
- **L0–L3 Tool Security Kernel, 4 Emergency Commands & Daemon Cross-Module Bridge (`KithAI/Safety` & `KithDaemon`)**:
  - `ToolArgumentValidator` enforces strongly typed JSON schemas (separating `CFBoolean` from integers, rejecting unknown keys/control chars/SSRF IP literals/`..` path traversals); `ToolSecurityKernel` enforces dual-layer `.l3ForbiddenSystem` prohibition (registration & sorted LLM schema export), mixed-group non-owner downgrade to group-safe L0, single-use expiry & `ownerAuthorizationRevision`-bound `L2ConfirmationToken` anti-replay, and per-turn 6-step / 2-repeat loop circuit breakers.
  - `EmergencyCommandRouter` intercepts exclusively 4 zero-LLM-token commands (`/无痕`, `/暂停 [分钟]`, `/恢复`, `/状态`) with non-owner group mutation blocking; `KithDaemon/Phase3BrainBridge` (`BudgetEvolutionAdapter` & `DaemonPhase3Coordinator`) wires `KithCore`, `KithMemory`, and `KithAI` at the DAG top layer with zero reverse dependencies.

---

## 7. Equal Multi-Channel IM Gateway (`KithChannels`)

- **Transport & Inbound Hygiene (`KithChannels/Transport`, `KithChannels/Pipeline`)**:
  - `ChannelWebSocketTransport` / `ChannelHTTPTransport` / `URLSessionChannelTransport` decouple IM adapters for 100% offline testing while enforcing `ChannelEndpointValidator` (`SSRFGuard` across `http`/`https`/`ws`/`wss`, explicit loopback-only local gateway support, strict LAN/private blocking, async redirect SSRF checks) and streaming `downloadBounded` anti-OOM limits; `ConnectionGenerationGuard` prevents stale disconnect overwrites and detects macOS sleep/wake wall-clock jumps.
  - `InboundEventDeduplicator` provides bounded LRU dual-key (`platformMessageID` + `eventID`) TTL deduplication; `ReconnectBacklogGuard` silently drops stale (`> 5min`) and burst-overflow (`> 10` per reconnect window) backlog while preserving exact original platform timestamps for downstream `FollowupScheduler.resetMisses`.
- **Safe Media, Forward Flattening & At-Most-Once Outbox (`KithChannels/Pipeline`)**:
  - `ChannelMediaNormalizer` streams media directly to `0600` files inside `KithPaths.cacheDir/channel-media/<adapterID>/` (zero Base64 memory retention), sniffing real magic bytes against `ChannelAttachmentKind`, hard-blocking spoofed HTML/SVG/Mach-O/ELF/PE payloads, and reading safe UTF-8/GB18030 text attachments (rejecting NUL binaries) wrapped in untrusted delimiters.
  - `ForwardMessageFlattener` flattens nested merged-forward trees with strict depth (`<= 4`) and node (`<= 50`) caps; `ChannelOutboxCoordinator` enforces At-most-once idempotent dispatch marking `.sending` synchronously before awaiting I/O and forbidding automatic retries after `.uncertain`.
- **Equal `OneBot v11 / Milky` Adapter (`KithChannels/OneBot`)**:
  - `OneBotModels`, `OneBotFaceCatalog` (`internal` adapter-private face mapping, zero leakage to `KithContracts`), and `OneBotCodec` provide strongly typed bidirectional segment/event/action decoding with closed outbound allowlists (zero `[String: Any]` or raw `qq-api` escape hatches), `self_id`/`channelID` anti-crosstalk quote guards, and three-shape bounded merged-forward flattening.
  - `OneBotChannelAdapter` implements `ChannelAdapter` (`maxTextUTF16Length = 4500`) with Bearer-header-only authentication (hard-blocking URL query tokens), `ChannelEndpointValidator` SSRF checks (loopback-capable for local gateways), `ConnectionGenerationGuard` sleep/wake ping probing, permanent `.wrongAccount` reconnect freeze, At-most-once outbox send, and graceful `get_forward_msg` / `delete_msg` degradation.
- **Equal Zero-Public-Exposure `Telegram` Long-Polling Adapter (`KithChannels/Telegram`)**:
  - `TelegramModels`, `TelegramWireSupport`, and `TelegramCodec` implement Thread-as-Chat mapping (`telegram:dm:<id>`, `telegram:group:<id>`, `telegram:group:<id>#<thread>`), UTF-16 surrogate-safe mention/reply/`forward_origin`/largest-photo parsing, `4096`-unit text splitting, `> 1024`-unit caption auto-splitting, and header-injection-safe RFC 7578 `multipart/form-data`.
  - `TelegramChannelAdapter` implements `ChannelAdapter` (`maxTextUTF16Length = 4096`, `supportsTypingIndicator = true`, `supportsPoke = false`) strictly via `getUpdates` Long-Polling (zero public webhook/port exposure), `getMe` account-mismatch freeze, single-generation polling with monotonic `FileTelegramOffsetStore` (`0600` under `KithPaths.stateDir`), Bot Token zero-leak redaction (`LogRedactor` + literal scrub), `getFile` + `ChannelMediaNormalizer` caching, `sendChatAction(typing)`, and graceful `deleteMessage` 48h degradation.
- **Cross-Channel Governance & Top-Layer Daemon Bridge (`KithChannels/Governance`, `KithDaemon`)**:
  - `ChannelCharacterRouter` binds `(platform, accountID)` strictly 1:1 to a character (allowing multiple distinct IM platforms to share one character's memory and replying back to the origin channel/adapter); `GroupAccessPolicy` enforces the 3 hard group rules (fail-closed allowlist with Telegram `#threadID` parent inheritance, default `@`/reply/name-call triggering, and owner-profile write purity); `ChannelHealthAlertMonitor` monitors connection states and pushes SSRF-guarded, `LogRedactor`-scrubbed Generic JSON / Bark outage, `.wrongAccount`, and recovery webhooks with anti-storm cooldowns.
  - `RegretRemoteSyncCoordinator` and `DaemonPhase4ChannelBridge` (`KithDaemon`) assemble `KithCore`, `KithMemory`, `KithAI`, and `KithChannels` at the top of the DAG without reverse dependencies, connecting inbound IM events through dedup/backlog guards, group policy, original-timestamp `FollowupScheduler.resetMisses`, `DaemonPhase3Coordinator`, inbound recall interruption, and unconditional local `RegretCascadeCleaner` + tombstone cleanup even when remote IM recall fails (e.g., Telegram 48h window).

---

## 8. Pure-Swift Real-Time Voice Core (`KithAI/Voice`)

- **100% Pure-Swift MLX Audio Stack (Zero Resident Python)**:
  - `KithAI` links all five pinned `mlx-audio-swift 0.2.2` library products (`MLXAudioCore`, `MLXAudioSTT`, `MLXAudioTTS`, `MLXAudioVAD`, `MLXAudioSTS`) alongside `mlx-swift 0.33.1`.
  - Pure `Sendable` voice DTOs (`PCMFloatChunk`, `ASRTranscriptEvent`, `TTSAudioChunk`, `VoiceReferenceProfile`, `VoiceReferenceHealthReport`, `TTSSynthesisRequest`, `VoiceVADDecision`, `SemanticTurnDecision`, `VoiceEngineKind`, `VoiceModelHealthState`) and 5 minimal internal protocols (`StreamingASREngine`, `StreamingTTSEngine`, `VoiceActivityDetector`, `SemanticTurnDetector`, `AudioDenoiser`) decouple voice subsystems for 100% deterministic offline testing.
- **Self-Healing Weight Quarantine & Three-Tier Memory Governance**:
  - `VoiceModelQuarantineStore` validates every local model directory strictly inside `KithPaths.mlxModelsDir` via `PathGuard` (valid JSON-object `config.json` + at least one non-empty `.safetensors`/`.npz`/`.bin` weight with zero 0-byte truncations) and atomically renames corrupted or poisoned directories to `<name>.quarantined-<unix_ts>` without silently deleting user files.
  - `ProductionMLXVoiceRuntimeBackend` isolates non-`Sendable` MLX `Module` handles (`Qwen3ASRModel`, `Qwen3TTSModel` + `Qwen3TTSReferenceConditioning`, `SileroVAD`, `SmartTurnModel`, `DeepFilterNetStreamer`, `MossFormer2SEModel`) inside a Swift 6 actor with zero `@unchecked Sendable`.
  - `MLXVoiceEngineHub` enforces pre-load validation, auto-quarantines models producing non-finite (`NaN`/`Inf`) outputs, and binds to `HardwareMemoryGovernor.registerReclaimHandler` to unload all resident MLX voice models and call `MLX.Memory.clearCache()` under memory pressure.
- **Three-Tier ASR Selection & macOS 26+ `SpeechAnalyzer` Fast Path**:
  - `VoiceTierASRSelector` defaults `.compact16GB` to `.appleSpeechFastPath` (releasing unified memory for `Qwen3-TTS`, `keepQwen3ASRResident = false`) when `SpeechAnalyzer` is available, while `.balanced24To36GB` and `.abundant48GBPlus` keep `Qwen3-ASR` resident alongside optional `SpeechAnalyzer` preview.
  - `AppleSpeechFastPathASR` guards `Speech.SpeechAnalyzer` + `Speech.SpeechTranscriber` behind `#if canImport(Speech)` and `if #available(macOS 26.0, *)` (0 warnings on `.macOS(.v15)`) and seamlessly replays buffered PCM to `Qwen3-ASR` whenever the fast path is unavailable or fails mid-stream.
- **Anti-HFP Split Audio Routing & Single-Layer Native VPIO (`CoreAudioHardwareProbe`, `SplitAudioRouteController`)**:
  - Queries macOS `CoreAudio` endpoints safely (`Unmanaged<CFString>`, `AudioBufferList`) and defaults Bluetooth A2DP/LE playback to pair with Mac built-in or USB microphones (`.physicalIsolationNoVPIO`), eliminating 8kHz HFP voice degradation and system audio ducking while optionally enabling a single-stage neural denoiser (`DeepFilterNet` / `MossFormer2SE`).
  - Speaker topologies use single-layer native `AVAudioIONode.setVoiceProcessingEnabled(true)` only; `SplitAudioRoutePlan` hard-enforces `allowsSecondarySoftwareAEC == false` across both constructors and JSON decoding to strictly prevent double-AEC distortion.
- **3-Tier Barge-In, Push-to-Talk & VAD + `SmartTurn` Semantic Endpointing (`BargeInTurnController`)**:
  - Supports `.sensitive` (`120ms`), `.balanced` (`220ms`), and `.conservative` (`380ms`) barge-in presets with single-frame cough reset, preserving opening barge-in syllables into the active utterance buffer while firing `DeliveryLockCoordinator.interruptDelivery(reason: .ownerBargeIn)` and `VoicePlaybackInterrupter.stopImmediatePlayback` immediately (`< 100ms`).
  - Combines SileroVAD pause accumulation with `SmartTurnModel` semantic completion checks so mid-sentence pauses never cut off the owner, alongside Push-to-Talk release commit and hard global mute dropping all inbound PCM frames with zero VAD invocations.
- **Dual-Track Streaming TTS & Asynchronous IM Voice Hygiene (`DualTrackTTSRouter`, `VoiceMessagePolicyEngine`)**:
  - `CloudStreamingTTSEngine` enforces `SSRFGuard` (pre-flight + per-request async redirect checks), `CloudTTSSecretResolver` endpoint-change key isolation during draft previews, disguised HTTP 200 HTML rejection, and PCM16/RIFF WAV decoding; `DualTrackTTSRouter` snapshots track/voice/speed per sentence for seamless sentence `N+1` hot-switching, single-track failure fallback, reference vocal inspection, and 16kHz-resampled TTS→ASR closed-loop self-checks.
  - `VoiceMessagePolicyEngine` applies character-level 4-tier policies (`.never` / `.onlyWhenRequested` / `.smartShortVoice` / `.alwaysVoice`), negation-first voice intent matching, code/URL/list fallback, and Emoji/control-scalar speech stripping; `VoiceAudioContainerInspector` parses WAV/OGG Opus/MP3/M4A headers purely in Swift while blocking 4096B all-zero silent WAVs and HTML spoofs, and `VoiceOutboundTranscoder` transcodes into `0600` `cache/voice-outbound/` via `ManagedFFmpeg` (`-protocol_whitelist file,pipe`) and `ProcessGroupRunner` (`-pgid` reaping).
- **7-Phase Real-Time Call State Machine & Top-Layer Daemon Voice Bridge (`VoiceCallSessionActor`, `DaemonPhase5VoiceBridge`)**:
  - `VoiceCallSessionActor` orchestrates `.idle` → `.connecting` → `.listening` ↔ `.thinking` ↔ `.speaking` (with `.muted`) → `.ended`, pushing immutable `VoiceCallCapsuleSnapshot` updates, seamlessly degrading to `DualLocalAuxiliaryBrain` on cloud outages (one-time gentle notice + auto-recovery), rolling back phases cleanly on errors, and emitting idempotent `VoiceCallSummaryCard`s on hangup.
  - `KithDaemon/Phase5VoiceBridge` (`DaemonPhase5VoiceBridge`) unites `KithCore`, `KithContracts`, `KithMemory`, `KithAI`, and `KithChannels` at the DAG top layer with zero reverse dependencies: wires `VoicePrefetcher` for strict zero-external-network call memory prefetch (`blockedRemoteProviders == true`) and non-blocking post-turn memory queueing, executes capability-checked IM voice delivery with pre-send container inspection and graceful text fallback, and exposes the versioned `WebRTCAudioTrackSignal` hook (linking `.hangup` to active call teardown).

---

## 9. Native Liquid Glass Desktop Design System & Static Guards (`KithApp`)

- **Dual-Track Material & Accessibility Resolution (`KithGlassRenderResolver`, `KithGlassSurfaceModifier`)**:
  - Decouples rendering policy into pure `Sendable` decisions (`KithGlassSurfaceRole`, `KithGlassMaterialMode`, `KithAmbientBackdropMode`, `KithGlassSurfaceSpec`) for 100% headless unit testing.
  - Applies native macOS 26+ `.glassEffect(.regular.tint(...).interactive(...), in:)` and `GlassEffectContainer` (`KithGlassGroupContainer`) while smoothly falling back to `.ultraThinMaterial` + tinted edge highlights on macOS 15; forces opaque anti-bleed surfaces when `accessibilityReduceTransparency` is active or when a `.sidebar` renders in full-screen/split-view.
  - Renders 3×3 `MeshGradient` ambient backdrops (`KithAmbientMeshBackground`) that degrade deterministically to static `LinearGradient` under Reduce Motion and solid `surfaceBackground` under Reduce Transparency.
- **Zero-Restart Theme State & WCAG 2.1 Enforcement (`ThemeStore`, `ThemeConfiguration`, `WCAGContrastResolver`)**:
  - `@Observable @MainActor ThemeStore` exposes live preset, appearance, and per-character accent updates plus atomic schema-validated JSON import/export (`ThemeJSONCodec`) that never mutates active state on malformed input.
  - All 4 curated Light/Dark presets (`auroraMist`, `sakuraAmber`, `mintBreeze`, `midnightVelvet`) natively satisfy WCAG AA, and custom palettes run through minimal-shift HSL `WCAGContrastResolver` auto-correction (`>= 4.5:1` body text, `>= 3.0:1` large text/icons).
- **`.xcstrings` Single Source of Truth & `ci_guard.sh` Enforcement**:
  - All user-visible copy resolves through strongly typed `L10nKey` / `L10n` backed by `Sources/KithApp/Resources/Localizable.xcstrings` (`zh-Hans` + `en` 100% key parity verified against compiled `Bundle.module` `.strings` tables).
  - `scripts/ci_guard.sh` enforces both `KithApp` source-level import isolation (forbidding `KithMemory`, `KithAI`, `KithChannels`, `KithDaemon`, `GRDB`, and `MLX*`) and zero bare string literals in SwiftUI display APIs.
- **Dual-Form Windowing, Floating Quick Panel, 6-Item Menu Bar & Graceful Exit (`KithApp/Windowing`, `KithDaemonRuntime`)**:
  - `AppActivationCoordinator` transitions `.accessory` ↔ `.regular` solely from primary window open/close counts; `FloatingQuickPanelController` drives a decoupled `.nonactivatingPanel` `NSPanel` (`KithFirstMouseHostingView` with `acceptsFirstMouse == true`, auto-hide on unpinned resign-key with draft preservation, pin toggle).
  - `MenuBarControlCardView` locks strictly 6 core control actions (`openMainWindow`, `toggleFloatingPanel`, `toggleVoiceCall`, `toggleIncognito`, `openResourceMonitor`, `pauseOutreachOrQuit`) styled with Liquid Glass popover surfaces and 100% `L10n` strings.
  - `GracefulExitCoordinator` enforces single-flight termination confirmation against live `KithDaemon` `ActiveLeaseSummary` queries (`.getActiveLeases`) before quit or daemon restart, offering wait/abort/cancel paths; `KithDaemonRuntime` guards `.applyRuntimeConfig` with an `isApplyingRuntimeConfig` reentrancy lock alongside optimistic `expectedRevision` checks (`requiredRestart == false`).
- **Character-Centric Workbench, Currency-Safe Markdown, Manual Screen Capture & Native PDF Preview (`KithApp/Workbench`)**:
  - `CharacterSidebarViewModel` exposes strictly configured channel filters (`desktop` / `oneBot` / `telegram`) without unconfigured placeholders, flushes departing drafts synchronously, and clears personality growth dots; `ConversationViewModel` enforces monotonic `requestSeq` anti-crosstalk, cursor pagination, 16ms/60fps streaming delta coalescing, CJK `isComposing` Return guards, `⌘S` write-lock draft revisions, bounded interrupted-draft resume queues, and single-message regret sync.
  - `MessageMarkdownParser` splits prose, verbatim fenced code blocks, and display/inline LaTeX math while preventing currency expressions (`$4.50`, `$100 and $200`) from misrendering as formulas; `ChatWorkbenchView` renders `LazyVStack` bubbles, subtle gray hints, 4-decimal micro-costs, regret context actions, resume queues, and gentle two-layer error cards with 100% `L10n` strings.
  - `ScreenCaptureController` & `ScreenCaptureFilterPolicy` permanently disable silent/scheduled recording (`allowsBackgroundOrScheduledCapture == false`), filter all `ownerPID == selfPID` Kith surfaces out of `SCContentFilter`, and hold one-shot captures in `pendingPreview` until explicit user confirmation; `PDFDocumentInspector` & `PDFPreviewCardView` parse PDF metadata with soft character truncation and expandable `PDFKit.PDFView`.
- **Companion Panels: Voice HUD, Gentle Brain Inspector, Memory/Evolution Review & Storage/Diagnostics Center (`KithApp/CompanionPanels`)**:
  - `VoiceCallHUDView` & `VoiceCallSummaryCardView` mirror cross-process `DesktopVoiceCapsuleState` / `DesktopVoiceCallSummaryCard` contracts with per-field error rollback (mute, PTT, next-sentence TTS track hot-switch, Bluetooth split-mic, 3-tier barge-in, idempotent hangup archiving); `BrainInspectorDrawerView` strips raw JSON payloads via balanced-bracket O(N) scanning and scrubs secrets via `LogRedactor` before rendering 4 gentle cards.
  - `MemoryEvolutionReviewView` provides memory archive search/delete, auto-pinning on owner manual dynamic-trait edits (`isPinned = true`), growth-dot read confirmation, and baseline-preserving full-version snapshot rollback.
  - `StorageAndDiagnosticsViewModel` & `StorageAndDiagnosticsView` unify 3-tier hardware memory override warnings, external SSD `.offlineReadOnly` download blocking, busy-asset deletion blocking, zero-restart validated `RuntimeConfigPatch` hot updates, 7-day rolling snapshot restoration, plain-language resource monitoring with gentle model memory reclaim, and `.broken-<ts>` credential self-healing resets.
- **60-Second Cold-Start Onboarding & Full Native SwiftUI App Assembly (`KithApp/Onboarding`, `KithDesktopAppController`, `KithDesktopRootView`, `KithAppEntry`)**:
  - `ColdStartOnboardingViewModel` & `ColdStartOnboardingView` provide a top-level encrypted-archive restore shortcut, Step 1 instant desktop chat unlock (explicit three-state `SecretPatchState` hot-applied with `requiredRestart == false`), and Step 2 optional IM binding (`validateBotAndOwnerNotEqual` hard-blocking self-reply loops) + strictly on-demand single TCC permission prompts.
  - `KithDesktopAppController` & `KithDesktopRootView` assemble all Phase 6 modules under strict `KithContracts`/`KithCore`-only isolation and provide pure local-UDS bridges (`applyHotConfigOverUDS`, `queryActiveLeasesOverUDS`) plus a deterministic `makePreviewDemo()` fixture factory.
  - `KithAppEntry` runs as a native `@main struct KithAppEntry: App` pairing `WindowGroup(id: "main-workbench")` (driving `AppActivationCoordinator` `.regular` ↔ `.accessory`) with `MenuBarExtra(.window)` hosting the 6-item `MenuBarControlCardView`.

---

## 10. Transparent Desktop Avatar & On-Demand Multimodal Pipeline (`KithApp/Avatar`, `KithAI/Multimodal`)

- **5-Slot HEVC-with-Alpha Transparent Desktop Avatar (`KithContracts`, `KithApp/Avatar`)**:
  - `MultimodalContracts` defines pure `Sendable` screen-space geometry (`AvatarRect`, `AvatarDisplayBounds`, `AvatarOverlayGeometry`), stealth/lock policy (`AvatarVisibilityPolicy`), playback state (`AvatarPlaybackState`), and deterministic `AvatarOverlayGeometryPolicy` (18pt magnetic edge snapping, multi-display hot-unplug anti-loss clamping, full-screen/screen-sharing stealth, and audio-envelope speaking resolution).
  - `AvatarAlphaPlayerView` pairs `AVQueuePlayer` + `AVPlayerLooper` + transparent `AVPlayerLayer` (`isOpaque = false`, `backgroundColor = .clear`) behind `AvatarRendererAdapter` (`AvatarRenderer`) with a zero-asset breathing luminous orb fallback (`AvatarPlaceholderOrbView`).
  - `AvatarOverlayPanelController` drives a borderless `.nonactivatingPanel` click-through `NSPanel` (`ignoresMouseEvents == true` default, temporary Option `⌥` drag/scale unlock suppressed by `stayPutLocked`, `sharingType = .none` stealth, `isolated deinit` monitor cleanup, zero impact on `AppActivationCoordinator`).
- **Zero-Download Vision + Metal Alpha Matting & HEVC Alpha Muxing (`KithAI/Multimodal`)**:
  - `VisionAlphaMattingPipeline` runs native macOS `VNGenerateForegroundInstanceMaskRequest` (falling back to `VNGeneratePersonSegmentationRequest`) with per-pixel `AlphaMaskTemporalSmoother` EMA flicker suppression and `CIContext(mtlDevice:)` + `CIBlendWithMask` linear-mask compositing into true-alpha RGBA frames without downloading external weights.
  - `AvatarMotionPromptTemplates` generates 5-slot seamless chroma-key loop prompts, and `AvatarHEVCAlphaTranscoder` validates character IDs/patterns/containment strictly within `<charactersDir>/<characterID>/avatars/*.mov` via `PathGuard` before invoking `ManagedFFmpeg` (`-protocol_whitelist file,pipe`, `hevc_videotoolbox -alpha_quality 0.75 -tag:v hvc1 -movflags +faststart`) and tightening output permissions to `0600`.
- **On-Demand Shared `uv` Managed Runtime, Consent Ledger & APFS Cleanup Guard (`KithContracts`, `KithCore/Runtime`, `KithApp/Avatar`)**:
  - `UVRuntimeContracts` enumerates the 5 strictly isolated sub-venvs (`venv-mflux`, `venv-sep`, `venv-svc`, `venv-colab`, `venv-matanyone2`; zero RVC; `S-Lab License 1.0` non-commercial consent flag on `MatAnyone 2`), sharing `<cacheDir>/uv` (`UV_CACHE_DIR`) and `<runtimeDir>/uv/python` (`UV_PYTHON_INSTALL_DIR`) under 12 locked `SubprocessEnvironment` isolation variables (`UV_PYTHON_PREFERENCE=only-managed`, `UV_NO_CONFIG=1`, `HF_HUB_DISABLE_XET=1`).
  - `UVLockValidator` blocks all prerelease/unpinned `uv.lock` TOML and requirement entries before spawning; `SlidingLogWindow` collapses `tqdm` `\r` spam inside a 4 KB UTF-8-safe ring; `UVRuntimeManager` enforces per-venv provisioning/execution busy locks (`isBusy(kind:)`) and deterministic `-pgid` grandchild reaping.
  - `MultimodalConsentLedger` (`0600` atomic `<stateDir>/multimodal_consent.json`) permanently blocks silent IM/automation downloads (`.blockedSilentIMDownload`) and enforces explicit desktop consent + `S-Lab License 1.0` checkbox gating via `MultimodalConsentSheetView` (100% `L10n` bilingual); `UVSubVenvCleanupGuard` enforces busy-mutex rejection, APFS-aware `PathGuard` containment, regular-file `pyvenv.cfg` secondary verification, and monotonic `scanEpoch` anti-stale-overwrite protection.
- **Deterministic Three-Track Image Router & Execution Backends (`KithContracts`, `KithAI/Multimodal`)**:
  - `MediaRoutingEngine` deterministically selects `.localMflux`, `.cloudAPI`, or `.googleColab` using `HardwareMemoryTier`-scaled `mflux` cache limits (`4`/`8`/`16 GB`), 32px dimension alignment, NFKC/`LogRedactor` privacy-to-cloud hard blocking, multi-speaker group L2 gating, non-edit reference-image text fallback, blind-vision hallucination notes, and `SerialLocalMediaQueue` (cap `1...4` FIFO with `.rateLimited` overflow rejection and mid-queue cancellation eviction).
  - `MfluxLocalImageBackend` enforces `--low-ram`, dynamic `--mlx-cache-limit-gb`, `--prompt=` option-injection defense, `HF_HUB_OFFLINE=1`, `truststore` system root injection, pre-spawn `PathGuard` reference-image containment, and `0600` PNG/JPEG/WebP magic-byte persistence; `CloudImageGenerationBackend` enforces hop-by-hop `SSRFGuard` across API + CDN URLs, Gemini `x-goog-api-key` header-only auth, Seedream `watermark: false`, OpenAI HTTP 400 single strip-parameter retry, non-fallbackable content moderation refusal (`fallbackable == false`), and 120s / 20 MB / magic-byte CDN validation; `GoogleColabImageBackend` guarantees unconditional remote VM destruction via detached teardown on completion, error, and Swift `Task` cancellation.
- **Zero-Shot Singing Cover & 5 Automated DSP Mastering Primitives (`KithContracts`, `KithAI/Multimodal`, Zero RVC)**:
  - `DualRoFormerStemSeparator` runs two isolated `venv-sep` stages (`stage1-karaoke` + optional `stage2-dereverb` with graceful fallback) backed by pre-written offline `download_checks.json`; `ZeroShotCoverPipeline` plugs `SoulXSingerSVCBackend` (`Apache-2.0`) and `YingMusicSVCBackend` (`MIT`) in `Python 3.12.16` `venv-svc` with SHA-256 dry-vocal feature-cache auto-invalidation, noisy-stdout last-line JSON receipt parsing, `PathGuard`+`lstat` local-only input/output enforcement, `0600` persistence, and unconditional `defer` staging cleanup.
  - `CoverMasteringDSP` & `CoverMasteringSupport` implement the 5 automated DSP primitives: O(N) squared-prefix-sum `ChorusWindowLocator`, pure-Swift radix-2 FFT Wiener spectral flatness `DereverbFlatnessGuard`, `-50 dBFS` `VocalActivityGate`, `CoverMasteringEngine` (`ManagedFFmpeg` `loudnorm`, `amix=inputs=2:duration=longest:normalize=0`, `alimiter=limit=0.95`, `afade`, `320k`, acapella direct mode, `0600` permissions, and pre-delivery `isSessionCurrent()` suppression), and `CoverDeliverySanitizer` (`LogRedactor` + traceback/path scrubbing into warm companion copy).
- **`MatAnyone 2`, Multimodal Input Analyzers & Top-Layer Daemon Multimodal Bridge (`KithAI/Multimodal`, `KithDaemon`)**:
  - `MatAnyone2Adapter` hard-gates execution on signed `S-Lab License 1.0` consent & zero silent IM downloads via `MultimodalConsentLedger` (`KithErrorCode.permissionDenied` before spawning), validates inputs via `PathGuard`+`lstat(S_IFREG)`, writes `0600` transparent avatar `.mov` artifacts, and unconditionally purges `matanyone2-job-*` staging via `defer`.
  - `ShortVideoAnalyzer` (`AVFoundation` MP4/MOV fast path + `ManagedFFmpeg -protocol_whitelist file` MKV/WebM fallback, 100 MB / 300s / 12-frame / 768px / 6000-char guardrails, `SubtitleTextCleaner`, `ASRSilenceHallucinationGuard`, 64-entry `VideoAnalysisLRUCache`), `PDFTextAnalyzer` (`PDFKit` pre-mmap `<= 50 MB` regular-file check & soft truncation), and `SecureWebReadAnalyzer` (hop-by-hop `SSRFGuard` redirect checking, UTF-8/GB18030 decoding, O(N) HTML/surrogate stripping, random 128-bit Nonce `<untrusted_web_content>` fence, and per-session `WebReadRateLimiter`).
  - `KithDaemon/Phase7MultimodalBridge` (`DaemonPhase7MultimodalBridge`) completes the Phase 7 acyclic top-layer closure: verifies `MultimodalConsentLedger` before any memory reclaim or subprocess spawn, automatically invokes `reclaimAllLocalMLXModels` strictly prior to local heavy GPU tasks on `<= 16GB` (`.compact16GB`) or `.critical` pressure while allowing coexistence on `24–36GB`/`>= 48GB` and sparing pure cloud jobs, tracks in-flight jobs in `ActiveLeaseSummary` (`.mediaSubprocess`), propagates instant `cancelTask` signals to `-pgid`/VM teardown, and probes `ChannelCaps` prior to IM media delivery with graceful desktop-notice fallback.

---

## 11. Diagnostics & Verification (`KithCore/Diagnostics`)

- **Sanitized Process Memory Sampling (`ProcessMemoryMetrics`)**:
  - Samples current-process `phys_footprint` and `resident_size` directly from Mach `Darwin.task_info(mach_task_self_, TASK_VM_INFO, ...)` and pairs them strictly with the detected `HardwareMemoryTier`, numeric OS version (`major.minor.patch`), and CPU architecture (`arm64`/`x86_64`) — never capturing hostnames, serial numbers, personal hardware Model Identifiers, or system usernames.
- **Zero-Leakage Diagnostic `.zip` Export (`DiagnosticBundleExporter`, `DiagnosticTextSanitizer`)**:
  - Assembles `manifest.json`, `system_profile.json`, `runtime_and_models.json`, `leases.json`, and bounded tail-truncated logs (`maxLogBytesPerFile`) inside a `0700` staging directory (`<tmpDir>/kith-diag-<UUID>/`, unconditionally deleted via `defer`) and packages them via `ProcessGroupRunner` invoking `/usr/bin/ditto -c -k --sequesterRsrc --keepParent` directly (zero `/bin/sh -c`, zero third-party ZIP dependency) before tightening output archive permissions to `0600`.
  - Enforces a strict two-layer privacy barrier: `LogRedactor` + bare bot-token scrubbing + `<KITH_ROOT>`/`<HOME>`/`<USER>` path normalization + recursive JSONL chat-body key stripping (`[REDACTED_CHAT_CONTENT]`), while rejecting any `.sqlite*`, `secrets.enc`, media files, symlinks, or out-of-bounds paths via `PathGuard` + `Darwin.lstat(S_IFREG)`.
