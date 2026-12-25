# Kith-server 架构总纲（Build Blueprint）

> 本文档为 `Kith-server` 公开开源项目经 Phase 0 全局终审冻结后的精简架构总纲，定义产品定位、v1.0 六大核心支柱、v1.1/搁置边界、2026 实查正式版技术基线，以及瘦身后的 Phase 0 – Phase 9 紧凑施工路线图（共 45 步）。

---

## 1. 产品定位与核心架构原则

`Kith-server` 是面向 **Apple Silicon macOS** 的独立 24 小时无头 AI 伴侣中枢与原生桌面端应用，立足纯粹、高内聚、零历史债务原则，围绕五大架构基石构建：

1. **IM 优先与全平台平等**：以多渠道 IM 为全天候低摩擦互动入口，v1.0 内置 **`OneBot v11 / Milky`** 与 **`Telegram`** 两个免公网平等标准渠道，绝不为单一 IM 平台在核心层写特判；macOS 桌面端作为唯美的伴侣互动窗口与控制中心。
2. **纯 Swift 实时核心 + 按需共享 Python `uv` 黄金分界**：
   - **100% 纯 Swift 原生常驻核心**：无头守护进程、对话编排、IM 网关、四层时间线记忆与可控人格演化、本地 MLX 实时语音/端侧辅助模型、原生 SwiftUI 桌面端与透明小人渲染。
   - **重型前沿多模态按需懒安装**：图像生成、零样本翻唱与高精度视频抠图按需懒安装至受控的 `uv` 隔离环境（共享 `UV_CACHE_DIR`、按任务分独立子 venv 防止依赖碰撞），用时在独立进程组（`setpgid`）拉起、用毕彻底回收，绝不拖累常驻内存与主守护进程。
3. **三档硬件自适应内存调度**：启动时探测 Apple Silicon 统一内存容量，自动切换三档策略（**`≤16GB` 紧凑档 / `24–36GB` 均衡档 / `≥48GB` 充裕档**），动态决定端侧模型常驻、量化档位、卸装阈值与 `mflux` 显存预算，严禁写死全局 16GB 上限。
4. **无公证兼容、去 XPC、100% 纯本机 UDS 无头架构**：关闭 App Sandbox、开启 Hardened Runtime，放弃 XPC 与 `SMAppService.daemon`；由菜单栏常驻宿主（`SMAppService.mainApp`）守护本地无头 `KithCoreDaemon`，**v1.0 通信 100% 仅走纯本机 Unix Domain Socket（UDS）**，零网络端口暴露面（内部保持清晰的无头协议分层，为未来自研移动端留出干净扩展口）。
5. **轻量化内部解耦（不做第三方插件框架）**：v1.0 彻底摒弃第三方外部插件动态加载框架，仅保留极简 Swift `protocol` 内部抽象（`ChannelAdapter` / `LLMProvider` / `AvatarRenderer`）与子进程级故障隔离，保障极简可维护性。

---

## 2. 版本范围边界

### 2.1 v1.0 锁定保留的 6 大核心支柱

1. **原生 Mac 桌面端 + 2 个平等免公网 IM 渠道 + 24h 纯本机 UDS 无头守护进程**
   - 跨端对话流坚持「从哪发回哪去、全渠道共享时间线」，支持引用、拍一拍、合并转发解析、**撤回联动**（立即中止未完成生成 + 禁入记忆 + 活人感轻吐槽）与**后悔药**（优先同步撤回远端 IM，失败优雅降级本地）；
   - 活人感对话流水线：2.5s 动态顺延防抖、可调拆条倾向、代码块全链路保护、投递期插话立即中止（`interruptDelivery` + `turnSendLocks` 互斥锁）、0ms 去人机味清洗、`thinkingGuard` 纯思考兜底、三层确定性自愈与全链路 6 步出站防泄漏；
   - 仅保留 **4 个极简 IM 应急口令**（`/无痕`、`/暂停`、`/恢复`、`/状态`）；白名单群聊仅保留 **3 条硬规矩**（白名单准入 + 默认 `@`/点名触发 + 非主人禁写核心画像）；
   - 精简多模型路由（主力脑 + 群聊可选省钱脑 + 1 备用引擎 + 桌面临时切换胶囊）、Prompt Cache 固定前缀滚动分块摘要与自适应压缩降级、`BudgetGuard` 每日硬熔断暂停提醒待手动解锁 + DeepSeek 错峰 5 折窗口；
   - 兼容 DeepSeek 视觉/长图缩放估算与可控思考强度、24h 手机备用断线告警 Webhook 与重连过期消息防刷屏、工具 L0–L3 安全分级（L3 彻底不对 LLM 开放）。
2. **四层时间线记忆 + 根治 6 重死因的可控人格演化 + 定时闹钟/随访**
   - 基于 GRDB v7 + `NLTokenizer` FTS5 + `sqlite-vector` v1.2.0（回退 `sqlite-vec` v0.1.9）+ 纯 Swift 本地向量精排；支持自然语言即时纠错、`valid_until` 时间线保留、向量 `sim ≥ 0.9` 去重合并、双日证据防造谣、1–2 跳联想扩散；
   - 严格按 `character_id` 物理隔离（配可选「主人基础名片」与初始共同回忆种子记忆），每 IM 账号 1:1 绑定单角色；无痕模式闲置 2h 自动退出、高敏正则硬过滤、删消息联动清脏记忆与删除账本防复活、主体严格区分；
   - **结构化维度可控人格演化（彻底根治原仓 6 重未触发死因）**：SQLite 持久轮次与时间计数、独立专用复盘 Prompt + Structured Output、默认 30–50 轮且间隔 ≥24h、凌晨错峰执行、无静默衰减/无误过滤/独立预留预算与单一 Actor 串行锁；1v1 关系要素（互称/共同老梗/雷区/共同瞬间）直接融入「相处动态层」；支持单条编辑/删除/钉选、成长印记蓝点与整版快照一键回滚；
   - 定时闹钟（`set_reminder` / `close_reminder`）与自然拉长间隔随访合一（防催命、折叠待办、免打扰绝不拦用户主动找她，角色独立时区 + `04:00` 熬夜逻辑日 + 生日自动长岁）；支持一键加密搬家备份与 7 天滚动快照。
3. **100% 纯 Swift 实时语音通话 + 异步语音条**
   - `mlx-audio-swift` 本地 `Qwen3-ASR`/`Qwen3-TTS` + Apple 原生 `SpeechAnalyzer` + 云端流式 TTS **下一句无缝热切换**；
   - 默认自动采用「蓝牙耳机放音 + Mac 内置/首选麦克风收音」分离路由，开启系统原生 Voice Processing（绝不叠二次软件 AEC）；3 档打断（Barge-in）灵敏度 + Push-to-Talk + 全局热键一键静音；
   - 悬浮通话胶囊 + 挂断自动生成「通话记录卡片」（点击看完整逐字稿）；参考干声质量体检与语速微调；角色级 4 档语音策略；4096B 静音 WAV 检测与 Emoji 剥离；零外网记忆预取与断网自动降级端侧辅助脑。
4. **唯美 Liquid Glass 原生桌面端 + 桌面透明小人**
   - macOS 原生 Liquid Glass 视觉体系，内置 4 套浅/深高彩开箱预设 + 自由调色板 + WCAG 对比度兜底校验，底层全量采用 `String Catalogs (.xcstrings)` 国际化；
   - 双形态窗口（关闭主窗自动切 `.accessory` 后台常驻；悬浮快捷小窗默认失焦收起可图钉置顶）+ 6 项精简菜单栏中控卡 + 角色为主轴动态侧边栏；
   - 温柔卡片式「大脑透视抽屉」、输入框草稿持久化、手动热键框选优先截屏并落入输入框预览确认（严禁后台静默录屏）；
   - 桌面透明小人：5 槽位 HEVC with Alpha 透明通道动效，默认鼠标穿透、按住 `⌥` 拖拽缩放，默认免下载 Apple Vision / Metal 抠图。
5. **按需共享 Python `uv` 多模态三件套 + Google Colab + 原生本地短视频理解**
   - 桌面端显式确认懒安装 + 受限上游模型许可确认弹窗（IM 端绝不静默下载大文件）；
   - 图像生成：本地 `mflux`（按三档内存动态算显存预算）+ 云端生图 + `google-colab-cli` 远程 GPU 生图；
   - 新一代零样本翻唱：双段 RoFormer（`audio-separator`）+ `SoulX-Singer` / `YingMusic-SVC` 零样本 SVC + 清唱干声槽 + 5 项通用 DSP 母带原语 + 自动清理中间临时文件；
   - 高精度视频抠图：`MatAnyone 2` 独立子进程（首次启用弹出 `S-Lab License 1.0` 非商用确认）；
   - 本地/IM 短视频理解走 Apple 原生 `AVFoundation` 硬件抽帧快路径（仅 MKV/WebM/内嵌字幕回退托管 `ffmpeg`）+ `Qwen3-ASR`；网页与原生 `PDFKit` 软截断 + SSRF 硬拦截。
6. **三档硬件自适应内存调度 + 统一模型与外接 SSD 存储中心 + 脱敏诊断包 + 24h 供电感知保活**
   - 外接 SSD 断连只读保护（绝不误判缺失重下）、统一磁盘占用治理、零敏感泄露诊断包导出、60 秒冷启动引导与按需 TCC 权限申请、24h 供电感知保活。

### 2.2 v1.1 路线图与边界清单

- **v1.1 明确规划**：
  1. 自研移动端（iOS/iPadOS）远程接入协议（TLS + 设备级 Token + 配对与即时吊销）与预留 WebRTC 跨网音视频；
  2. 长尾 IM 渠道适配器（飞书 / 钉钉 / 企业微信 / QQ 官方 Bot / 微信）与可选 QQ 空间互动；
  3. 角色生态导入导出：SillyTavern 角色卡导入、纯角色卡脱敏分享包、人格 AI 润色与双版本 Diff、桌面小人动作包；
  4. 多角色同屏互动、局域网算力节点协同、轻量化连续情绪余韵/凌晨反思日记/后台视觉记忆库、联网搜索 `web_search` 与个人 Markdown 知识库、本地多 LoRA / `ComfyUI` 直连。
- **无限期搁置（不入 v1.0 / v1.1）**：Bilibili / 抖音等第三方刷视频平台爬虫、扫码逛站与搜歌。
- **彻底废弃（永久不引入）**：第三方动态插件加载框架与进程内 JS 插件、通用电脑接管生产力 Agent（Shell/FS 接管）、Anthropic / Claude / MCP 成分、传统训练型 RVC 翻唱与 GPL `Rubber Band`、本地与云端生视频、Codex OAuth、虚拟身体饥饿投喂/66 种情绪辞典/全天候闲时意识流轮询。

---

## 3. 2026 实查正式版技术基线表（零预览版）

> 以下版本均已联网实查官方 Release 与 PyPI Wheel 确认，严禁 `alpha` / `beta` / `rc` / `nightly`。

### 3.1 纯 Swift 实时核心（SwiftPM）

| 组件 / 依赖 | 精确锁定正式版 | 许可证 | 关键兼容性与工程约束 |
| :--- | :--- | :--- | :--- |
| **工具链与语言** | `Swift 6.4`（兼容 `swift-tools-version: 6.3`，macOS Apple Silicon） | Apache-2.0 | 严格并发零警告；含 MLX Target 强制走完整 Xcode `xcodebuild` 门禁 |
| `ml-explore/mlx-swift` | **`0.33.1`** (2026-12-07) | MIT | MLX 全家桶统一锁版锚点 |
| `ml-explore/mlx-swift-lm` | **`3.33.0`** (2026-11-17) | MIT | 约束 `mlx-swift` `.upToNextMinor(from: "0.33.0")`，精确对齐 `0.33.1` |
| `Neywa-Labs/mlx-audio-swift` | **`v0.2.2`** (2026-12-09) | MIT | 约束 `mlx-swift` `.upToNextMajor(from: "0.33.0")`，精确对齐 `0.33.1` |
| `groue/GRDB.swift` | **`v7.12.1`** (2026-11-30) | MIT | 内置 `SQLITE_ENABLE_FTS5` / `SQLITE_ENABLE_SNAPSHOT`；全量参数化绑定 |
| `sqliteai/sqlite-vector` | **`1.2.0`** (2026-11-01) | Apache-2.0 | 官方 XCFramework 经 `sqlite3_load_extension` 加载（独立 Daemon 需对齐 Framework 路径或静态 C 编入）；余弦检索**强制显式指定 `FLOAT32` 或 `INT8`，严禁省略 `qtype` 或用 `UINT8`** |
| `asg017/sqlite-vec`（备选回退） | **`v0.1.9`** (2026-03-31) | MIT / Apache-2.0 | 纯 C 静态合并编入 + `sqlite3_auto_extension`；若动态扩展加载遇 Hardened Runtime 摩擦则无痛切换 |
| **Apple 原生系统框架** | `SwiftUI` (Liquid Glass) / `AVFoundation` / `SpeechAnalyzer` / `Vision` / `Metal` / `PDFKit` / `NLTokenizer` / `Security` | Apple SDK | 视图层零业务逻辑；系统原生 Voice Processing 绝不叠二次软件 AEC |

### 3.2 按需共享 Python `uv` 与外部媒体层（独立进程隔离）

| 组件 / 工具 | 精确锁定正式版 | 许可证 | 独立子 venv / 兼容性说明（共享 `UV_CACHE_DIR`） |
| :--- | :--- | :--- | :--- |
| `astral-sh/uv` | **`0.14.0`** (2026-12-17) | Apache-2.0 / MIT | 统一管理 Python 解释器与缓存；强制 `UV_PYTHON_PREFERENCE=only-managed` |
| `FFmpeg` | **`9.1 "Gauss"`** (2026-11-20) | LGPL-2.1+ / GPL-2.0+ | 唯一托管外部编解码二进制；SHA-256 校验原子安装，仅子进程调用严禁静态链接 |
| **现代主力 Python 分支** | **`Python 3.14.11`** (2026-12-08) | PSF-2.0 | `torch 2.16.0` / `mlx 0.32.2` / `onnxruntime 1.32.0` / `numpy 2.5.5` / `scipy 1.18.1` 均已齐备 `macosx_*_arm64` `cp314` 预编译 Wheel |
| `mflux`（`venv-mflux`） | **`0.25.0`**（`Python 3.14.11`） | MIT | 依赖 `mlx>=0.32.0,<0.33.0`、`torch>=2.13`、`transformers>=5.5`、`huggingface-hub>=1.1.6` |
| `audio-separator`（`venv-sep`） | **`0.49.2`**（`Python 3.14.11`） | MIT | 约束 `>=3.10,!=3.14.1`（`3.14.11` 兼容）；依赖 `torch>=2.13`、`onnxruntime>=1.17` |
| `google-colab-cli`（`venv-colab`） | **`0.8.1`**（`Python 3.14.11`） | Apache-2.0 | 约束 `>=3.12`；用于远程 Colab GPU 生图卸载 |
| `SoulX-Singer` / `YingMusic-SVC`（`venv-svc`） | 上游锁 Commit（`Python 3.12.16` 兼容隔离） | Apache-2.0 / MIT | 上游锁 `torch==2.2.0`/`2.4.0` 与 `numpy<2`（仅提供至 `cp312` arm64 Wheel），由 `uv` 透明拉取 `3.12.16` 独立子 venv 隔离，与现代栈零冲突 |
| `pq-yang/MatAnyone2`（`venv-matanyone2`） | **`v1.0.0`**（独立子 venv） | **S-Lab License 1.0（非商用）** | 锁 `huggingface_hub==0.36.2`、`imageio==2.25.0`；首次启用前桌面端强制弹出非商用许可确认 |

---

## 4. 瘦身后 10 阶段 45 步紧凑施工路线图（Phase 0 – Phase 9）

> 经 Phase 0 终审聚焦 v1.0 六大核心支柱后，施工路线图从 64 步精简至 **45 步**（Phase 1 – Phase 9 共 **40 步**），每步均为高内聚可验证的原子里程碑。

| 阶段 | 步骤区间 | 步数 | 核心交付里程碑 |
| :--- | :--- | :---: | :--- |
| **Phase 0：初始化、全仓盘点与架构冻结** | `Step 0 – Step 4` | 5 | 公开仓库脱敏初始化、旧仓 127 批全量盘点定案、Step 3 增量过滤、2026 依赖实查、终审瘦身文档冻结与 Phase 1 规格书（**已完成**） |
| **Phase 1：运行时核心底座与纯本机守护进程** | `Step 5 – Step 10` | 6 | 7 模块 SPM DAG 与 `xcodebuild` 门禁、`KithContracts` 契约、`KithPaths`/外接 SSD/托管 `ffmpeg`、双轨加密密钥与安全防御、三档内存调度与 24h 保活、无 XPC 纯本机 UDS `KithCoreDaemon` |
| **Phase 2：四层时间线记忆、可控人格演化与随访** | `Step 11 – Step 16` | 6 | GRDB v7 与多角色隔离、FTS5 + `sqlite-vector` 混合检索、记忆写入去重与隐私删改闭环、根治 6 重死因的可控人格演化（融合 1v1 相处动态层与整版回滚）、定时闹钟与自然退避随访、加密搬家备份与 7 天滚动快照 |
| **Phase 3：推理网关、对话编排与安全内核** | `Step 17 – Step 21` | 5 | 精简多模型路由与 Prompt Cache 分块摘要、`BudgetGuard` 熔断与 DeepSeek 错峰、端侧 `mlx-swift-lm` 降级脑、活人感对话流水线与 6 步出站防泄漏、L0–L3 工具安全内核与 4 应急口令 |
| **Phase 4：全渠道平等 IM 网关** | `Step 22 – Step 25` | 4 | `KithChannels` 统一传输/媒体/去重/At-most-once Outbox 底座、`OneBot v11/Milky` 适配器、`Telegram` 适配器、跨端路由/群聊 3 硬规矩/撤回后悔药/24h Webhook 告警 |
| **Phase 5：100% 纯 Swift 实时语音与语音条** | `Step 26 – Step 29` | 4 | `mlx-audio-swift` 本地 `Qwen3-ASR/TTS` + `SpeechAnalyzer`、蓝牙放音/Mac 麦分离路由与 3 档打断/PTT、双轨 TTS 无缝热切换与 4 档语音策略、悬浮胶囊与通话记录卡片及断网降级 |
| **Phase 6：唯美 Liquid Glass 原生桌面端** | `Step 30 – Step 34` | 5 | Liquid Glass + 4 套 presets + WCAG + `.xcstrings`、双形态窗口（`.accessory` + 可图钉悬浮窗）与 6 项菜单栏中控卡、对话工作台与热键框选截屏预览、温柔卡片式大脑透视抽屉与记忆/人格审阅、60 秒冷启动与脱敏诊断包 |
| **Phase 7：桌面透明小人与按需 `uv` 多模态三件套** | `Step 35 – Step 39` | 5 | 5 槽位 HEVC with Alpha 透明小人（穿透/`⌥` 缩放 + 免下载 Vision 抠图）、按需 `uv` 子 venv 托管中心与许可弹窗、三轨生图（`mflux`/云端/Colab）、新一代零样本翻唱与 DSP 母带、`MatAnyone 2` 抠图与原生 `AVFoundation` 短视频/`PDFKit`/网页理解 |
| **Phase 8：端到端验收、长稳压测与安全审计** | `Step 40 – Step 42` | 3 | 全链路真集成测试与 `xcodebuild` 门禁验收、三档硬件内存压测与全量 `.xcstrings` 审计、SQL/Shell/SSRF 渗透与许可证合规审计 |
| **Phase 9：Hardened Runtime 打包与 v1.0 发布** | `Step 43 – Step 44` | 2 | Hardened Runtime 独立构建与 60 秒冷启动/搬家回归测试、文档冻结脱敏终审与 `v1.0.0` 正式发布基线 |
