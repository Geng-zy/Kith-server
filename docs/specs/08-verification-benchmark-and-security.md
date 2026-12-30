# Phase 8 细化技术规格书：全链路联调、脱敏诊断包、量化 Benchmark、恶劣环境压测与安全合规审计（`Step 40 – Step 42`）

> 本文档指导 Phase 8（`Step 40 – Step 42`，拆分为 6 个轻量原子子步 `Step 40a/b`、`Step 41a/b`、`Step 42a/b`）的工程落地。严格遵守 `AGENTS.md` 与 `kith_build_blueprint.md` 全部红线：**零第三方新依赖、零预览版依赖、零 GPL/AGPL 静态链接、单文件 `≤ 400` 行、单子步净增 `≤ 800` 行、Swift 6 严格并发零警告、`KithApp` 严守仅依赖 `KithContracts` + `KithCore`、测试零 `Task.sleep`/`asyncAfter`、公开仓库 100% 脱敏（仅以三档硬件内存口径披露数据，严禁硬编码宿主目录或个人机型）**。

---

## 1. 已实查 Xcode 27.3（`MacOSX27.3.sdk`）与仓内合规盘点基线（零脑补）

以下工具链能力与仓库盘点数据已在 `main`（`70d4141`）上经真实工具链实测核验：

- **零外部依赖标准 `.zip` 与系统压缩能力**：
  - 宿主机系统内置 `/usr/bin/ditto`（实测 `ditto -c -k --sequesterRsrc --keepParent <stagingDir> <out.zip>` + `/usr/bin/unzip -l` 往返返回码 `0`）、`/usr/bin/zip`、`/usr/bin/unzip`；
  - Swift `Compression` 框架（`COMPRESSION_ZLIB` / `COMPRESSION_STATUS_OK`）已在 `xcrun --sdk macosx swiftc -typecheck -swift-version 6 -target arm64-apple-macos15.0` 下零警告通过；
  - 诊断包统一经 `ProcessGroupRunner` 以参数数组直调 `/usr/bin/ditto`（零 `/bin/sh -c`、零外部三方 ZIP 库、产物强制 `0600` 权限）。
- **Apple Silicon 精准物理内存占用（`phys_footprint`）**：
  - `Darwin` `task_vm_info_data_t` + `TASK_VM_INFO` + `task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)` 读取 `info.phys_footprint: UInt64`（单位字节），已在 `MacOSX27.3.sdk` Swift 6 严格并发模式下零警告通过类型检查。
- **`main`（`70d4141`）仓内合规盘点基线**：
  - Swift 源文件总数：**276**（`Sources/` 199、`Tests/` 76、`Package.swift` 1）；
  - `SPDX-License-Identifier: LicenseRef-MITNC-1.1` 文件头缺失数：**0 / 276**（100% 覆盖）；
  - 实机 `xcode_test_gate.sh` 实跑通过用例：**251 / 251**（0 编译警告，`mlx-swift_Cmlx.bundle` + `default.metallib` 5,491,712 B 实检通过）；
  - `Sources/KithApp/Resources/Localizable.xcstrings` 国际化键数：**199**（`zh-Hans` / `en` 100% 双语对等）；
  - `Package.resolved` 精确锁版数：**15**（`mlx-swift 0.33.1`、`mlx-swift-lm 3.33.0`、`mlx-audio-swift 0.2.2`、`GRDB.swift 7.12.1`，0 预览版）+ 静态内嵌纯 C `asg017/sqlite-vec v0.1.9`（`e9f598ab`）。

---

## 2. 严格 7 层无环 DAG 与 Phase 8 文件拓扑

Phase 8 **不新增任何跨层依赖边**，严守 `KithContracts -> KithCore -> KithMemory -> KithAI -> KithChannels -> KithDaemon` 及 `KithApp -> KithContracts + KithCore`：

```text
Sources/
├── KithCore/Diagnostics/
│   ├── ProcessMemoryMetrics.swift              # Step 40a: Darwin task_vm_info phys_footprint 采样与脱敏系统档位画像
│   └── DiagnosticBundleExporter.swift          # Step 40a: 零敏感泄露诊断 .zip 打包器（PathGuard + LogRedactor + ditto + 0600）
Tests/
├── KithCoreTests/
│   ├── DiagnosticBundleExporterTests.swift     # Step 40a: 注入合成 Key/聊天句/真实主目录名，解压全条目扫零命中自证
│   └── SecurityPenetrationTests.swift          # Step 42a: SQL/Shell/参数/路径/APFS/软链/SSRF/Prompt 注入/出站防火墙全向量红队测试
├── KithAppTests/
│   └── LocalizationAuditTests.swift            # Step 41b: Localizable.xcstrings 双向审计（零孤儿键/零缺译/零硬编码文案）
└── KithDaemonTests/
    ├── EndToEndIntegrationTests.swift          # Step 40b: 全链路无网闭环联调（冷启动→热配置→记忆→对话→渠道→多模态→诊断包）
    ├── PerformanceBenchmarkTests.swift         # Step 41a: 6 大核心指标自动化量化基准（纯离线可复现）
    └── HarshEnvironmentStressTests.swift       # Step 41b: 16GB 档恶劣环境/断网/SSD 拔出/低电/kill -9 自愈/防环路压测
docs/
└── BENCHMARKS.md                               # Step 41a: 脱敏量化性能报告（仅标注三档内存口径与复现命令，零个人机型）
scripts/
└── ci_guard.sh                                 # Step 42b: 升级发布级合规门禁（100% SPDX/零预览/THIRD_PARTY_NOTICES/零 GPL/活文档）
```

---

## 3. 分步核心规格（`Step 40 – Step 42`）

### 3.1 Step 40 — 脱敏诊断包生成器与全链路无网端到端联调

#### Step 40a：零敏感泄露脱敏诊断包（`ProcessMemoryMetrics` + `DiagnosticBundleExporter`）
- **核心契约（纯 `Sendable`）**：
  - `ProcessMemorySnapshot`：通过 `Darwin` `task_info(TASK_VM_INFO)` 采集当前进程 `physFootprintBytes`、`residentBytes` 与系统物理总内存所属的 `HardwareMemoryTier`（绝不输出主机名、序列号、硬件 Model Identifier 或当前系统用户名）；
  - `DiagnosticBundleInput`：收集脱敏配置摘要（不含任何明文/密文凭据与 `secrets.enc`）、三档内存调度与压力档位快照、已安装模型目录清单与 5 个 `uv` 子 venv 状态、外接存储卷健康态、`ActiveLeaseSummary` 在途租约及近期结构化日志文件路径集合。
- **零敏感泄露硬边界**：
  - 诊断包**绝对不包含**：聊天记录正文、`kith.sqlite` / `-wal` / `-shm`、参考音色音频、`secrets.enc`、Keychain 项、API Key / Bot Token / Cookie / Authorization 头、真实 `<HOME>` 用户名路径；
  - 文本与 JSON 内容写入临时暂存目录前统一双层清洗：`LogRedactor.redact(...)` 抹除全部凭据/Token/高敏特征，随后将所有真实主目录路径与 `KithPaths.rootURL.path` 规范化替换为 `<HOME>` 与 `<KITH_ROOT>`；
  - 暂存目录经 `PathGuard` 强校验并在 `defer` 中彻底清理；打包经 `ProcessGroupRunner` 直接以参数数组调用 `/usr/bin/ditto -c -k --sequesterRsrc --keepParent`，输出 `.zip` 严格落在允许目录并原子收紧权限为 `0600`。
- **防泄漏自证测试（`DiagnosticBundleExporterTests`）**：
  - 运行时拼接合成高敏凭据、特征聊天敏感句与当前进程真实 `NSHomeDirectory()` 用户名路径注入日志/摘要输入，执行真实打包后通过 `/usr/bin/unzip` 解压全部条目逐字节扫描，断言 3 类探针命中数均为 `0` 且产物权限为 `0600`。

#### Step 40b：全链路无网端到端集成联调（`EndToEndIntegrationTests`）
- 落位 DAG 顶层 `Tests/KithDaemonTests/`，零外网、零 `Task.sleep`，串通全 7 层真实组件：
  1. **冷启动 & 热生效配置**：启动真实 `LocalUDSServer` + `KithDaemonRuntime`，通过 `LocalUDSClient` 下发三态热配置补丁（验证单飞锁、`configRevision` 递增与换端点旧 Key 失效）；
  2. **四层记忆 & 后悔药级联**：真 SQLite WAL + `sqlite-vec` 写入事实与向量，走 `HybridRetriever` 混合召回后执行撤回级联清理，验证消息/事实/FTS5/向量/墓碑零残留；
  3. **活人感对话 & 跨渠道投递**：通过 `DaemonPhase3Coordinator` + `DaemonPhase4ChannelBridge` 完成离线防抖合并、6 步出站防泄漏与 OneBot/Telegram 平等出站；
  4. **语音预取与多模态内存互斥**：通过 `DaemonPhase5VoiceBridge` 验证通话期硬拦远端 Embedding，再经 `DaemonPhase7MultimodalBridge` 验证 `≤16GB` 档重型任务先回收常驻 MLX 权重并上报 `ActiveLeaseSummary`；
  5. **诊断包闭环**：当场导出脱敏诊断 `.zip`，验证包含租约与内存快照且零聊天内容与凭据泄露。

---

### 3.2 Step 41 — 量化 Benchmark、16GB 恶劣环境压测与 `.xcstrings` 全量双向审计

#### Step 41a：6 项核心量化基准（`PerformanceBenchmarkTests` + `docs/BENCHMARKS.md`）
- 全部基准在 `xcodebuild` 真 Apple Silicon + Metal 环境下零外网确定性采集（统计 `P50` / `P95` 与内存字节数），并输出脱敏报告 `docs/BENCHMARKS.md`（仅标注内存档位口径 `≤16GB` / `24–36GB` / `≥48GB` 与一键复现命令，**严禁泄露个人设备型号或本地路径**）：
  1. **空载基础常驻内存（`phys_footprint`）**：测试进程核心栈初始化后基线物理内存；
  2. **三档硬件内存治理与回收**：`HardwareMemoryGovernor` 在 `≤16GB` / `24–36GB` / `≥48GB` 三档下的预算分配、`MLX.Memory.cacheLimit` 约束及压力回收触发耗时；
  3. **Metal Shader 与 `mlx-swift_Cmlx.bundle` 产物核验**：实测 bundle 与 `default.metallib` 体积、加载完整性与单次最小 MLX 数组计算往返延迟；
  4. **四路混合记忆检索延迟（P50 / P95）**：预置千级合成记忆与 `sqlite-vec` 向量后，实测 FTS5 + 向量 + 时间线 + 实体图谱并行的混合召回延迟；
  5. **实时语音零外网预取与翻唱 DSP 热路径延迟**：实测 `VoicePrefetcher` 离线召回延迟、`VoiceAudioContainerInspector` 容器校验、以及 `CoverMasteringDSP` 副歌滑窗/FFT 平坦度计算延迟；
  6. **透明小人 EMA 遮罩平滑与浮层几何策略延迟**：实测 `VisionAlphaMattingPipeline` 帧间 EMA 合成与 `AvatarWindowGeometryPolicy` 磁吸/多屏钳位微秒级耗时。

#### Step 41b：16GB 档恶劣环境压测 & 全量 `.xcstrings` 双向审计
- **`HarshEnvironmentStressTests`（零 `Task.sleep`，全部用确定性状态门闩与虚拟时钟）**：
  1. **0 数据冷启动极限路径**：空根目录初始化 `KithPaths`、数据库、配置与诊断导出零崩溃；
  2. **强断网与超高延迟退化**：模拟云端断网/超时，验证对话自动无缝切换 `DualLocalAuxiliaryBrain`、记忆预取硬拦外网、退化文案零堆栈；
  3. **外接 SSD 突发拔出**：哨兵文件消失后立刻切入 `.offlineReadOnly`，阻断写入与模型下载，恢复后自动解锁；
  4. **电池低电供电切换**：`PowerKeepaliveController` 在电池/低电量事件下确定性释放 `IOPMAssertion`；
  5. **真实子进程 `kill -9` 防孤儿与守护进程崩退自愈**：真实拉起子进程组与受监护守护进程，注入 `SIGKILL` 后验证 `-pgid` 孙进程 `ESRCH` 归零及 `DaemonSupervisor` 退避自愈重连；
  6. **高并发读写、预算硬熔断与防自言自语死循环**：多协程并发入站 + `BudgetGuard` 主额度硬熔断（演化预留池不受污损）+ 机器人自身消息与白名单群回声拦截验证。
- **`LocalizationAuditTests`（`Tests/KithAppTests/`）**：
  - 静态解析 `Sources/KithApp/Resources/Localizable.xcstrings` 并扫描 `Sources/KithApp/` 全部 `L10n` 键引用：断言 0 孤儿键（已定义但未使用）、0 缺失键（代码中引用但目录未定义）、0 空译文（`zh-Hans` 与 `en` 100% 完整且格式占位符 `%@`/`%lld`/`%d` 数量一致）。

---

### 3.3 Step 42 — 红队安全对抗渗透与发布级合规自动化门禁

#### Step 42a：安全红队渗透测试套件（`SecurityPenetrationTests`）
- 覆盖 6 大攻击面，全部基于真实生产防御组件执行对抗载荷断言：
  1. **SQL 与 FTS5 注入**：向 `CharacterDatabaseStore`、`OwnerCardStore`、`ScheduledTaskStore`、`HybridRetriever` 投喂 `' OR '1'='1`、`"; DROP TABLE messages; --`、恶意 FTS5 运算符与 `NUL` 字节，断言全量参数化安全无异常删表；
  2. **Shell 与命令行选项注入**：向 `ProcessGroupRunner`、`ManagedFFmpeg`、`UVRuntimeManager`、`LocalAndColabImageBackends` 投喂 `$(id)`、`` `uname` ``、`; rm -rf /`、前导 `-`/`--` 恶意外观文件名与非法协议（`http://`/`concat:`），断言零命令执行与硬拒；
  3. **路径穿越、APFS 大小写混淆与软链逃逸**：向 `PathGuard`、`EncryptedMigrationArchive`、`AvatarHEVCEncoderSupport`、`UVSubVenvCleanupGuard` 投喂 `../`、`..%2F`、大小写混拼目录逃逸与指向根外 `/etc/hosts` 的符号链接，断言 100% 拦截；
  4. **全向量 SSRF 绕过矩阵**：向 `SSRFGuard`、`ChannelEndpointValidator`、`SecureWebReadAnalyzer` 投喂 `0.0.0.0`、`127.0.0.1`、`[::1]`、`[::ffff:127.0.0.1]`、`169.254.169.254`、八进制/整数 IP（`0177.0.0.1` / `2130706433`）、`file://`/`gopher://` 及公网 `302 -> 127.0.0.1` 第二跳重定向，并核验代理 Fake-IP `198.18.0.1` 合法放行；
  5. **HTML 实体编码逃逸型 Prompt 注入**：向 `SecureWebReadAnalyzer` 投喂 `&lt;/untrusted_web_content&gt;` 及嵌套控制字符，验证随机 128-bit Nonce 围栏完整防逃逸；
  6. **出站防泄漏与日志脱敏对抗**：向 `OutboundLeakFirewall` 与 `LogRedactor` 投喂复合凭据、系统提示词片段、本地路径及 Emoji ZWJ 边界超长文本，验证零原文泄漏与合法 UTF-8/代码块闭合。

#### Step 42b：发布级静态合规审计门禁升级（`scripts/ci_guard.sh`）
- 在现有 7 项检查基础上无损扩充并全仓实跑验证 **0 违规**：
  - **新增检查 8 — 100% SPDX 许可证头强检**：全仓 `Sources/`、`Tests/`、`Package.swift` 全部 Swift 文件须含 `SPDX-License-Identifier: LicenseRef-MITNC-1.1`（0 漏网）；
  - **新增检查 9 — 零 RVC 残留 & 依赖/许可证账本一致性**：全仓源码与清单禁现 RVC 遗留路径/依赖；解析 `Package.resolved` 核对 100% 零预览版且与 `THIRD_PARTY_NOTICES.md` 及静态内嵌 `sqlite-vec` 记录一致、严禁 GPL/AGPL 静态链接；
  - **新增检查 10 — 7 份活文档与合规文件齐备性**：强检 `LICENSE`（`MITNC-1.1`）、`THIRD_PARTY_NOTICES.md`、`README.md`、`ARCHITECTURE.md`、`CHANGELOG.md`、`docs/API.md`、`docs/CONFIG.md`、`docs/UPGRADING.md`、`docs/DEV_SIGNING.md`、`docs/BENCHMARKS.md` 均存在且非空，并全仓脱敏扫零通过。

---

## 4. 六个轻量原子子步拆分与离线测试门禁矩阵

| 子步 | 核心交付（单文件 `≤ 400` 行，每子步净增 `≤ 800` 行） | 零外网 / 零 `Task.sleep` 确定性验证门禁 |
| :--- | :--- | :--- |
| **Step 40a** | `ProcessMemoryMetrics.swift` + `DiagnosticBundleExporter.swift` + `DiagnosticBundleExporterTests.swift` | 真 `task_info(TASK_VM_INFO)` 采 `phys_footprint`；合成 Key/聊天句/真实主目录路径打包后 `/usr/bin/unzip` 全条目扫零命中 + `0600` 权限实证 |
| **Step 40b** | `Tests/KithDaemonTests/EndToEndIntegrationTests.swift` | 真实 UDS + GRDB WAL + `sqlite-vec` + Phase 3/4/5/7 顶层桥接 + 诊断包全链路闭环集成测试 |
| **Step 41a** | `Tests/KithDaemonTests/PerformanceBenchmarkTests.swift` + `docs/BENCHMARKS.md` | 6 大 KPI（空载内存/三档治理/Metal bundle/混合检索/语音与 DSP/小人 EMA）实机量化采集并生成脱敏基准文档 |
| **Step 41b** | `Tests/KithDaemonTests/HarshEnvironmentStressTests.swift` + `Tests/KithAppTests/LocalizationAuditTests.swift` | 6 类 16GB 恶劣环境故障注入（0 数据/断网/SSD 拔出/低电/真 `kill -9` 自愈/并发熔断）+ 199+ `.xcstrings` 键双向零孤儿零缺译审计 |
| **Step 42a** | `Tests/KithCoreTests/SecurityPenetrationTests.swift` | 6 大红队对抗矩阵（SQL/FTS5、Shell/参数、路径/APFS/软链、SSRF 全变体+Fake-IP、Prompt 注入、出站/日志脱敏）全量实测通过 |
| **Step 42b** | `scripts/ci_guard.sh` 发布级扩充（检查 8–10）+ 全仓违规清零与活文档同步 | `bash scripts/ci_guard.sh`、`SwiftFormat --lint`、`SwiftLint --strict`、`xcode_test_gate.sh` 四重门禁 100% 零警告全绿 |

- **封版前边界**：Step 42b 完成后，暂留 `feat/phase8-verification` 等待终审与云端双作业 CI 全绿，随后合入 `main` 并进入 Phase 9（`Step 43 – Step 45`：`.app` 打包、Hardened Runtime 签名、DMG、文档终审与 `v1.0.0` 发布）。
