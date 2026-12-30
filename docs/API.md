# Local IPC & Core Contracts API Reference

This document specifies the local-only Unix Domain Socket (UDS) wire protocol, IPC messages, reserved WebRTC audio signaling payloads, internal Swift extension protocols, and domain error codes implemented in `KithContracts` and `KithCore`.

---

## 1. Local UDS Binary Wire Framing (`UDSFrameCodec`)

All communication between `KithApp` (`LocalUDSClient`) and `KithDaemon` (`LocalUDSServer`) runs over an `AF_UNIX` (`SOCK_STREAM`) socket at `<KITH_ROOT>/runtime/kithd.sock` with `0600` file permissions and `SO_NOSIGPIPE`.

### Frame Layout

```text
+-----------------------------------+------------------------------------------+
| Length Prefix (4 bytes, Big-Endian UInt32) | UTF-8 JSON Payload (DaemonIPCFrame) |
+-----------------------------------+------------------------------------------+
```

- **Minimum payload size**: `1` byte (`0`-byte length headers are rejected immediately with `.invalidContractFormat`).
- **Maximum payload size**: `4 MiB` (`4,194,304` bytes default `UDSFrameCodec.defaultMaxFrameBytes`; oversized headers are rejected before buffer allocation to prevent OOM).
- **Stream reassembly**: `UDSFrameDecoderBuffer` handles arbitrary sticky frames and byte-by-byte partial reads.
- **Path limit**: Socket paths are checked strictly against macOS `sockaddr_un.sun_path` (`< 104` UTF-8 bytes including NUL terminator).
- **Multiplexing**: Requests carry a unique `DaemonRequest.id`; responses correlate via `DaemonResponse.requestID`. Server push events arrive asynchronously on the same full-duplex connection via `LocalUDSClient.events: AsyncStream<DaemonServerEvent>`.

---

## 2. Top-Level IPC Frame & Control-Plane RPCs

### `DaemonIPCFrame`

```swift
public enum DaemonIPCFrame: Sendable, Equatable, Codable {
    case request(DaemonRequest)
    case response(DaemonResponse)
    case event(DaemonServerEvent)
}
```

- Current wire protocol version: `DaemonProtocolVersion.current` (`major: 1, minor: 0`).

### `DaemonRequestPayload`

| Case | `methodName` | Current Daemon Status | Response Payload |
| :--- | :--- | :--- | :--- |
| `.ping` | `"ping"` | Implemented in `KithDaemonRuntime` | `.ok(.pong(timestamp:pid:))` |
| `.getStatus` | `"status"` | Implemented in `KithDaemonRuntime` | `.ok(.status(DaemonStatusSnapshot))` |
| `.hardwareSnapshot` | `"hardwareSnapshot"` | Implemented in `KithDaemonRuntime` | `.ok(.hardwareSnapshot(DaemonHardwareSnapshotPayload))` |
| `.reclaimModels(reason:)` | `"reclaimModels"` | Implemented in `KithDaemonRuntime` | `.ok(.reclaimResult(DaemonReclaimModelsPayload))` |
| `.shutdown` | `"shutdown"` | Implemented in `KithDaemonRuntime` | `.ok(.acknowledged)` followed by graceful shutdown |
| `.sendMessage(channelID:text:attachmentRelativePaths:)` | `"sendMessage"` | Reserved (Phase 3/4) | Currently `.error(.daemonIPCProtocolMismatch)` |
| `.sendWebRTCSignal(WebRTCAudioTrackSignal)` | `"sendWebRTCSignal"` | Reserved (Phase 3/4) | Currently `.error(.daemonIPCProtocolMismatch)` |
| `.cancelTask(taskID:)` | `"cancelTask"` | Reserved (Phase 3/4) | Currently `.error(.daemonIPCProtocolMismatch)` |

### `DaemonServerEvent` (`public typealias DaemonEventPayload = DaemonServerEvent`)

| Event Case | Payload Summary |
| :--- | :--- |
| `.heartbeat(timestamp:uptimeSeconds:memoryTier:)` | Periodic daemon liveness and active memory tier |
| `.channelEvent(ChannelEvent)` | Normalized inbound IM message, recall, poke, typing, or connection state event |
| `.taskProgress(BackgroundTaskProgress)` | Progress updates (`0.0...1.0`, phase, localized `titleKey`) for async jobs |
| `.storageAndMemoryChanged(memoryTier:volumeStatus:)` | Memory tier override/change or external SSD mount/offline transition |
| `.webRTCSignal(WebRTCAudioTrackSignal)` | Server-emitted WebRTC audio-track SDP/ICE/hangup signal |
| `.daemonShuttingDown(pid:reason:)` | Broadcast immediately prior to deterministic daemon teardown |

---

## 3. Reserved WebRTC Audio-Track Signaling Contract

Defined in `Sources/KithContracts/WebRTCSignalingContracts.swift`:

- `WebRTCSignalingSchemaVersion`: `v1 = 1` (unknown schema versions fail decoding with `DecodingError.dataCorruptedError`).
- `WebRTCSDPType`: `offer`, `answer`, `pranswer`, `rollback`.
- `WebRTCSessionDescription`: `type: WebRTCSDPType`, `sdp: String`, `preferredAudioCodecs: [String]` (defaults to `["opus"]` when omitted).
- `WebRTCICECandidate`: `candidate: String`, `sdpMid: String?`, `sdpMLineIndex: Int32?`.
- `WebRTCSignalPayload`: `.offer(WebRTCSessionDescription)`, `.answer(WebRTCSessionDescription)`, `.iceCandidate(WebRTCICECandidate)`, `.hangup(reason: String?)`.
- `WebRTCAudioTrackSignal`: `sessionID: String` (non-empty validated on decode), `schemaVersion: WebRTCSignalingSchemaVersion`, `payload: WebRTCSignalPayload`.
- **Forward compatibility**: Extra unknown optional JSON fields in either the outer envelope or nested descriptions are ignored cleanly by `Codable`, while incompatible `schemaVersion` values are explicitly rejected.

---

## 4. Core Domain Contracts & Internal Protocols

### Canonical Channel Identifier (`ChannelEntityID`)

- Canonical string representation: `<platform>:<kind>:<rawID>` where `<kind>` is `dm` (`.direct`) or `group` (`.group`).
- Validation rejects empty segments, extra `:`, whitespace in `platform`, and any ASCII/Unicode control scalar (`< 0x20`, `0x7F`, `0x80...0x9F`).

### Capability Matrix (`ChannelCaps`) & Outbound Receipt (`DeliveryOutcome`)

- `ChannelCaps` declares 12 platform-neutral capabilities: `supportsQuote`, `supportsRecall`, `supportsEdit`, `supportsTypingIndicator`, `supportsVoiceMessage`, `supportsImage`, `supportsVideo`, `supportsFile`, `supportsMergedForward`, `supportsPoke`, `supportsMention`, `maxTextUTF16Length`.
- `DeliveryOutcome` has four states:
  - `.sent(remoteMessageID:)` (`canAutoRetry == false`)
  - `.failed(retryable:reasonCode:)` (`canAutoRetry == retryable`)
  - `.uncertain(reasonCode:)` (`canAutoRetry == false` — strict at-most-once guard against ghost duplicate sends)
  - `.cancelled` (`canAutoRetry == false`)

### Three Minimal Internal Extension Protocols

| Protocol | Module | Role |
| :--- | :--- | :--- |
| `ChannelAdapter` | `KithContracts` | Equal multi-channel IM adapter boundary (`start`, `stop`, `send`, `recall`, `sendTyping`, `caps`) |
| `LLMProvider` | `KithContracts` | Unified streaming inference boundary for cloud and local MLX models (`streamCompletion`) |
| `AvatarRenderer` | `KithContracts` | Five-slot (`idle`/`speaking`/`listening`/`thinking`/`sleeping`) transparent desktop avatar renderer |

### Memory Retrieval Provider Protocols (`KithMemory`)

To preserve strict acyclic module isolation (`KithMemory` never links `KithAI`), embedding and reranking backends are injected via two pure `Sendable` protocols in `Sources/KithMemory/Retrieval/EmbeddingProviderGuard.swift`:

| Protocol | Properties & Method | Runtime Guard (`EmbeddingProviderGuard`) |
| :--- | :--- | :--- |
| `EmbeddingProvider` | `providerID`, `endpoint`, `modelName`, `isLocal`, `embed(texts: [String]) async throws -> [[Float]]` | 4s remote hard timeout (cancels slow tasks), 30min HTTP `401`/`402`/`403` cooldown with instant reset via `invalidateCooldownOnCredentialChange(providerID:)`, shape/finiteness validation & smooth FTS5 fallback |
| `RerankerProvider` | `providerID`, `isLocal`, `rerank(query: String, candidates: [String]) async throws -> [Double]` | Same 4s remote timeout, 30min auth/billing cooldown breaker & finite-score validation; local providers bypass remote network limits |

Key retrieval entrypoints in `KithMemory`:
- `HybridRetriever.retrieve(from:query:) -> HybridRetrievalResult`: four-channel parallel recall (`fts`, `vector`, `graph`, `timeline`), short follow-up `contextCue` expansion (up to 2 recent turns), RRF fusion (`k = 60`), `0.6x` expired-fact downweight, importance/evidence-day salience scaling, and 500-chunk privacy-checked SQL hydration.
- `VoicePrefetcher`: actor exposing `warmCache(characterID:from:maxEntries:)`, zero-external-network `prefetchForVoiceTurn(...)` (hard-blocks any `isLocal == false` provider and reports `blockedRemoteProviders` + `latencyMilliseconds`), and reentrancy-safe non-blocking FIFO post-turn write queue (`enqueuePostTurnRecord` / `drainPendingWrites`).
- `MemoryPrivacyGuard` / `IncognitoController` / `RegretCascadeCleaner`: NFKC + `\p{Cf}` zero-width sensitive blocking (with Luhn bank-card verification), bidirectional prompt-tag sanitization, group write-authority & rule-injection guardrails, 2-hour idle auto-exit incognito mode, and single-transaction message regret cascade cleanup (`.physicalDelete` / `.softRecall`) + `memory_deletions` tombstones.
- `MemoryIngestor`: transactional write-governance entrypoints `ingest(_:into:) -> MemoryIngestionOutcome` (sensitive/authority firewall, recall/incognito/tombstone `unchanged()` guard, `valid_until` timeline correction, `sim >= 0.90` vector dedup merge with `04:00` logical-day dual-day semantic promotion, `seed` exemption) and `updateFactGist(...) -> FactUpdateOutcome` (re-segments FTS5 via trigger and clears stale vector columns).
- `PersonaSnapshotStore` & Evolution Protocols (`PersonaReviewProvider`, `EvolutionBudgetChecker`): decoupled pure-`Sendable` evolution contracts (`PersonaTraitDimension`, `EvolutionPacingPreset`, `EvolutionApplyMode`, `PersonaEvolutionProposal`) and transactional dynamic-layer storage supporting manual-edit auto-pinning (`is_pinned = 1`), `<= 3` per-cycle amplitude capping, baseline + versioned `persona_snapshots`, `unread_growth_dot` lifecycle, `'trait'` tombstones, and tombstone-filtered `rollbackToSnapshot`.
- `MindMaintenanceActor` / `PersonalityEvolutionEngine` / `ReplayMindHarness`: per-character serialized maintenance lock (`runSerialized`, `tryRunExclusive`, `isBusy`), SQLite-persistent evolution scheduler (`recordConversationTurn`, `runReviewIfDue`, `approveProposal`, `rejectProposal` with incognito skip, restart catch-up, independent budget gating without watermark loss, and `.autoApply`/`.requireApproval` modes), and deterministic multi-day `replayMind` harness.
- `ReminderTimeParser` / `ScheduledTaskStore`: DST-safe deterministic reminder time parser (`[10s, 365d]` bounds, relative offsets, noon-anchored next-day rollover) and unified SQLite 4-state (`pending -> sending -> sent / uncertain`) task store enforcing non-owner cross-chat blocking, 10-channel/50-global pending quotas, disambiguated keyword cancellation (`.ambiguous` prevents blind deletion), and startup `sending -> uncertain` anti-double-send recovery.
- `QuietHoursWindow` / `FollowupScheduler` & Injection Protocols (`ReminderSpeechGenerator`, `ScheduledTaskDeliverer`): DST-safe daytime/cross-midnight quiet-hours window (`allowsUserInitiatedChat` always `true`), 3s speech-generation timeout with instant `fallback_text` degradation, `[沉默]` proactive abstention without backoff penalty, `1x -> 2x -> 4x -> 8x` capped anti-nag scheduling (`scheduleFollowupWithBackoff`), and reconnect-safe `resetMisses` (ignoring timestamps `< lastMissAt` and preserving `.alarm` tasks).
- `RollingSnapshotManager` / `FreshStartService`: consistent `PRAGMA wal_checkpoint(TRUNCATE)` + parameterized `VACUUM INTO ?` single-file `0600` snapshots (`PRAGMA quick_check` verified) with 7-day `.daily` pruning (`pre-restore`/`pre-fresh-start` exempt), and atomic 8-table character runtime reset preserving `memory_deletions` tombstones, profile/IM bindings, and `owner_card.json`.
- `EncryptedMigrationArchive` (`exportArchive`, `verifyArchive`, `importArchive`): pure-Swift streaming Darwin ZLIB + AAD-bound PBKDF2-HMAC-SHA256/AES-256-GCM migration packages with `MigrationArchiveLimits` anti-Zip-Bomb enforcement, strict whitelist anti-Zip-Slip staging, zero-side-effect read-only verification, mandatory `pre-restore` safety snapshots, and post-restore `memory_deletions` tombstone replay.

### Inference Providers & Streaming Transport (`KithAI`)

- `LLMHTTPTransport` / `URLSessionLLMHTTPTransport`: pure `Sendable` streaming HTTP abstraction with `SSRFGuard` endpoint validation, cross-origin redirect credential stripping, `IncrementalLineBuffer` (multi-byte UTF-8 safe), and `LLMProviderSupport.classifyHTTPFailure` (distinguishing `.unsupportedParameter`, `.sensitiveImageRejected`, `.textContentRefused`, `.contextLengthExceeded`, `.rateLimited`, `.authFailed`, `.transientNetwork`).
- `OpenAICompatibleProvider`: streaming `LLMProvider` for DeepSeek / OpenRouter / OpenAI-compatible endpoints supporting `reasoning_content`/`reasoning`, incremental tool calls, cache usage (`prompt_cache_hit_tokens` / `prompt_tokens_details.cached_tokens`), single-retry HTTP 400 optional-parameter stripping, and `probeModels()`.
- `GeminiNativeProvider`: native Gemini SSE streaming `LLMProvider` passing API keys exclusively via `x-goog-api-key` header (zero URL query keys), decoding `thought` reasoning, `functionCall`, and `cachedContentTokenCount`.
- `OllamaProvider`: local loopback-only (`127.0.0.1`/`localhost`/`::1`) NDJSON streaming `LLMProvider` rejecting remote or LAN endpoints via `SSRFGuard` policy.
- `ModelRouter`: four-role actor (`desktopSessionOverride` > `groupEconomy` > `primary`, plus single-shot `fallback` on pre-output retryable errors) with ephemeral desktop session isolation, single sensitive-image strip retry, and strict whole-turn text refusal isolation (`ModelRouteRefusalError(forbidMemoryIngestion: true)`).
- `NativeVisionImagePreprocessor`: Apple `ImageIO` zero-full-decode vision preprocessor preserving in-budget images verbatim, scaling oversized images with EXIF orientation correction to `VisionPixelBudget` (`.deepSeekLowBudget` / `.standardHighBudget` / `.custom`), slicing tall screenshots (`aspect > 2.5`) with 12% overlap bands, detecting animated frames, and estimating visual tokens.
- `ContextCompactor` & `ContextSummaryGenerator`: Prompt Cache prefix locking (`StaticPromptPrefix` SHA-256 `staticPrefixHash` at index 0, `DynamicTurnSuffix` strictly at tail), deterministic CJK+Latin token estimation, `80%` high-watermark delayed direct compaction (`CompactionCheckpoint` inheriting `sessionReasoningEffort` & static prefix), recent-turn & active tool-result protection, and adaptive shrink-batch fallback.
- `BudgetGuard` & `OffPeakScheduler`: persistent `0600` micro-USD (`1 USD = 1_000_000 microUSD`) daily budget ledger (`reserve` / `commit` / `release` / `unlockForToday` / `canSpendEvolutionBudget`) tracking per-module and per-model cached/uncached tokens with hard main-pool circuit breaking, isolated persona-evolution reserve, and pure-UTC DeepSeek 50% off-peak window scheduling (`[16:30 UTC, 00:30 UTC)`).
- `DualLocalAuxiliaryBrain` & `AuxiliaryTaskDispatcher`: dual-insurance zero-cost on-device auxiliary inference (`AppleFoundationModelsBackend` on macOS 26+ → `MLXLocalAuxiliaryBackend` gated by `HardwareMemoryGovernor` with `MLX.Memory.clearCache()` pressure eviction) and 4-slot `AuxiliaryModelRouting` (`memoryExtraction` / `compactionSummary` / `personaEvolution` / `reminderSpeech`, defaulting all slots to `.localZeroCost` with per-slot `.cloudOrCustom` overrides).
- `RuntimeConfigStore` & `RuntimeConfigSnapshot`: copy-on-write zero-restart hot-reload store publishing immutable snapshots (`revision`, `ownerAuthorizationRevision`, lexicographically deduplicated `sortedAllowedToolNames` & `staticPrefixHash`, `auxiliaryRouting`, `budgetConfig`) to live `AsyncStream` subscribers without restarting `KithCoreDaemon`.
- `TurnDebouncer` & `DeliveryLockCoordinator` (`KithAI/Orchestrator`): virtual-clock `2.5s` sliding inbound message debouncer (`8.0s` hard cap, typing deferral, recall removal, group `allFromOwner` purity flag) and per-channel cancellation-safe FIFO send lock (`withChannelSendLock`) with monotonic delivery epoch interruption (`TurnInterruptionReason`, `interruptDelivery` firing in-flight cancel hooks and skipping remaining bubbles).
- `ReplySegmenter` & `OutboundLeakFirewall` (`KithAI/Orchestrator`): linear-time fenced code & list block placeholder protection, 0ms rule-based anti-slop cleanup & `>= 6` repeat folding (exempting Base64, URLs, verbatim repeat, and non-empty fallback) with tunable bubble splitting (`.compact` / `.natural` / `.chatty`, capped `<= 5`), plus mandatory 6-step ordered outbound leak prevention (`stripThinkingBlocks` → `stripPseudoProtocols` → `guardPromptAndAudience` → `redactSensitiveCredentials` with Luhn/ID/PEM checks → grapheme/code-fence-safe `safeUTF16Truncate` → redacted `auditLog`).
- `ThinkingGuard` & `TurnPipeline` (`KithAI/Orchestrator`): reasoning-only completion detection (`needsThinkingRescue` / `buildRescueRequest` doubling `maxOutputTokens` & down-shifting `reasoningEffort`), empty-reply zero-tool retry, end-to-end turn execution (`executeTurn` / `handleUserRecall`) combining recall blocking + one-shot burn-after-read recall tease, `BudgetGuard` hard-trip short-circuit, three-tier self-healing (`ModelRouter` → `DualLocalAuxiliaryBrain` → gentle offline copy, keeping whole-turn policy refusals isolated with `forbidMemoryIngestion = true`), and mandatory firewall + segmenter + locked epoch-checked bubble delivery.
- `ToolArgumentValidator` & `ToolSecurityKernel` (`KithAI/Safety`): strict JSON-schema argument validation (distinguishing JSON `Bool` vs `Int`, unknown-key/control-char rejection, `SSRFGuard` URL/IP literal checks, and `..`/absolute path traversal blocking) paired with fail-closed L0–L3 enforcement (dual-layer L3 registration & export block, group non-owner downgrade to group-safe L0, one-shot `ownerAuthorizationRevision`-bound `L2ConfirmationToken` anti-replay, and per-turn 6-step / 2-repeat loop circuit breakers).
- `EmergencyCommandRouter` (`KithAI/Safety`) & `Phase3BrainBridge` (`KithDaemon`): zero-LLM-token 4-command allowlist (`/无痕`, `/暂停 [1–10080]`, `/恢复`, `/状态`) with non-owner group protection, bridged at the top of the DAG via `BudgetEvolutionAdapter` (`EvolutionBudgetChecker` → `BudgetGuard`) and `DaemonPhase3Coordinator` (wiring `IncognitoController` 2h auto-exit, `HardwareMemoryGovernor`, `BudgetGuard`, `ModelRouter`, and `TurnPipeline`).

### Pure-Swift Real-Time Voice Contracts (`KithAI/Voice`)

- `VoiceContracts` & `VoiceReferenceAnalyzer` (`Sources/KithAI/Voice/VoiceContracts.swift`, `VoiceReferenceAnalyzer.swift`): links pinned `mlx-audio-swift 0.2.2` products (`MLXAudioCore`, `MLXAudioSTT`, `MLXAudioTTS`, `MLXAudioVAD`, `MLXAudioSTS`; verified via `MLXAudioLinkageProbe`) and defines pure `Sendable` voice DTOs (`PCMFloatChunk`, `ASRTranscriptEvent`, `TTSAudioChunk`, `VoiceReferenceHealthReport`, validated `VoiceReferenceProfile`, `TTSSynthesisRequest`, `VoiceVADDecision`, `SemanticTurnDecision`, `VoiceEngineKind`, `VoiceModelHealthState`), pure-math `VoiceReferenceAnalyzer.analyze(pcm:)` (3–15s duration, `>= -38 dBFS` RMS, `<= 2%` clipping, `< 60%` silence, finite-sample guard), and 5 minimal `Sendable` internal protocols (`StreamingASREngine`, `StreamingTTSEngine`, `VoiceActivityDetector`, `SemanticTurnDetector`, `AudioDenoiser`).
- `VoiceModelQuarantineStore` & `VoiceTierASRSelector` (`Sources/KithAI/Voice/VoiceModelQuarantineStore.swift`): `PathGuard`-confined pre-load model directory validator (`config.json` JSON object + non-empty weight check rejecting 0-byte truncations), non-destructive `<name>.quarantined-<unix_ts>` quarantine renamer, and 3-tier `HardwareMemoryTier` ASR route selector (`VoiceASRRoutePlan`).
- `MLXVoiceRuntimeBackend`, `ProductionMLXVoiceRuntimeBackend`, & `MLXVoiceEngineHub` (`Sources/KithAI/Voice/ProductionMLXVoiceRuntimeBackend.swift`, `MLXAudioVoiceEngines.swift`): actor-isolated `mlx-audio-swift 0.2.2` runtime (`Qwen3ASRModel`, `Qwen3TTSModel`/`Qwen3TTSReferenceConditioning`, `SileroVAD`, `SmartTurnModel`, `DeepFilterNetStreamer`, `MossFormer2SEModel`), automatic NaN/Inf poisoned-output quarantine, `HardwareMemoryGovernor` pressure eviction (`MLX.Memory.clearCache()`), and thin adapters for all 5 voice protocols.
- `AppleSpeechFastPathASR` & `AppleSpeechFastPathBackend` (`Sources/KithAI/Voice/AppleSpeechFastPathASR.swift`): `@available(macOS 26.0, *)`-guarded `SpeechAnalyzer` + `SpeechTranscriber` streaming fast path (`.macOS(.v15)` zero warnings) with zero-loss buffered PCM fallback to `Qwen3-ASR`.
- `CoreAudioHardwareProbe` & `SplitAudioRouteController` (`Sources/KithAI/Voice/CoreAudioHardwareProbe.swift`, `SplitAudioRouteController.swift`): CoreAudio hardware endpoint enumeration (`AudioDeviceTransport`, `AudioHardwareDeviceDescriptor`), deterministic Bluetooth A2DP/LE split routing (`SplitAudioRoutePlanner` defaulting to Bluetooth output + built-in/USB mic to avoid 8kHz HFP ducking), single-layer native VPIO (`SystemAVAudioEngineRouteApplier`), and tamper-checked `allowsSecondarySoftwareAEC == false` invariant.
- `BargeInTurnController` (`Sources/KithAI/Voice/BargeInTurnController.swift`): 3-tier barge-in sensitivity presets (`BargeInSensitivity`: `.sensitive` / `.balanced` / `.conservative` + `BargeInThresholds`), Push-to-Talk (`VoiceInputCaptureMode.pushToTalk` release commit), hard global mute dropping inbound PCM with zero VAD calls, SileroVAD + `SmartTurn` semantic endpointing (`UtteranceCommitTrigger`), opening-syllable preservation on barge-in, and immediate `DeliveryLockCoordinator.interruptDelivery(.ownerBargeIn)` + `VoicePlaybackInterrupter` cutoff.
- `CloudStreamingTTSEngine` & `DualTrackTTSRouter` (`Sources/KithAI/Voice/CloudStreamingTTSEngine.swift`, `VoiceAudioPayloadDecoder.swift`, `DualTrackTTSRouter.swift`): SSRF-enforced OpenAI-compatible/custom cloud streaming TTS (`CloudTTSSecretResolver` forbidding saved-key reuse across draft endpoint changes, redirect SSRF & credential stripping, disguised HTML rejection, lossless PCM16/WAV decoding), sentence-boundary seamless local/cloud hot-switching (`DualTrackTTSRouter.synthesizeSentence` with single-track failure fallback), reference vocal inspection, and 16kHz-resampled TTS→ASR closed-loop self-check (`TTSASRSelfCheckReport`).
- `VoiceAudioContainerInspector`, `VoiceMessagePolicyEngine`, & `VoiceOutboundTranscoder` (`Sources/KithAI/Voice/VoiceAudioContainerInspector.swift`, `VoiceMessagePolicyEngine.swift`): zero-`ffmpeg` pure-byte WAV/OGG Opus (RFC 7845 48kHz)/MP3 (ID3v2 + Layer III)/M4A (`moov`/`mvhd`) duration parser rejecting 4096B all-zero silent WAVs and HTML spoofs, 4-tier asynchronous IM voice policy with negation-first intent matching & Emoji stripping, and `PathGuard`/`ManagedFFmpeg`-confined `0600` OGG Opus/M4A outbound voice transcoding (`cacheDir`-relative `voice-outbound/<file>` paths).
- `VoiceCallModels` & `VoiceCallSessionActor` (`Sources/KithAI/Voice/VoiceCallModels.swift`, `VoiceCallSessionActor.swift`): 7-phase real-time voice call state machine (`.idle`/`.connecting`/`.listening`/`.thinking`/`.speaking`/`.muted`/`.ended`), immutable floating desktop capsule snapshots (`VoiceCallCapsuleSnapshot`), seamless cloud-outage degradation to `DualLocalAuxiliaryBrain` with one-time notice and automatic cloud recovery, barge-in cutoff, decoupled memory prefetch/enqueue hooks (`VoiceMemoryPrefetchHook`, `VoicePostTurnMemoryEnqueueHook`), `ModelRouterVoiceCloudResponder`, and idempotent hangup `VoiceCallSummaryCard`.
- `DaemonPhase5VoiceBridge` (`Sources/KithDaemon/Phase5VoiceBridge.swift`, `Phase5VoiceBridgeModels.swift`): top-layer acyclic bridge assembling `VoiceCallSessionActor`, `KithMemory.VoicePrefetcher` (enforcing zero external network calls with `VoicePrefetchTelemetry` and non-blocking post-turn memory queueing), `ChannelAdapter` capability-checked async IM voice delivery (`VoiceMessageDeliveryResult` with pre-send `VoiceAudioContainerInspector.inspectFile` and graceful plain-text fallback), and versioned `WebRTCAudioTrackSignal` handling (`WebRTCSignalAck`, closing active calls on `.hangup`).

### Equal Multi-Channel IM Gateway (`KithChannels`)

- `ChannelWebSocketTransport` / `ChannelHTTPTransport` / `URLSessionChannelTransport` (`KithChannels/Transport`): pure `Sendable` transport abstractions (with bounded streaming `downloadBounded` anti-OOM protection), `ConnectionGenerationGuard` (monotonic generation anti-race & macOS sleep/wake wall-clock jump detection), and `ChannelEndpointValidator` (reusing `SSRFGuard` across `http`/`https`/`ws`/`wss`, optionally permitting local loopback `127.0.0.1`/`localhost`/`::1` while always blocking LAN/private/metadata ranges).
- `InboundEventDeduplicator` & `ReconnectBacklogGuard` (`KithChannels/Pipeline`): bounded LRU dual-key (`platformMessageID` + `eventID`) deduplicator with deterministic TTL expiry, and reconnect backlog guard dropping stale (`> 5min`) or burst-cap (`> 10` per reconnect window) messages while preserving original platform timestamps.
- `ChannelMediaNormalizer`, `ForwardMessageFlattener` & `ChannelOutboxCoordinator` (`KithChannels/Pipeline`): zero-Base64 bounded media downloader with magic-byte allowlist (blocking spoofed HTML/SVG/Mach-O/ELF/PE) and `0600` `PathGuard`-confined cache storage + UTF-8/GB18030 NUL-safe text attachment reader; bounded recursive (`<= 4` depth, `<= 50` nodes) merged-forward flattener; and At-most-once `idempotencyKey` outbox coordinator forbidding automatic retries on `.sending` or `.uncertain`.
- `OneBotModels`, `OneBotFaceCatalog` & `OneBotCodec` (`KithChannels/OneBot`): strongly typed `Sendable` OneBot v11 / Milky bidirectional codec (closed outbound segment/action allowlists with zero raw `qq-api` or untyped `call` escape hatches), adapter-private `internal` system face catalog, strict `self_id`/`channelID` anti-crosstalk quote lookup verification, `sub_type == 7` filtering, three-shape merged-forward decoding via `ForwardMessageFlattener`, and poke/recall event mapping.
- `OneBotAdapterConfig` & `OneBotChannelAdapter` (`KithChannels/OneBot`): `ChannelAdapter` actor supporting forward and authenticated reverse (`OneBotReverseWebSocketAcceptor`) WebSocket modes, Bearer-header-only auth (blocking query `access_token`/`token`), `ChannelEndpointValidator` SSRF enforcement, `ConnectionGenerationGuard` sleep/wake ping probing (`probeHeartbeatIfNeeded`), permanent `.wrongAccount` reconnect freeze, At-most-once `ChannelOutboxCoordinator` send, and graceful `get_forward_msg` / `delete_msg` degradation.
- `TelegramModels`, `TelegramWireSupport` & `TelegramCodec` (`KithChannels/Telegram`): strongly typed Telegram Bot API bidirectional codec implementing Thread-as-Chat mapping (`telegram:dm:<id>`, `telegram:group:<id>`, `telegram:group:<id>#<thread>`), `getMe` profile decoding, UTF-16 safe mention/reply/`forward_origin`/largest-photo parsing, `4096`-unit text chunking & `1024`-unit media caption auto-splitting, and header-injection-safe RFC 7578 `multipart/form-data` encoding.
- `TelegramAdapterConfig`, `FileTelegramOffsetStore` & `TelegramChannelAdapter` (`KithChannels/Telegram`): pure Long-Polling `ChannelAdapter` actor (zero webhook exposure) enforcing `ChannelEndpointValidator` SSRF checks, Bot Token zero-leak redaction (`lastErrorDiagnostic()`), `getMe` `.wrongAccount` freeze, single-generation polling with post-dispatch atomic monotonic cursor saves (`paths.stateDir/telegram-offsets/<adapterID>.offset`), `getFile` + `ChannelMediaNormalizer` caching, At-most-once outbox send with `> 1024` caption split, `sendChatAction(typing)` topic support, and `deleteMessage` 48h graceful degradation.
- `ChannelCharacterRouter`, `GroupAccessPolicy` & `ChannelHealthAlertMonitor` (`KithChannels/Governance`): strict 1:1 `(platform, accountID) -> characterID` routing with multi-platform sharing & atomic adapter removal; fail-closed 3-rule group policy (allowlist with Telegram parent-group topic inheritance, `@`/reply/name-call trigger gate, and owner-profile write purity); and SSRF-guarded, `LogRedactor`-scrubbed 24h outage/wrong-account/recovery webhook alerting (`genericJSON` & `bark`) with cooldown anti-storm protection.
- `RegretRemoteSyncCoordinator` & `DaemonPhase4ChannelBridge` (`KithDaemon`): top-layer DAG bridge connecting equal `ChannelAdapter`s (`OneBotChannelAdapter`, `TelegramChannelAdapter`) with `ChannelCharacterRouter`, `GroupAccessPolicy`, `ChannelHealthAlertMonitor`, `FollowupScheduler.resetMisses` (original platform timestamp), `DaemonPhase3Coordinator`, inbound recall hooks (`TurnDebouncer` + `TurnPipeline.handleUserRecall`), and unconditional local `RegretCascadeCleaner` + tombstones on both remote-sent and degraded (`48h` / permission-denied) regret requests.

### Native Desktop Design System & Localization (`KithApp`)

- `L10nKey` & `L10n` (`Sources/KithApp/DesignSystem/L10n.swift`, `Sources/KithApp/Resources/Localizable.xcstrings`): strongly typed `Sendable` localization keys bound exclusively to `KithApp`'s `Bundle.module` with 100% key parity across `zh-Hans` and `en`, plus compiled `.strings` table inspection helpers (`localizationTableURL(for:)`, `loadLocalizedTable(for:)`).
- `SRGBColor`, `WCAGLevel`, `WCAGContrastResolution`, & `WCAGContrastResolver` (`Sources/KithApp/DesignSystem/ThemeModels.swift`): finite `[0, 1]` sRGB color value with standard WCAG 2.1 linearization (`0.04045`), alpha-over compositing contrast ratio, and minimal-shift HSL lightness/opacity auto-correction guaranteeing `>= 4.5:1` (`.bodyText`) and `>= 3.0:1` (`.largeTextOrIcon`).
- `ThemePresetID`, `ThemeConfiguration`, `ResolvedThemePalette`, & `ThemeJSONCodec` (`Sources/KithApp/DesignSystem/ThemePresets.swift`, `ThemeConfiguration.swift`): 4 curated Light/Dark high-chroma presets (`.auroraMist`, `.sakuraAmber`, `.mintBreeze`, `.midnightVelvet`) with 9-anchor 3×3 `MeshGradient` palettes natively passing WCAG AA, free-form hue/saturation/glass/character-accent overrides, and bounded schema-validated JSON import/export (`schemaVersion == 1`).
- `KithGlassRenderResolver`, `KithGlassSurfaceModifier`, `KithGlassGroupContainer`, & `KithAmbientMeshBackground` (`Sources/KithApp/DesignSystem/KithGlassSurface.swift`): pure `Sendable` Liquid Glass / macOS 15 `.ultraThinMaterial` / opaque anti-bleed resolver (`KithGlassSurfaceRole`, `KithGlassMaterialMode`, `KithAmbientBackdropMode`, `KithGlassSurfaceSpec`) paired with zero-warning macOS 26+ `.glassEffect` + `GlassEffectContainer` and accessibility-degrading 3×3 `MeshGradient` views.
- `ThemeStore` (`Sources/KithApp/DesignSystem/ThemeStore.swift`): `@Observable @MainActor` zero-restart theme container with atomic validated `applyConfiguration` / `importThemeJSON`, preset/appearance/character-accent setters, and `EnvironmentValues` entries (`kithThemeStore`, `kithResolvedPalette`).
- `DesktopControlContracts` (`Sources/KithContracts/DesktopControlContracts.swift`, `DaemonIPCContracts.swift`, `KithDaemonRuntime.swift`): active-lease summaries (`ActiveLeaseKind`, `ActiveLeaseItem`, `ActiveLeaseSummary`), explicit three-state `SecretPatchState` (`.unchanged` / `.replace(String)` / `.clear`), endpoint-change secret-wipe guard (`ProviderCredentialPatch.validate()`), optimistic-revision `RuntimeConfigPatch` / `RuntimeConfigAppliedSnapshot`, and local UDS RPCs `.getActiveLeases` / `.applyRuntimeConfig` + `.runtimeConfigUpdated` push events (`requiredRestart == false`).
- `FloatingQuickPanelController` (`Sources/KithApp/Windowing/FloatingQuickPanelController.swift`): pure `Sendable` `FloatingPanelState` / `FloatingPanelStateMachine` (auto-hide on `handleWindowDidResignKey` when unpinned, stay open when pinned, preserve unsent drafts across hides), `KithFirstMouseHostingView` (`acceptsFirstMouse == true`), and non-activating floating `NSPanel` controller decoupled from `AppActivationCoordinator`.
- `GracefulExitCoordinator` & `GracefulExitConfirmationView` (`Sources/KithApp/Windowing/GracefulExitCoordinator.swift`): `@Observable @MainActor` single-flight quit/restart coordinator querying `ActiveLeaseSummary`, proceeding immediately when idle or presenting a 3-choice (`waitForCompletionThenProceed` / `abortActiveAndProceed` / `cancel`) Liquid Glass confirmation sheet while blocking duplicate clicks.
- `MenuBarControlCardView`, `MenuBarControlState`, & `MenuBarControlAction` (`Sources/KithApp/Windowing/MenuBarControlCardView.swift`): strictly 6-action (`allCases.count == 6`) Liquid Glass menu bar control card displaying voice mute state, incognito countdown, 3-tier memory/daemon health, channel alert badge, outreach pause toggle, and graceful quit entry via 100% `L10n` copy.
- `WorkbenchContracts` (`Sources/KithContracts/WorkbenchContracts.swift`): pure `Sendable` workbench DTOs (`ChannelBadgeKind`, `CharacterSidebarItem`, `TimelineCursorPageRequest`, `TimelineMessageStatus`, `TimelineMessageItem`, `TimelineCursorPage`, `RegretActionKind`, `RegretActionReceipt`) and `MicroCostFormatter` preserving 4 decimal places for micro-costs (`0 < amount < 0.01`).
- `CharacterSidebarViewModel` & `ConversationViewModel` (`Sources/KithApp/Workbench/CharacterSidebarViewModel.swift`, `ConversationViewModel.swift`): `@Observable @MainActor` character-centric sidebar (strictly configured channel filters, draft flush on switch, growth-dot clearing) and long-session workbench ViewModel (monotonic `requestSeq` stale-response dropping, cursor pagination, 16ms/60fps streaming coalescing, CJK `isComposing` Return guard, `⌘S` write-lock revision, interrupted resume queue, and regret remote-degradation sync).
- `MessageMarkdownParser` & `ChatWorkbenchView` (`Sources/KithApp/Workbench/MessageMarkdownParser.swift`, `ChatWorkbenchView.swift`): pure `Sendable` block/inline parser preserving fenced code indentation and separating currency `$` from genuine LaTeX math, paired with a thin `LazyVStack` Liquid Glass workbench view (regret context menu, resume queue, gentle two-layer error card, and preview-confirmed composer).
- `ScreenCaptureController`, `ScreenCaptureFilterPolicy`, & `PDFPreviewCardView` (`Sources/KithApp/Workbench/ScreenCaptureService.swift`, `PDFPreviewCardView.swift`): manual-only (`allowsBackgroundOrScheduledCapture == false`) `ScreenCaptureKit` one-shot capture excluding all `ownerPID == selfPID` Kith windows into a confirmation preview slot, plus `PDFDocumentInspector` soft-truncated metadata extraction and expandable `PDFKit.PDFView` cards.
- `CompanionPanelContracts` (`Sources/KithContracts/CompanionPanelContracts.swift`): pure `Sendable` cross-process voice HUD DTOs (`DesktopVoiceCallPhase`, `DesktopTTSTrackChoice`, `DesktopBargeInSensitivity`, `DesktopVoiceCapsuleState`, `DesktopVoiceTranscriptLine`, `DesktopVoiceCallSummaryCard`) and gentle Brain Inspector DTOs (`BrainMemorySourceKind`, `BrainMemoryClueCard`, `BrainInspectorSnapshot`).
- `VoiceCallHUDView`, `VoiceCallSummaryCardView`, & `BrainInspectorDrawerView` (`Sources/KithApp/CompanionPanels/VoiceCallHUDView.swift`, `BrainInspectorDrawerView.swift`): rollback-safe `VoiceCallHUDViewModel` (mute, PTT, next-sentence TTS hot-switch, Bluetooth split-mic, 3-tier barge-in, idempotent hangup summaries) + Liquid Glass floating HUD & expandable transcript cards, plus `BrainInspectorSanitizer` (stripping raw JSON payloads & scrubbing secrets via `LogRedactor`) and default-collapsed 4-card gentle Brain Inspector drawer.
- `CompanionManagementContracts` (`Sources/KithContracts/CompanionManagementContracts.swift`): pure `Sendable` DTOs (`DesktopMemoryEntry`, `DesktopDynamicTraitItem`, `DesktopPersonaSnapshotItem`, `StorageAssetKind`, `ManagedStorageItem`, `ResourceWorkerItem`, `RollingSnapshotSummary`, `CredentialDiagnosticIssue`, `CredentialResetReceipt`).
- `MemoryEvolutionReviewView`, `StorageAndDiagnosticsViewModel`, & `StorageAndDiagnosticsView` (`Sources/KithApp/CompanionPanels/MemoryEvolutionReviewView.swift`, `StorageAndDiagnosticsViewModel.swift`, `StorageAndDiagnosticsView.swift`): memory search/edit/tombstone-delete, auto-pinning on manual dynamic-trait edit, growth-dot clear, full-version rollback, above-hardware memory tier warning, external SSD offline read-only download gate, busy-asset deletion block, validated zero-restart hot config patches, and `.broken-*` credential self-healing reset.
- `ColdStartOnboardingViewModel` & `ColdStartOnboardingView` (`Sources/KithApp/Onboarding/ColdStartOnboardingViewModel.swift`, `ColdStartOnboardingView.swift`): 60-second 2-step onboarding with top-level migration archive restore shortcut, Step 1 hot-applied API chat unlock (`SecretPatchState`), Step 2 `validateBotAndOwnerNotEqual` loop guard, and strictly on-demand TCC permission requests.
- `KithDesktopAppController`, `KithDesktopRootView`, & `KithAppEntry` (`Sources/KithApp/KithDesktopAppController.swift`, `KithDesktopRootView.swift`, `KithAppEntry.swift`): full native SwiftUI `App` (`WindowGroup` + `MenuBarExtra(.window)`), `LocalUDSClient` zero-restart hot-config & active-lease bridges, and deterministic `makePreviewDemo()` assembly.

### Transparent Desktop Avatar & Multimodal Contracts (`KithContracts`, `KithApp/Avatar`)

- `MultimodalContracts` (`Sources/KithContracts/MultimodalContracts.swift`): pure `Sendable` desktop avatar geometry and policy contracts (`AvatarRect` with finite + `>= 64pt` clamping, `AvatarSnappedEdge`, `AvatarDisplayBounds`, `AvatarOverlayGeometry` clamped to `0.5...2.5`, `AvatarVisibilityPolicy` with `hideInFullScreenApps` / `hideDuringScreenSharing` / `stayPutLocked`, `AvatarPlaybackState`) and deterministic `AvatarOverlayGeometryPolicy` (`snapToEdges`, `clampToAvailableDisplays` multi-display hot-unplug recovery, `shouldHideAvatar`, `resolveEnvelopeSlot`).
- `AvatarPlaybackController`, `AvatarRendererAdapter`, & `AvatarAlphaPlayerView` (`Sources/KithApp/Avatar/AvatarAlphaPlayerView.swift`): 5-slot HEVC-with-Alpha transparent `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` (`isOpaque = false`, `backgroundColor = CGColor.clear`) player implementing `AvatarRenderer` without concurrency warnings, backed by a zero-asset breathing luminous orb placeholder (`AvatarPlaceholderOrbView`) when a slot has no custom video.
- `AvatarOverlayPanelController` (`Sources/KithApp/Avatar/AvatarOverlayPanelController.swift`): borderless `.nonactivatingPanel` click-through (`ignoresMouseEvents == true` by default) overlay controller unlocking drag/proportional-scale while holding Option (`⌥`) unless `stayPutLocked` is enabled, applying 18pt magnetic edge snapping, recovering off-screen windows on display unplug (`reconcileDisplays`), enforcing full-screen/screen-sharing stealth (`sharingType = .none`), and staying decoupled from `AppActivationCoordinator`.
- `AlphaMaskTemporalSmoother`, `AppleVisionMaskExtractor`, & `VisionAlphaMattingPipeline` (`Sources/KithAI/Multimodal/VisionAlphaMattingPipeline.swift`): zero-download native macOS `Vision` foreground/person mask extraction (`VNGenerateForegroundInstanceMaskRequest` → `VNGeneratePersonSegmentationRequest`), deterministic per-pixel EMA temporal smoothing (`beta ∈ [0.05, 1.0]`, auto-reset on resize), and `CIContext(mtlDevice:)` + `CIBlendWithMask` linear-mask compositing into true-alpha RGBA8 `CGImage` frames.
- `AvatarMotionPromptTemplates` & `AvatarHEVCAlphaTranscoder` (`Sources/KithAI/Multimodal/AvatarHEVCEncoderSupport.swift`): 5-slot seamless chroma-key loop prompt generator and `PathGuard`-confined `ManagedFFmpeg` HEVC-with-Alpha (`.mov`) muxer enforcing `-protocol_whitelist file,pipe`, `hevc_videotoolbox`, `-alpha_quality`, `-tag:v hvc1`, `-movflags +faststart`, pre-spawn character/path validation, and `0600` output permissions.
- `UVRuntimeContracts` (`Sources/KithContracts/UVRuntimeContracts.swift`): pure `Sendable` contracts for 5 isolated `uv` sub-venvs (`UVSubVenvKind`, `UVSubVenvSpec` with `catalogSpec(for:)` baseline including `MatAnyone 2` `S-Lab License 1.0` `requiresNonCommercialConsent == true` and zero RVC, `UVEnvironmentStatus`, `UVSubVenvSnapshot`, `MultimodalConsentRecord`).
- `UVLockValidator`, `SlidingLogWindow`, & `UVRuntimeManager` (`Sources/KithCore/Runtime/UVLockValidator.swift`, `SlidingLogWindow.swift`, `UVRuntimeManager.swift`): pre-spawn zero-preview `uv.lock` TOML & exact-pin (`==` / 40-hex `git+https`) validator, UTF-8 boundary-safe 4 KB `tqdm` `\r`-collapsing sliding log window, and actor-coordinated 5-venv provisioning/execution/inspection sharing `UV_CACHE_DIR` (`<cacheDir>/uv`) and `UV_PYTHON_INSTALL_DIR` (`<runtimeDir>/uv/python`) with `UV_PYTHON_PREFERENCE=only-managed`, `UV_NO_CONFIG=1`, `HF_HUB_DISABLE_XET=1`, busy mutual-exclusion (`isBusy(kind:)`), and `-pgid` grandchild reaping.
- `MultimodalConsentLedger`, `UVSubVenvCleanupGuard`, & `MultimodalConsentSheetView` (`Sources/KithCore/Runtime/RuntimeConsentAndLeaseGuard.swift`, `Sources/KithApp/Avatar/MultimodalConsentSheetView.swift`): `0600` persisted consent ledger (`MultimodalTriggerOrigin` / `MultimodalDownloadGateDecision`) enforcing zero silent IM downloads and upstream license-change re-consent, APFS-safe `pyvenv.cfg` regular-file verified cleanup guard with busy-mutex and monotonic `scanEpoch` stale-scan rejection, and 100% `L10n` desktop consent sheet with mandatory non-commercial checkbox lock.
- `MediaRoutingContracts`, `MediaPrivacyClassifier`, `MediaRoutingEngine`, & `SerialLocalMediaQueue` (`Sources/KithContracts/MediaRoutingContracts.swift`, `Sources/KithAI/Multimodal/MediaRouter.swift`): deterministic 3-track image router (`localMflux` / `cloudAPI` / `googleColab`), 3-tier hardware `mflux` cache budget (`4`/`8`/`16 GB`), 32px dimension alignment, non-edit reference-image text fallback, blind-vision anti-hallucination note, privacy-to-cloud hard block (`LogRedactor` + explicit/PII rules), multi-speaker group L2 block, and cap-4 FIFO serial queue with immediate mid-queue cancellation eviction (`KithErrorCode.rateLimited`).
- `MfluxLocalImageBackend`, `GoogleColabImageBackend`, `CloudImageGenerationBackend`, & `ImageMagicValidator` (`Sources/KithAI/Multimodal/LocalAndColabImageBackends.swift`, `CloudImageGenerationBackend.swift`): 3-track execution backends enforcing `--low-ram`/dynamic `4`/`8`/`16 GB` cache limit/`--prompt=`/`HF_HUB_OFFLINE=1`/`truststore`/`PathGuard` ref validation (`mflux`), hop-by-hop `SSRFGuard` + Gemini header-only auth + Seedream `watermark: false` + OpenAI 400 strip-parameter single retry + `fallbackable == false` moderation refusal + 120s/20 MB/magic-byte CDN download (`cloudAPI`), and unconditional detached VM destruction on completion/error/cancellation (`googleColab`).
- `SingingCoverContracts`, `DualRoFormerStemSeparator`, `SoulXSingerSVCBackend`, `YingMusicSVCBackend`, & `ZeroShotCoverPipeline` (`Sources/KithContracts/SingingCoverContracts.swift`, `Sources/KithAI/Multimodal/CoverStemSeparatorSupport.swift`, `ZeroShotCoverPipeline.swift`): zero-RVC singing cover pipeline with offline `download_checks.json`, isolated Stage-1/Stage-2 RoFormer subdirectories (graceful dereverb fallback), pluggable `SoulX-Singer`/`YingMusic-SVC` A/B switching (`Python 3.12.16` `venv-svc`), automatic dry-vocal SHA-256 feature-cache invalidation, noisy-stdout last-line JSON receipt parsing, `PathGuard` local-only input enforcement, `0600` outputs, and unconditional `defer` staging cleanup.
- `ChorusWindowLocator`, `DereverbFlatnessGuard`, `VocalActivityGate`, `CoverMasteringEngine`, & `CoverDeliverySanitizer` (`Sources/KithAI/Multimodal/CoverMasteringDSP.swift`, `CoverMasteringSupport.swift`): 5 automated singing-cover DSP primitives (O(N) sliding RMS chorus locator, pure-Swift radix-2 FFT spectral flatness dereverb noise-burst fallback, `-50 dBFS` instrumental early rejection, `ManagedFFmpeg` `loudnorm`/`amix=inputs=2:duration=longest:normalize=0`/`alimiter=limit=0.95`/`afade`/`320k` full-mix & acapella mastering with `0600` output and `isSessionCurrent()` suppression, and `LogRedactor`-scrubbed companion failure copy).
- `MatAnyone2Adapter`, `ShortVideoAnalyzer`, `VideoAnalysisLRUCache`, `PDFTextAnalyzer`, & `SecureWebReadAnalyzer` (`Sources/KithAI/Multimodal/MatAnyone2Adapter.swift`, `ShortVideoAndPDFAnalyzers.swift`, `PDFTextAnalyzer.swift`, `SecureWebReadAnalyzer.swift`): `S-Lab License 1.0` consent-gated `MatAnyone 2` adapter (`KithErrorCode.permissionDenied` before spawn, `0600` output, `defer` cleanup), `AVFoundation` MP4/MOV fast path + `ManagedFFmpeg` MKV/WebM fallback (`<= 100 MB` / `<= 300s` / `<= 12` frames / ASR silence-hallucination guard / LRU-64 cache / `PDFKit` pre-mmap `<= 50 MB` soft truncation), and hop-by-hop `SSRFGuard` + GB18030 + O(N) HTML sanitizer + random 128-bit Nonce fence + per-session `WebReadRateLimiter`.
- `DaemonPhase7MultimodalBridge` (`Sources/KithDaemon/Phase7MultimodalBridge.swift`, `Phase7MultimodalBridgeModels.swift`): top-layer acyclic multimodal coordinator enforcing pre-reclaim `MultimodalConsentLedger` gates, 3-tier `HardwareMemoryGovernor` mutual exclusion (`<= 16GB` reclaims local MLX before `.localImageMflux`/`.singingCover`/`.matAnyone2` while sparing `.cloudImage`/`.colabImage` and allowing `>= 24GB` coexistence), `ActiveLeaseSummary` (`.mediaSubprocess`) quit protection, instant `cancelTask` cancellation propagation, and `ChannelCaps` IM delivery probing with `.downgradeToDesktopNotice` fallback.

### Diagnostics & Sanitized Bundle Export (`KithCore/Diagnostics`)

- `ProcessMemorySnapshot` & `ProcessMemoryMetrics` (`Sources/KithCore/Diagnostics/ProcessMemoryMetrics.swift`): captures current-process Mach `TASK_VM_INFO` `phys_footprint` and `resident_size` alongside `HardwareMemoryTier`, numeric `osVersionString`, and CPU `architecture` with zero hostnames, hardware identifiers, or usernames.
- `DiagnosticTextSanitizer`, `DiagnosticBundleInput`, `DiagnosticBundleReceipt`, & `DiagnosticBundleExporter` (`Sources/KithCore/Diagnostics/DiagnosticBundleExporter.swift`): exports zero-leakage `0600` `.zip` diagnostic archives via `ProcessGroupRunner` + `/usr/bin/ditto` (zero `/bin/sh -c`), enforcing `LogRedactor` + bare bot-token redaction, `<KITH_ROOT>`/`<HOME>`/`<USER>` path scrubbing, recursive JSONL chat-body stripping (`[REDACTED_CHAT_CONTENT]`), `PathGuard` + `Darwin.lstat(S_IFREG)` log-only filtering (rejecting `.sqlite*`, `secrets.enc`, and out-of-bounds files), pre-spawn output-path validation, and unconditional `defer` staging cleanup.

### Lightweight Release Update Checker (`KithCore/Release`)

- `SemanticVersion`, `ReleaseUpdateNotice`, `ReleaseUpdateStatus`, `ReleaseUpdateTransport`, `URLSessionReleaseUpdateTransport`, & `ReleaseUpdateChecker` (`Sources/KithCore/Release/ReleaseUpdateChecker.swift`): Sparkle-free GitHub Releases stable-version checker enforcing strict `MAJOR.MINOR.PATCH` parsing (ignoring `draft`, `prerelease`, and prerelease suffixes), hop-by-hop HTTPS + `SSRFGuard` redirect validation (`<= 3` hops, `<= 256 KiB` body cap, 10s timeout), HTTPS `html_url` validation, and non-intrusive `brew upgrade --cask kith` upgrade copy without auto-downloading or executing remote binaries.

### Tool Security Tiers (`ToolSecurityTier`)

- `.l0ReadOnly` — Read-only queries (exposed to LLM, no confirmation).
- `.l1LocalWriteOrParse` — Local bounded writes/parsing (exposed to LLM, no confirmation).
- `.l2MeteredCompute` — Metered external/heavy actions (exposed to LLM, `requiresExplicitConfirmation == true`).
- `.l3ForbiddenSystem` — High-sensitivity OS actions (`isExposedToLLM == false`, completely hidden from all LLM tool schemas).

---

## 5. Domain Error Codes (`KithErrorCode`)

Every `KithDomainError` carries a stable `code`, a localized `.xcstrings` `userFacingSummaryKey`, a sanitized `diagnosticDetail`, and `isRetryable`:

| Enum Case | Wire String Value | Typical Trigger |
| :--- | :--- | :--- |
| `.invalidContractFormat` | `"contract.invalid_format"` | Malformed `ChannelEntityID`, IPC frame, proxy/mirror URL, or env key |
| `.securityPathTraversal` | `"security.path_traversal"` | Path escapes `KithPaths` root, symlink escape, deletion guard, or protected env override |
| `.securitySSRFBlocked` | `"security.ssrf_blocked"` | Blocked URL scheme, local hostname, private/loopback/metadata IP, or DNS failure |
| `.securityToolForbidden` | `"security.tool_forbidden"` | Attempt to invoke an L3 forbidden tool |
| `.permissionDenied` | `"security.permission_denied"` | Missing non-commercial license consent (e.g., `S-Lab License 1.0`) or forbidden silent IM download |
| `.secretStoreFailure` | `"secret.store_failure"` | Keychain `OSStatus` error, corrupted/tampered `secrets.enc`, or wrong passphrase |
| `.storageExternalVolumeOffline` | `"storage.external_volume_offline"` | External SSD disconnected or sentinel UUID mismatch |
| `.storagePersistenceFailure` | `"storage.persistence_failure"` | SQLite downgrade refusal, I/O error, or log flush/rotation failure |
| `.budgetExceeded` | `"ai.budget_exceeded"` | Daily/background token or cost budget cap reached |
| `.providerUnavailable` | `"ai.provider_unavailable"` | Remote or local inference provider unreachable |
| `.channelDisconnected` | `"channel.disconnected"` | IM transport connection dropped |
| `.channelWrongAccount` | `"channel.wrong_account"` | Logged-in IM account mismatches bound character account (halts reconnect) |
| `.daemonIPCProtocolMismatch` | `"daemon.ipc_protocol_mismatch"` | Unsupported RPC or wire protocol mismatch |
| `.daemonAlreadyRunning` | `"daemon.already_running"` | Exclusive `flock` held on `kithd.pid` by an active daemon |
| `.daemonUnavailable` | `"daemon.unavailable"` | Local UDS socket unreachable or disconnected mid-request |
| `.subprocessFailed` | `"runtime.subprocess_failed"` | External binary (`ffmpeg`/Python), IOKit assertion, or `SMAppService` error |
| `.rateLimited` | `"runtime.rate_limited"` | Bounded local queue capacity (`1...4`) or session rate limit reached |
