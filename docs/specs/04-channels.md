# Phase 4 细化技术规格书：全渠道平等 IM 网关（`Step 22 – Step 25`）

> 本文档指导 Phase 4（`Step 22 – Step 25`，主落位 `KithChannels` 模块及 `KithDaemon` 跨模块桥接层，配 `KithChannelsTests` / `KithDaemonTests`）的 Swift 6 原生编码实现。严格遵守 `AGENTS.md` 全部红线：全 IM 平台平等零偏科、严守无环 DAG、零外部插件框架、不提前引入 v1.1 渠道（飞书/钉钉/企微/QQ 官方 Bot/微信/QQ 空间）、单文件 `≤ 400–500` 行、Swift 6 严格并发零警告、公开仓库 100% 脱敏。

---

## 1. 模块边界与目录规划（严守无环 DAG）

- `KithChannels` 仅依赖 `KithCore`（含 `KithContracts`），**严禁反向依赖 `KithMemory`、`KithAI` 或 `KithDaemon`**。
- 跨模块协同（如入站撤回联动 `TurnPipeline.handleUserRecall`、后悔药联动 `RegretCascadeCleaner`、重连旧消息时间戳透传 `FollowupScheduler.resetMisses`、群聊 `allFromOwner` 透传 `TurnDebouncer` / `ToolSecurityKernel`）统一在顶层 `KithDaemon/Phase4ChannelBridge.swift` 经纯 `Sendable` 协议/闭包装配，确保 `KithChannelsTests` 可 100% 离线、零外网、零 `Task.sleep` 确定性运行：

```text
Sources/KithChannels/
├── Transport/     # Step 22a: ChannelWebSocketTransport、ChannelHTTPTransport、URLSession 生产驱动
├── Pipeline/      # Step 22a/b: InboundEventDeduplicator、ReconnectBacklogGuard、ChannelMediaNormalizer、ChannelOutboxCoordinator、ForwardMessageFlattener
├── OneBot/        # Step 23a/b: OneBotModels & Codec（含适配器内私有表情映射）、OneBotChannelAdapter
├── Telegram/      # Step 24a/b: TelegramModels & Codec（含 Thread-as-Chat & Caption 拆条）、TelegramChannelAdapter
└── Governance/    # Step 25a: ChannelCharacterRouter、GroupAccessPolicy、ChannelHealthAlertMonitor

Sources/KithDaemon/
└── Phase4ChannelBridge.swift  # Step 25b: RegretRemoteSyncCoordinator 与跨 4 模块顶层闭环装配
```

---

## 2. Step 22 — `KithChannels` 平等底座：传输、去重、防刷屏、安全媒体与 At-most-once Outbox

为保持单步轻快高质量（每步 ≤ ~750 行），拆分为 `22a` 与 `22b`：

### 2.1 Step 22a：纯 `Sendable` 传输协议、入站去重与重连积压防刷屏
- **统一传输抽象（`ChannelTransportProtocols.swift`）**：
  - `ChannelWebSocketTransport`（连接、发送文本/二进制帧、接收异步消息流、ping 探活、优雅断开）与 `ChannelHTTPTransport`（`data(for:)` 与受限字节流下载）；
  - 提供基于 `URLSessionWebSocketTask` / `URLSession` 的生产默认实现：HTTP/WS 均复用 `SSRFGuard`（按需显式允许本机环回 `127.0.0.1`/`localhost`/`::1` 接入本地网关），自动注入 `generation` 世代号防旧断连覆盖新连接，支持 macOS 休眠时钟跳变主动探活与僵尸连接剔除。
- **入站事件去重（`InboundEventDeduplicator.swift`）**：
  - `public actor InboundEventDeduplicator`，采用有界 LRU（默认容量 `4096` + 可选 TTL）按 `(adapterID, platformMessageID)` 及可选 `eventID` 双键去重，防止重连重播与重复推送。
- **重连积压防刷屏（`ReconnectBacklogGuard.swift`）**：
  - 纯值类型/Actor 守护重连后的历史积压消息：
    - 超过时效阈值（默认 `> 5 分钟`，可注入 `now: Date`）或超出单次重连突发条数上限（默认 `10` 条）的积压旧消息标为 `.staleBacklogDropped` / `.burstCapDropped`，**绝不触发连环回复轰炸**；
    - 全链路严格保留平台原始 `message.timestamp`（绝不用本地接收时间覆写），确保跨模块透传给 `FollowupScheduler.resetMisses` 时自动忽略旧补录消息、防止错误清零退避计数。

### 2.2 Step 22b：安全媒体标准化、合并转发扁平化与 At-most-once Outbox
- **安全媒体标准化（`ChannelMediaNormalizer.swift`）**：
  - 彻底**去 Base64 驻留内存**，统一将入站图片/语音/视频/文件流式下载落盘至 `KithPaths.cacheDir/channel-media/<adapterID>/` 受控目录；
  - 下载前强制经 `SSRFGuard` 校验远端 URL（按适配器策略放行本地环回网关），落盘路径强制经 `PathGuard.validateContainedURL` 防穿越；
  - 强制体积上限（默认图片/语音 `16 MiB`、视频/文件 `50 MiB`）与魔数/MIME/扩展名白名单校验（拒绝伪装 HTML 或可执行文件）；同步提供平台无关只读文本附件安全读取（`≤ 2 MiB`、NUL 字节二进制嗅探、UTF-8→GB18030 解码与防提示词注入包裹）。
- **合并转发有界扁平化（`ForwardMessageFlattener.swift`）**：
  - 全平台通用有界递归（最大深度 `≤ 4`、最大节点数 `≤ 50`）合并转发文本提取器，输出可读发送者+时间+摘要，防止深度嵌套或环状转发栈溢出。
- **At-most-once Outbox 协调器（`ChannelOutboxCoordinator.swift`）**：
  - `public actor ChannelOutboxCoordinator`，按幂等 `idempotencyKey` 记录出站状态机（`pending → sending → sent / failed / uncertain / cancelled`），采用**先标记/出队再投递**的 At-most-once 语义；
  - 遇网络超时或未知回执立即标为 `DeliveryOutcome.uncertain(reasonCode:)`，**严格遵守 `canAutoRetry == false`，绝不盲目重试导致重复刷屏**；记录中断原因与脱敏投递审计摘要。

---

## 3. Step 23 — `OneBot v11 / Milky` 免公网平等适配器（`OneBotChannelAdapter`）

拆分为 `23a`（纯值协议编解码与私有表情收口）与 `23b`（WS 生命周期、账号核对与适配器本体）：

### 3.1 Step 23a：双向事件/动作编解码（`OneBotCodec.swift`）
- 严格实现 `OneBot v11`（兼容 Milky 消息段语义）双向编解码：
  - 入站消息段：`text`、`image`、`at`（解析真 `@` 目标与自号判定）、`reply`（映射 `ChannelQuoteReference`，校验 `self_id`/`chatId` 防串线）、`record`（语音）、`forward`（支持合并转发节点三形态，经 `ForwardMessageFlattener` 有界解析）；
  - 入站通知事件：拍一拍 `notify/poke` → `ChannelEvent.pokeReceived`；`group_recall` / `friend_recall` → `ChannelEvent.messageRecalled`；排除非消息干扰子类型（如异常 `sub_type == 7`）；
  - 329 条平台系统表情文本映射**100% 私有收口于 `Sources/KithChannels/OneBot/` 内部**，绝不向 `KithContracts` 或核心编排层渗漏单平台特判；
  - 严禁暴露裸 `qq-api` 或无类型 `call(action, params)` 逃生口。

### 3.2 Step 23b：`OneBotChannelAdapter` 生命周期与安全防线
- 实现 `KithContracts.ChannelAdapter`（声明精确 `ChannelCaps`：`supportsQuote/Recall/Poke/Mention/Voice/Image/MergedForward = true`、`maxTextUTF16Length = 4500`）；
- 支持纯 Swift `URLSessionWebSocketTask` 正向连接（及受控反向连接抽象），鉴权 Token **仅允许通过 `Authorization: Bearer <token>` 请求头传递，严禁拼入 WS URL Query 明文泄露**；
- 端点经 `SSRFGuard` 校验，显式支持本机环回 `127.0.0.1`/`localhost`/`::1` 接入本地 OneBot/Milky 网关；
- 心跳保活 + 指数退避重连 + `generation` 世代防竞态 + **账号核对门禁**（若网关回报 `self_id != expectedAccountID` 立即转入 `.wrongAccount(expectedAccountID:actualAccountID:)` 并冻结自动重连防错号代回）；
- 支持 `get_forward_msg` 拉取合并转发与 `delete_msg` 远端撤回（超时返回 `.uncertain`，权限不足或已撤回返回 `.failed(retryable: false)` 优雅降级）。

---

## 4. Step 24 — `Telegram` 免公网 Long-Polling 平等适配器（`TelegramChannelAdapter`）

拆分为 `24a`（协议编解码、Thread-as-Chat 与 Caption 拆条）与 `24b`（Long-Polling 游标驱动与适配器本体）：

### 4.1 Step 24a：协议编解码与安全映射（`TelegramCodec.swift`）
- 严格映射 Telegram Bot API JSON 对象至平等的 `ChannelEvent` / `ChannelMessage`：
  - **Thread-as-Chat 映射**：私聊映射 `telegram:dm:<chat_id>`；普通群映射 `telegram:group:<chat_id>`；超级群话题线程（`message_thread_id != nil`）映射 `telegram:group:<chat_id>#<thread_id>`，出站自动拆解并回填 `message_thread_id`；
  - 完整解析 `reply_to_message`（`ChannelQuoteReference`）、`forward_origin` / 转发来源头（扁平化前缀）、图片/语音（`voice`/`audio`）/文档附件及 `@botUsername` 提及；
  - 遵循 Telegram 限制：文本 `maxTextUTF16Length = 4096`，媒体 `caption` 超过 `1024` 字符自动拆分为媒体 + 续发文字气泡，发送媒体使用标准 `multipart/form-data`。

### 4.2 Step 24b：`TelegramChannelAdapter` 纯 Long-Polling 驱动
- 实现 `KithContracts.ChannelAdapter`（`supportsTypingIndicator/Quote/Recall/Voice/Image/Video/File = true`、`supportsPoke = false`）；
- **彻底免公网**：100% 走 `getUpdates` Long-Polling（零公网域名、零反代、零 Webhook 端口暴露），通过单一世代号防止并发重复拉取；
- **安全游标与防泄漏**：
  - 持久化/原子推进 `offset = lastUpdateID + 1`（仅在入站分发完成或明确丢弃后推进，启动首轮可跳过历史积压防风暴）；
  - Bot Token 绝不写入任何日志或诊断字段（经 `LogRedactor` 二次兜底）；
  - `getFile` 媒体下载严格经 `ChannelMediaNormalizer` + `SSRFGuard` 落盘受控缓存；
  - 支持 `sendChatAction(typing)` 与 `deleteMessage` 远端撤回（遇 Telegram 48 小时超限或权限不足优雅返回 `.failed(retryable: false)` 供上层无缝降级本地清理）。

---

## 5. Step 25 — 跨端路由、白名单群 3 条硬规矩、撤回/后悔药与 24h 断线告警

拆分为 `25a`（`KithChannels/Governance` 纯策略模块）与 `25b`（`KithDaemon/Phase4ChannelBridge.swift` 顶层全链路装配）：

### 5.1 Step 25a：跨端路由、白名单群 3 硬规矩与 24h 断线 Webhook 告警
- **跨端 1:1 绑定路由（`ChannelCharacterRouter.swift`）**：
  - 强制每个 `(platform, accountID)` 渠道实例 **1:1 绑定单个 `characterID`**，坚持「从哪发回哪去、全渠道共享同一角色时间线记忆」；移除渠道实例时原子清理绑定与会话态（同时保留角色记忆）。
- **白名单群聊 3 条硬规矩（`GroupAccessPolicy.swift`）**：
  1. **白名单准入（Fail-Closed）**：未在白名单内的群消息一律静默丢弃（`.dropNotAllowlisted`）——零回复、零入记忆、零触发工具；
  2. **默认仅 `@`/点名触发**：白名单群内仅当显式 `@` Bot（`mentionedIDs` 命中）或正文命中角色点名/别名（或引用回复 Bot 消息）时放行响应（支持显式单群配置开关，但默认严格 `@`/点名触发）；
  3. **非主人禁写核心画像**：无论何种触发，严格透传 `isFromOwner`（及合批 `allFromOwner`），非主人消息绝不允许写入 `owner` 核心画像或触发越权工具。
- **24h 手机备用断线告警 Webhook（`ChannelHealthAlertMonitor.swift`）**：
  - 监听所有 `ChannelConnectionState` 变更：当通道持续断连超过阈值（默认 `180s`，支持虚拟时钟注入）或进入 `.wrongAccount` 时，经 `SSRFGuard.validateResolvedEndpoint` 校验后推送脱敏 Webhook 告警（支持通用 JSON 与 Bark 风格载荷）；
  - 内置冷却期（默认 `30min`）防止告警风暴，并在通道恢复 `.connected` 后发送一次恢复通知；载荷严格脱敏，绝不含凭据或聊天原文。

### 5.2 Step 25b：撤回/后悔药远端同步降级与 `KithDaemon/Phase4ChannelBridge.swift`
- **撤回与后悔药远端同步降级（`RegretRemoteSyncCoordinator`）**：
  - **入站撤回**：收到任意渠道 `ChannelEvent.messageRecalled` → 立即同步调用 `TurnDebouncer.removeRecalledMessage` + `TurnPipeline.handleUserRecall`（中止在途气泡 + 禁入记忆 + 一次性即焚轻吐槽）；
  - **后悔药（主动撤回/删除）**：优先调用对应 `ChannelAdapter.recall(messageID:in:)` 尝试同步撤回远端 IM 消息；无论远端返回 `.sent`、`.failed`（如 Telegram 超 48h / 权限不足）还是 `.uncertain`，**均保证执行本地 `RegretCascadeCleaner` 单事务级联清理与墓碑落盘**，并向用户返回明确降级回执（区分“已远端+本地同步撤回”与“远端无法撤回，已本地彻底遗忘”）。
- **`DaemonPhase4ChannelBridge`（`Sources/KithDaemon/Phase4ChannelBridge.swift`）**：
  - 在 DAG 顶层组装 `ChannelCharacterRouter` + `GroupAccessPolicy` + `InboundEventDeduplicator` + `ReconnectBacklogGuard` + `ChannelOutboxCoordinator` + `ChannelHealthAlertMonitor` + `DaemonPhase3Coordinator` + `RegretCascadeCleaner`，打通从任意 IM 入站事件到防抖、应急口令、记忆、推理与安全出站的完整闭环。

---

## 6. 分步拆分与验收门禁（`Step 22 – Step 25`）

| 子步 | 核心交付 | 关键真测试验收（零外网、零 `Task.sleep`、零假绿灯） |
| :--- | :--- | :--- |
| **Step 22a** | `ChannelTransportProtocols`、`InboundEventDeduplicator`、`ReconnectBacklogGuard` | 有界 LRU 双键去重、>5min 积压旧消息静默丢弃、单批上限防刷屏、原始时间戳保真透传 |
| **Step 22b** | `ChannelMediaNormalizer`、`ForwardMessageFlattener`、`ChannelOutboxCoordinator` | `SSRFGuard`+`PathGuard` 流式媒体缓存与 MIME/体积拦截、深度 ≤4 转发扁平化、At-most-once 幂等与 `.uncertain` 禁自动重试 |
| **Step 23a** | `OneBotModels` & `OneBotCodec`（含适配器私有表情收口） | 双向消息段（text/image/at/reply/record/forward）、poke/recall 事件、`self_id` 串线防护与三形态合并转发解码 |
| **Step 23b** | `OneBotChannelAdapter` | 本地 Stub WS 驱动实测、Bearer 头零 Query Token、`wrongAccount` 冻结重连、`get_forward_msg` 与 `delete_msg` 优雅降级 |
| **Step 24a** | `TelegramModels` & `TelegramCodec` | Thread-as-Chat（`message_thread_id` ↔ `ChannelEntityID`）、`reply_to_message`/转发源解析、1024 字 caption 自动拆条 |
| **Step 24b** | `TelegramChannelAdapter` | 本地 Stub HTTP Long-Polling `getUpdates` 游标推进、Token 零日志泄露、`sendChatAction`/`getFile`/`deleteMessage` 48h 降级 |
| **Step 25a** | `ChannelCharacterRouter`、`GroupAccessPolicy`、`ChannelHealthAlertMonitor` | 1:1 账号角色绑定、白名单群 3 条硬规矩（非白名单静默/`@` 触发/非主人画像隔离）、断线超阈值 Webhook 告警 + 冷却防风暴 + 恢复通知 |
| **Step 25b** | `RegretRemoteSyncCoordinator`、`DaemonPhase4ChannelBridge` | 跨 4 模块真闭环集成测试：OneBot/Telegram 平等入站 → 群规矩/应急口令/撤回联动 → 后悔药远端成功与失败降级本地 `RegretCascadeCleaner` 墓碑落盘 |

- **全局硬门禁**：每个子步均须通过 `SwiftFormat 0.64.8 --lint`、`SwiftLint 0.65.1 --strict`、`bash scripts/ci_guard.sh`（单文件 `≤ 500` 行、建议业务文件 `≤ 350` 行、零裸 `try?`、零空 `catch`、零 `@unchecked Sendable`、零 SQL 插值/Shell `-c`）与 `bash scripts/xcode_test_gate.sh`（0 警告、全量实跑用例通过、`mlx-swift_Cmlx.bundle` & `default.metallib` 检出）。
