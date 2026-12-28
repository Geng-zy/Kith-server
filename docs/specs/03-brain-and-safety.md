# Phase 3 细化技术规格书：推理网关、对话编排与安全内核（`Step 17 – Step 21`）

> 本文档指导 Phase 3（`Step 17 – Step 21`，主落位 `KithAI` 模块及 `KithDaemon` 桥接适配层，配 `KithAITests` / `KithDaemonTests`）的 Swift 6 原生编码实现。严格遵守 `AGENTS.md` 全部红线：Swift 6 严格并发零警告、单文件 `≤ 400–500` 行、零外部插件框架、零历史 Node/DSH 照搬、含 MLX 目标强制走 `xcodebuild` 门禁、公开仓库 100% 脱敏。

---

## 1. 模块边界与目录规划（严守无环 DAG）

- `KithAI` 仅依赖 `KithCore`（含 `KithContracts`）与精确锁版的 `mlx-swift 0.33.1` / `mlx-swift-lm 3.33.0` / `mlx-audio-swift 0.2.2`，**严禁反向依赖 `KithMemory`、`KithChannels` 或 `KithDaemon`**。
- 跨模块协同统一通过纯 `Sendable` 协议在 `KithDaemon` 装配层桥接（例如 `BudgetGuard` 适配 `KithMemory.EvolutionBudgetChecker`，`/无痕` 桥接 `IncognitoController`，出站隐私复审注入 `KithMemory` 回调），确保 `KithAITests` 可 100% 脱离网络与真实外置密钥确定性运行：

```text
Sources/KithAI/
├── Providers/     # Step 17a: OpenAICompatibleProvider、GeminiNativeProvider、OllamaProvider、ModelRouter
├── Vision/        # Step 17b: NativeVisionImagePreprocessor（ImageIO 低像素预算 & 长图重叠切片）
├── Context/       # Step 17b: ContextCompactor（Prompt Cache 静态前缀 + 高水位延迟直达压缩）
├── Budget/        # Step 18a: BudgetGuard（日账本硬熔断 + 演化预留）、OffPeakScheduler（DeepSeek 错峰）
├── LocalBrain/    # Step 18b: DualLocalAuxiliaryBrain（Foundation Models → mlx-swift-lm）、AuxiliaryModelRouting、RuntimeConfigSnapshot
├── Orchestrator/  # Step 19a/b: TurnDebouncer、DeliveryLockCoordinator、TurnPipeline、ThinkingGuard、OutboundLeakFirewall
└── Safety/        # Step 20 & 21: ToolSecurityKernel（L0–L3 硬隔离）、ToolArgumentValidator、EmergencyCommandRouter
```

---

## 2. Step 17 — 精简多模型路由、原生视觉长图适配与 Prompt Cache 延迟直达压缩

为保持单步轻快高质量，拆分为 `17a` 与 `17b`：

### 2.1 Step 17a：极简 `LLMProvider` 三协议实现与四角色路由
- **三协议原生实现**（全部实现 `KithContracts.LLMProvider`，零第三方插件框架）：
  1. `OpenAICompatibleProvider`：统一覆盖 DeepSeek / OpenRouter / 任意 OpenAI 兼容端点；支持流式 SSE 增量解码（`textDelta` / `reasoningDelta` / `toolCall` / `completed`）、`/models` 自动探测分类、DeepSeek 默认开启图文输入及自定义 `reasoning_effort`（含 `none`/`Off` 显式关闭，遇 400 不支持参数自动剥参降级重试 1 次）；
  2. `GeminiNativeProvider`：使用 `x-goog-api-key` 请求头传参（**严禁 `?key=` URL Query 泄露**），原生流式 SSE 解析与多图内联编码；
  3. `OllamaProvider`：纯本机 `http://127.0.0.1:11434` NDJSON 流式推理，受 `SSRFGuard` 显式本机白名单开关管控。
- **精简四角色模型路由（`ModelRouter`）**：
  - `primary`（主力对话脑）、`groupEconomy`（群聊可选省钱脑）、`fallback`（1 个备用引擎）、`desktopSessionOverride`（桌面临时切换胶囊，仅作用于当前桌面会话、不污染持久化配置）；
  - 全部 HTTP 端点均须过 `SSRFGuard`（按需放行显式声明的本机 Ollama）与 `EndpointBoundSecretManager`（换端点强制清旧 Key）；
  - 精准区分错误语义：仅敏感图片拒收时剥图重试 1 次；整轮文本拒收则立即终止并标记禁止写入长期记忆；触及 `max_tokens` 或小上下文窗口时触发降档/压缩重试。

### 2.2 Step 17b：Apple `ImageIO` 原生视觉预处理与 `ContextCompactor`
- **原生视觉低像素预算与长截图切片（`NativeVisionImagePreprocessor`）**：
  - 全量使用 macOS 原生 `ImageIO`（`CGImageSourceCreateThumbnailAtIndex` + `kCGImageSourceCreateThumbnailWithTransform = true`），**零全图位图解码峰值**且自动修正 EXIF 旋转；
  - 按目标模型视觉像素预算档位（如 DeepSeek 低像素预算 / 通用高预算 / 自定义上限）精确等比缩放并输出精确视觉 Token 估算，**绝不在低像素预算下二次过度降质**；
  - 极端长截图（高宽比 `> 2.5` 或单边超限）自动按固定重叠带（如 `10%–12%` overlap）垂直切片为多张局部图有序送审，避免自定义模型拒收或文字糊死；超多图时保首图降级，全败安全退回文字说明；动图附多帧提示避免误判静图。
- **Prompt Cache 静态前缀 + 延迟直达压缩（`ContextCompactor`）**：
  - 严格锁定消息前缀不变（静态核心人设 + 稳定工具集合排序 + 系统常量），动态检索记忆与时间上下文统一追加于后缀，保障 DeepSeek 等服务端 Prompt Cache 高命中；
  - **高水位延迟直达压缩**：仅当估算上下文占用达到高水位（默认 `80%` `maxContextTokens`）或遇上下文超限错误时触发；单步生成不可变 `CompactionCheckpoint` 摘要覆盖早期历史，**完整保留最近 `N` 轮对话（默认 6 轮）与所有未完成/活跃工具执行结果**；
  - **Cache 保护硬不变式**：压缩摘要请求**必须严格继承当前会话的 `LLMReasoningEffort` 与静态前缀哈希签名（`staticPrefixHash`）**，严禁切换推理档位或改写前缀导致 DeepSeek 服务端 Prompt Cache 击穿；上下文仍超限时按自适应缩块步进降级压缩。

---

## 3. Step 18 — `BudgetGuard` 硬熔断、DeepSeek 错峰、双保险端侧辅助脑与热生效配置

拆分为 `18a` 与 `18b`：

### 3.1 Step 18a：`BudgetGuard` 每日硬熔断与 DeepSeek 错峰调度
- **`BudgetGuard`（Swift `actor` + 持久化 `0600` JSON/SQLite 账本）**：
  - 按「日期（角色或全局设定时区）× 模块（主对话 / 记忆提炼 / 压缩摘要 / 人格演化 / 语音提醒）× 模型」统计真实 `promptTokens`、`cachedPromptTokens`、`completionTokens` 与估算费用（保留 4 位小数精度）；
  - **硬熔断铁律**：达到用户设定的每日主额度上限时立即置位 `.tripped(requiresManualUnlock: true)`，硬拦截后续付费云端出站并返回显式温和提醒，**必须由用户显式调用 `unlockForToday(...)` 手动解锁，绝不静默超支**；
  - **演化独立预留池**：对外提供符合 Phase 2 `EvolutionBudgetChecker` 语义的独立预留配额判断（默认预留独立日配额池，主对话耗尽不饿死演化、演化也不偷吃主对话上限）；支持并发预占与失败自动回退释放。
- **DeepSeek 错峰 5 折窗口调度器（`OffPeakScheduler`）**：
  - 严格按 **UTC `16:30–00:30`（北京时间 `00:30–08:30`）** 判定错峰窗口（全量支持注入 `now: Date`，DST 无关纯 UTC 算术）；
  - 可延迟后台任务（人格演化、批量记忆整理）优先调度至错峰窗执行；紧急任务与用户主对话永不受错峰阻塞。

### 3.2 Step 18b：双保险端侧零费辅助脑、按槽位路由与零重启热生效
- **双保险端侧零费辅助脑（`DualLocalAuxiliaryBrain`）**：
  - **第 1 优先级**：在 `#if canImport(FoundationModels)` 且 `@available(macOS 26.0, *)` 环境下探测 Apple 原生 `SystemLanguageModel.default.availability`；可用时零额外显存占用直接服务轻量化摘要/提炼任务；
  - **第 2 优先级（无缝降级）**：当系统低于 macOS 26、Apple Intelligence 未开启、受限或上下文超限时，自动平滑降级至纯 Swift `mlx-swift-lm` 本地推理引擎（严格经 `HardwareMemoryGovernor.withHeavyComputeSlot` 受三档统一内存配额与 4-bit 量化预算约束，响应内存警告立即卸载模型权重）。
- **按任务可选辅助模型路由（`AuxiliaryModelRouting`）**：
  - 4 个独立任务槽位：`memoryExtraction`、`compactionSummary`、`personaEvolution`、`reminderSpeech`；
  - 默认零配置全部指向 `.localZeroCost`（`DualLocalAuxiliaryBrain`）；高级用户可按单槽位覆写指定云端/本地模型目标（未覆写槽位继续零费本地运行）。
- **零重启热生效快照（`RuntimeConfigSnapshot` + `RuntimeConfigStore` actor）**：
  - 将人设文本、动态层注入开关、工具白名单/稳定排序、模型路由、预算阈值与辅助模型路由收敛为单一不可变值类型 `RuntimeConfigSnapshot`（带单调递增 `revision: UInt64` 与 `staticPrefixHash`）；
  - 任意配置保存经原子校验后立即切换快照指针并递增 `revision`，下一轮对话自动读取最新快照，**绝不重启 `KithCoreDaemon`、绝不断开在连 IM 或实时语音通话**；主人权限变更同步刷新 `ownerAuthorizationRevision` 使在途旧审批失效。

---

## 4. Step 19 — 活人感对话编排流水线与全链路 6 步出站防泄漏

拆分为 `19a`（防抖、中断锁、清洗与 6 步防泄漏）与 `19b`（完整对话编排流水线与三层自愈）：

### 4.1 `2.5s` 动态顺延防抖、投递期互斥锁与统一中断来源
- **动态顺延防抖（`TurnDebouncer`）**：私聊/群聊收到碎片消息启动 `2.5s` 可注入时钟防抖窗（收到同会话新消息或 `typing` 信号顺延，达硬上限封顶立即合批），彻底零 `Task.sleep` 盲测（通过可注入 `ContinuousClock` / 确定性触发器验收）；
- **统一中断原因（`TurnInterruptionReason`）**：严格枚举 `.ownerBargeIn` / `.userRecall` / `.networkTimeout` / `.daemonRestart` / `.userStop`；
- **投递期插话立即中止与互斥锁（`DeliveryLockCoordinator`）**：
  - 每会话独占 `turnSendLocks`（防定时随访/主动消息插队打散多气泡回复）；
  - 多气泡分条投递期间一旦收到用户新消息（`.ownerBargeIn`）或撤回（`.userRecall`），立即递增会话 Epoch 并触发 `interruptDelivery` 取消剩余未发气泡；
- **撤回联动钩子**：用户撤回在途消息时，立即中止未完成生成、通知上层阻断记忆写入，并按需触发可开关的「活人感轻吐槽」上下文备注（撤回原文纯内存一次性消费即焚，绝不落盘）。

### 4.2 可调拆条、代码块保护、0ms 去人机味、`thinkingGuard` 与三层自愈
- **结构化拆条与代码块全链路保护（`ReplySegmenter`）**：
  - 根据可调拆条倾向（`compact` / `natural` / `chatty`）切分短气泡（单轮文本 `≤ 5` 泡），**先抽取并占位保护全部 Markdown 围栏代码块（`` ```...``` ``）与有序/无序列表块，严禁在代码块内部切条、洗 Markdown 或展开 `@mention`**；
  - **0ms 去人机味清洗**：纯正则/规则零延迟剥离机械客套套话与连续短串复读（`≥ 6` 次且豁免 Base64）；当用户明确要求「原样复述」时自动豁免；清洗后严禁洗空吞消息（洗空自动回退安全原文）；
  - **`thinkingGuard`**：当思考模型整轮仅产出 `reasoningDelta` 而 `textDelta` 为空时，自动放大 `maxOutputTokens` 或切换非纯思考补救重试 1 次；
  - **三层确定性自愈**：① 瞬时网络/限流退避重试（支持空回无工具补问 1 次）→ ② 切换 `ModelRouter.fallback` 备用引擎（若云端断网则切端侧降级脑）→ ③ 返回温柔自然、零报错堆栈的离线提示语。

### 4.3 全链路 6 步出站防泄漏（`OutboundLeakFirewall`）
所有发往桌面端与任意 IM 渠道的出站文本**必须**按固定严格顺序通过以下 6 步（绝不跳步）：
1. **Step 1 — 思考块剥离**：彻底移除 `<think>...</think>`、`<reasoning>...</reasoning>` 及未闭合思考残留；
2. **Step 2 — 伪协议与工具调用残留剥离**：清除 `<tool_call>`、`<function_calls>`、孤立 JSON 工具调用块、伪系统标签（`<system>` / `[SYSTEM]` / `<|im_start|>` / `### System:`）及落单 HTML 残片；
3. **Step 3 — 提示词注入与系统指纹拦截**：检测 System Prompt 复读指纹、内部时间/上下文注入回声标记及受众越权片段（非主人会话触发跨会话私密隔离回调拦截）；
4. **Step 4 — 高敏凭据二次拦截**：经 `LogRedactor` + 高敏规范化扫描拦截意外回显的 API Key、私钥、Bearer Token、身份证号与通过 Luhn 校验的银行卡号；
5. **Step 5 — UTF-8 / UTF-16 安全截断**：按目标 `ChannelCaps.maxTextUTF16Length` 截断，严禁劈裂 UTF-16 代理对（Emoji）或截断未闭合代码块；
6. **Step 6 — 结构化脱敏审计**：若任一步触发拦截或改写，经 `KithLogger` 记录脱敏事件码与规则命中数（**严禁记录被拦截密钥原文**），返回 `OutboundSanitizationReport`。

---

## 5. Step 20 & Step 21 — L0–L3 工具安全内核与 4 极简应急口令

### 5.1 Step 20：L0–L3 最小权限工具安全内核（`ToolSecurityKernel`）
- **严格四级隔离（复用 `KithContracts.ToolSecurityTier`）**：
  - `L0 (.l0ReadOnly)`：纯只读安全工具（如查时间、读已授权日程/记忆摘要），直接暴露给 LLM；
  - `L1 (.l1LocalWriteOrParse)`：受限伴侣内写/解析工具（如 `set_reminder`、`close_reminder`、网页/PDF 受控解析），直接暴露但强校验参数与 `SSRFGuard`/`PathGuard`；
  - `L2 (.l2MeteredCompute)`：需用户显式确认的高耗/外部动作（如云端生图/远程 Colab/翻唱），必须携带有效确认令牌（绑定当前 `ownerAuthorizationRevision` 防旧授权重放）；
  - **`L3 (.l3ForbiddenSystem)`：永久禁区**——`ToolRegistry` 注册即拒绝或永久隐藏，**`exportLLMSchemas()` 硬过滤 `tier.isExposedToLLM == true`**，且 `execute(...)` 入口二次硬阻断并抛 `KithDomainError(code: .securityToolForbidden)`（双层防线零绕过）。
- **防死循环、参数强校验与群聊降权**：
  - 工具清单未知默认空集（fail-closed）；所有入参经强类型 JSON Schema 校验（拒非法类型/超长字段/控制字符/缺失必填项）；
  - 单轮最大工具调用步数硬上限（默认 `6` 步）+ 同参重复调用熔断防死循环；
  - 群聊防抖合批只要包含任意非主人消息（`allFromOwner == false`），自动收紧至仅允许 `L0` 及群安全子集，执行入口二次核验发言人身份。

### 5.2 Step 21：仅保留 4 个极简应急口令（`EmergencyCommandRouter`）
- **全渠道绝对优先、零 LLM Token、确定性直出**（绝不交给 LLM，绝不允许扩展覆盖）：
  1. **`/无痕`**：切换或开启/关闭当前会话无痕态（通过注入闭包联动 Phase 2 `IncognitoController` 的 2h 自动退出状态机，返回清晰状态确认）；
  2. **`/暂停`（支持可选 `<分钟>` 参数，如 `/暂停 30`，默认持久暂停至手动恢复）**：静默当前会话自动回复并持久化到期时间戳（过期自动恢复）；
  3. **`/恢复`**：立即解除 `/暂停` 状态并恢复正常互动；
  4. **`/状态`**：零外网返回当前脱敏运行态摘要（无痕态、暂停剩余时长、当前主力/降级脑名称、今日预算占用比例与熔断状态、当前硬件内存档位）。
- 严格拒绝非 4 口令的任意旧版管理员命令回归；群聊中仅允许主人触发 `/无痕`、`/暂停`、`/恢复`（非主人静默忽略或温和拒绝，防群友恶意关停）。

---

## 6. 分步拆分、单文件红线与验收门禁（`Step 17 – Step 21`）

| 子步 | 核心交付 | 关键真测试验收（零 `Task.sleep`、零假绿灯） |
| :--- | :--- | :--- |
| **Step 17a** | `OpenAICompatibleProvider`、`GeminiNativeProvider`、`OllamaProvider`、`ModelRouter` | 本地 Stub `URLProtocol` 流式 SSE/NDJSON 实测、Gemini `x-goog-api-key` 零 Query 泄露、400 剥参重试、敏感图剥图 vs 文本拒收分流 |
| **Step 17b** | `NativeVisionImagePreprocessor`、`ContextCompactor` | 真实 `ImageIO` 缩放与长图重叠切片像素断言、80% 高水位直达压缩继承 `ReasoningEffort` 与 `staticPrefixHash`、保留近 6 轮与活跃工具结果 |
| **Step 18a** | `BudgetGuard`、`OffPeakScheduler` | 每日账本持久化、达上限硬熔断拦截 + 手动解锁恢复、独立演化预留互不饿死、UTC `16:30–00:30` 错峰边界实测 |
| **Step 18b** | `DualLocalAuxiliaryBrain`、`AuxiliaryModelRouting`、`RuntimeConfigSnapshot` | macOS 26+ `FoundationModels` 探测与 `mlx-swift-lm` 降级切换、4 槽位默认零费与单槽覆写、配置热更新零重启递增 `revision` |
| **Step 19a** | `TurnDebouncer`、`DeliveryLockCoordinator`、`ReplySegmenter`、`OutboundLeakFirewall` | 2.5s 顺延合批、投递中 `.ownerBargeIn`/`.userRecall` 秒断剩余气泡、代码块不劈裂、6 步防泄漏逐项拦截（思考块/伪工具/密钥/UTF-16 Emoji 代理对） |
| **Step 19b** | `TurnPipeline`、`ThinkingGuard`、三层确定性自愈 | 纯思考空正文自动补救、瞬时错误重试 → 切备用脑 → 温柔离线语全链路、撤回禁入记忆 + 轻吐槽钩子 |
| **Step 20** | `ToolSecurityKernel`、`ToolArgumentValidator` | L3 绝不出现在导出 Schema 且强调用抛 `.securityToolForbidden`、L2 需匹配最新 `ownerAuthorizationRevision`、6 步循环熔断、群混入非主人降权 |
| **Step 21** | `EmergencyCommandRouter` + `KithDaemon` Phase 3 集成接线 | 4 口令零 Token 直出、`/暂停 30` 到期自动恢复、`/无痕` 联动 `IncognitoController`、非主人群聊权限防护与端到端闭环 |

- **全局硬门禁**：每个子步均须通过 `SwiftFormat 0.64.8 --lint`、`SwiftLint 0.65.1 --strict`、`bash scripts/ci_guard.sh`（单文件 `≤ 500` 行、建议业务文件 `≤ 350` 行、零裸 `try?`、零空 `catch`、零 `@unchecked Sendable`、零 SQL 插值/Shell `-c`）与 `bash scripts/xcode_test_gate.sh`（0 警告、全量实跑用例通过、`mlx-swift_Cmlx.bundle` & `default.metallib` 检出）。
