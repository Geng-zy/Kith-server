# Phase 7 细化技术规格书：桌面透明小人与按需 `uv` 多模态三件套（`Step 35 – Step 39`）

> 本文档指导 Phase 7（`Step 35 – Step 39`，覆盖 `KithContracts`、`KithCore/Runtime`、`KithAI/Multimodal`、`KithApp/Avatar` 与 `KithDaemon` 顶层桥接）的 Swift 6 实现。严格遵守 `AGENTS.md` 与 `kith_build_blueprint.md` 全部红线：**零 RVC、零预览版依赖、零预装 Python、零自动静默下载大体积权重或非商用模型、零 GPL/AGPL 静态链接、单文件 `≤ 400–500` 行、Swift 6 严格并发零警告、`KithApp` 严格仅依赖 `KithContracts` + `KithCore`、测试零 `Task.sleep`/`asyncAfter`、公开仓库 100% 脱敏**。

---

## 1. 已实查 Xcode 27.3（`MacOSX27.3.sdk`）与 `uv` 基线（零脑补）

以下框架符号已通过 `xcrun --sdk macosx swiftc -typecheck -swift-version 6 -target arm64-apple-macos15.0` 在 `MacOSX27.3.sdk` 实测通过；宿主机未预装 `uv` 与 `ffmpeg`（符合零预装按需懒安装设计）：

- **`AVFoundation`（HEVC with Alpha 透明循环播放 & 短视频硬解抽帧）**：
  - 透明循环：`AVURLAsset(url:)`、`try await asset.load(.duration)` / `try await asset.load(.tracks)`、`AVPlayerItem(asset:)`、`AVQueuePlayer(playerItem:)`、`AVPlayerLooper(player:templateItem:)`、`AVPlayerLayer(player:)`（`isOpaque = false`、`backgroundColor = CGColor.clear`）；
  - 短片抽帧：`AVAssetImageGenerator(asset:)`（`appliesPreferredTrackTransform = true`、`try await generator.image(at:) -> (image: CGImage, actualTime: CMTime)`）。
- **`Vision` + `CoreImage` + `Metal`（免下载默认视频抠图与时序平滑）**：
  - `VNGenerateForegroundInstanceMaskRequest`（`obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) -> CVPixelBuffer`）；
  - `VNGeneratePersonSegmentationRequest`（`qualityLevel = .balanced`）、`VNImageRequestHandler(cgImage:options:)`、`MTLCreateSystemDefaultDevice()`、`CIContext(mtlDevice:)`、`CIFilter(name: "CIBlendWithMask")`。
- **`AppKit`（透明小人穿透浮层、Option 解锁拖拽与防丢保护）**：
  - `NSPanel(contentRect:styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)`、`isOpaque = false`、`backgroundColor = .clear`、`ignoresMouseEvents = true`、`sharingType = .none`（录屏隐身）；
  - `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)` / `NSEvent.addLocalMonitorForEvents(matching: .flagsChanged)` / `NSEvent.removeMonitor(_:)`、`NSScreen.screens` 跨屏边界钳位。
- **按需 `uv` 与多模态正式版锁定基线（严禁 `alpha`/`beta`/`rc`/`nightly`）**：
  - `astral-sh/uv 0.14.0`（Apache-2.0 / MIT）+ 托管 `FFmpeg 9.1`（SHA-256 校验原子安装，仅子进程调用）；
  - 现代主力 `Python 3.14.11` 独立子 venv：`venv-mflux`（`mflux 0.25.0`, MIT）、`venv-sep`（`audio-separator 0.49.2`, MIT）、`venv-colab`（`google-colab-cli 0.8.1`, Apache-2.0）；
  - 兼容隔离 `Python 3.12.16` 子 venv：`venv-svc`（`SoulX-Singer` / `YingMusic-SVC` 锁定稳定提交，Apache-2.0 / MIT，解决上游 `torch 2.2/2.4` + `numpy<2` 约束，**彻底零 RVC / 零 GPL Rubber Band**）；
  - `venv-matanyone2`（`MatAnyone 2 v1.0.0`，**S-Lab License 1.0 非商用许可**，启用前桌面端强制弹出许可确认弹窗并留存同意记录）。

---

## 2. 严格 7 层无环 DAG 分层与目录拓扑

```text
Sources/
├── KithContracts/
│   ├── InternalProtocols.swift                 # 已有 AvatarSlot / AvatarRenderer（Step 35a 扩展状态与能力）
│   └── MultimodalContracts.swift               # Step 35a/36a: 多模态任务胶囊、许可同意记录、uv 子 venv 状态、MediaRouter DTO
├── KithCore/Runtime/
│   ├── UVRuntimeManager.swift                  # Step 36a: 共享 UV_CACHE_DIR + only-managed + 5 独立子 venv + uv.lock 零预览校验
│   └── RuntimeConsentAndLeaseGuard.swift       # Step 36b: 首次确认/非商用许可持久账本 + APFS 安全清理（pyvenv.cfg + scanEpoch）
├── KithAI/Multimodal/
│   ├── VisionAlphaMattingPipeline.swift        # Step 35b: 免下载 Vision+Metal 时序平滑抠图 + Flow 提示词 + ManagedFFmpeg HEVC Alpha 封装
│   ├── MediaRouter.swift                       # Step 37a: 确定性路由（本地 mflux / 云端 / Colab）+ 三档内存预算 + 防隐私外泄
│   ├── ImageGenerationBackends.swift           # Step 37b: mflux(--low-ram/动态 cache-limit/truststore) + 云端 SSRF + Colab 用完即毁 VM
│   ├── ZeroShotCoverPipeline.swift             # Step 38a: 双段 RoFormer + SoulX-Singer/YingMusic-SVC 可插拔 A/B 适配（零 RVC）
│   ├── CoverMasteringDSP.swift                 # Step 38b: 5 项自动化 DSP 母带原语（副歌窗/平坦度回退/-50dB 早筛/amix+LUFS+alimiter）
│   ├── MatAnyone2Adapter.swift                 # Step 39a: MatAnyone 2 独立子进程适配（强检 S-Lab 同意记录 + 4KB 滑动日志窗）
│   └── MultimodalInputAnalyzers.swift          # Step 39a: AVFoundation 短视频+ASR 汇总、PDFKit 软截断、SSRF+GBK/Nonce 围栏 web_read
├── KithApp/Avatar/                             # 严守仅依赖 KithContracts + KithCore
│   ├── AvatarAlphaPlayerView.swift             # Step 35a: 5 槽位 HEVC with Alpha 透明播放 + 内置轻量占位动效
│   ├── AvatarOverlayPanelController.swift      # Step 35a: 穿透/⌥ 拖拽缩放/边缘吸附/NSScreen 防丢/全屏与录屏隐身控制器
│   └── MultimodalConsentSheetView.swift        # Step 36b: 首次懒安装体积提示 & S-Lab 非商用许可弹窗 UI（100% L10n）
└── KithDaemon/
    └── Phase7MultimodalBridge.swift            # Step 39b: 顶层无环桥接（≤16GB 先 reclaimAllModels + ActiveLease + -pgid 取消回收）
```

---

## 3. 分步核心规格（`Step 35 – Step 39`）

### 3.1 Step 35 — 5 槽位 HEVC with Alpha 透明小人 & 免下载 Vision+Metal 视频抠图
- **5 槽位契约与内置占位动效（Step 35a）**：
  - 复用 `AvatarSlot`（`idle` / `speaking` / `listening` / `thinking` / `sleeping`）与 `AvatarRenderer`，新增 `AvatarOverlayGeometry`、`AvatarVisibilityPolicy` 与 `AvatarPlaybackState`（纯 `Sendable`）；
  - `AvatarAlphaPlayerView` 使用 `AVQueuePlayer` + `AVPlayerLooper` + 透明 `AVPlayerLayer`（`isOpaque = false`, `backgroundColor = .clear`）无缝交叉淡入切换 5 槽位；未导入视频时渲染内置极轻 SwiftUI 呼吸光球占位动效，零黑底、零资源缺失崩溃。
- **穿透浮层与边界保护（Step 35a）**：
  - `AvatarOverlayPanelController` 管理 `.borderless` + `.nonactivatingPanel` 透明 `NSPanel`：默认 `ignoresMouseEvents = true` 全鼠标穿透；监听 `flagsChanged` 检测到按住 `⌥`（Option）键时临时解锁拖拽与等比缩放，松开立即恢复穿透；
  - 纯值类型 `AvatarWindowGeometryPolicy` 负责磁吸边缘（阈值 18pt）、多屏 `NSScreen.screens` 热插拔坐标防丢钳位（外接屏拔出自动拉回主屏可见区）、以及全屏游戏/演示与录屏态自动隐身（`sharingType = .none` + 隐藏策略）。
- **免下载 Vision+Metal 抠图与 HEVC Alpha 封装（Step 35b）**：
  - `VisionAlphaMattingPipeline` 零外部权重下载：逐帧以 `VNGenerateForegroundInstanceMaskRequest`（失败回退 `VNGeneratePersonSegmentationRequest`）提取前景遮罩，经 `CIContext(mtlDevice:)` 对相邻帧遮罩执行指数移动平均（EMA）时序平滑防边缘闪烁，`CIBlendWithMask` 合成 BGRA 透明帧；
  - 提供面向 Google Flow / 外部绿幕短片的标准提示词模板生成器，并经 `ManagedFFmpeg`（`-protocol_whitelist file,pipe`，`hevc_videotoolbox -alpha_quality 0.75 -tag:v hvc1`）转封装标准 HEVC with Alpha `.mov`，产物严格落入 `KithPaths` 角色小人目录（`PathGuard` 强校验）。

### 3.2 Step 36 — 按需共享 Python `uv` 托管中心、首次确认与非商用许可门禁
- **单一缓存、按任务分独立子 venv（Step 36a）**：
  - `UVSubVenvKind` 精确枚举 5 个隔离环境：`mflux` / `audioSeparator` / `zeroShotSVC` / `colab` / `matAnyone2`，分别映射到 `KithPaths.runtimeDir/uv/venvs/<name>`，全部共享 `KithPaths.cacheDir/uv`（`UV_CACHE_DIR`）与 `KithPaths.runtimeDir/uv/python`（`UV_PYTHON_INSTALL_DIR`）；
  - 强制注入 `SubprocessEnvironment` 全量劫持变量（含 `UV_PYTHON_PREFERENCE=only-managed`、`HF_HOME`、`HUGGINGFACE_HUB_CACHE`、`HF_HUB_DISABLE_XET=1`、代理与国内镜像源回退列表），绝不污染宿主默认目录；
  - 安装前解析 `uv.lock`（或锁定依赖规格）硬拦截一切 `alpha`/`beta`/`rc`/`dev`/`nightly` 预览版与未锁版本范围；所有外部执行一律经 `ProcessGroupRunner`（`setpgid`），退出/取消立即 `-pgid` 回收防 GB 级 Python 孤儿进程，stdout/stderr 采用 4KB 滑动窗口过滤 tqdm `\r` 防 OOM。
- **首次确认、非商用许可账本与 APFS 安全清理（Step 36b）**：
  - 持久化 `MultimodalConsentLedger`（`0600` 原子落盘）：记录用户对「按需懒安装体积确认」及受限模型（如 `MatAnyone 2` 的 `S-Lab License 1.0` 非商用条款）的显式同意时间戳与许可 URL；**IM 端触发未安装能力时严禁静默下载**，仅返回温和提示引导用户到桌面端确认；
  - 清理/卸载运行环境复用 APFS 大小写不敏感 `PathGuard` + `pyvenv.cfg` 二次复核 + 忙碌态互斥锁 + `scanEpoch` 版本号防旧扫描覆盖清理后新态；`MultimodalConsentSheetView` 落位 `KithApp/Avatar/`，100% 经 `L10n` 渲染。

### 3.3 Step 37 — 确定性 `MediaRouter` 与三轨生图管线
- **确定性 `MediaRouter`（Step 37a）**：
  - 依据配置优先级、三档内存档位（`HardwareMemoryTier`）、外接 SSD 在线状态与目标画幅确定性选择生图轨（本地 `mflux` / 云端 API / `google-colab-cli`）；
  - 云端出站前强制调用隐私检测（拦截受保护私密文本外泄），无视觉回看能力时显式标记防模型瞎编细节提示；群聊多发言人合批拦截 L2 确认单；严格串行本地生图队列（上限 4）。
- **三轨生图后端（Step 37b）**：
  - **本地 `mflux 0.25.0`**：必带 `--low-ram` 并按三档硬件内存动态计算 `--mlx-cache-limit-gb`（`≤16GB`: `4`、`24–36GB`: `8`、`≥48GB`: `16`，**严禁写死单一上限**）；宽高对齐 32 倍数、`--prompt=<text>` 等号传参防选项注入、推理强制 `HF_HUB_OFFLINE=1`、注入 `truststore` 复用系统根证书、非编辑模型收到参考图安全降级文生图；
  - **云端生图**：全量 `SSRFGuard` + 重定向复验、Gemini 严走 `x-goog-api-key` 请求头（禁 Query）、Seedream 显式 `watermark: false`、OpenAI 兼容 400 动态剥参重试、违禁审核设 `fallbackable = false` 禁走备用链、CDN 下载 120s 超时 + 20MB 封顶 + `image/*` 魔数校验、绝不接受模型传入任意本地路径；
  - **`google-colab-cli 0.8.1`**：按需拉起远程 GPU 会话执行生图并拉回图片后**`defer` 强制销毁/断开远端 VM**，超时或取消经 `-pgid` 彻底清理。

### 3.4 Step 38 — 新一代零样本翻唱管线与 5 项自动化 DSP 母带链（彻底无 RVC）
- **双段 RoFormer + 可插拔零样本 SVC A/B 适配（Step 38a）**：
  - 仅接受用户直接提供的本地/IM 音频（零第三方搜歌爬虫）；每步使用独立临时子目录防 stem 文件名碰撞，`defer` 自动清理中间大文件；
  - 阶段 1：`venv-sep`（`audio-separator 0.49.2`）执行双段 RoFormer（人声/伴奏分离 + 去和声/去混响），预置离线 `download_checks.json` 防断网直连 GitHub 卡死；
  - 阶段 2：纯协议 `ZeroShotSVCBackend` 支持 **`SoulX-Singer`** 与 **`YingMusic-SVC`** 可插拔 A/B 切换（运行于 `Python 3.12.16` 独立 `venv-svc`），支持「清唱干声槽」绑定参考人声并在干声变更时自动失效旧特征缓存；解析 Python 末行单行 JSON 状态回执。
- **5 项自动化 DSP 母带混音原语（Step 38b）**：
  1. RMS 能量滑窗自动定位副歌高潮片段并应用首尾淡入淡出；
  2. 去混响「频谱平坦度逐帧回退（`dereverbBlend`）」保护，抑制 Mel-Band RoFormer 偶发 +15–20 dB 噪点放大；
  3. 分离人声轨 `-50 dBFS` 静音门禁早筛纯音乐输入（提前温柔反馈，避免白算）；
  4. `ManagedFFmpeg` 母带混音参数构建：`amix=inputs=2:duration=longest:normalize=0` + 相对 LUFS 响度对齐 + `alimiter=limit=0.95` + `320k` 成品编码（清唱模式直出人声）；
  5. 非必选增强步失败优雅降级，发前复核会话 `isCurrent()` 并经角色拟人洗句播报失败原因（拦截堆栈/Token/路径泄漏）。

### 3.5 Step 39 — `MatAnyone 2`、全形态输入理解与 `KithDaemon` 顶层闭环桥接
- **`MatAnyone 2 v1.0.0` 独立子进程适配（Step 39a）**：
  - 执行前双检 `MultimodalConsentLedger` 已签署 `S-Lab License 1.0` 非商用同意；运行于独立 `venv-matanyone2`，经 `ProcessGroupRunner` + 4KB 滑动日志窗 + 超时取消 `-pgid` 强回收；输出透明序列转封装 HEVC with Alpha `.mov`。
- **全形态输入解析器（Step 39a）**：
  - **短视频理解**：MP4/MOV 优先 `AVFoundation` 零进程测时长 + `AVAssetImageGenerator` 硬件抽帧（仅 MKV/WebM/内嵌字幕回退 `ManagedFFmpeg` `-hide_banner -nostdin -protocol_whitelist file`）；固化护栏（`≤100MB` / `≤300s` / 默认 6 帧硬顶 12 帧 / 最长边 `≤768` / 字幕 `.srt/.vtt/.ass` 清洗 / 软截断 6000 字 / 45s 总超时），结合 `Qwen3-ASR` 音频转写（防静音幻觉误跳视觉）与 GRDB 内容哈希 LRU 64 条缓存；
  - **`PDFKit` 文本抽取**：体积/页数/字数软截断与后台解析；
  - **SSRF 强防护 `web_read`**：全链路 `SSRFGuard` 逐跳校验重定向真实 IP、O(N) 线性 HTML 清洗（拦截 `0xD800–0xDFFF` 代理区码点）、UTF-8 / **GBK / GB18030 中文编码探测**、外文正文字数软截断并包裹**每次随机生成 Nonce 的不可信围栏**防 Prompt 注入 + 会话级限流。
- **顶层 `DaemonPhase7MultimodalBridge` 闭环装配（Step 39b）**：
  - 落位 `Sources/KithDaemon/`（唯一可同时编排 `KithCore`/`KithMemory`/`KithAI`/`KithChannels` 的无环顶层）；
  - 联动 `HardwareMemoryGovernor` 三档互斥：**在 `≤16GB` 档启动 `mflux` / `audio-separator` / `SVC` / `MatAnyone 2` 重型子进程前，自动调用 `reclaimAllModels()` 卸载常驻 MLX 语音/辅助 LM 权重防 OOM**，并在重型槽位释放后允许按需重新加载；
  - 全量接入 `ActiveLeaseSummary`（向退出/重启门禁上报在途多模态任务，防止中途杀进程损毁缓存）与任务取消 `-pgid` 强回收；发回 IM 前先查 `ChannelCaps` 能力。

---

## 4. 轻量原子子步拆分、离线测试门禁与合规边界

| 子步 | 核心交付（单文件 `≤ 400–500` 行，每子步代码量 `≤ 800` 行） | 零外网 / 零 `Task.sleep` 离线确定性测试门禁 |
| :--- | :--- | :--- |
| **Step 35a** | `MultimodalContracts.swift`（小人部分）+ `AvatarAlphaPlayerView.swift` + `AvatarOverlayPanelController.swift` | 5 槽位切换与无视频占位状态机、穿透/`⌥` 键切换、边缘磁吸与多屏热插拔防丢钳位、录屏隐身策略单测 |
| **Step 35b** | `VisionAlphaMattingPipeline.swift`（EMA 时序遮罩平滑 + Flow 提示词 + `ManagedFFmpeg` HEVC Alpha 参数与路径校验） | 合成 `CVPixelBuffer` 遮罩时序 EMA 平滑数值单测、HEVC Alpha `ffmpeg` 参数白名单与防路径穿越断言 |
| **Step 36a** | `MultimodalContracts.swift`（`uv` 部分）+ `UVRuntimeManager.swift`（5 子 venv 布局、`uv.lock` 零预览校验、env 劫持与 4KB 日志滑动窗） | 假 `uv` 桩脚本实测 5 子 venv 路径与 `UV_CACHE_DIR` 共享、拦截 `rc`/`beta`/`nightly`、`-pgid` 杀灭孙进程 `ESRCH` 验尸 |
| **Step 36b** | `RuntimeConsentAndLeaseGuard.swift` + `MultimodalConsentSheetView.swift`（+ `.xcstrings` 双语键） | 未同意阻断下载、IM 端拒静默安装、S-Lab 非商用同意持久留证、`pyvenv.cfg` 二次复核与 `scanEpoch` 防竞态覆写单测 |
| **Step 37a** | `MediaRouter.swift`（三轨路由策略、三档内存预算表、隐私拦截、防幻觉与群多发言人 L2 拦截） | 三档硬件 `cache-limit-gb`（4/8/16）矩阵、离线外接 SSD 降级、隐私词拒发云端、4 并发串行队列单测 |
| **Step 37b** | `ImageGenerationBackends.swift`（`mflux` + 云端 SSRF/Seedream/Gemini-header/400 剥参 + `google-colab-cli` 用完即毁 VM） | 伪装 HTTP 桩测 Gemini 仅 Header 鉴权、Seedream `watermark:false`、违禁 `fallbackable=false`、Colab 异常/取消必调销毁、等号 `--prompt=` 防注入 |
| **Step 38a** | `ZeroShotCoverPipeline.swift`（双段 RoFormer + `SoulX-Singer`/`YingMusic-SVC` A/B 协议适配、干声缓存失效、独立子目录清理） | 离线脚本桩实测双段分离→SVC A/B 切换、干声变更清缓存、末行 JSON 解析、异常必删临时目录与零 RVC 符号断言 |
| **Step 38b** | `CoverMasteringDSP.swift`（5 项 DSP 原语：副歌 RMS 窗、平坦度回退、`-50 dBFS` 早筛、`amix`/LUFS/`alimiter`、洗句防漏） | 合成波形实测副歌窗定位、平坦度混合权重、静音轨早筛、托管 `ffmpeg` 混音参数与拟人报错脱敏单测 |
| **Step 39a** | `MatAnyone2Adapter.swift` + `MultimodalInputAnalyzers.swift`（`AVFoundation` 短片+ASR、`PDFKit`、SSRF+GBK/Nonce `web_read`） | 未签 S-Lab 许可硬拒 `MatAnyone 2`、内存合成视频/PDF 解析与软截断、GB18030 解码、随机 Nonce 防注入与私网重定向 SSRF 拦截 |
| **Step 39b** | `Phase7MultimodalBridge.swift`（顶层编排：`≤16GB` 先 `reclaimAllModels`、`ActiveLeaseSummary` 登记、`-pgid` 取消与 `ChannelCaps` 探能） | 顶层集成实测 `≤16GB` 先卸 MLX 再启生图、`24–36GB` 并存、活跃租约阻断退出、取消即回收与全量 `xcode_test_gate.sh` 绿灯 |

- **合规与 `THIRD_PARTY_NOTICES.md` 边界**：凡正式引入任何新增托管工具或外部模型引用（`uv`、`mflux`、`audio-separator`、`google-colab-cli`、`SoulX-Singer`、`YingMusic-SVC`、`MatAnyone 2`），须在对应施工步骤同 Commit 同步更新 `THIRD_PARTY_NOTICES.md`、`docs/CONFIG.md` 与 `CHANGELOG.md`，明确标注上游许可证（特别是 `MatAnyone 2` 的 `S-Lab License 1.0` 非商用声明与仅用户主动按需下载边界），严禁任何权重或 venv 产物入库 Git。
