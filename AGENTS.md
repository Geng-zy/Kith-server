# AGENTS.md — Kith-server 工程最高守则与进度锚点

> 本文件为 `Kith-server` 公开仓库的工程协作最高守则。所有代码实现、架构变更、测试验收与文档维护均须严格遵守。

---

## 1. 当前进度锚点

- **当前阶段**：`Phase 0–8（Step 0 – Step 42）已全部完成并合入 main；准备起草 Phase 9（Step 43 – Step 44）Hardened Runtime 打包、Homebrew Tap Cask 自动化与 v1.0.0 发布规格书`
- **进度同步要求**：每完成一个正式施工步骤，须在同一 Commit 更新本锚点与相关文档。

---

## 2. 绝对红线（不可妥协）

1. **公开仓库绝对脱敏**
   - 任何代码、注释、文档、测试夹具与 Commit 信息中，严禁出现本机绝对主目录路径、个人隐私信息、真实凭据/密钥或个人硬件设备型号信息。
   - 文档或示例需要展示路径时，一律使用 `<HOME>/...` 等脱敏占位符，严禁硬编码真实用户目录路径。
2. **零 Anthropic 成分**
   - 源码、依赖、协议与架构中严禁出现 Rattle、Claude、Anthropic Messages 协议或 MCP（Model Context Protocol）。
   - v1.0 不构建第三方外部插件加载框架；内部扩展采用极简 Swift `protocol` 边界，前后端直连采用 100% 纯本机 Unix Domain Socket（UDS）。
3. **全维度零历史债务**
   - 历史旧项目仅用于核对功能清单与防坑经验，**严禁参考其 UI 样式、严禁照搬旧实现**。
   - 每一项保留功能均须重新联网查阅最新正式版官方文档与业界最佳实践，追求当前最优架构与实现。
4. **严禁任何预览版依赖**
   - SwiftPM、Python 与所有第三方工具依赖均严禁引入 `alpha`、`beta`、`rc`、`nightly` 或不稳定开发分支，必须锁定稳定正式版本。
5. **`mlx-swift` 全家桶精确锁版对齐**
   - `mlx-swift`（`0.33.1`）、`mlx-swift-lm`（`3.33.0`）、`mlx-audio-swift`（`v0.2.2`）及关联依赖必须精确锁版并确保传递版本严格对齐，杜绝版本漂移与符号冲突。
6. **含 MLX 的 Target 强制走 `xcodebuild` 门禁**
   - 任何直接或间接依赖 MLX / Metal Shader 的 Target，构建与测试**必须**走 `xcodebuild`，并强制校验：
     - 实际执行测试用例数 `> 0`；
     - 构建产物中包含并正确加载 `mlx-swift_Cmlx.bundle`。
   - **严禁裸跑 `swift test`** 制造缺少 Metal 核执行的“假绿灯”。
7. **签名与守护进程架构边界**
   - 关闭 App Sandbox，开启 Hardened Runtime。
   - 彻底**去 XPC**、**去 `SMAppService.daemon`**，采用无公证兼容的统一无头守护进程架构（菜单栏宿主 `SMAppService.mainApp` + 独立本机 UDS `KithCoreDaemon`）。
   - v1.0 守护进程 **100% 仅监听纯本机 UDS**，零网络端口暴露面。
8. **单根目录 `KithPaths` 与外部进程环境变量劫持**
   - 所有数据、配置、缓存、日志与运行态目录统一收敛至 `KithPaths` 单根目录抽象，严禁在业务代码中散落路径拼接。
   - 启动任何外部子进程（如按需 Python `uv`、`ffmpeg`）时，必须通过环境变量劫持（如 `HOME`、`XDG_CONFIG_HOME`、`XDG_CACHE_HOME`、`HF_HOME`、`UV_CACHE_DIR`、`UV_PYTHON_INSTALL_DIR` 等）约束其文件读写边界，防止污染宿主默认目录。
9. **全链路安全输入与边界防御**
   - **防 SQL 注入**：全部数据库查询必须使用参数化绑定，严禁字符串拼接 SQL。
   - **防 Shell 注入**：启动外部命令一律通过可执行路径 + 参数数组传参，严禁拼接 shell 命令字符串。
   - **防路径穿越**：所有外部/用户传入路径须标准化解析并校验严格归属 `KithPaths` 允许根目录。
   - **防 SSRF**：网页与远端资源抓取强制校验协议白名单与解析后的目标 IP，拦截环回、私网、链路本地、云元数据及 IPv6 变种网段（放行代理 Fake-IP `198.18.0.0/15`）。

---

## 3. 12 维度开源工程质量标准

1. **SPM 物理分包无循环依赖与清晰协议边界**：按领域与职责拆分 7 层 SwiftPM 模块（`KithContracts` → `KithCore` → `KithMemory` → `KithAI` → `KithChannels` → `KithDaemon` → `KithApp`），依赖图严格保持有向无环（DAG）；内部扩展通过极简 Swift `protocol`（`ChannelAdapter` / `LLMProvider` / `AvatarRenderer`）解耦。
2. **前后端职责分离与 SwiftUI 视图层零业务逻辑**：无头守护进程（`KithDaemon`）与原生桌面端（`KithApp`）经本机 UDS 清晰解耦；SwiftUI View 仅负责渲染与事件派发，所有状态机、网络、持久化与调度逻辑下沉至 ViewModel / Domain 层。
3. **单文件行数控制**：单个源码文件严格控制在 `≤ 400–500` 行；超限必须按职责拆解，禁止堆砌上帝文件。
4. **Swift 6 严格并发零警告**：全面启用 Swift 6 严格并发检查，编译与测试零警告，显式界定 Actor 隔离域与值语义。
5. **配置强校验、安全存储与最小权限隔离**：所有外部配置、渠道入参与环境变量均须强类型 Schema 校验；凭据统一走双轨加密存储（Keychain / AES-256-GCM `secrets.enc`）；工具执行严格受 L0–L3 最小权限体系管控，L3 系统高敏动作彻底对 LLM 不可见。
6. **子进程故障隔离与确定性生命周期回收**：按需 Python `uv` 重型多模态子进程（生图/翻唱/抠图）与 `ffmpeg` 必须在独立进程组（`setpgid`）内受超时与并发限流管控，单任务崩溃或外部 IM 断连绝不得拖垮主守护进程；取消或退出时通过 `-pgid` 彻底回收防孤儿进程，异步流与句柄显式优雅释放。
7. **显式错误处理与脱敏结构化日志**：全链路使用领域化错误类型与结构化分级日志；凭据、Token、Cookie 与高敏正则原文严禁落盘，诊断包强制零敏感泄露。
8. **国际化地基先行**：全部用户可见文案统一经由 `String Catalogs (.xcstrings)` 管理，禁止硬编码散落字符串。
9. **持久化可迁移与幂等**：数据库结构变更必须编写可验证的顺序 Migration，支持 `WAL`/`SAVEPOINT` 与损坏自愈留证，保障断电恢复与升级一致性。
10. **真实测试金字塔**：核心逻辑配高信噪比单元测试，关键链路配真实集成测试，含 MLX 目标严格过 `xcodebuild` 门禁。
11. **代码与文档同 Commit 同步（7 份活文档清单）**：仓库维护 7 份工程活文档——`README.md`、`ARCHITECTURE.md`、`docs/API.md`、`docs/CONFIG.md`、`CHANGELOG.md`、`docs/UPGRADING.md`、`docs/DEV_SIGNING.md`；今后凡涉及模块边界、对外接口、契约、数据 Schema、配置项、签名权限或目录约定变更，必须在同一 Commit 同步更新对应文档、`CHANGELOG.md` 与本文件进度锚点。
12. **开源许可证合规与资产清洁度**：严禁 GPL / AGPL 静态链接；新增或变更任何第三方依赖与外部模型须同步更新 `THIRD_PARTY_NOTICES.md`；禁止将模型权重、大体积音视频、本地构建产物、临时文件与密钥提交至 Git。

---

## 4. 每步强制五步闭环

每个开发步骤必须严格按以下五步完成，缺一不可：

1. **① 联网查最新正式版资料**：核实目标库、框架、Apple API 与上游项目的最新正式版本及推荐做法，杜绝凭过时记忆编码或引入预览版。
2. **② 有歧义先停手反问（Ask-First）**：遇到产品规则、边界条件、架构权衡或外部依赖许可存在不确定性时，立即停手并向维护者明确提问，严禁擅自臆测。
3. **③ Swift 6 零警告实现**：在清晰模块边界内编写干净、可测试、单文件 ≤ 400–500 行、零历史债务的 Swift 6 代码。
4. **④ 反造假 / 真集成测试 / `xcodebuild` 门禁**：运行真实构建与测试验证（含 MLX 目标强制走 `xcodebuild`，核验实跑用例数 > 0 且存在 `mlx-swift_Cmlx.bundle`），严禁假断言、空测或跳过失败。
5. **⑤ 复盘 / 文档同步 / 脱敏自检并提交**：逐项复盘质量红线、同 Commit 更新文档与进度锚点、执行脱敏正则扫描确认零敏感信息后再提交推送。

---

## 5. 反 AI 通病禁令

- **严禁 `try?` 吞错**：不得使用无理由 `try?` 或空 `catch` 掩盖错误路径；确需忽略可预期非致命错误时必须显式记录上下文或注释说明语义。
- **严禁无理由 `@unchecked Sendable`**：不得为消除并发编译报错而随意添加 `@unchecked Sendable` 或 `nonisolated(unsafe)`；必须优先通过值类型、Actor 或显式同步锁根治数据竞争。
- **三振回退原则（Three-Strike Rollback）**：同一缺陷连续修复 3 次仍未根本解决时，立即停止“补丁叠补丁”，回退至干净基线并重新审视根因与设计方案。
- **严禁 `asyncAfter` 掩盖竞态**：严禁使用 `DispatchQueue.main.asyncAfter` 或 `Task.sleep` 盲等来规避并发时序缺陷或测试不稳定；须使用确定性状态信号、AsyncStream 或显式同步原语。
- **严禁叠二次软件 AEC**：在系统原生音频引擎（如 Voice Processing）已开启硬件/系统级回声消除时，严禁额外叠加第二层软件 AEC，避免音频失真与延迟飙升。
- **严禁 `sqlite-vector` 余弦检索误用 `UINT8`**：`sqlite-vector` 省略 `qtype` 时对非负向量会默认选中 `UINT8`，导致余弦召回崩坏；余弦相似度检索必须显式指定 `type=FLOAT32,distance=COSINE` 或 `qtype=INT8`。
- **严禁按 16GB 写死全局内存上限**：所有模型驻留与缓存预算（含 `mflux` 显存上限）必须遵循三档硬件自适应内存调度（`≤16GB` / `24–36GB` / `≥48GB`），严禁硬编码单一内存上限。
- **严禁后台静默录屏**：屏幕采集仅允许由用户显式手动触发（热键框选优先并经输入框预览确认），严禁任何静默轮询截图或后台录屏行为。

---

## 6. 标准 3 行交付汇报格式与门禁 B 铁律

每完成一个原子步骤，必须按以下精炼 3 行格式如实汇报结果（严禁漏报或掩盖未执行项）：

1. **Commit & 改动文件**：仓库/Commit Hash、本次核心改动清单、`git status` 与反造假 / 文档一致性 / 脱敏扫描结论
2. **编译与测试结果**：`xcodebuild` 编译工具链与命令、实跑用例总数、零警告、`mlx-swift_Cmlx.bundle` / `default.metallib` 核验结果，以及本机未跑项的诚实说明
3. **门禁 B 复盘摘要与卡点**：门禁 B 自查发现与修正项、是否已同 Commit 同步活文档（如 `AGENTS.md` / `docs/specs/`）、当前阻塞项或待拍板问题（无则写“无”）
