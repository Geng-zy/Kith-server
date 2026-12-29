# Phase 6 细化技术规格书：唯美 Liquid Glass 原生桌面端（`Step 30 – Step 34`）

> 本文档指导 Phase 6（`Step 30 – Step 34`，主落位 `Sources/KithApp/` 与配套纯契约扩展 `Sources/KithContracts/`，配 `Tests/KithAppTests/`）的 Swift 6 原生桌面端实现。严格遵守 `AGENTS.md` 与 `kith_build_blueprint.md` 全部红线：**严禁参考或照搬任何旧版 UI 样式与布局**、`KithApp` 严格零依赖业务层（仅依赖 `KithContracts` + `KithCore`）、SwiftUI View 层零业务逻辑、零重启配置热生效、严禁后台静默录屏、全量 `.xcstrings` 国际化、单文件 `≤ 400–500` 行、Swift 6 严格并发零警告、公开仓库 100% 脱敏。

---

## 1. 已核验 macOS SDK（Xcode 27.3 / `MacOSX27.3.sdk`）API 基线与兼容策略

- **Liquid Glass（`SwiftUICore` / `SwiftUI`，`@available(macOS 26.0, *)`）**：
  - 核心类型与修饰符：`Glass`（`Sendable, Equatable`：`.regular`、`.clear`、`.identity`、`.tint(_:)`、`.interactive(_:)`）、`View.glassEffect(_:in:)`、`GlassEffectContainer<Content>(spacing:content:)`、`View.glassEffectID(_:in:)`、`View.glassEffectUnion(id:namespace:)`、`View.glassEffectTransition(_:)`（`.matchedGeometry` / `.materialize` / `.identity`）、`GlassButtonStyle` / `GlassProminentButtonStyle`；
  - **`.macOS(.v15)` 部署目标双轨兼容**：统一收口至设计系统修饰符 `KithGlassSurfaceModifier`——`if #available(macOS 26.0, *)` 使用原生 `.glassEffect(...)` 与 `GlassEffectContainer`，macOS 15 自动回退 `.ultraThinMaterial` + 半透明高光描边；全屏/分屏侧边栏提供不透明底衬防壁纸穿帮。
- **动态流光渐变与无障碍**：`MeshGradient`（`SwiftUICore`, `@available(macOS 15.0, *)`）渲染低频柔光底纹，监听 `accessibilityReduceMotion` 自动退化为静态线性渐变，监听 `accessibilityReduceTransparency` 自动提升底板不透明度。
- **国际化地基（`String Catalogs`）**：`Package.swift` 已配置 `defaultLocalization: "zh-Hans"`；Step 30a 为 `KithApp` 增补 `resources: [.process("Resources")]` 与 `Sources/KithApp/Resources/Localizable.xcstrings`（内置 `zh-Hans` + `en`），视图与文案层统一通过 `String(localized:bundle: .module)` / `LocalizedStringResource` 检索，测试与 `ci_guard.sh` 联动拦截界面硬编码展示字符串。
- **AppKit 双形态窗口与菜单栏**：
  - 复用 `Sources/KithApp/AppActivationCoordinator.swift`（`NSApplication.shared.setActivationPolicy(.regular / .accessory)` + `SMAppService.mainApp`）；
  - 悬浮快捷小窗基于 `NSPanel`（`.styleMask` 含 `.nonactivatingPanel`、`level = .floating`、`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`），宿主视图覆写 `acceptsFirstMouse(for:)` 确保非激活态首击即响应；
  - 菜单栏中控卡采用 `MenuBarExtra` + `.menuBarExtraStyle(.window)`。
- **手动截屏与文档预览**：
  - `ScreenCaptureKit`：`SCShareableContent.excludingDesktopWindows(_:onScreenWindowsOnly:)`、`SCContentFilter(display:excludingApplications:exceptingWindows:)`（按 `ProcessInfo.processInfo.processIdentifier` 排除 Kith 自身 HUD/悬浮窗/桌面小人）、`SCScreenshotManager.captureImage(contentFilter:configuration:)`（`macOS 14.0+`）与区域捕获 `SCScreenshotManager.captureImage(in:)`（`macOS 15.2+`）；
  - `PDFKit`：`PDFDocument` + `PDFView`（后台队列解析元信息与缩略图，避免阻塞主线程）。

---

## 2. 模块边界、DAG 隔离与无头 UDS 契约架构

- **7 层无环 DAG 硬隔离**：`KithApp` **仅依赖 `KithContracts` 与 `KithCore`**（`scripts/ci_guard.sh` 强制校验，严禁导入 `KithMemory`、`KithAI`、`KithChannels` 或 `KithDaemon`）；Phase 6 单元测试落位 `Tests/KithAppTests/`（依赖 `KithApp`、`KithContracts`、`KithCore`）。
- **视图层零业务逻辑**：
  - SwiftUI `View` 仅做声明式布局、视觉样式绑定与轻量事件派发；
  - 所有业务状态、UDS 通信、递增请求序号防乱序（`requestSeq` + `Cancellation`）、草稿防丢与防呆规则全部收敛于 `@Observable @MainActor` 薄 ViewModel 与纯 `Sendable` Store/Policy 层，确保 100% 无头单测可验证。
- **纯本机 UDS IPC 契约扩展（落位 `Sources/KithContracts/`）**：
  - 扩展 `DaemonRequestPayload` / `DaemonResponsePayload` / `DaemonServerEvent`（纯 `Sendable, Equatable, Codable`）：
    - `ActiveLeaseSummary`（活跃通话、在途多模态子进程、活跃 IM 投递列表，支撑优雅退出/重启确认弹窗）；
    - `RuntimeConfigPatch` & `RuntimeConfigAppliedSnapshot`（含**显式三态密钥** `.unchanged` / `.replace(String)` / `.clear`，保存即经 UDS 推送 `KithDaemon` **零重启热生效**，切端点强制清旧 Key）；
    - 角色时间线分页游标（`hasMore` / `nextCursor`）、流式增量帧、单条后悔药动作（编辑重发/重生成/删除联动清脏记忆与远端撤回）、大脑透视摘要、记忆/人格演化审阅与回滚、语音通话胶囊/记录卡片、存储与外接 SSD 盘点、脱敏诊断包与凭据复位。

```text
Sources/KithApp/
├── Resources/Localizable.xcstrings          # Step 30a: zh-Hans + en 唯一文案事实源
├── DesignSystem/
│   ├── ThemeModels.swift                    # Step 30a: 4 预设 + 自由调色板 + WCAG 2.1 自动纠偏 + JSON 导入导出
│   ├── KithGlassSurface.swift               # Step 30b: Liquid Glass / macOS 15 Material 统一修饰符与 MeshGradient 底纹
│   └── L10n.swift                           # Step 30a: 强类型 Bundle.module 国际化键包装
├── Windowing/
│   ├── AppActivationCoordinator.swift       # 已有: .regular / .accessory 与 SMAppService.mainApp
│   ├── FloatingQuickPanelController.swift   # Step 31a: 非激活悬浮 NSPanel（默认失焦收起 / 图钉置顶 / acceptsFirstMouse）
│   ├── MenuBarControlCardView.swift         # Step 31b: 6 项精简菜单栏中控卡
│   └── GracefulExitCoordinator.swift        # Step 31b: ActiveLeaseSummary 退出/重启确认与单活确认队列
├── Workbench/
│   ├── CharacterSidebarViewModel.swift      # Step 32a: 角色主轴动态侧边栏 + 渠道徽章 + 切角 flush 草稿
│   ├── ConversationViewModel.swift          # Step 32a: 分页虚拟化、60fps 流式合帧、插话续发队列、单条后悔药、CJK 防误发
│   ├── ChatWorkbenchView.swift              # Step 32b: 丝滑对话工作台、Markdown/LaTeX 防误渲染、浅灰状态、温柔双层报错卡
│   ├── ScreenCaptureService.swift           # Step 32b: 手动热键框选 ScreenCaptureKit（排除自身窗口 + 发送前预览确认）
│   └── PDFPreviewCardView.swift             # Step 32b: PDFKit 异步预览卡与软截断摘要
├── CompanionPanels/
│   ├── VoiceCallHUDView.swift               # Step 33a: 悬浮通话胶囊、TTS 下一句热切、分离麦/3 档打断/PTT 与通话记录卡
│   ├── BrainInspectorDrawerView.swift       # Step 33a: 温柔卡片式可折叠大脑透视抽屉（零原始 JSON）
│   ├── MemoryEvolutionReviewView.swift      # Step 33b: 记忆搜索/改删、相处动态层钉选、成长蓝点与整版一键回滚
│   └── StorageAndDiagnosticsView.swift      # Step 33b: 模型与外接 SSD 中心、三档内存覆盖、系统资源卡、凭据自愈复位与脱敏导出
└── Onboarding/
    └── ColdStartOnboardingView.swift        # Step 34a: 60 秒 2 步冷启动向导 + 从备份恢复直达 + 按需 TCC/代理自检
```

---

## 3. 分步核心规格（`Step 30 – Step 34`）

### 3.1 Step 30 — Liquid Glass 视觉设计系统、高彩调色体系与 `.xcstrings` 国际化
- **4 套浅/深高彩开箱预设（`ThemePresetID`）**：每套完整覆盖浅色与深色双外观、角色气泡主色、流光底纹色锚点与玻璃着墨强度：
  1. `auroraMist`（晴岚晨雾：冷蓝紫透光 + 温白纸感）；
  2. `sakuraAmber`（绯樱暖琥：柔粉珊瑚 + 暖沙金高光）；
  3. `mintBreeze`（青岚薄荷：清透青翠 + 冰川灰蓝）；
  4. `midnightVelvet`（星夜天鹅绒：深海靛蓝 + 紫晶暖金高对比）。
- **自由调色板与 WCAG 2.1 自动纠偏**：支持 `MeshGradient` 色点微调、主色相/饱和度/玻璃通透度滑杆、单角色专属主色拾取；纯算法计算相对亮度与对比度，**正文不足 `4.5:1`（大字/图标不足 `3.0:1`）时自动按感知亮度梯度校正前景色并标注提示**；支持主题方案纯 JSON 导出与经 Schema 校验的安全导入。
- **零硬编码国际化**：全部可见文案、错误说明、无障碍 `accessibilityLabel` 与菜单项统一收敛至 `Localizable.xcstrings`（`zh-Hans` / `en`）；增设单测校验中英键集 100% 对等、无空译文，且在 `ci_guard.sh` 中对 `Sources/KithApp/` 视图文件启用展示字面量守卫。

### 3.2 Step 31 — 双形态窗口、悬浮快捷小窗、6 项菜单栏中控卡与在途租约优雅退出
- **双形态窗口生命周期**：主窗关闭时经 `AppActivationCoordinator.windowDidClose` 切回 `.accessory`（零 Dock 图标后台常驻），唤起主窗自动恢复 `.regular` 并聚焦；窗口不可见时自动暂停非必要轮询、重现时增量补拉。
- **悬浮快捷小窗（`FloatingQuickPanelController`）**：热键或菜单栏一键呼出角标悬浮 `NSPanel`，默认**失去焦点自动收起**，右上角提供「图钉置顶」切换常驻；支持直接快聊与查看当前角色状态，首击响应（`acceptsFirstMouse`），不抢占主窗焦点状态。
- **6 项精简菜单栏中控卡**：固定精炼 6 项核心操作，杜绝膨胀——① 打开主窗口；② 呼出/收起悬浮小窗；③ 一键发起/挂断语音通话（含实时静音态）；④ 切换无痕模式（2h 自动退出倒计时）；⑤ 守护进程与三档内存健康状态条（点击直达资源监控）；⑥ 暂停全部主动打扰 / 退出 Kith。
- **在途租约优雅退出/重启确认**：退出或重启 `KithDaemon` 前先查询 `ActiveLeaseSummary`；若存在活跃语音通话、正在运行的重型多模态子进程或未完结 IM 投递，则弹出单活确认弹窗清晰列出在途项，提供「等待完成后退出」「安全中止并退出」「取消」三选，并联动 `DaemonSupervisor.stop()` 优雅回收。

### 3.3 Step 32 — 角色主轴动态侧边栏、丝滑长对话工作台、后悔药与手动框选截屏
- **角色主轴动态多渠道侧边栏**：以角色卡为一级导航，支持跨渠道聚合时间线与按渠道过滤；**仅展示已配置的渠道徽章（`Desktop` / `OneBot` / `Telegram`）**，绝不堆砌未配置平台的灰色占位；展示「成长印记蓝点」未读角标；切换角色前立即 flush 输入框草稿防丢失。
- **丝滑长对话工作台与防呆**：
  - `LazyVStack` + 游标分页按需加载历史，流式输出通过 `MainActor` 16ms 合帧节流稳住 60fps；
  - Markdown 渲染采用 `AttributedString` + 独立代码块卡片（防破坏缩进）并**严格区分货币符号（如 `\$100`）与 LaTeX 数学公式防误渲染**；
  - 语音/插话中断后，将未发完或被截断输入暂存至「待续发队列条」供一键续发或丢弃；
  - CJK 输入法组字态（`isComposing`）拦截回车防选词误发；`⌘S` 保存持写锁并递增状态修订号防轮询覆写草稿；超小额费用（`< 0.01`）保留 4 位有效小数；
  - 过程状态采用低调浅灰细字（如“正在查阅记忆…”“正在整理回复…”），错误统一采用温柔双层卡（表层人话安抚 + 折叠展开技术详情与“复制脱敏诊断摘要”按钮）。
- **单条消息「后悔药」**：悬停/右键菜单提供「编辑并重发」「重新生成」「删除并遗忘」；删除调用 UDS 联动 `RegretRemoteSyncCoordinator`（远端 IM 优先同步撤回，超时/48h 失败优雅提示“已本地遗忘，远端未撤回”）并级联清理脏记忆与写入墓碑防复活。
- **原生 `PDFKit` 预览与手动框选截屏**：
  - 拖入或接收 PDF 显示异步 `PDFPreviewCardView`（封面缩略图、页数、软截断提示、点击展开 `PDFView` 预览）；
  - 截屏**严格禁止任何后台定时轮询或静默录屏**：仅响应用户显式点击截屏按钮或主动按下全局框选热键，调用 `ScreenCaptureKit` 过滤 Kith 自身进程全部窗口（防拍入悬浮窗/HUD/小人），截得图像先落入输入框预览条，由用户确认或点击叉号移除后才随消息发出。

### 3.4 Step 33 — 语音通话悬浮 HUD、温柔卡片式大脑透视抽屉、记忆/演化审阅与统一存储/诊断中心
- **实时语音通话 HUD 与通话记录卡**：
  - 悬浮胶囊（Liquid Glass 药丸形态）展示实时声波律动、通话计时、当前音轨与本地/云端 TTS 指示；提供一键静音、PTT 按住说话提示、**本地/云端 TTS 下一句无缝热切换**、蓝牙放音+Mac 麦分离路由开关与 3 档打断灵敏度快捷切换；
  - 挂断后对话流自动插入可展开 `VoiceCallSummaryCard`（时长、离线降级徽标、摘要与完整逐字稿折叠视图）。
- **温柔卡片式可折叠「大脑透视抽屉」**：默认折叠，展开后以柔和自然语言卡片呈现当前轮次的「调用的记忆线索」「检索命中来源」「当前活跃模型与 Prompt Cache 命中」「工具安全等级」——**绝对零原始 JSON 堆砌**。
- **记忆档案与可控人格演化审阅页**：
  - 记忆搜索、按层/来源筛选、单条编辑、仅主人私聊锁与删除（同步写墓碑防复活）；
  - 结构化「相处动态层」（5 维特质 + 互称/共同老梗/雷区/共同瞬间）支持单条手改（自动钉选 `isPinned = true`）、解除钉选；
  - 人格演化时间线与成长蓝点已读确认，点击任意历史快照即可**整版一键时光回滚**（保留基线 `v0` 且遵守墓碑不复活原则）。
- **统一模型与外接 SSD 存储中心 + 系统资源监控 + 凭据诊断复位**：
  - 展示实测硬件内存档位、支持三档手动覆盖（高于物理内存显式弹出风险提醒）与实时内存压力仪表；
  - 盘点本地 MLX / 缓存 / 托管工具体积，支持断点续传进度、忙碌态禁删保护与一键安全清理；
  - 外接 SSD Security-Scoped Bookmark 绑定与断连只读警示条（清晰说明“未丢失、重插即恢复，绝不误下覆盖”）；
  - DeepSeek 错峰 5 折开关、代理与镜像源（实时热生效）、一键全量加密搬家包导入/导出与 7 天滚动快照恢复；
  - 人话版系统资源监控卡（守护进程、MLX 驻留与子进程占用 + 一键“温和释放模型内存”触发 `reclaimModels`）；
  - 凭据/档案损坏诊断复位向导：检测到 `secrets.enc` 无法解密或配置损坏时，引导用户一键保留 `.broken-<ts>` 备份副本并安全复位重新录入，杜绝启动死循环。

### 3.5 Step 34 — 60 秒 2 步冷启动向导与 2 轮实机浅/深色视觉审阅打磨
- **60 秒 2 步冷启动向导**：
  - 首页顶部直达「从加密搬家包恢复」入口（跳过全新配置）；
  - **Step 1（极速开聊）**：选定主力模型提供商、填入 API Key（三态安全存储）、连通性秒测后**立即解锁桌面开聊**；
  - **Step 2（按需选配，可一键跳过）**：绑定 `OneBot` / `Telegram`（前置校验 Bot 号 ≠ 主人号，检测到已就绪连接自动提供跳过）、代理/国内镜像探测，以及按需逐项引导麦克风/屏幕录制等 TCC 权限（不一次性索权）；
  - 所有设置更改均写入 `RuntimeConfigPatch` 经 UDS **零重启热生效**。
- **强制 2 轮实机视觉审阅打磨闭环**：
  - 将 `ui-screenshots/` 加入 `.gitignore`（严禁将截图提交至公开 Git 仓库）；
  - 编写可复现的实机截图采集与自检流程，覆盖浅色 + 深色双主题下 6 个核心视图（主工作台、悬浮快捷窗、菜单栏中控卡、语音通话 HUD、大脑透视与记忆演化页、存储与 60 秒冷启动页）；
  - **至少完成 2 轮完整“实机截屏 → 视觉与对比度/排版审阅 → 精修打磨 → 复拍验真”循环**，确认零穿帮、零截断、零对比度告警后方可封版 Phase 6。

---

## 4. 轻量原子子步拆分与验收门禁（每子步代码量 ≤ 800 行）

| 子步 | 核心交付（单文件 ≤ 400–500 行，每步 ≤ 800 行） | 离线无头单测 & 实机验收门禁 |
| :--- | :--- | :--- |
| **Step 30a** | `Package.swift`（`KithApp` 资源 + `KithAppTests`）+ `Localizable.xcstrings`（`zh-Hans`/`en`）+ `ThemeModels.swift`（4 预设、自由调色板、WCAG 2.1 自动纠偏、JSON 编解码）+ `L10n.swift` | 4 预设浅/深对比度全过 `>= 4.5:1`、低对比度自动纠偏、JSON 往返与坏输入拒收、`zh-Hans`/`en` 键集 100% 对等 |
| **Step 30b** | `KithGlassSurface.swift`（macOS 26 Liquid Glass / macOS 15 Material 统一修饰符、`MeshGradient` 无障碍退化、全屏侧边栏不透明底衬）+ `ci_guard.sh` 增补 `KithApp` 文案/隔离守卫 | 视图修饰符参数与无障碍开关状态单测、`ci_guard.sh` + `xcodebuild` macOS 27.3 SDK 编译零警告 |
| **Step 31a** | `KithContracts` 补齐 `ActiveLeaseSummary` / `RuntimeConfigPatch` / `SecretPatchState` + `FloatingQuickPanelController.swift`（非激活悬浮窗、失焦收起/图钉置顶、`acceptsFirstMouse`） | `FloatingPanelState` 失焦收起 vs 图钉常驻、`AppActivationCoordinator` 窗口计数切换 `.accessory`/`.regular` 单测 |
| **Step 31b** | `MenuBarControlCardView.swift`（6 项精简中控卡）+ `GracefulExitCoordinator.swift`（在途租约优雅退出/重启确认与单活确认队列） | 无租约直退、有活跃通话/多模态租约阻断并列明细、二次确认单活防连点与取消即时回退单测 |
| **Step 32a** | `KithContracts` 补齐对话分页/流式/后悔药契约 + `CharacterSidebarViewModel.swift` + `ConversationViewModel.swift`（分页、60fps 合帧、插话续发队列、单条后悔药、CJK 防误发、递增 `requestSeq` 防乱序） | 过期响应丢弃、切角 flush 草稿、`isComposing` 拦回车、后悔药删消息联动墓碑与远端降级提示、超小额 4 位小数单测 |
| **Step 32b** | `ChatWorkbenchView.swift`（Markdown/代码块/货币 `\$` 防误渲染、浅灰状态、双层报错卡）+ `ScreenCaptureService.swift`（手动框选排除自身进程 + 发送前预览）+ `PDFPreviewCardView.swift` | 货币 `\$` 与 LaTeX 区分、截屏过滤本进程 PID 规则与绝无自动定时采集断言、`PDFDocument` 软截断单测 |
| **Step 33a** | `VoiceCallHUDView.swift`（悬浮胶囊、TTS 下一句热切、分离麦/3 档打断/PTT、可展开 `VoiceCallSummaryCard`）+ `BrainInspectorDrawerView.swift`（温柔卡片式、零原始 JSON） | 通话 HUD 状态绑定、热切 TTS 与静音派发、大脑透视卡片脱敏与零原始 JSON 渲染规则单测 |
| **Step 33b** | `MemoryEvolutionReviewView.swift`（搜索改删、相处层钉选、蓝点已读、整版回滚）+ `StorageAndDiagnosticsView.swift`（三档内存覆盖警示、外接 SSD 断连只读条、错峰/搬家/7 天快照、资源监控与凭据损坏复位） | 钉选/回滚状态机、三档超物理内存警告、忙碌态禁清理、凭据损坏保留 `.broken-*` 复位流程、显式三态密钥热生效单测 |
| **Step 34a** | `ColdStartOnboardingView.swift`（60 秒 2 步向导、备份恢复直达、Bot≠主人预检、按需 TCC/代理自检）+ `KithAppEntry.swift` 全量装配与 `KithDaemon` UDS 闭环对接 | 2 步向导状态机、Bot==主人硬拦截、已有连接一键跳过、三态密钥与配置热生效端到端 UDS 集成测试 |
| **Step 34b** | `.gitignore` 增补 `ui-screenshots/` + 实机浅/深色截图采验闭环（≥2 轮视觉审阅打磨修复）+ 7 份活文档同步收官 | 实机浅/深色 6 视图 2 轮视觉验真通过、全量 `SwiftFormat` / `SwiftLint` / `ci_guard.sh` / `xcode_test_gate.sh` 零警告绿灯 |

- **每步必过硬门禁**：`SwiftFormat 0.64.8 --lint .`、`SwiftLint 0.65.1 --strict`、`bash scripts/ci_guard.sh`（0 违规、DAG 隔离、单文件 `≤ 500` 行、测试零 `Task.sleep`/`asyncAfter`）与 `bash scripts/xcode_test_gate.sh`（0 警告、实跑全量用例、`mlx-swift_Cmlx.bundle` & `default.metallib` 检出）。
