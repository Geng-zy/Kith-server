# Phase 5 细化技术规格书：100% 纯 Swift 实时语音与异步语音条（`Step 26 – Step 29`）

> 本文档指导 Phase 5（`Step 26 – Step 29`，主落位 `Sources/KithAI/Voice/` 及顶层 `Sources/KithDaemon/Phase5VoiceBridge.swift`，配 `KithAITests` / `KithDaemonTests`）的 Swift 6 原生编码实现。严格遵守 `AGENTS.md` 全部红线：100% 纯 Swift 原生语音核（零常驻 Python）、`mlx-audio-swift 0.2.2` 精确锁版、绝对禁止在系统 VPIO 之上叠加二次软件 AEC、严守无环 DAG、三档硬件自适应内存调度（严禁硬编码 16GB）、单文件 `≤ 400–500` 行、Swift 6 严格并发零警告、公开仓库 100% 脱敏。

---

## 1. 已核验锁版 API 基线（零脑补符号）

### 1.1 `mlx-audio-swift 0.2.2` 导出产品与实查类型
- **库产品清单**：`MLXAudioCore`、`MLXAudioTTS`、`MLXAudioSTT`（`KithAI` 已链接）；**`MLXAudioVAD` 与 `MLXAudioSTS` 须在 Step 26a 补充至根 `Package.swift` 的 `KithAI` 依赖列表**（保持 `mlx-audio-swift == 0.2.2` 与 `mlx-swift == 0.33.1` 零漂移）。
- **已核验核心公开类型**：
  - `MLXAudioSTT`：`Qwen3ASRModel`（`generate(audio:generationParameters:) -> STTOutput`、`generateStream(...)`）；
  - `MLXAudioTTS`：`Qwen3TTSModel: Module, SpeechGenerationModel`（`generate(...)`、`generateStream(...)`、`prepareReferenceConditioning(...) -> Qwen3TTSReferenceConditioning` 实现 3s 零样本音色克隆、`fromPretrained`、`fromModelDirectory(_:)`）；
  - `MLXAudioVAD`：`SileroVAD`（`initialState(batchSize:sampleRate:)`、`feed(...)`、`predictProba(...)`、`getSpeechTimestamps(...)`）、`FSMNVAD`、`SmartTurnModel`（`prepareInputFeatures(_:sampleRate:)`、`predictEndpoint(_:threshold:) -> SmartTurnEndpointOutput`）；
  - `MLXAudioSTS`：`DeepFilterNetStreamer`（`reset()`、`processChunk(_:isLast:) -> [Float]`、`flush()`）、`DeepFilterNetStreamingConfig`、`MossFormer2SEModel: STSModel`（`fromPretrained`、`fromDirectory(_:)`、`fromLocal(_:)`）。

### 1.2 macOS SDK 实查原生语音与音频路由 API
- **`Speech` 框架（macOS 26+ 快路径）**：`final public actor SpeechAnalyzer: Sendable`（`init(modules:options:)`、`init(inputSequence:modules:options:analysisContext:volatileRangeChangedHandler:)`）与 `final public class SpeechTranscriber: SpeechModule, LocaleDependentSpeechModule`（`init(locale:preset:)`），均标注 `@available(macOS 26.0, *)`（源码以 `#if canImport(Speech)` + `if #available(macOS 26.0, *)` 守卫，兼容 `.macOS(.v15)` 部署目标零警告）。
- **`AVFAudio` / `CoreAudio` 分离路由与原生 VPIO**：
  - `AVAudioIONode.setVoiceProcessingEnabled(_:)`、`isVoiceProcessingBypassed`、`isVoiceProcessingAGCEnabled`（macOS 10.15+）；
  - `CoreAudio` 设备探测：`kAudioHardwarePropertyDevices`、`kAudioDevicePropertyTransportType`、`kAudioDevicePropertyStreams`、`kAudioDeviceTransportTypeBluetooth` / `kAudioDeviceTransportTypeBluetoothLE` / 内置麦传输类型；通过 `kAudioOutputUnitProperty_CurrentDevice` 分别绑定输出与输入设备，防止蓝牙耳机因同时采集麦克风被迫切换 8kHz HFP 糊音。

---

## 2. 模块边界与目录规划（严守无环 DAG）

- `KithAI` 仅依赖 `KithCore`（含 `KithContracts`）与 MLX 家族，**严禁反向依赖 `KithMemory`、`KithChannels` 或 `KithDaemon`**。
- 跨模块通话闭环（`KithMemory.VoicePrefetcher` 零外网记忆预取、`KithAI.TurnPipeline`/`DualLocalAuxiliaryBrain`、`KithChannels` 异步语音条发送与 `DaemonIPCContracts` 悬浮胶囊/通话卡片事件）统一装配于顶层 `Sources/KithDaemon/Phase5VoiceBridge.swift`：

```text
Sources/KithAI/Voice/
├── VoiceContracts.swift            # Step 26a: 纯 Sendable 语音模型与 5 协议抽象
├── MLXAudioVoiceEngines.swift      # Step 26b: Qwen3-ASR/TTS、SileroVAD、SmartTurn、DeepFilterNet/MossFormer2、坏权重隔离与三档内存回收
├── AppleSpeechFastPathASR.swift    # Step 26b: macOS 26+ SpeechAnalyzer 端侧快路径 ASR（16GB 优先）
├── SplitAudioRouteController.swift # Step 27a: CoreAudio 蓝牙放音+Mac 麦分离路由、防压音、VPIO 单层防叠 AEC
├── BargeInTurnController.swift     # Step 27b: 3 档打断灵敏度、PTT、全局静音、VAD+SmartTurn <100ms 掐断
├── DualTrackTTSRouter.swift        # Step 28a: 本地 Qwen3-TTS / 云端流式 TTS 下一句无缝热切换 + 参考干声体检与语速
├── VoiceMessagePolicyEngine.swift  # Step 28b: 4 档异步 IM 语音条策略、求语音意图（排否定词）、纯字节容器头校验、Emoji 剥离与 ManagedFFmpeg 转码
└── VoiceCallSessionActor.swift     # Step 29a: 7 态通话状态机、悬浮胶囊快照、断网降级端侧脑与通话汇总卡片

Sources/KithDaemon/
└── Phase5VoiceBridge.swift         # Step 29b: 接入 VoicePrefetcher 零外网预取、TurnPipeline、ChannelAdapter 语音条与 WebRTC 音轨预留接口
```

---

## 3. Step 26 — 100% 纯 Swift `mlx-audio-swift` 内核与 `SpeechAnalyzer` 快路径

拆分为 `26a`（`Package.swift` 补齐 `MLXAudioVAD`/`MLXAudioSTS` + 纯 `Sendable` 语音契约与协议）与 `26b`（MLX 引擎封装、坏权重隔离、三档内存治理与 `SpeechAnalyzer` 快路径）：

### 3.1 Step 26a：依赖补齐与 `VoiceContracts.swift`
- 在 `Package.swift` 中为 `KithAI` 增补 `.product(name: "MLXAudioVAD", package: "mlx-audio-swift")` 与 `.product(name: "MLXAudioSTS", package: "mlx-audio-swift")`，零版本漂移；
- 定义纯 `Sendable` 协议与值类型（100% 离线可测注入）：
  - `PCMFloatChunk`（`samples: [Float]`、`sampleRate: Int`、`channels: Int`、`timestampSeconds: Double`）；
  - `ASRTranscriptEvent`（`.partial(text:)` / `.final(text:confidence:durationSeconds:)`）；
  - `TTSAudioChunk`（`pcm: PCMFloatChunk`、`sentenceIndex: Int`、`isFinalChunkOfSentence: Bool`、`providerID: String`）；
  - `VoiceReferenceProfile`（参考干声路径、采样率、有效时长、信噪比体检结果、语速倍率 `0.75...1.35`）；
  - 5 个极简纯 `Sendable` 内部协议：`StreamingASREngine`、`StreamingTTSEngine`、`VoiceActivityDetector`、`SemanticTurnDetector`（返回 `endpointProbability: Float` 与 `isTurnComplete: Bool`）、`AudioDenoiser`。

### 3.2 Step 26b：`MLXAudioVoiceEngines.swift` & `AppleSpeechFastPathASR.swift`
- **MLX 语音引擎托管**：封装 `Qwen3ASRModel`、`Qwen3TTSModel`（支持 `Qwen3TTSReferenceConditioning` 3s 零样本音色克隆与语速控制）、`SileroVAD`、`SmartTurnModel`、`DeepFilterNetStreamer` / `MossFormer2SEModel`；
- **三档硬件自适应与内存回收**：通过 `HardwareMemoryGovernor.registerReclaimHandler` 注册语音模型卸载钩子（压力/回收时释放模型实例并调用 `MLX.Memory.clearCache()`）；16GB 紧凑档默认优先启用 macOS 26+ `SpeechAnalyzer` 释放 MLX 显存给 `Qwen3-TTS`，24–36GB 与 ≥48GB 档按需常驻 `Qwen3-ASR` + `Qwen3-TTS`；
- **坏权重/毒化模型自愈隔离**：模型目录加载或首帧校验失败（缺失 `config.json`/权重截断/非有限张量输出）时，自动将损坏目录标记隔离为 `.quarantined-<unix_ts>`（严格经 `PathGuard` 校验归属 `KithPaths.mlxModelsDir`），抛出结构化领域错误并触发降级路径，绝不崩溃守护进程；
- **`AppleSpeechFastPathASR`**：在 macOS 26+ 封装 `SpeechAnalyzer` + `SpeechTranscriber` 流式首字上屏，低版本或资产未就绪时平滑回退 `Qwen3-ASR`。

---

## 4. Step 27 — `AVAudioEngine` 防压音、分离路由与 3 档打断 / PTT

拆分为 `27a`（音频设备分离路由与 VPIO 单层防叠 AEC）与 `27b`（3 档打断灵敏度、PTT、全局静音与 `< 100ms` 瞬时掐断）：

### 4.1 Step 27a：`SplitAudioRouteController.swift`
- 定义 `AudioHardwareDeviceDescriptor`（`deviceID`、`name`、`transportType`: `.builtIn` / `.bluetoothA2DP` / `.bluetoothLE` / `.usb` / `.virtual`、`hasInput`、`hasOutput`）与 `AudioHardwareProbe` 协议（生产实现调用 `CoreAudio` 查询，测试 100% 离线注入）；
- **默认分离路由解析器（`SplitAudioRoutePlan`）**：
  - 当检测到蓝牙输出设备（A2DP/LE）时，默认选中**蓝牙耳机放音 + Mac 内置（或用户首选非蓝牙）麦克风收音**，杜绝蓝牙被迫切入 8kHz HFP 导致的音质劣化与系统压音；支持用户显式指定单一设备覆盖；
  - 仅在设备物理拓扑允许时按需开启单一层级原生 Voice Processing（`setVoiceProcessingEnabled(true)`），**强制不变式：`allowsSecondarySoftwareAEC == false`，任何路径绝不允许在原生 VPIO 之上叠加第二层软件 AEC**；当路由为“蓝牙耳机放音 + Mac 内置麦”物理隔音拓扑时，自动启用温和防压音配置并按需仅挂轻量单级降噪（`DeepFilterNet`/`MossFormer2`）。

### 4.2 Step 27b：`BargeInTurnController.swift`
- **3 档打断灵敏度（`BargeInSensitivity`）**：
  - `.sensitive`（低阈值、短连续语音窗口 `>= 120ms` 即触发插话）；
  - `.balanced`（默认：中等 VAD 阈值 + 连续语音 `>= 220ms` 过滤咳嗽/轻响）；
  - `.conservative`（高阈值 + 连续语音 `>= 380ms` 或需更高置信度，抗外放/环境噪误触发）；
- **PTT（Push-to-Talk）与全局静音**：支持按住说话（`setPushToTalkPressed(_:)`，松手立即闭合当前轮次送交识别）与全局热键一键静音（`setMuted(_:)`，静音期间硬丢弃所有入站 PCM 帧）；
- **VAD + `SmartTurn` 语义停顿与 `< 100ms` 掐断**：
  - 监听态下将 `SileroVAD` 静音停顿与 `SmartTurnModel` 语义完结概率联合判定（短停顿不抢话，语义已完结立即提交）；
  - 播报态下命中有效打断立即回调 `onBargeInTriggered`（同步通知 `DeliveryLockCoordinator.interruptDelivery(reason: .ownerBargeIn)` 并在 `< 100ms` 内停止当前播放器缓冲与取消待合成队列）。

---

## 5. Step 28 — 双轨流式 TTS 下一句热切换与 4 档异步语音条

拆分为 `28a`（双轨流式 TTS 下一句无缝热切换 + 参考干声体检与自检）与 `28b`（4 档语音策略、求语音意图、容器防伪与托管 `ffmpeg` 转码）：

### 5.1 Step 28a：`DualTrackTTSRouter.swift`
- **双轨引擎路由**：统一管理本地 `Qwen3-TTS` 与云端流式 TTS（兼容 OpenAI `/v1/audio/speech` 及自定义 HTTP 流式端点，强制经 `SSRFGuard.validateResolvedEndpoint` 与 `SecretStore` 校验，**草稿试听切端点严禁沿用旧 Key**）；
- **下一句无缝热切换**：以句子边界（`sentenceIndex`）为切换原子点——正在播报第 `N` 句时调用 `switchTrack(to:)` 或 `updateDraftSettings(...)`，第 `N` 句平滑播完，**第 `N+1` 句零中断立即使用新轨/新音色/新语速合成**；单轨瞬时故障时自动降级另一轨；
- **参考干声质量体检 + TTS→ASR 闭环自检**：体检验证 3–15s 有效人声时长、RMS 响度、削波率与静音比例（给出清晰可执行提示）；闭环自检合成标准短句经 16k WAV 喂入当前 ASR 返回 `{ said, heard, latencyMs }`。

### 5.2 Step 28b：`VoiceMessagePolicyEngine.swift`
- **角色级 4 档语音策略（`VoiceReplyPolicy`）**：`.never`（永不发语音）、`.onlyWhenRequested`（仅显式要求语音时）、`.smartShortVoice`（默认：短句情绪/日常回复按概率与长度上限发语音，长文/代码/列表强制文字）、`.alwaysVoice`（凡无代码块与超长文本均发语音）；
- **显式求语音意图识别**：精准识别“发条语音/念给我听/想听你声音”等正面意图，**严格排除否定词**（“别发语音/不要发语音/打字就行/别说话”），且包含代码块/URL/超长结构化清单时强制回落纯文字；
- **语音合成与防坑净水线**：
  - 合成前剥离 Emoji 与不可朗读控制符（避免 TTS 逐字朗读符号；若剥离后为空则回退文字）；
  - 零 `ffmpeg` 原生字节解析音频容器头时长（WAV/MP3/OGG Opus 48kHz/M4A），硬拦截 **4096B 全零静音 WAV** 与 **HTTP 200 伪装 HTML 错误页**（裸 PCM16 自动封装合法 WAV 头）；
  - 需要封装为 IM 兼容语音条（OGG Opus / M4A）时，通过 `ManagedFFmpeg` + `ProcessGroupRunner`（`setpgid` + `-protocol_whitelist file,pipe` + 超时强杀 `-pgid`）受控落盘至 `KithPaths.cacheDir/voice-outbound/`（`0600`）。

---

## 6. Step 29 — 实时通话状态机、零外网记忆预取、断网降级与顶层桥接

拆分为 `29a`（`VoiceCallSessionActor.swift`）与 `29b`（`KithDaemon/Phase5VoiceBridge.swift`）：

### 6.1 Step 29a：`VoiceCallSessionActor.swift`
- **7 态通话状态机（`VoiceCallPhase`）**：`.idle` → `.connecting` → `.listening` ↔ `.thinking` ↔ `.speaking`（可切 `.muted`）→ `.ended`；
- **实时悬浮胶囊快照（`VoiceCallCapsuleSnapshot`）**：不可变 `Sendable, Codable` 状态（`sessionID`、`characterID`、`phase`、`elapsedSeconds`、`isMuted`、`isPTTActive`、`activeRouteSummary`、`activeTTSLabel`、`isOfflineDegraded`、`liveTranscriptPreview`）；
- **断网自动降级端侧脑与自动恢复**：通话中云端 `ModelRouter` 不可用时，立即无缝切至 Phase 3 `DualLocalAuxiliaryBrain`（Apple `Foundation Models` / `mlx-swift-lm`）并附带一句自然温柔提示，云端探测恢复后下一轮自动切回主脑；
- **挂断通话记录卡片（`VoiceCallSummaryCard`）**：挂断瞬间产出完整结构化卡片（`sessionID`、`startedAt`、`endedAt`、`durationSeconds`、`transcriptTurns`、`summaryText`、`queuedMemoryWriteCount`、`wasOfflineDegraded`），供桌面端渲染并点击展开完整逐字稿。

### 6.2 Step 29b：`KithDaemon/Phase5VoiceBridge.swift`
- 在 DAG 顶层装配 `VoiceCallSessionActor`、`KithMemory.VoicePrefetcher`、`KithAI.DualLocalAuxiliaryBrain` / `TurnPipeline`、`VoiceMessagePolicyEngine` 与 `KithChannels` 适配器：
  - **通话热路径强制零外网预取**：每轮语音识别完成后，通过 `VoicePrefetcher.prefetchForVoiceTurn(...)` 100% 仅查内存热缓存 + 本地 SQLite FTS5 + 端侧向量（硬拦截任何远端 Embedding 请求），并将新产生的通话记忆异步投入 `VoicePrefetcher.enqueuePostTurnRecord` 队列，绝不阻塞实时对话延迟；
  - **异步 IM 语音条闭环**：按 `VoiceMessagePolicyEngine` 判定自动走 `DualTrackTTSRouter` + `ManagedFFmpeg` 产出 `0600` 音频附件并经 `ChannelAdapter.send` 原路发回（遵循 `ChannelCaps.supportsVoiceMessage` 前置探能）；
  - **WebRTC 音频轨道预留衔接**：挂载 Phase 1 `WebRTCAudioTrackSignal`（`KithContracts/WebRTCSignalingContracts.swift`）路由钩子占位，为 v1.1 自研移动端跨网通话留出零重构扩展口。

---

## 7. 分步拆分与验收门禁（`Step 26 – Step 29`）

| 子步 | 核心交付 | 关键真测试验收（零外网、零 `Task.sleep`、零假绿灯） |
| :--- | :--- | :--- |
| **Step 26a** | `Package.swift`（增补 `MLXAudioVAD`/`MLXAudioSTS`）+ `VoiceContracts.swift` | 5 协议与值语义契约编解码、参考干声参数校验、DAG 边界与 `xcodebuild` MLX 门禁通过 |
| **Step 26b** | `MLXAudioVoiceEngines.swift`、`AppleSpeechFastPathASR.swift` | 坏权重目录自动 `.quarantined-*` 隔离自愈、`HardwareMemoryGovernor` 三档选路与卸载钩子、macOS 26+ `SpeechAnalyzer` 条件编译与回退 |
| **Step 27a** | `SplitAudioRouteController.swift` | 蓝牙 A2DP 输出 + Mac 内置麦自动分离路由、显式覆盖、`allowsSecondarySoftwareAEC == false` 铁律防叠 AEC 断言 |
| **Step 27b** | `BargeInTurnController.swift` | 3 档打断灵敏度阈值矩阵、PTT 松手闭合、静音硬丢帧、VAD+SmartTurn 停顿与 `<100ms` 瞬时掐断 `DeliveryLockCoordinator` 联动 |
| **Step 28a** | `DualTrackTTSRouter.swift` | 播报第 `N` 句中切换引擎第 `N+1` 句无缝生效、单轨故障降级、切端点严清旧 Key、干声体检与 TTS→ASR 闭环自检 |
| **Step 28b** | `VoiceMessagePolicyEngine.swift` | 4 档语音策略、求语音意图排除否定词、Emoji 剥离防空、4096B 全零 WAV & 伪装 HTML 拦截、原生容器头时长解析与 `ManagedFFmpeg` 参数构建 |
| **Step 29a** | `VoiceCallSessionActor.swift` | 7 态状态机转换、打断掐断、悬浮胶囊快照、断网无缝降级 `DualLocalAuxiliaryBrain` 与恢复切回、挂断通话记录卡片 |
| **Step 29b** | `KithDaemon/Phase5VoiceBridge.swift` | 跨 4 模块真闭环集成测试：通话热路径接入真实 `VoicePrefetcher`（实证 `blockedRemoteProviders` 零外网）、后置记忆队列入库、IM 异步语音条探能发回与 `WebRTCAudioTrackSignal` 预留钩子 |

- **全局硬门禁**：每个子步均须通过 `SwiftFormat 0.64.8 --lint`、`SwiftLint 0.65.1 --strict`、`bash scripts/ci_guard.sh`（单文件 `≤ 500` 行、零裸 `try?`、零空 `catch`、零 `@unchecked Sendable`、测试零盲等）与 `bash scripts/xcode_test_gate.sh`（0 警告、全量实跑用例通过、`mlx-swift_Cmlx.bundle` & `default.metallib` 检出）。
