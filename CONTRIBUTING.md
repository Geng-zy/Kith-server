# Contributing to Kith-server

感谢你关注并参与 `Kith-server` 的开源建设！在提交 Issue 或 Pull Request 之前，请仔细阅读以下开发门槛、代码规范与提交流程。

---

## 1. 开发环境门槛

- **硬件平台**：Apple Silicon Mac（ARM64，具备统一内存与 Metal GPU 支持）
- **操作系统**：macOS Apple Silicon 正式版
- **核心工具链**：完整版 **Xcode** 与 **Swift 6.3 / 6.4** 正式版工具链（须完整安装 Xcode 以提供 `xcodebuild` 与 Metal Shader 编译能力；仅安装 Command Line Tools 无法通过含 MLX 的完整测试门禁）
- **依赖原则**：严禁引入 `alpha`、`beta`、`rc`、`nightly` 等预览版依赖；MLX 全家桶须精确对齐至 `mlx-swift 0.33.1`。

---

## 2. 代码与架构规范

1. **格式与静态检查**：请保持代码符合仓库约定的 `SwiftFormat` 与 `SwiftLint` 规范，并在 Swift 6 严格并发检查下达到**零警告**。
2. **文件体量控制**：单个源码文件严格控制在 **≤ 400–500 行**；逻辑复杂时应按单一职责拆分为清晰的小模块。
3. **模块边界**：严格遵循 7 层 SwiftPM DAG（`KithContracts` → `KithCore` → `KithMemory` → `KithAI` → `KithChannels` → `KithDaemon` → `KithApp`），严禁出现循环依赖。
4. **前后端职责分离与视图层零业务逻辑**：SwiftUI View 仅负责声明式 UI 渲染与交互事件派发，所有状态机、异步调度、持久化与网络逻辑必须下沉至 ViewModel / Domain 层；桌面端与 `KithCoreDaemon` 通过纯本机 UDS 通信。
5. **零 Anthropic 成分红线**：请勿向本仓库提交任何涉及 Anthropic、Claude、Rattle 或 MCP（Model Context Protocol）的源码、适配器或依赖。
6. **严禁反模式**：禁止使用无理由 `try?` 吞错、无充分安全论证的 `@unchecked Sendable`、以 `asyncAfter`/`Task.sleep` 掩盖并发竞态、`sqlite-vector` 余弦检索省略 `qtype` 或误用 `UINT8`、写死 16GB 内存上限，以及任何形式的后台静默录屏。

---

## 3. 强制测试与 `xcodebuild` 门禁

- **纯逻辑模块**：须附带高信噪比单元测试，禁止空测试或无意义假断言。
- **含 MLX / Metal 依赖的 Target**：**强制使用 `xcodebuild`** 运行构建与测试（严禁仅依赖裸跑 `swift test` 的假绿灯结果），且必须同时满足：
  1. 实际执行的测试用例数量 `> 0`；
  2. 构建产物中已正确包含 `mlx-swift_Cmlx.bundle`。
- 所有提交在发起 PR 前须确保本地构建与测试全绿、零警告。

---

## 4. 多语言国际化贡献指引

- 本项目自 v1.0 起全面采用 Xcode **`String Catalogs (.xcstrings)`** 管理本地化文案。
- 新增或修改用户可见界面文字时：
  - 严禁在 SwiftUI 或业务逻辑中散落未本地化的硬编码展示文案；
  - 请在对应 `.xcstrings` 目录中补充准确的基准语言条目，并为存在语境歧义的短词填写清晰注释（Comment），方便多语言译者准确翻译。

---

## 5. 文档同步与公开脱敏要求

- **同 Commit 文档同步**：凡修改对外接口、UDS 协议、配置项、数据 Schema、依赖清单或工程约束的提交，必须在**同一个 Commit** 中同步更新对应文档（包括但不限于 `kith_build_blueprint.md`、`AGENTS.md`、`THIRD_PARTY_NOTICES.md`、`SECURITY.md`）。
- **提交前脱敏自检**：本仓库为公开仓库，提交前请务必检查 `git diff` 与 `git status`，确保绝不包含：
  - 本机绝对主目录路径（文档示例请统一使用 `<HOME>/...`）；
  - 任何个人隐私、密钥、Token、`secrets.enc` 或 `.env` 文件；
  - 模型权重、音视频媒体或本地构建产物。

---

## 6. 开源协议说明

- 本项目原创代码遵循仓库根目录 [`LICENSE`](./LICENSE) 所载的 **`MIT + No Capture License (MITNC-1.1)`**（`LicenseRef-MITNC-1.1`）。
- 向本仓库提交 Pull Request 或代码贡献，即表示你确认对该贡献拥有合法授权，并同意按 `MITNC-1.1` 协议将其纳入本项目发布；若引入新的第三方开源组件，须同步遵守 [`THIRD_PARTY_NOTICES.md`](./THIRD_PARTY_NOTICES.md) 的合规登记与禁止 GPL 静态链接规则。
