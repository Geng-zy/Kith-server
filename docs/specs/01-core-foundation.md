# Phase 1 细化技术规格书：运行时核心底座与纯本机守护进程（`Step 5 – Step 10`）

> 本文档直接指导 Phase 1（`Step 5 – Step 10`）的 Swift 6 原生编码实现。所有类型须满足 Swift 6 严格并发零警告、单文件 `≤ 400–500` 行、零历史债务与公开仓库 100% 脱敏红线。

---

## 1. SPM 物理分包 DAG 与内部解耦边界（`Step 5`）

采用单仓多模块 SwiftPM 布局（`swift-tools-version: 6.3`，`.macOS(.v15)` 以上按目标能力向上兼容），严格维持有向无环图（DAG），**严禁任何反向或循环依赖**：

```mermaid
flowchart TD
    KithContracts["KithContracts (纯值语义 Sendable 契约与协议)"]
    KithCore["KithCore (KithPaths / 密钥 / 日志 / 安全边界 / 内存调度 / 子进程)"]
    KithMemory["KithMemory (GRDB v7 / FTS5 / 向量检索 / 人格演化 / 定时随访)"]
    KithAI["KithAI (LLM 路由 / BudgetGuard / mlx-swift-lm / mlx-audio-swift)"]
    KithChannels["KithChannels (统一 IM 底座 / OneBot v11-Milky / Telegram)"]
    KithDaemon["KithDaemon (无头核心进程 / 纯本机 UDS 服务端 / 对话编排)"]
    KithApp["KithApp (SwiftUI 菜单栏宿主 & 桌面端 / UDS 客户端 / 透明小人)"]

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

- **绝对边界约束**：
  - `KithApp` **不直接链接** `KithMemory` / `KithAI` / `KithChannels` / `KithDaemon` 的业务实现，前后端 100% 经由纯本机 UDS 协议通信，确保 SwiftUI 视图层零业务逻辑与独立故障域；
  - v1.0 不构建第三方外部插件框架，所有内部可扩展点收敛为 `KithContracts` 中 3 个极简 Swift `protocol`：`ChannelAdapter`、`LLMProvider`、`AvatarRenderer`；
  - 测试目标按纯逻辑与含 MLX 分层：`KithContractsTests`、`KithCoreTests`、`KithMemoryTests`、`KithChannelsTests`、`KithAITests`（含 MLX，强制走 `xcodebuild` 门禁）、`KithDaemonTests`。

---

## 2. 2026 精确正式版依赖基线（`Package.swift` 锁版）

严禁引入任何 `alpha` / `beta` / `rc` / `nightly`。根 `Package.swift` 显式精确锁定 `mlx-swift` 以消除 `mlx-swift-lm` 与 `mlx-audio-swift` 的传递漂移：

| 依赖包 | 精确锁定版本 | 引入目标 | 关键集成备注 |
| :--- | :--- | :--- | :--- |
| `ml-explore/mlx-swift` | `exact: "0.33.1"` | `KithAI` | MLX 全家桶唯一对齐锚点（`mlx-swift-lm 3.33.0` 与 `mlx-audio-swift v0.2.2` 均兼容 `0.33.1`） |
| `ml-explore/mlx-swift-lm` | `exact: "3.33.0"` | `KithAI` | 端侧辅助脑；测试强制校验 `mlx-swift_Cmlx.bundle` |
| `Neywa-Labs/mlx-audio-swift` | `exact: "0.2.2"` | `KithAI` | 端侧本地 `Qwen3-ASR` / `Qwen3-TTS` |
| `groue/GRDB.swift` | `exact: "7.12.1"` | `KithMemory` | 内置 `SQLITE_ENABLE_FTS5` / `SQLITE_ENABLE_SNAPSHOT` |
| `sqliteai/sqlite-vector` | `exact: "1.2.0"` | `KithMemory` | 官方 XCFramework 通过 `sqlite3_load_extension` 加载；独立 Daemon 须从同级 Frameworks 定位或由 C 源码静态编入；**余弦检索强制显式指定 `FLOAT32` 或 `INT8`，严禁省略 `qtype` 或用 `UINT8`** |
| `asg017/sqlite-vec`（备选） | `exact: "0.1.9"` | `KithMemory`（可选回退） | 纯 C 静态合并目标 + `sqlite3_auto_extension`；若 Hardened Runtime 拦截动态 SQLite 扩展加载则直接切换 |

> 按需 Python 层不进入 `Package.swift`，由 `KithCore` 托管 `uv 0.14.0` 与 `FFmpeg 9.1 "Gauss"`；现代任务（`mflux 0.25.0`、`audio-separator 0.49.2`、`google-colab-cli 0.8.1`）统一走 `Python 3.14.11` 独立子 venv，上游锁旧版 `torch 2.2/2.4` 的零样本翻唱引擎（`SoulX-Singer` / `YingMusic-SVC`）由 `uv` 自动拉取 `Python 3.12.16` 独立子 venv，全部共享 `UV_CACHE_DIR`。

---

## 3. `KithContracts` 核心 `Sendable` 契约草图（`Step 6`）

所有跨模块 DTO 均为 `public struct` / `public enum`，遵循 `Sendable, Codable, Equatable`（零 `@unchecked Sendable`）：

```swift
/// 全渠道平等统一标识："<platform>:<kind>:<id>"，如 "telegram:dm:123456"
public struct ChannelEntityID: Sendable, Hashable, Codable {
    public let platform: String
    public let kind: ConversationKind // .direct | .group
    public let rawID: String
}

/// 渠道能力矩阵（各适配器声明自身真实能力，核心层零单一平台硬编码特判）
public struct ChannelCaps: Sendable, Equatable, Codable {
    public let supportsQuote: Bool
    public let supportsRecall: Bool
    public let supportsEdit: Bool
    public let supportsTypingIndicator: Bool
    public let supportsVoiceMessage: Bool
    public let supportsImage: Bool
    public let supportsVideo: Bool
    public let supportsFile: Bool
    public let supportsMergedForward: Bool
    public let supportsPoke: Bool
    public let supportsMention: Bool
    public let maxTextUTF16Length: Int
}

/// 出站投递四态回执：uncertain 绝不自动重试，防止幽灵重发
public enum DeliveryOutcome: Sendable, Equatable, Codable {
    case sent(remoteMessageID: String)
    case failed(retryable: Bool, reasonCode: String)
    case uncertain(reasonCode: String)
    case cancelled
}

/// 显式三态密钥更新：区分未修改 / 更新值 / 显式清空（JSON null）
public enum SecretPatchValue: Sendable, Equatable, Codable {
    case unchanged
    case set(String)
    case clear
}

/// 三档硬件自适应统一内存调度档位（严禁按 16GB 写死全局上限）
public enum HardwareMemoryTier: String, Sendable, Equatable, Codable {
    case compact16GB        // <= 16 GiB：端侧按需装卸、激进回收、mflux 显存低预算
    case balanced24To36GB   // 24–36 GiB：核心语音常驻、辅助脑/多模态互斥驻留
    case abundant48GBPlus   // >= 48 GiB：语音 + 辅助脑常驻、多模态高预算并行
}

public struct ModelAssetEntry: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let family: String        // "mlx-lm" | "mlx-audio" | "mflux" | "svc" | "matanyone2"
    public let relativePath: String
    public let expectedBytes: Int64
    public let sha256: String?
    public let requiresLicenseConsent: Bool
    public let licenseSummary: String?
}
```

- **3 个极简内部 `protocol`**（置于 `KithContracts`）：
  1. `ChannelAdapter: Sendable`：`id`、`caps`、`start(eventHandler:)`、`stop()`、`send(_:)`、`recall(messageID:in:)`、`sendTyping(in:)`；
  2. `LLMProvider: Sendable`：`id`、`capabilities`、`streamCompletion(_:) -> AsyncThrowingStream<LLMChunk, Error>`；
  3. `AvatarRenderer: Sendable`：`loadSlot(_:videoURL:)`、`transition(to:)`、`setInteractiveMode(_:)`。

---

## 4. `KithPaths` 单根目录、外接 SSD 与环境变量劫持（`Step 7`）

### 4.1 统一目录布局（默认根 `<HOME>/Library/Application Support/Kith`）

业务代码**严禁**自行拼接 `~/.kith` 或硬编码主目录，统一经 `KithPaths` 值对象获取：

```text
<KITH_ROOT>/
├── config/
│   ├── settings.json           # 非敏感主配置（损坏备份 .broken-<ts>，绝不静默覆盖）
│   └── secrets.enc             # 开源分发/搬家模式 AES-256-GCM 加密凭据
├── data/
│   ├── characters/<char_id>/   # 按 character_id 物理隔离的 GRDB SQLite、快照与媒体
│   └── shared/owner_card.json  # 可选共享主人基础名片
├── models/                     # 可整体重定向至外接 SSD 卷
│   ├── .kith-volume-sentinel   # 外接卷身份哨兵文件（UUID + 创建时间戳）
│   ├── mlx/
│   └── multimodal/
├── runtime/
│   ├── kithd.sock              # 唯一本机 UDS 套接字（POSIX 0600）
│   ├── kithd.pid               # 单例锁与进程号
│   ├── bin/ffmpeg              # 托管唯一 Apple Silicon 静态 ffmpeg（SHA-256 原子安装）
│   ├── uv/                     # 托管 uv 二进制、UV_PYTHON_INSTALL_DIR、共享 UV_CACHE_DIR
│   └── venvs/                  # 按任务隔离子 venv：venv-mflux / venv-sep / venv-svc / venv-matanyone2 / venv-colab
├── cache/                      # 可安全清理白名单缓存（视频抽帧哈希缓存、临时媒体）
├── logs/                       # 脱敏轮转日志（严禁落盘凭据与私密原文）
└── backups/                    # 7 天滚动快照与 pre-restore-* 自动留底
```

### 4.2 外接 SSD 断连保护
- 将 `models/` 或整个 `<KITH_ROOT>` 指向 `/Volumes/<ExternalDrive>/...` 时，先校验目标卷已挂载且 `.kith-volume-sentinel` UUID 匹配；
- 一旦检测到外接卷离线或哨兵缺失，立即切换为 **`.externalVolumeOffline` 只读降级状态**并推送桌面提醒，**严禁将缺失目录误判为“未下载”而触发重复下载或覆盖写入**。

### 4.3 外部子进程环境变量全量劫持表

每次拉起 `uv` / Python / `ffmpeg` 子进程均通过 `SubprocessLauncher` 清空非必要继承变量并强制注入：

| 环境变量 | 劫持目标值 | 目的 |
| :--- | :--- | :--- |
| `HOME` | `<KITH_ROOT>/runtime/sandbox-home` | 防止第三方库污染宿主 `<HOME>` |
| `TMPDIR` | `<KITH_ROOT>/cache/tmp` | 临时中间文件可控且统一清理 |
| `XDG_CONFIG_HOME` | `<KITH_ROOT>/runtime/sandbox-home/.config` | 收敛配置读写 |
| `XDG_CACHE_HOME` | `<KITH_ROOT>/cache/xdg` | 收敛缓存读写 |
| `HF_HOME` | `<MODELS_ROOT>/hf-cache` | 统一 Hugging Face 权重存储 |
| `UV_CACHE_DIR` | `<KITH_ROOT>/runtime/uv/cache` | 多子 venv 共享下载缓存 |
| `UV_PYTHON_INSTALL_DIR` | `<KITH_ROOT>/runtime/uv/python` | 受管 Python `3.14.11` / `3.12.16` 独立存放 |
| `UV_PYTHON_PREFERENCE` | `only-managed` | 禁止误拾取宿主混乱 Python |
| `PYTHONNOUSERSITE` | `1` | 禁止加载宿主 `~/.local/lib` |

- **托管 `ffmpeg` 安全规约**：下载后校验 SHA-256 与自检（`-version`）通过再 `rename` 原子落位；所有音视频调用强制追加 `-protocol_whitelist file,pipe`（禁止 `http`/`concat` 远程协议注入）。

---

## 5. 双轨加密密钥、脱敏日志与全链路安全边界（`Step 8`）

1. **双轨密钥存储（`SecretStore`）**：
   - 常规开发/已签名桌面环境优先走 macOS **Keychain**（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）；
   - 无公证开源分发及搬家包走 **AES-256-GCM**（`CryptoKit.AES.GCM` + 独立 96-bit Nonce + PBKDF2/HKDF 派生主密钥）写入 `secrets.enc`（文件权限 `0600`）；
   - **关键防坑不变式**：切换服务 `provider` 或 `baseURL` 而未提供新 Key 时，**强制清除旧 Key**，严禁把旧供应商 Key 发往新端点；JSON 保存支持 `SecretPatchValue.clear`（显式 `null`）清密。
2. **脱敏结构化日志（`KithLogger`）**：
   - 基于 `OSLog` + JSONL 轮转落盘；写盘前强制走有序正则管线——**先掩码 `Authorization: Bearer <token>` 与常见云商 Key 前缀，再掩码通用 `key=value`、Cookie、手机号/身份证/银行卡号**，确保日志与诊断包零敏感泄露。
3. **四重输入与边界硬防线**：
   - **防 SQL 注入**：GRDB 全量参数化绑定，CI 静态禁止拼接 SQL 字符串；
   - **防 Shell 注入**：`Process` 一律传入 `executableURL` + `arguments: [String]`，严禁调用 `/bin/sh -c`；用户输入参数使用 `--flag=value` 或 `--` 隔断防选项注入；
   - **防路径穿越（含 APFS 大小写防线）**：先对路径执行 `resolvingSymlinksInPath().standardizedFileURL`，并在 macOS APFS 大小写不敏感卷上统一按规范化大小写比对父链 `dev:ino`（配合 `O_NOFOLLOW`），校验严格归属允许根目录；
   - **防 SSRF**：仅允许 `http`/`https`；连接前强制解析 DNS 并校验全部返回 IP——硬拦截 `127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`、`100.64.0.0/10`（CGNAT）、`::1`、`fc00::/7`、`fe80::/10` 及 IPv4-mapped/translated/NAT64/6to4/Teredo IPv6 变种，**显式放行代理常见 Fake-IP 网段 `198.18.0.0/15`**；跨源重定向剥离 `Authorization`/`Cookie` 头并强制流式读取字节上限。

---

## 6. 三档内存调度、菜单栏宿主与纯本机 UDS 守护进程（`Step 9 – Step 10`）

1. **三档硬件自适应内存调度器（`HardwareMemoryGovernor`）**：
   - 启动时通过 `ProcessInfo.processInfo.physicalMemory` 判定 `HardwareMemoryTier`，并监听 `DispatchSource.makeMemoryPressureSource`（`.warning` / `.critical`）动态触发闲置端侧模型卸载；
   - 为 `mlx-swift-lm`、`mlx-audio-swift` 与 `mflux` 子进程分别计算动态显存上限（严禁任何位置写死 `4GB` 或 `16GB` 常量）。
2. **24h 供电感知保活（`PowerKeepaliveController`）**：
   - 使用 `IOPMAssertionCreateWithName` 在活跃通话、重型多模态任务或接入外接电源开启 24h IM 守护时按需持有防系统休眠断言；切电池且电量低于阈值时自动降级释放断言并推送温和提示。
3. **菜单栏常驻宿主 + 独立 `KithCoreDaemon`（无 XPC / 无 `SMAppService.daemon`）**：
   - 开机自启仅通过 `SMAppService.mainApp` 注册主应用，关闭主窗后 `NSApp.setActivationPolicy(.accessory)` 驻留菜单栏，打开主窗切回 `.regular`；
   - `KithApp` 启动并看护同包内独立无头可执行文件 `KithCoreDaemon`（意外退出按指数退避自动拉起，连续 3 次 10 秒内闪退进入安全诊断态）；
   - **100% 纯本机 UDS 通信协议**：监听 `<KITH_ROOT>/runtime/kithd.sock`（`0600`），采用 4 字节大端长度前缀 + UTF-8 JSON 帧（`Request` / `Response` / `ServerEvent`），启动前校验 `kithd.pid` 存活后清理残留旧 socket 文件；v1.0 **零 TCP/HTTP 监听端口**；
   - **子进程组防孤儿回收（`ProcessGroupRunner`）**：拉起所有 `uv` / `ffmpeg` 子进程时设置 `setpgid(0, 0)`，任务取消、超时或守护进程 `SIGTERM`/`SIGINT` 退出时统一执行 `kill(-pgid, SIGTERM)` → 宽限期后 `kill(-pgid, SIGKILL)`，杜绝 GB 级孤儿进程与显存泄漏。

---

## 7. 工程化规范与 CI 门禁（贯穿 Phase 1 – Phase 9）

- **代码格式与体量门禁**：仓库提供 `.swiftformat` 与 `.swiftlint.yml`，强制单文件 `≤ 500` 行（推荐 `≤ 400` 行）、Swift 6 严格并发零警告；
- **静态反造假与脱敏扫描脚本（`scripts/ci_guard.sh`）**：
  1. 扫描本机绝对主目录路径与敏感词（硬编码用户目录前缀、个人隐私、硬编码密钥、`Anthropic`/`Claude`/`MCP`），命中即阻断；
  2. 静态审计新增 Swift 源码中的裸 `try?`、无注释 `@unchecked Sendable`、测试中 `Task.sleep`/`asyncAfter` 盲等；
- **强制 `xcodebuild` 门禁脚本（`scripts/xcode_test_gate.sh`）**：
  - 所有含或间接依赖 MLX / Metal 的 Target 必须走 `xcodebuild test -scheme <Scheme> -destination 'platform=macOS,arch=arm64'`；
  - 自动解析测试日志强制断言：① 实际执行测试数 `> 0` 且 `0` 失败；② 构建产物目录存在 `mlx-swift_Cmlx.bundle`（严禁裸跑 `swift test` 假绿灯）。
