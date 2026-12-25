# 原仓全量盘点与分批追踪表（Phase 0 / Step 2）

> 本文件记录旧项目（`kith-mac`）的全量文件盘点与分批审计进度。所有路径均为旧仓内**相对路径**，严格遵守公开仓库脱敏规范。
> 盘点原则：仅用于核对功能清单，**严禁参考旧版 UI 样式、严禁照搬旧实现**；所有保留功能均须重新联网查阅最新正式版资料追求业界最优解。

---

## 1. 盘点口径与排除项说明

- **纳入盘点总计**：`885` 个源码 / 配置 / 文档 / 测试文件，合计 `175,247` 行，共划分为 **`127` 个批次**。
- **分批规则**：按功能模块聚合，每批约 5–10 个相关文件，单批代码量控制在约 1,500–2,000 行以内；凡单文件超过 2,000 行者单独成批（共 4 个超限单文件：`CHANGELOG.md`、`docs/ACCEPTANCE-LOG.md`、`docs/ui-baseline/api-fixtures.json`、`test/e2e.test.js`）。
- **已排除目录与文件（共 118 个文件 + `.git/`）**：
  - **版本控制目录**：`.git/`
  - **构建产物（1 个文件）**：`client/client.js`（由 `scripts/build-client.mjs` 通过 esbuild 打包 `client/src/` 生成，10,016 行）
  - **依赖锁文件（1 个文件）**：`package-lock.json`
  - **模型权重与打包运行时（7 个文件）**：`models/` 全部文件（`model_int8.onnx`、`vocab.txt`、`onnxruntime/ort-wasm-simd-threaded.wasm`、`onnxruntime/ort.wasm.bundle.min.mjs` 及对应 `LICENSE`/`ThirdPartyNotices.txt`）
  - **二进制图片与静态媒体（109 个文件）**：`assets/`（2 个 `.jpg`、2 个 `.svg`）、`docs/screenshots/`（22 个 `.png`）、`docs/ui-baseline/`（83 个 `.png` 截图）

---

## 2. 批次汇总表

| 批次号 | 模块主题 | 文件数 | 总行数 | 审计状态 |
| :--- | :--- | ---: | ---: | :--- |
| B001 | 根配置与工程治理（1/2） | 10 | 1,025 | 已定案 |
| B002 | 根配置与工程治理（2/2） | 4 | 389 | 已定案 |
| B003 | 历史变更日志（超 2,000 行单文件：CHANGELOG.md） | 1 | 3,460 | 已定案 |
| B004 | 旧仓核心设计/架构文档（1/2） | 8 | 1,626 | 已定案 |
| B005 | 旧仓核心设计/架构文档（2/2） | 2 | 1,506 | 已定案 |
| B006 | 旧仓验收日志（超 2,000 行单文件：docs/ACCEPTANCE-LOG.md） | 1 | 6,083 | 已定案 |
| B007 | 领域 TypeScript 契约与主入口/人格模板（1/2） | 9 | 750 | 已定案 |
| B008 | 领域 TypeScript 契约与主入口/人格模板（2/2） | 4 | 1,110 | 已定案 |
| B009 | 核心层：配置系统与归一化 | 8 | 1,933 | 已定案 |
| B010 | 核心层：备份、归档与原子恢复（1/2） | 7 | 1,495 | 已定案 |
| B011 | 核心层：备份、归档与原子恢复（2/2） | 4 | 556 | 已定案 |
| B012 | 核心层：权限、群策略、时钟与日历 | 9 | 1,409 | 已定案 |
| B013 | 核心层：LLM/网络/媒体与运行环境工具（1/4） | 10 | 1,187 | 已定案 |
| B014 | 核心层：LLM/网络/媒体与运行环境工具（2/4） | 9 | 1,675 | 已定案 |
| B015 | 核心层：LLM/网络/媒体与运行环境工具（3/4） | 9 | 1,379 | 已定案 |
| B016 | 核心层：LLM/网络/媒体与运行环境工具（4/4） | 4 | 822 | 已定案 |
| B017 | 安全与防泄漏核心（security） | 8 | 1,654 | 已定案 |
| B018 | 宿主适配与生命周期（host）（1/2） | 9 | 1,895 | 已定案 |
| B019 | 宿主适配与生命周期（host）（2/2） | 10 | 1,186 | 已定案 |
| B020 | 用户扩展引擎（extensions） | 4 | 1,111 | 已定案 |
| B021 | 对话中枢：Hub 组合与运行时控制（1/2） | 5 | 1,116 | 讨论中 |
| B022 | 对话中枢：Hub 组合与运行时控制（2/2） | 2 | 1,103 | 讨论中 |
| B023 | 对话中枢：入站门禁、命令与注意力 | 8 | 1,499 | 讨论中 |
| B024 | 对话中枢：去人机味与回复风格/流水 | 10 | 1,302 | 讨论中 |
| B025 | 对话中枢：出站投递与文件/媒体发送 | 9 | 721 | 讨论中 |
| B026 | 对话中枢：会话挂载、恢复与子任务调度（1/2） | 10 | 1,071 | 讨论中 |
| B027 | 对话中枢：会话挂载、恢复与子任务调度（2/2） | 6 | 806 | 讨论中 |
| B028 | 对话中枢：群聊上下文、引用与视觉记忆辅助（1/3） | 10 | 789 | 讨论中 |
| B029 | 对话中枢：群聊上下文、引用与视觉记忆辅助（2/3） | 10 | 804 | 讨论中 |
| B030 | 对话中枢：群聊上下文、引用与视觉记忆辅助（3/3） | 9 | 1,100 | 讨论中 |
| B031 | IM 通道：通用桥接与共享原语（1/2） | 7 | 1,085 | 未读 |
| B032 | IM 通道：通用桥接与共享原语（2/2） | 4 | 1,056 | 未读 |
| B033 | IM 通道：多平台适配器（Telegram/飞书/钉钉/企微/微信/QQBot）（1/2） | 4 | 1,626 | 未读 |
| B034 | IM 通道：多平台适配器（Telegram/飞书/钉钉/企微/微信/QQBot）（2/2） | 3 | 1,338 | 未读 |
| B035 | IM 通道：QQ 核心传输、收发与空间解析（1/3） | 9 | 1,408 | 未读 |
| B036 | IM 通道：QQ 核心传输、收发与空间解析（2/3） | 5 | 1,380 | 未读 |
| B037 | IM 通道：QQ 核心传输、收发与空间解析（3/3） | 3 | 648 | 未读 |
| B038 | IM 通道：QQ 功能特性子模块（1/4） | 10 | 1,034 | 未读 |
| B039 | IM 通道：QQ 功能特性子模块（2/4） | 10 | 908 | 未读 |
| B040 | IM 通道：QQ 功能特性子模块（3/4） | 10 | 1,171 | 未读 |
| B041 | IM 通道：QQ 功能特性子模块（4/4） | 6 | 1,245 | 未读 |
| B042 | 心智核心：主引擎、存储与版本快照（1/3） | 9 | 925 | 未读 |
| B043 | 心智核心：主引擎、存储与版本快照（2/3） | 9 | 1,602 | 未读 |
| B044 | 心智核心：主引擎、存储与版本快照（3/3） | 6 | 1,388 | 未读 |
| B045 | 心智核心：记忆编码、检索、遗忘与隐私（1/3） | 10 | 1,080 | 未读 |
| B046 | 心智核心：记忆编码、检索、遗忘与隐私（2/3） | 10 | 1,356 | 未读 |
| B047 | 心智核心：记忆编码、检索、遗忘与隐私（3/3） | 7 | 856 | 未读 |
| B048 | 心智核心：身体、情绪、动机与内在状态（1/2） | 5 | 1,263 | 未读 |
| B049 | 心智核心：身体、情绪、动机与内在状态（2/2） | 4 | 1,014 | 未读 |
| B050 | 心智核心：人格演化、关系图谱与自我认知（1/2） | 6 | 841 | 未读 |
| B051 | 心智核心：人格演化、关系图谱与自我认知（2/2） | 4 | 1,558 | 未读 |
| B052 | 心智适配层：上下文、工具、提醒与端侧向量（1/4） | 10 | 1,216 | 未读 |
| B053 | 心智适配层：上下文、工具、提醒与端侧向量（2/4） | 10 | 1,558 | 未读 |
| B054 | 心智适配层：上下文、工具、提醒与端侧向量（3/4） | 10 | 1,782 | 未读 |
| B055 | 心智适配层：上下文、工具、提醒与端侧向量（4/4） | 9 | 976 | 未读 |
| B056 | 语音引擎：ASR 与多轨 TTS（voice）（1/2） | 6 | 1,022 | 未读 |
| B057 | 语音引擎：ASR 与多轨 TTS（voice）（2/2） | 5 | 665 | 未读 |
| B058 | 翻唱管线：点歌/人声分离/RVC 换声与 Python 音色处理（song）（1/3） | 9 | 1,667 | 未读 |
| B059 | 翻唱管线：点歌/人声分离/RVC 换声与 Python 音色处理（song）（2/3） | 9 | 1,313 | 未读 |
| B060 | 翻唱管线：点歌/人声分离/RVC 换声与 Python 音色处理（song）（3/3） | 4 | 334 | 未读 |
| B061 | 内置模块：Bilibili 互动与相册（modules/bili） | 5 | 1,742 | 未读 |
| B062 | 内置模块：视频生成与三级渐进视频理解 | 6 | 1,420 | 未读 |
| B063 | 内置模块：生图/翻唱/语音/表情/输入恢复入口 | 9 | 1,299 | 未读 |
| B064 | 特性层：云端生图与 Codex OAuth | 9 | 1,240 | 未读 |
| B065 | 特性层：本地 MLX 生图、画作与形象管理 | 4 | 1,505 | 未读 |
| B066 | 特性层：表情包、知识库、联网工具与通知（1/2） | 5 | 704 | 未读 |
| B067 | 特性层：表情包、知识库、联网工具与通知（2/2） | 3 | 1,413 | 未读 |
| B068 | 特性层：面板与心智/运行环境/备份 HTTP 路由（1/2） | 8 | 1,472 | 未读 |
| B069 | 特性层：面板与心智/运行环境/备份 HTTP 路由（2/2） | 5 | 981 | 未读 |
| B070 | 旧版前端契约：类型定义与基础库（仅审功能与 API 契约）（1/3） | 9 | 1,340 | 未读 |
| B071 | 旧版前端契约：类型定义与基础库（仅审功能与 API 契约）（2/3） | 9 | 1,592 | 未读 |
| B072 | 旧版前端契约：类型定义与基础库（仅审功能与 API 契约）（3/3） | 4 | 1,426 | 未读 |
| B073 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（1/6） | 6 | 1,481 | 未读 |
| B074 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（2/6） | 4 | 1,719 | 未读 |
| B075 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（3/6） | 5 | 1,816 | 未读 |
| B076 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（4/6） | 6 | 1,835 | 未读 |
| B077 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（5/6） | 5 | 1,922 | 未读 |
| B078 | 旧版前端页面：功能面盘点（严禁参考 UI 样式）（6/6） | 4 | 1,284 | 未读 |
| B079 | 旧版前端组件：功能面盘点（严禁参考 UI 样式）（1/2） | 6 | 1,464 | 未读 |
| B080 | 旧版前端组件：功能面盘点（严禁参考 UI 样式）（2/2） | 4 | 1,025 | 未读 |
| B081 | 旧版前端样式表（依红线严禁参考，仅记录留档） | 6 | 1,481 | 已定案 |
| B082 | 工程构建、回放与验收脚本（scripts）（1/2） | 6 | 285 | 已定案 |
| B083 | 工程构建、回放与验收脚本（scripts）（2/2） | 5 | 1,459 | 已定案 |
| B084 | 旧版 UI 基线夹具（api-fixtures.json）（超 2,000 行单文件：docs/ui-baseline/api-fixtures.json） | 1 | 12,422 | 已定案 |
| B085 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（1/7） | 10 | 275 | 已定案 |
| B086 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（2/7） | 10 | 152 | 已定案 |
| B087 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（3/7） | 10 | 1,675 | 已定案 |
| B088 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（4/7） | 10 | 629 | 已定案 |
| B089 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（5/7） | 10 | 223 | 已定案 |
| B090 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（6/7） | 9 | 1,650 | 已定案 |
| B091 | 旧版 UI 基线元信息与历史分批审计清单（docs/repo-audit）（7/7） | 4 | 343 | 已定案 |
| B092 | 端到端集成测试（test/e2e.test.js）（超 2,000 行单文件：test/e2e.test.js） | 1 | 2,398 | 已定案 |
| B093 | 测试辅助工具与升级/路由夹具（helpers & fixtures）（1/2） | 8 | 258 | 已定案 |
| B094 | 测试辅助工具与升级/路由夹具（helpers & fixtures）（2/2） | 4 | 506 | 已定案 |
| B095 | 单元测试集（test/unit）（1/4） | 5 | 1,606 | 已定案 |
| B096 | 单元测试集（test/unit）（2/4） | 5 | 1,551 | 已定案 |
| B097 | 单元测试集（test/unit）（3/4） | 4 | 1,738 | 已定案 |
| B098 | 单元测试集（test/unit）（4/4） | 4 | 1,030 | 已定案 |
| B099 | 功能测试：核心、配置、备份与安全（1/4） | 10 | 1,598 | 已定案 |
| B100 | 功能测试：核心、配置、备份与安全（2/4） | 10 | 973 | 已定案 |
| B101 | 功能测试：核心、配置、备份与安全（3/4） | 9 | 1,913 | 已定案 |
| B102 | 功能测试：核心、配置、备份与安全（4/4） | 5 | 596 | 已定案 |
| B103 | 功能测试：对话中枢、群聊与回复节奏（1/4） | 10 | 1,439 | 已定案 |
| B104 | 功能测试：对话中枢、群聊与回复节奏（2/4） | 10 | 1,336 | 已定案 |
| B105 | 功能测试：对话中枢、群聊与回复节奏（3/4） | 9 | 1,442 | 已定案 |
| B106 | 功能测试：对话中枢、群聊与回复节奏（4/4） | 4 | 640 | 已定案 |
| B107 | 功能测试：多渠道 IM、QQ 与 QQ 空间（1/4） | 7 | 1,606 | 已定案 |
| B108 | 功能测试：多渠道 IM、QQ 与 QQ 空间（2/4） | 10 | 1,467 | 已定案 |
| B109 | 功能测试：多渠道 IM、QQ 与 QQ 空间（3/4） | 10 | 1,415 | 已定案 |
| B110 | 功能测试：多渠道 IM、QQ 与 QQ 空间（4/4） | 5 | 855 | 已定案 |
| B111 | 功能测试：心智、四层记忆与人格关系（1/6） | 4 | 1,514 | 已定案 |
| B112 | 功能测试：心智、四层记忆与人格关系（2/6） | 6 | 1,864 | 已定案 |
| B113 | 功能测试：心智、四层记忆与人格关系（3/6） | 9 | 1,910 | 已定案 |
| B114 | 功能测试：心智、四层记忆与人格关系（4/6） | 10 | 1,904 | 已定案 |
| B115 | 功能测试：心智、四层记忆与人格关系（5/6） | 7 | 1,618 | 已定案 |
| B116 | 功能测试：心智、四层记忆与人格关系（6/6） | 4 | 271 | 已定案 |
| B117 | 功能测试：语音、翻唱、生图、视频与 B 站（1/4） | 8 | 1,897 | 已定案 |
| B118 | 功能测试：语音、翻唱、生图、视频与 B 站（2/4） | 10 | 1,426 | 已定案 |
| B119 | 功能测试：语音、翻唱、生图、视频与 B 站（3/4） | 9 | 1,535 | 已定案 |
| B120 | 功能测试：语音、翻唱、生图、视频与 B 站（4/4） | 4 | 498 | 已定案 |
| B121 | 功能测试：面板、客户端与阶段回归测试（1/7） | 10 | 1,085 | 已定案 |
| B122 | 功能测试：面板、客户端与阶段回归测试（2/7） | 10 | 1,577 | 已定案 |
| B123 | 功能测试：面板、客户端与阶段回归测试（3/7） | 10 | 1,234 | 已定案 |
| B124 | 功能测试：面板、客户端与阶段回归测试（4/7） | 10 | 1,732 | 已定案 |
| B125 | 功能测试：面板、客户端与阶段回归测试（5/7） | 10 | 1,943 | 已定案 |
| B126 | 功能测试：面板、客户端与阶段回归测试（6/7） | 10 | 1,262 | 已定案 |
| B127 | 功能测试：面板、客户端与阶段回归测试（7/7） | 5 | 459 | 已定案 |

---

## 3. 全部文件清单

| 批次 | 文件路径 | 行数 | 模块/职责 | 状态 | 结论摘要 |
| :--- | :--- | ---: | :--- | :--- | :--- |
| B001 | `.dependency-cruiser.cjs` | 170 | 旧仓模块依赖边界检查规则 | 已定案 | 全仓DAG零循环与跨层禁令（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `.github/workflows/pr-check.yml` | 134 | GitHub Actions CI 工作流（pr-check.yml） | 已定案 | 双平台CI清单构建打包门禁（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `.github/workflows/release.yml` | 111 | GitHub Actions CI 工作流（release.yml） | 已定案 | Tag发版校验与SHA256发布（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `.gitignore` | 11 | 旧仓 Git 忽略规则 | 已定案 | 忽略依赖日志缓存与打包产物（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `.oxlintrc.json` | 17 | 旧仓 Oxlint 静态检查配置 | 已定案 | ES2024零警告Lint配置（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `AGENTS.md` | 48 | Kith（kith-mac） — Agent 工作指南 | 已定案 | 旧仓Agent路由与硬约束（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `LICENSE` | 21 | 旧仓开源许可证声明 | 已定案 | MIT开源许可证声明（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `README.md` | 255 | Kith for macOS | 已定案 | 8平台心智多模态中文总览（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `README_EN.md` | 194 | Kith for macOS | 已定案 | 8平台心智多模态英文总览（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B001 | `THIRD-PARTY-NOTICES.md` | 64 | 第三方组件署名与许可（THIRD-PARTY NOTICES） | 已定案 | 第三方素材模型与组件许可声明（保留DAG/CI/脱敏理念；废弃JS栈与NC素材） |
| B002 | `cordis.patch.yml` | 239 | Kith —— DSH bundle patch（插件自带的挂载声明） | 已定案 | DSH五套预设挂载声明（废弃DSH/Cordis/Node配置） |
| B002 | `package.json` | 101 | 旧仓 Node 包清单与脚本定义 | 已定案 | 零运行依赖配置与发布白名单（废弃DSH/Cordis/Node配置） |
| B002 | `tsconfig.client.json` | 17 | TypeScript 编译配置（tsconfig.client.json） | 已定案 | 前端严格TS无隐式any配置（废弃DSH/Cordis/Node配置） |
| B002 | `tsconfig.json` | 32 | TypeScript 编译配置（tsconfig.json） | 已定案 | 全仓严格TS类型检查配置（废弃DSH/Cordis/Node配置） |
| B003 | `CHANGELOG.md` | 3460 | 更新记录 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B004 | `docs/DESIGN.md` | 34 | 设计要点与实现取舍 | 已定案 | 人设记忆群聊与媒体设计取舍（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/EXTERNAL-ACCEPTANCE.md` | 72 | 外部验收清单 | 已定案 | 8类真机账号硬件外部验收清单（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/FEATURES-AND-IMPLEMENTATION.md` | 88 | Kith for macOS 功能与实现 | 已定案 | 工作台与全功能源码映射索引（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/HOST-COMPAT.md` | 72 | 宿主兼容判定（DSH 0.2.2-rc.3） | 已定案 | DSH宿主符号兼容逐项核验（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/MODULE-TUTORIAL.md` | 120 | 为 Kith for macOS 编写模块 | 已定案 | 旧模块开发发布与子代理红线（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/OVERLAP-AUDIT.md` | 44 | 与 DSH 的能力重叠审计 | 已定案 | 与DSH宿主能力重叠去留审计（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/REFACTOR-PLAN.md` | 165 | Kith 重构总纲（目标架构 · 审计口径 · 批次计划） | 已定案 | 分层架构深模块与分批重构总纲（吸收验收/防坑规则；废弃DSH文档） |
| B004 | `docs/REPO-INVENTORY.md` | 1031 | 全仓清单与审计结论 | 已定案 | 1003文件全仓审计事实清单（吸收验收/防坑规则；废弃DSH文档） |
| B005 | `docs/SESSION-HANDOFF.md` | 1309 | Kith macOS 新会话交接 | 已定案 | 旧仓交接部署发版排障与坑点（精简入v1.0/v1.1；吸收静音WAV防坑） |
| B005 | `docs/USER-MANUAL.md` | 197 | Kith for macOS 使用手册 | 已定案 | 功能配置心智规则与排障手册（精简入v1.0/v1.1；吸收静音WAV防坑） |
| B006 | `docs/ACCEPTANCE-LOG.md` | 6083 | 验收记录（每批四类证据） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B007 | `personas/dafeiyu.md` | 87 | 示例角色设定模板（dafeiyu.md） | 已定案 | 默认角色人格卡与真人打字范例（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `src/integration/README.md` | 22 | 宿主工具接缝（integration） | 已定案 | DSH宿主工具探测接缝说明（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `src/integration/host-tools.js` | 88 | 宿主全局工具的发现与探测。 | 已定案 | 宿主全局工具名多级探测与兜底（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `src/panel/route-kit.js` | 35 | 面板路由的共享小工具。 | 已定案 | 面板路由统一回执与心智注入壳（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `src/persona/personas.js` | 174 | 人格卡：Markdown 文件（可带 --- 头），放在 ~/.dsh/plugins-data/kith/personas/。 | 已定案 | 人格卡加载校验与动态规则拼装（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `src/tools/tools.js` | 2 | 兼容出口：工具定义已下沉至 core/tools.js。 | 已定案 | 工具定义历史兼容转发出口（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `types/dsh-host.d.ts` | 94 | 领域 TypeScript 类型契约（dsh-host.d.ts） | 已定案 | DSH宿主UI与服务类型声明（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `types/kith-channels.d.ts` | 73 | Channels domain TypeScript contracts (Phase 1-C2) | 已定案 | 多渠道统一接口与能力协商契约（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B007 | `types/kith-chat.d.ts` | 175 | Chat domain shared types (expanded in Phase 1-C2 Task 3) | 已定案 | 对话枢纽配置与入站调度契约（留ChannelCaps/0ms清洗；弃DSH宿主） |
| B008 | `types/kith-core.d.ts` | 333 | Core & Security & Persona & Integration domain TypeScript contracts  | 已定案 | 核心配置模型与运行环境契约（留契约边界/TOFU/盘点；弃进程内扩展） |
| B008 | `types/kith-extensions.d.ts` | 189 | 用户扩展引擎（src/extensions/）共享 TypeScript 契约（M5-C1） | 已定案 | 权限化扩展与TOFU信任契约（留契约边界/TOFU/盘点；弃进程内扩展） |
| B008 | `types/kith-features.d.ts` | 388 | Kith 内置能力（Built-in Features）公共类型声明。 | 已定案 | 内置能力总线与事件心智契约（留契约边界/TOFU/盘点；弃进程内扩展） |
| B008 | `types/kith-mind.d.ts` | 200 | Mind & Mind-Adapter domain TypeScript contracts (Phase 1-C2) | 已定案 | 心智记忆线索与视觉记忆契约（留契约边界/TOFU/盘点；弃进程内扩展） |
| B009 | `src/core/config-defaults.js` | 365 | 插件配置的默认值表（纯数据，不读写文件）。 | 已定案 | 全量功能配置默认值定义表（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/config-normalize-chat.js` | 260 | 配置归一化子模块（群聊策略、对话/心智迁移、云备份、内置模块与桥接）。 | 已定案 | 群聊对话心智备份与扩展归一化（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/config-normalize-media.js` | 365 | 配置归一化子模块（语音/TTS/ASR、表情、日记、空间互动、本地模型、生图与翻唱）。 | 已定案 | 音视频表情日记生图翻唱归一化（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/config-normalize.js` | 294 | 配置归一化：把「手改过的 / 旧版本留下的 / 面板刚提交的」原始对象整理成当前形状。 | 已定案 | 核心平台安全成本配置主归一化（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/config.js` | 303 | 插件配置的对外门面：读数、存数、对外公开、面板合并。 | 已定案 | 配置读写密钥脱敏与端点防泄露（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/local-image-schema.js` | 101 | 本地生图配置的共享枚举白名单与纯输入校验（置于 core 层，供 config-normalize-media、config 与 fea | 已定案 | 本地生图枚举与路径安全校验（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/store.js` | 140 | 数据目录、JSON 读写（UTF-8 无 BOM、先写临时文件再改名）。 | 已定案 | 原子写盘严格读档与权限收紧（留清旧Key/原子写搬家；弃旧别名补丁） |
| B009 | `src/core/workspace-move.js` | 105 | 工作区搬家：DSH 把会话路径写在日志头、工作区表和缓存里，没有改路径的接口，运行中也不能动这些文件。 | 已定案 | 工作区事务化搬家校验与回滚（留清旧Key/原子写搬家；弃旧别名补丁） |
| B010 | `src/core/backup-fs.js` | 161 | 备份的路径安全层：所有落盘动作都经过这里。 | 已定案 | 备份路径防穿越与事务回滚原语（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-pack.js` | 262 | 备份归档生成与校验：安全遍历数据目录/DSH 会话、写入 ZIP + 清单，并做只读完整性检验。 | 已定案 | 流式打包校验与原子发布归档（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-policy.js` | 250 | 备份策略、文件名校验、本地保留与恢复状态查询（纯路径/清单策略，不执行打包与落盘替换）。 | 已定案 | 备份过滤策略与留底清理规则（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-publish.js` | 101 | 恢复的发布事务：把暂存好的 .restore 换上去，换失败就回滚，进程中途死掉也能在下次启动时收拾。 | 已定案 | 恢复暂存日志化发布与断电恢复（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-push.js` | 309 | 云备份推送：把 backups/ 里最新的备份 zip 推到 Gitee 私有仓库，按保留份数清旧的。 | 已定案 | Gitee私有仓分卷云备份（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-restore.js` | 364 | 恢复暂存与重启前原子替换：解包校验至 .restore/、启动期替换数据与会话、回滚留底及延期会话迁移。 | 已定案 | 两阶段暂存与重启前原子恢复（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B010 | `src/core/backup-shared.js` | 48 | 云备份里「多个后端都要用」的东西：测试钩子、令牌打码、保留计划、文件名规则。 | 已定案 | 云备份共享脱敏校验与淘汰计划（留轻备份/验包/留底防重放；弃Gitee分卷） |
| B011 | `src/core/backup-webdav.js` | 189 | 云备份的 WebDAV 后端：设置校验、建文件夹、列目录、下载、上传。 | 已定案 | WebDAV云备份同步与恢复（WebDAV归v1.1；弃手写ZIP32轮子） |
| B011 | `src/core/backup-zip.js` | 215 | 备份用的 ZIP 编解码（写头 / 读目录 / 边解压边校验）。 | 已定案 | 流式安全ZIP编解码与防爆仓（WebDAV归v1.1；弃手写ZIP32轮子） |
| B011 | `src/core/backup.js` | 30 | 一键备份公开门面：聚合并再导出策略与保留（backup-policy）、打包与校验（backup-pack）、暂存与恢复（backup- | 已定案 | 本地备份与恢复公开门面汇总（WebDAV归v1.1；弃手写ZIP32轮子） |
| B011 | `src/core/zip.js` | 122 | 极简 zip 读取：只支持「不压缩」和「deflate」两种（几乎所有 zip 都是这两种），够导入模型用。 | 已定案 | 双安全级别内存ZIP读取器（WebDAV归v1.1；弃手写ZIP32轮子） |
| B012 | `src/core/access.js` | 149 | 谁能跟她说话、她在每个会话里有多大权限。纯函数。 | 已定案 | 多平台白名单与分级工具权限（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/chat-model.js` | 73 | 按聊天选模型：管理员在面板 / 配置里指定「哪个私聊、哪个群、所有私聊、所有群」各用哪个模型。纯函数。 | 已定案 | 按会话分级指定模型与思考深度（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/chinese-calendar.js` | 360 | 中国传统节日、常见公历节日与 24 节气（零运行时依赖：Jean Meeus 太阳视黄经定气算法 + Node 24 内置 Intl 农 | 已定案 | 零依赖农历传统节日与24节气（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/clock.js` | 304 | 时间：取系统时间，按她自己的时区换算成当地的日期、时刻、星期。 | 已定案 | 角色独立时区时钟与口语时段解析（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/group-policy.js` | 156 | 群聊回复策略：什么时候必回、什么时候插话、什么时候闭嘴。纯函数，便于测试。 | 已定案 | 群聊必回插话闭嘴与防刷屏策略（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/ids.js` | 142 | 聊天和人的 id：全程带平台，不同平台的号不会撞。和心智核心（src/mind/place.js）是同一个约定。 | 已定案 | 跨平台会话与人物ID统一规范（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/member-filter.js` | 65 | 群消息成员触发限制：纯配置判断，不联网、不创建计时器。 | 已定案 | 群特定成员忽略与仅观察过滤（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/offpeak.js` | 107 | DeepSeek 峰谷定价：判断「现在是不是峰时」，给后台模型调用让路（默认关，管理员手动开）。 | 已定案 | DeepSeek峰谷错峰调度判定（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B012 | `src/core/qzone-audience.js` | 53 | QQ 空间的说说可见范围：权限位和空间自身一致，发说说时按它算 ugc_right / target_uins。 | 已定案 | QQ空间说说可见范围防误公开（留时区日切/群阀/DeepSeek错峰；空间归v1.1） |
| B013 | `src/core/bridge.js` | 251 | 联动：让 DSH 里别的插件、别的会话，还有电脑上别的程序也能用她。 | 已定案 | 开放HTTP/事件流与跨进程联动（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/changelog.js` | 9 | CHANGELOG.md 里某个版本那一段（「## 0.3.0」到下一个「## 」）。只读展示，不参与更新。 | 已定案 | 按版本号截取变更日志片段（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/delivery-text.js` | 20 | 投递结果 → 给管理员看的一句话。纯函数，不碰状态。 | 已定案 | 投递回执状态转中文摘要（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/github-mirror.js` | 181 | GitHub 镜像加速与直连回退：供插件自更新与社区模块索引/压缩包下载共用。 | 已定案 | GitHub镜像回退与SSRF护栏（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/image-info.js` | 60 | 图片的小工具：类型、尺寸、GIF 帧数、表情包尺寸够不够。纯函数，和平台无关。 | 已定案 | 图尺寸MIME与表情合规校验（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/img.js` | 137 | 图片小工具：找 ffmpeg、把图缩小（生图的结果要回传给模型时用，太大的图不能直接塞进上下文）。 | 已定案 | 缩图预览回传与多引擎兜底（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/input-rejection.js` | 56 | 网关/模型内容拒收与敏感词拦截识别：供聊天恢复、输入撤回与记忆编码复用。 | 已定案 | 模型敏感内容与纯图拒收识别（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/keywords.js` | 49 | 从一句话里挑出能拿来找记忆的词（关键词线索）。 | 已定案 | 中文分词与二字词记忆线索提取（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/llm.js` | 286 | 直接问一次宿主模型（不进会话）：给表情起备注、心情判断、记忆提炼等后台小任务用。 | 已定案 | 独立识图/思考强度探测与重试（留镜像/识图代理/日志；Bridge归v1.1） |
| B013 | `src/core/logger.js` | 138 | 日志：按天写文件 + 内存里留最近几百条给面板看。所有文本先脱敏。 | 已定案 | 按天轮转/体积淘汰与脱敏日志（留镜像/识图代理/日志；Bridge归v1.1） |
| B014 | `src/core/media.js` | 34 | 面向模块的媒体读取：返回字节，不暴露全局数据目录或素材文件路径。 | 已定案 | 面向插件的字节级媒体只读代理（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/models-list.js` | 71 | 「获取可用模型」：给面板里的生图 / 语音识别 / 向量 / 精排服务用，按 baseUrl + apiKey | 已定案 | 外部服务模型探测与用途分类（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/net.js` | 301 | 下载图片 / 语音：限大小、限协议、挡掉内网地址（防 SSRF）。也支持 base64:// 和本地文件。 | 已定案 | SSRF拦截与流式限容媒体下载（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/persona-limits.js` | 8 | 人格卡的字数上限。 | 已定案 | 人格卡字数上限防提示词膨胀（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/python.js` | 240 | 插件里所有用 Python 的功能（心智核心的本地小模型、本地生图、翻唱、语音组件……）共用同一份 Python 和同一个 uv， | 已定案 | 共享uv底座与国内源测速切换（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/qr-svg.js` | 353 | 零依赖 ISO/IEC 18004 Byte 模式二维码 SVG 编码器（Version 1–10，纠错等级 L）。 | 已定案 | 零依赖二维码矩阵与SVG编码（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/qr.js` | 320 | 统一二维码扫码会话基础设施：创建、状态轮询（并发去重）、超时过期、自动清理与防泄漏。 | 已定案 | 多平台扫码会话池与凭据隔离（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/redact.js` | 48 | 出站文本和日志脱敏：token、密码、Cookie 一律不能原样出现。 | 已定案 | 凭据正则与动态秘钥双层脱敏（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B014 | `src/core/runtime-manifest.js` | 300 | 运行时单一真相源（Single Source of Truth）： | 已定案 | 运行环境包对齐与缓存白名单（留SSRF/脱敏/uv/扫码池；弃Python-MLX） |
| B015 | `src/core/runtime-migrate.js` | 297 | 共享 Python 与 uv 运行时底座零软链彻底搬迁与受管 venv 原地自愈： | 已定案 | 运行时底座无软链迁移与自愈（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/sticker-path.js` | 17 | 表情包文件的安全路径解析：只接受「纯文件名 + 图片扩展名」，否则返回空串。 | 已定案 | 表情文件名防穿越路径校验（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/tags.js` | 69 | 平台消息里的格式标签：QQ 小黄脸、表情包、戳一戳。收发核心只处理标签语义， | 已定案 | 语音/表情标签解析与TTS清洗（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/tasks.js` | 153 | `core` 模块源码（tasks.js） | 已定案 | 多模态任务状态机与请求者取消（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/text.js` | 13 | 文字处理的小工具。 | 已定案 | 孤立UTF-16代理符清理防400（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/tokens.js` | 62 | 每天的后台模型预算：记下每种用途花了多少，超了就不做（排到第二天），聊天不走这里、不受影响。 | 已定案 | 后台每日Token预算与并发预占（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/tools-managed.js` | 326 | Apple Silicon macOS 专用 FFmpeg 外置工具管理（探测链、SHA256 校验下载与原子安装）。 | 已定案 | 托管FFmpeg探测校验与原子装（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/tools.js` | 60 | 工具的写法。具体的工具都在各个模块里（src/modules/*），按会话注册（agent.ctx.tools.register），只出 | 已定案 | 慢工具提示与跨平台工具名别名（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B015 | `src/core/update.js` | 382 | 插件更新检查与一键更新：支持 GitHub Release + 镜像回退、tar.gz 安全校验解包，并严格保护 link（软链接）与  | 已定案 | Release校验自更新与重启标记（留后台日预算/托管ffmpeg/去Emoji；弃旧迁移） |
| B016 | `src/core/usage-pricing.js` | 208 | token 计费与模块归属：价目表、模型匹配、花费换算、工具→模块映射。 | 已定案 | 多模型峰谷阶梯价目与模块归账（留账单/三级视频理解；清Claude定价） |
| B016 | `src/core/usage.js` | 264 | token 用量与花费：按「每次调用一行」存，读的时候再聚合（口径参考 qq-agent-plus）。 | 已定案 | 按天用量明细聚合与缓存命中率（留账单/三级视频理解；清Claude定价） |
| B016 | `src/core/video-frames.js` | 288 | 短视频关键帧提取（底层公共模块）：严格 SSRF 校验 + 体积上限下载到临时目录， | 已定案 | 短视频SSRF下载与均匀关键帧（留账单/三级视频理解；清Claude定价） |
| B016 | `src/core/wav.js` | 62 | WAV 小工具：把任意 PCM16 WAV 转成 DSH 语音识别要的 16kHz 单声道 PCM16 WAV。纯函数。 | 已定案 | PCM16解析与16k单声道重采样（留账单/三级视频理解；清Claude定价） |
| B017 | `src/security/approval.js` | 130 | DSH 要授权时，在管理员 QQ 私聊里问一句，回复「确认」就批准这一次（#162）。 | 已定案 | IM私聊审批队列与双端竞态（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/danger-parse.js` | 64 | 危险命令判定用的「命令串切分」工具：token 化、去引号、取 basename、按 ; ／ && 分段。 | 已定案 | Shell命令切分与前缀剥离（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/danger-rules.js` | 361 | 危险命令规则与 shell 解析（纯函数，不接触 QQ / 配置）。 | 已定案 | 危险命令分层规则与递归扫描（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/danger.js` | 167 | 危险终端命令确认（可选保护，默认关）。 | 已定案 | 危险终端命令私聊确认护栏（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/html-fragments.js` | 212 | 模型偶尔会在正文前后吐出一段 HTML 收尾片段（`</p>`、`</div>`、`</section>`）。 | 已定案 | 落单块级HTML残片清理器（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/leak-guard.js` | 253 | 出口清洗使用的提示词指纹与原文区间；这里只做识别，不负责投递。 | 已定案 | 提示词指纹与系统注入防漏（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/outbound-clean.js` | 191 | 出站文本清洗：洗 Markdown、剥掉模型漏出的工具调用/泄漏标记、按长度上限截断。 | 已定案 | 出站全链路清洗截断与私密拦截（留出站6步清洗/L2审批；弃Shell黑名单） |
| B017 | `src/security/tool-text-guard.js` | 276 | 出站协议/工具调用文本防御：识别并剥离 DSML / antml / XML 协议标签、伪装 JSON 调用、自然语言调用语句与通用工具 | 已定案 | 出站协议标签与伪工具调用剥离（留出站6步清洗/L2审批；弃Shell黑名单） |
| B018 | `src/host.js` | 325 | Kith · 宿主半边（DSH 插件组合根） | 已定案 | DSH插件组合根与全模块装配（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/avatar.js` | 13 | 形象图的位置与状态：自定义头像放在数据目录（重装插件不丢），没有就用插件自带的那张。 | 已定案 | 自定义形象图路径与状态读取（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/backup-schedule.js` | 112 | 云备份的定时器：每天到点自动打包，并把最新备份推到 Gitee / WebDAV。 | 已定案 | 每日定时云备份调度与中止控制（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/builtin-feature-api.js` | 277 | 原生内置能力 API 构造与 core 边界隔离（三审 #177：原型链斩断、QR 隔离、只读配置快照）。 | 已定案 | 内置能力隔离API与代理封装（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/builtin-features.js` | 293 | 原生内置能力宿主：静态直接装配 9 个通用能力与 7 个 QQ 平台特性，零磁盘扫描、零动态 import、零轮询。 | 已定案 | 静态内置能力宿主与钩子总线（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/channel-wiring.js` | 253 | 平台连接管理器装配、入站事件串行分发与宿主模型列表缓存（从 src/host.js 拆出）。 | 已定案 | 多渠道接线与串行入站钩子（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/config-reactions.js` | 169 | 配置变更响应与敏感凭据脱敏登记（从 src/host.js 拆出）。 | 已定案 | 配置变更热响应与密钥脱敏登记（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/disconnect-alert.js` | 215 | QQ 网关断线多渠道告警：仅在启用且非试运行/调试模式下，对 connected -> disconnected／error 做防抖与冷 | 已定案 | 网关断线多渠道防抖冷却告警（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B018 | `src/host/http.js` | 238 | 面板接口的 HTTP 小工具与访问闸。 | 已定案 | 管理面回环Host与CSRF闸（留热响应/Webhook告警/HTTP防CSRF；弃DSH） |
| B019 | `src/host/mind.js` | 107 | 心智核心的装配：把聊天中枢、人格卡、模型调用接到 createMindAdapter 上。 | 已定案 | 心智装配、主动触达与醒来回放（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/notice-compose.js` | 57 | 审批 / 提问上报的「文案与工作区定位」：把 DSH 里卡住的事写成她能用自己话说出去的 facts。 | 已定案 | 宿主卡住事项转述文案与节流（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/notice-handlers.js` | 69 | 审批 / 提问的「上报」入口：只上报、不代答，DSH 界面照常弹。 | 已定案 | 宿主审批与提问事件上报监听（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/overview.js` | 83 | 面板概览聚合：把宿主状态压成一个 /state 响应。 | 已定案 | 面板状态概览数据聚合接口（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/panel-save.js` | 41 | 面板「保存设置」的副作用编排：合并配置、模型缓存、总开关、模块同步和调试会话。 | 已定案 | 面板保存设置副作用编排（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/post-only.js` | 56 | 需要请求包体的面板接口：一律只接受 POST。 | 已定案 | 含包体接口强制POST白名单（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/prompt-vars.js` | 97 | 人格与规则提示词变量。 | 已定案 | 人格与规则提示词动态变量注入（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/routes.js` | 253 | 面板路由的唯一注册点：host.js 只把依赖递进来，不关心具体有哪些页面。 | 已定案 | 管理面板全量路由聚合注册表（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/safety-lifecycle.js` | 223 | 宿主安全防护（危险命令 / 审批转述）、事件监听、看门狗启动与确定性卸载收尾（从 src/host.js 拆出）。 | 已定案 | 安全护栏、看门狗与确定性卸载（留运维概览/环境清理；弃宿主转述与POST表） |
| B019 | `src/host/web-routes.js` | 200 | Web 面板路由挂载与 desktop / web / headless 按需注入适配（从 src/host.js 拆出）。 | 已定案 | 面板挂载与Webhook扫码路由（留运维概览/环境清理；弃宿主转述与POST表） |
| B020 | `src/extensions/context.js` | 297 | 权限化用户扩展上下文（ExtensionContext）：权限门控、命名空间强制前缀、原子 KV 存储与超时/故障隔离。 | 已定案 | 扩展权限上下文与超时隔离（留TOFU/safeMode/声明表单；转UDS子进程） |
| B020 | `src/extensions/dispatch.js` | 217 | 扩展运行时隔离分发器（工具/命令/规则/上下文/事件/钩子/子路由）与旧模块目录只读提示。 | 已定案 | 扩展隔离分发与脚手架UI读取（留TOFU/safeMode/声明表单；转UDS子进程） |
| B020 | `src/extensions/engine.js` | 298 | 权限化用户扩展引擎：按需扫描（零轮询）、SHA-256 TOFU 信任校验、全局安全模式与管理生命周期。 | 已定案 | TOFU扩展引擎与安全模式（留TOFU/safeMode/声明表单；转UDS子进程） |
| B020 | `src/extensions/manifest.js` | 299 | 用户扩展清单解析、路径安全边界（防穿越/软链逃逸/APFS 大小写绕过）与确定性 SHA-256 信任哈希。 | 已定案 | 扩展清单校验与防软链哈希（留TOFU/safeMode/声明表单；转UDS子进程） |
| B021 | `src/chat/deliver-turn.js` | 244 | `chat` 模块源码（deliver-turn.js） | 讨论中 | 轮次出站清洗转语音与中止投递 |
| B021 | `src/chat/hub-delivery.js` | 300 | 出站投递与消息装配管线：文本、语音、语音文件、文件（含中继）、表情包、图片与轮次多气泡投递。 | 讨论中 | 出站各媒体发送器与回复日志装配 |
| B021 | `src/chat/hub-media.js` | 205 | 媒体感知与输入预备管线：引用解析、语音转写、图片缩放/准入、正在输入状态、历史补全与视觉路由。 | 讨论中 | 入站引用转写识图抽帧与打字装配 |
| B021 | `src/chat/hub-pure.js` | 98 | hub 里那些「不依赖任何会话状态」的小工具。 | 讨论中 | 无状态文本整形去图块与路径辅助 |
| B021 | `src/chat/hub-push.js` | 269 | 会话入队与轮次调度：提示词钩子、视觉裁剪、心智前置、历史补全、图片准入、steer/followup 与错误恢复。 | 讨论中 | 会话入队插话回执与拒收兜底 |
| B022 | `src/chat/hub-runtime.js` | 604 | 消息中枢运行时状态、队列与确定性释放（dispose）控制器。 | 讨论中 | 有界状态桶并发锁与确定性释放 |
| B022 | `src/chat/hub.js` | 499 | 消息中枢组合根：QQ / Telegram 等平台会话 ↔ DSH 会话。 | 讨论中 | 消息中枢组合根与全链路装配 |
| B023 | `src/chat/attention.js` | 442 | `chat` 模块源码（attention.js） | 讨论中 | 防抖合批顺延秘书闸与单注意力 |
| B023 | `src/chat/commands.js` | 256 | QQ 里的管理员命令：/silent /active 之类，直接在 QQ 上管她。只认管理员；在总开关关着时也能用（所以 /on 才有用 | 讨论中 | 斜杠管理员命令解析与定时闭嘴 |
| B023 | `src/chat/notify-events.js` | 105 | QQ 通知和戳一戳：记流水、过滤白名单、把戳一戳转成一条消息。 | 讨论中 | 撤回瞬时缓存通知与戳一戳路由 |
| B023 | `src/chat/on-delivered.js` | 37 | 收到有效回执后的记账：消息 ID、心智发言、投喂回执和回复流水。 | 讨论中 | 投递回执记账与已发消息ID去重 |
| B023 | `src/chat/on-message-gate.js` | 225 | 入站消息决策闸：管理员斜杠命令执行、群聊插话/必回决策与心智回复门禁。 | 讨论中 | 命令鉴权群聊接话与静默决策闸 |
| B023 | `src/chat/on-message.js` | 290 | 入站消息主流程：自发消息/过滤/群聊缓冲、媒体与语音感知、调用门禁判断后组装上下文入队。 | 讨论中 | 入站过滤转发抽帧感知与合批 |
| B023 | `src/chat/owner-intake.js` | 100 | 外部入口（已鉴权管理员消息）摄入：复用已有聊天会话、语音转写、心智感知、聊天流水与入队逻辑。 | 讨论中 | 外部已鉴权管理员消息复用摄入 |
| B023 | `src/chat/typing-indicator.js` | 44 | 「对方正在输入」的心跳：只对私聊、开着、非试运行、且渠道声明支持 typing 的会话生效； | 讨论中 | 私聊出站正在输入定时心跳管理 |
| B024 | `src/chat/chat-log.js` | 150 | 聊天流水：近几天的工作文件（完整经历在心智核心）。 | 讨论中 | 按天JSONL流水与跨受众读隔离 |
| B024 | `src/chat/html-fragments.js` | 2 | 兼容出口：实现已下沉至 security/html-fragments.js。 | 讨论中 | 安全模块HTML清洗兼容转发 |
| B024 | `src/chat/humanize-rules.js` | 236 | 去人机味漏斗第 1 层（0ms 规则清洗）与第 2 层（0ms 精准打分器 + 近 6 轮防复读）。 | 讨论中 | 0ms洗壳打分与近6轮防复读 |
| B024 | `src/chat/humanize.js` | 217 | 去人机味三层省 Token 漏斗与第 3 层极精瘦单次「判定 + 自然口语补写」引擎。 | 讨论中 | 三层去人机味漏斗与L3模型改写 |
| B024 | `src/chat/outbound-clean.js` | 2 | 兼容出口：出站文本清洗已下沉至 security/outbound-clean.js，供 chat 与 channels 共用。 | 讨论中 | 安全模块出站清洗兼容转发 |
| B024 | `src/chat/output-guard.js` | 122 | `chat` 模块源码（output-guard.js） | 讨论中 | 思考/草稿拦截与复读熔断 |
| B024 | `src/chat/privacy-cleaning.js` | 158 | 隐私与出站清洗辅助：按对象版本隔离提示词原文与隐私屏蔽标记，记录会话用量并清理被网关拒收的上下文输入。 | 讨论中 | 受众隐私版本隔离与拒收清理 |
| B024 | `src/chat/reply-journal.js` | 48 | 她实际发出回复后的流水：群话题计时、私聊/群聊最后发言、代发记录和活动通知。 | 讨论中 | 发出后群话题计时与代发记录 |
| B024 | `src/chat/reply-style.js` | 46 | `chat` 模块源码（reply-style.js） | 讨论中 | 聊天语感提示与原样复述豁免 |
| B024 | `src/chat/reply.js` | 321 | 把模型的一轮回复拆成要发到 QQ 的「一条条消息」。 | 讨论中 | 标签拆条、群压缩与打字延迟 |
| B025 | `src/chat/file-policy.js` | 74 | 发文件/发图的路径与大小策略：宿主目录、面板额外目录和本机文件校验。 | 讨论中 | 发文件/图路径白名单与大小校验 |
| B025 | `src/chat/file-relay.js` | 115 | 给「看不到本机文件」的 QQ 网关递大文件：网关跑在 Docker / 虚拟机里时，本机路径对它不存在， | 讨论中 | 回环口令大文件临时下载中继 |
| B025 | `src/chat/send-file.js` | 96 | 把一个文件发到聊天平台：本机路径优先、明确失败才回落 base64/本机下载口。 | 讨论中 | 文件名清洗、直发失败回落中继 |
| B025 | `src/chat/send-image.js` | 62 | 发图：本地路径优先直发，明确失败才回 base64；结果不确定不重发。 | 讨论中 | 发图路径优先与确败回落转码 |
| B025 | `src/chat/send-segments.js` | 113 | 消息段最终出口：清洗、扩展钩子、隐私检查、截断、调试/试运行、网关发送和回执。 | 讨论中 | 出站总闸、钩子重洗与回执确认 |
| B025 | `src/chat/send-sticker.js` | 48 | 发表情：平台原生表情优先，否则按普通图片降级；只有收到回执才记使用。 | 讨论中 | 表情发送、降级发图与回执计数 |
| B025 | `src/chat/send-text.js` | 57 | 发文字：清洗、表情标签、群 @、引用以及锚点被拒后的正文重发。 | 讨论中 | 文本发送、代码豁免与锚点降级 |
| B025 | `src/chat/send-voice.js` | 107 | 发语音：TTS 合成、时长补齐、失败回退文字、表情单独补发。 | 讨论中 | 语音发送、确败回文与表情补发 |
| B025 | `src/chat/voice-file.js` | 49 | 语音条文件发送：时长探测 + 音频文件 base64 发送。 | 讨论中 | 音频时长探测与语音文件发送 |
| B026 | `src/chat/agent-resolve.js` | 195 | `chat` 模块源码（agent-resolve.js） | 讨论中 | DSH会话解析、轮换与交接等待 |
| B026 | `src/chat/debug-say.js` | 50 | 面板里的「调试对话」：走正常的管理员私聊链路（带此刻、记忆、心情、眼前的人）， | 讨论中 | 面板调试对话直连RPC |
| B026 | `src/chat/model-target.js` | 74 | `chat` 模块源码（model-target.js） | 讨论中 | 分层选模与思考强度能力收敛 |
| B026 | `src/chat/mount-debug.js` | 61 | 调试模式的「建一条调试会话 + 第一次开场白」。 | 讨论中 | DSH调试会话预建与开场白 |
| B026 | `src/chat/mount-plan.js` | 32 | 会话挂载的决策：是否为管理员私聊完整权限会话、以及挂载指纹是什么。 | 讨论中 | 会话挂载权限判定与缓存指纹 |
| B026 | `src/chat/mount.js` | 210 | `chat` 模块源码（mount.js） | 讨论中 | DSH挂载、慢工具提示与群权限闸 |
| B026 | `src/chat/run-subagent-turn.js` | 116 | `chat` 模块源码（run-subagent-turn.js） | 讨论中 | DSH子智能体委派与超时中止 |
| B026 | `src/chat/run-system-turn.js` | 205 | 后台轮次（系统任务 / 主动草稿 / 日记生成）：在专用 system 会话里跑一轮并支持超时恢复与冷却退避。 | 讨论中 | 后台轮次单飞、退避与卡死取消 |
| B026 | `src/chat/session-archive.js` | 124 | 会话归档与重置：只管理 Kith 自己映射的 DSH 会话；归档前检查工作树标记以免误删用户自行创建的 worktree。 | 讨论中 | DSH会话归档重置与工作树保护 |
| B026 | `src/chat/session-backoff.js` | 4 | 调度器只判断这个标识；退避状态和梯度统一由 hub 管理。 | 讨论中 | 会话退避错误码标识 |
| B027 | `src/chat/session-create.js` | 125 | `chat` 模块源码（session-create.js） | 讨论中 | DSH建会话去重与挂区失败退避 |
| B027 | `src/chat/session-events.js` | 313 | `chat` 模块源码（session-events.js） | 讨论中 | 回合状态机、代际围栏与恢复 |
| B027 | `src/chat/session-ownership.js` | 78 | 「这个会话 / 这一轮是谁的」几个判定：管理员私聊、这一轮有没有管理员、说话的是谁、 | 讨论中 | 会话归属与本轮全员主人判定 |
| B027 | `src/chat/session-recovery.js` | 129 | `chat` 模块源码（session-recovery.js） | 讨论中 | DSH挂区重试与孤儿会话清理 |
| B027 | `src/chat/subagent-delegation.js` | 91 | 子智能体委派辅助：维护常驻父级 agent 句柄、判断调用来源（管理员最近活跃 vs 后台），并在卸载时中止运行中子任务。 | 讨论中 | 子智能体父句柄与宿主身份注入 |
| B027 | `src/chat/workspace.js` | 70 | `chat` 模块源码（workspace.js） | 讨论中 | DSH工作区注册与会话标题生成 |
| B028 | `src/chat/access.js` | 4 | 兼容出口：实现在 src/core/access.js。 | 讨论中 | 兼容壳，转发访问控制模块 |
| B028 | `src/chat/chat-model.js` | 4 | 兼容出口：实现在 src/core/chat-model.js。 | 讨论中 | 兼容壳，转发聊天模型模块 |
| B028 | `src/chat/context-notes.js` | 29 | 交给她之前，往这一轮的内容里补两段「上下文备注」，都在读后即删： | 讨论中 | 读后即删事件与异处发言备注 |
| B028 | `src/chat/group-context.js` | 365 | `chat` 模块源码（group-context.js） | 讨论中 | 群上下文拼装、懒转发与看图纠错 |
| B028 | `src/chat/group-policy.js` | 4 | 兼容出口：实现在 src/core/group-policy.js。 | 讨论中 | 兼容壳，转发群策略模块 |
| B028 | `src/chat/group-roles.js` | 73 | 她在每个群里的身份（群主 / 群管理员 / 普通成员）：决定能不能做群管。查一次缓存 10 分钟。 | 讨论中 | 群主管理员身份缓存与权限查验 |
| B028 | `src/chat/history-seed.js` | 97 | 新会话第一次说话时「补看最近几条历史」（默认开，由 chat.seedHistory 控制）： | 讨论中 | 新会话首轮历史接续与过滤补全 |
| B028 | `src/chat/image-admission.js` | 43 | 给模型的图片准入：把这条消息里的图片交给 DSH 的 attachments 服务校验；数量或总大小超限时 | 讨论中 | 宿主图片准入校验与超限降级 |
| B028 | `src/chat/images.js` | 60 | 收到图片的下载、缩小和动图说明。 | 讨论中 | 图片下载、动图提示与缩图适配 |
| B028 | `src/chat/mentions.js` | 110 | 群里真 @：她写的 <at:QQ号>、<at:名字> 或顺手打的「@名字」，发的时候换成 QQ 的 @ 消息段（对方会收到提醒）。 | 讨论中 | 群成员标签与自然@最长名展开 |
| B029 | `src/chat/privileged-tools.js` | 15 | 只有「这一轮说话的人全是管理员」时才能用的 QQ 工具。 | 讨论中 | 全员管理员轮次特权工具白名单 |
| B029 | `src/chat/quote-format.js` | 44 | 引用内容的文字格式化：谁说的、说了什么、什么时候、有哪些附件。 | 讨论中 | 引用正文缩进、绝对时间与防注入 |
| B029 | `src/chat/quote.js` | 78 | 引用消息解析：QQ 引用只有 message_id，正文要再取一次；带短期缓存。 | 讨论中 | 引用消息解析缓存与嵌套转发展开 |
| B029 | `src/chat/react-sticker.js` | 172 | 给对方的某条消息「贴个表情」：要不要贴、贴哪个由她（心智）与语境、配置一起决定， | 讨论中 | 语境感知贴表情防违和与限频 |
| B029 | `src/chat/recall-cache.js` | 166 | 纯内存撤回原文短期缓存：按规范化会话 ID 严格隔离，带 TTL 与容量上限，绝不落盘。 | 讨论中 | 纯内存分会话撤回原文短期缓存 |
| B029 | `src/chat/recent-media.js` | 73 | 最近图片 / 表情的短期引用：按聊天保留 6 张，重启恢复时不重置 30 分钟有效期。 | 讨论中 | 最近6图30分钟持久化引用槽 |
| B029 | `src/chat/reference.js` | 62 | 消息引用/最近媒体到图片附件的转换，以及「是否在回复机器人」判断。 | 讨论中 | 引用及近期媒体取图与回复判定 |
| B029 | `src/chat/steps.js` | 84 | 一轮里的多段正文。 | 讨论中 | 多步分开发送与思考定稿救援 |
| B029 | `src/chat/sticker-collect.js` | 36 | 看到别人发的表情要不要收：按 collectMode（auto 全收 / ask 她挑 / owner 只听管理员）决定， | 讨论中 | 三模式表情包收集策略分流 |
| B029 | `src/chat/sticker-stash.js` | 74 | 「她挑表情」的暂存：这一轮收到的表情按会话记着，她想收时凭编号来取。 | 讨论中 | 选表情暂存槽与隐蔽轻提示语 |
| B030 | `src/chat/tags.js` | 2 | 兼容出口：标签解析已下沉至 core/tags.js。 | 讨论中 | 兼容壳，转发标签解析模块 |
| B030 | `src/chat/title-filter.js` | 106 | 按群头衔不回：在勾选的群里，专属头衔正好是某个词（默认「大肥鱼」）的成员说话、戳她，她都不理。 | 讨论中 | 白名单群头衔过滤防机器人互聊 |
| B030 | `src/chat/tool-scope.js` | 80 | 会话级的工具闸：群聊里「管理员开口才给本机工具」，以及给非完整权限会话 | 讨论中 | 会话级工具白名单闸门动态开合 |
| B030 | `src/chat/transcribe.js` | 85 | 语音转文字：云端 ASR、QQ 网关和 DSH SenseVoice。 | 讨论中 | 云端渠道本地三路语音转文字 |
| B030 | `src/chat/turn-helpers.js` | 79 | 戳回去、静默、一轮投递入口和后台发送的排队辅助。 | 讨论中 | 回戳、沉默清态、防泄密与发送锁 |
| B030 | `src/chat/turn-state.js` | 247 | `chat` 模块源码（turn-state.js） | 讨论中 | 轮次状态机、超时恢复与空回补问 |
| B030 | `src/chat/usage-accounting.js` | 50 | 一轮模型调用的用量怎么记账。 | 讨论中 | Token汇总与模块归因记账 |
| B030 | `src/chat/vision-routing.js` | 116 | 识图路由与兜底描述：决定聊天里的图片是直传模型、交给独立识图模型转述，还是降级成文字提示。 | 讨论中 | 识图三态路由与独立代理转述 |
| B030 | `src/chat/visual-memory.js` | 335 | 后台视觉记忆沉淀：把聊天收到的照片、短视频关键帧、QQ 空间好友动态配图异步提炼为简洁中文摘要 | 讨论中 | 后台视觉记忆异步提炼与配额防爆 |
| B031 | `src/channels/adapter-facade.js` | 69 | 统一的 PlatformAdapter 外形，参考 AstrBot： | 未读 | - |
| B031 | `src/channels/bridge/index.js` | 320 | 通用 Bridge 适配器：标准 JSON 双向协议，同时支持出站 WebSocket 客户端与入站 HMAC 签名 Webhook + | 未读 | - |
| B031 | `src/channels/forward-format.js` | 113 | 平台无关的合并转发文本格式化与引用摘要展开辅助（供 channels/* 与 chat/* 共用）。 | 未读 | - |
| B031 | `src/channels/ids.js` | 4 | 兼容出口：实现在 src/core/ids.js。 | 未读 | - |
| B031 | `src/channels/index.js` | 302 | 聊天平台的连接层：壳通过这里收发消息，不直接碰任何平台的接口。QQ 是第一个（./qq/），以后的飞书、企业微信照同一个接口写。 | 未读 | - |
| B031 | `src/channels/manager.js` | 61 | 平台运行时：注册表 + 生命周期 + 统一事件。宿主只面对这个对象，不再自己给每个平台接事件。 | 未读 | - |
| B031 | `src/channels/registry.js` | 216 | 平台适配器注册表：借鉴 AstrBot 的 PlatformAdapter / PlatformManager 分层。 | 未读 | - |
| B032 | `src/channels/shared/adapter-helpers.js` | 286 | 跨平台适配器共享深模块：有界去重缓存、私聊/群白名单门控、Token 并发刷新缓存、媒体读取与标准入站消息构造。 | 未读 | - |
| B032 | `src/channels/shared/audio-transcode.js` | 171 | 零 npm 依赖音频格式嗅探与托管 FFmpeg 转码适配（WAV / Ogg Opus / MP3 / AMR 互转与优雅降级）。 | 未读 | - |
| B032 | `src/channels/shared/webhook-crypto.js` | 257 | 零依赖 Webhook 统一安全验签与加解密工具：HMAC 常量时间比对、时间窗防重放、企微/飞书 AES-256-CBC 加解密、QQ | 未读 | - |
| B032 | `src/channels/shared/ws-client.js` | 342 | 零依赖 Node 24 原生 WebSocket 长连接引擎：支持动态地址/鉴权头、心跳保活、指数退避重连、并发防重与错误脱敏。 | 未读 | - |
| B033 | `src/channels/dingtalk/index.js` | 385 | 钉钉企业机器人适配器：优先使用官方 Stream Mode（WebSocket 长连接，无需公网 IP）并支持可选 HMAC Webho | 未读 | - |
| B033 | `src/channels/feishu/index.js` | 580 | 飞书 / Lark 平台适配器：支持官方 WebSocket（PBBP2 长连接，无需公网端口）与可选加密 Webhook 回调。 | 未读 | - |
| B033 | `src/channels/feishu/pbbp2.js` | 171 | 零依赖飞书 PBBP2（Protocol Buffer Binary Protocol v2）长连接二进制帧编解码。 | 未读 | - |
| B033 | `src/channels/qqbot/index.js` | 490 | QQ 官方 Bot（腾讯开放平台）适配器：支持官方 WebSocket Gateway 长连接（推荐，免公网 IP）与可选 Ed2551 | 未读 | - |
| B034 | `src/channels/telegram/index.js` | 386 | Telegram 平台适配器：长轮询 Bot API，不要求公网端口。 | 未读 | - |
| B034 | `src/channels/wechat-clawbot/index.js` | 538 | 微信 ClawBot / iLink 适配器：接入统一 core.qr 扫码登录、0o600 原子凭据保护、长轮询消息收发与托管 FFm | 未读 | - |
| B034 | `src/channels/wecom/index.js` | 414 | 企业微信平台适配器：支持加密 Webhook 回调（GET echostr 核验 + SHA1 验签 + AES-256-CBC 解密） | 未读 | - |
| B035 | `src/channels/qq/adapter.js` | 12 | AstrBot 风格的 QQ 适配器入口。平台只拿到统一 Adapter，OneBot 细节收在 transport。 | 未读 | - |
| B035 | `src/channels/qq/cards.js` | 244 | QQ JSON / XML 卡片解析与聊天记录 resid 提取。纯函数，带输入长度裁剪与线性 XML 扫描（防 ReDoS）。 | 未读 | - |
| B035 | `src/channels/qq/contract.js` | 18 | QQ 平台契约：平台 id、能力、chatId 解析。不包含连接或业务。 | 未读 | - |
| B035 | `src/channels/qq/convert.js` | 210 | QQ / OneBot v11 事件 → 统一消息。纯函数。 | 未读 | - |
| B035 | `src/channels/qq/diagnose.js` | 129 | 接 QQ 卡住时的一键诊断（Mac 版，参考原项目 b27ef5a 的思路重写）。 | 未读 | - |
| B035 | `src/channels/qq/face-table.js` | 333 | QQ 系统表情全表：id 是表情回应 / CQ 码里用的编号（QQ 的 QSid），name 是 QQ 里显示的名字（已去掉前缀斜杠）。 | 未读 | - |
| B035 | `src/channels/qq/faces.js` | 126 | QQ 系统表情（小黄脸）：名字 ↔ 编号。她在回复里写 <face:捂脸>，发的时候换成 QQ 自带的表情，和文字在同一条消息里。 | 未读 | - |
| B035 | `src/channels/qq/forward.js` | 112 | 合并转发：把聊天记录展开成文字，顺带收集里面的图片。转发里可以再套转发，所以按层往下拉。 | 未读 | - |
| B035 | `src/channels/qq/inbox.js` | 224 | `channels/qq` 模块源码（inbox.js） | 未读 | - |
| B036 | `src/channels/qq/index.js` | 178 | QQ 的连接：OneBot v11（macOS 上是你自己跑的 SnowLuma）。连网关、核对登录的是不是机器人号、补发队列、 | 未读 | - |
| B036 | `src/channels/qq/notices.js` | 113 | QQ 通知事件翻成她能看懂的一句话。字段按 SnowLuma 的事件来；这里只管翻译，要不要记由中枢决定。 | 未读 | - |
| B036 | `src/channels/qq/outbox.js` | 198 | 网关未就绪时的本地发送队列：只在“确定没发出去”时入队，连接后补发。 | 未读 | - |
| B036 | `src/channels/qq/qzone-ops.js` | 325 | QZone 8 个 Web CGI 操作的请求构造与响应解析。 | 未读 | - |
| B036 | `src/channels/qq/qzone-parse.js` | 566 | QZone Web CGI 响应解析、凭据 Cookie/bkn 格式化与参数/结构映射纯函数。 | 未读 | - |
| B037 | `src/channels/qq/qzone-session.js` | 179 | QZone 会话凭据缓存与实例级串行限速 HTTP 传输（消除模块全局并发尾链状态）。 | 未读 | - |
| B037 | `src/channels/qq/qzone-web.js` | 106 | QQ 空间 Web API 客户端门面。 | 未读 | - |
| B037 | `src/channels/qq/transport.js` | 363 | OneBot v11 transport：HTTP 调接口，WS（Universal）收事件，断线自动重连。 | 未读 | - |
| B038 | `src/channels/qq/features/actions.js` | 49 | QQ 的轻量动作：贴表情、戳一戳、输入状态、语音转 wav / 转文字。 | 未读 | - |
| B038 | `src/channels/qq/features/config.js` | 26 | QQ 平台读取配置的薄层：连接地址、启用状态、机器人号。 | 未读 | - |
| B038 | `src/channels/qq/features/connection.js` | 46 | QQ 连接状态、登录信息、诊断、重连。连接本身由 transport 负责。 | 未读 | - |
| B038 | `src/channels/qq/features/contacts/index.js` | 328 | 内置模块：好友 / 加群申请与白名单。 | 未读 | - |
| B038 | `src/channels/qq/features/diary/README.md` | 44 | 空间日记 | 未读 | - |
| B038 | `src/channels/qq/features/diary/archive.js` | 131 | 只归档已经取得的公开浏览图；不会截取桌面、私人聊天，也不会替管理员选择输出目录。 | 未读 | - |
| B038 | `src/channels/qq/features/diary/assets.js` | 94 | 预览和发布用同一份已缓存的图片；外部请求逐跳检查，接口只接受内容摘要。 | 未读 | - |
| B038 | `src/channels/qq/features/diary/diary-image.js` | 31 | 空间日记的配图：优先用今天她自己画的图，其次用今天收进表情库的表情包。 | 未读 | - |
| B038 | `src/channels/qq/features/diary/index.js` | 158 | 内置模块：空间日记。根据可公开的经历和当前心情写 QQ 空间说说。 | 未读 | - |
| B038 | `src/channels/qq/features/diary/media.js` | 127 | `channels/qq/features/diary` 模块源码（media.js） | 未读 | - |
| B039 | `src/channels/qq/features/diary/qzone-audience.js` | 4 | 兼容出口：实现在 src/core/qzone-audience.js。 | 未读 | - |
| B039 | `src/channels/qq/features/diary/qzone.js` | 376 | QQ 空间：按配置写日记、发说说和核对发布记录。 | 未读 | - |
| B039 | `src/channels/qq/features/diary/sources.js` | 177 | 图文日记只取表情、公开浏览记录和管理员明确指定的目录，不读取聊天流水或私人记忆。 | 未读 | - |
| B039 | `src/channels/qq/features/dispatch.js` | 40 | 核对登录通过后的事件分发：raw → message / poke / notice / 群文件。 | 未读 | - |
| B039 | `src/channels/qq/features/events.js` | 67 | QQ 入站事件的二次归类：戳一戳、群文件、通知、正在输入。 | 未读 | - |
| B039 | `src/channels/qq/features/face-codec.js` | 12 | QQ 系统表情编解码：<face:名字> ↔ face id，以及文本到消息段。 | 未读 | - |
| B039 | `src/channels/qq/features/gate-status.js` | 66 | 网关状态 + 登录核对：连接状态机、核对登录号是不是机器人、核对期间先把事件攒着。 | 未读 | - |
| B039 | `src/channels/qq/features/group-admin/index.js` | 131 | 内置模块：群管。管理员开口时禁言、解禁、踢人、改头衔、发公告；她知道自己在每个群是什么身份。 | 未读 | - |
| B039 | `src/channels/qq/features/history.js` | 20 | QQ 历史消息：只封装 OneBot 的 get_group_msg_history / get_friend_msg_history。 | 未读 | - |
| B039 | `src/channels/qq/features/index.js` | 15 | 原生集成的 7 个 QQ 平台专属能力，保留原有 id 与业务配置键。 | 未读 | - |
| B040 | `src/channels/qq/features/lifecycle.js` | 37 | QQ 适配器生命周期：启动/停止/看门狗/清理。 | 未读 | - |
| B040 | `src/channels/qq/features/login.js` | 91 | QQ 登录核对：连上后确认是机器人号；核对期间暂存事件，通过后补处理。 | 未读 | - |
| B040 | `src/channels/qq/features/outbound.js` | 63 | QQ 出站：发消息、发文件，以及网关没连上时的补发队列决定。 | 未读 | - |
| B040 | `src/channels/qq/features/outbox-flush.js` | 33 | 补发队列：连接恢复后按 outbox 的 TTL 重发。用工厂延迟创建，避免在 ready()/channel 初始化前触发 TDZ。 | 未读 | - |
| B040 | `src/channels/qq/features/outbox-wiring.js` | 49 | 补发队列的接线：把 outbox、网关调用与「发出了就广播 delivered」连起来，并按间隔定时重试。 | 未读 | - |
| B040 | `src/channels/qq/features/people.js` | 39 | QQ 的人和群：只做 OneBot action 封装，不负责消息收发或业务策略。 | 未读 | - |
| B040 | `src/channels/qq/features/profile/index.js` | 244 | 内置模块：管理员私聊时查看自己的 QQ 资料，以及按权限修改昵称、签名、头像。 | 未读 | - |
| B040 | `src/channels/qq/features/profile/qq-profile.js` | 169 | 只读查询机器人自身的 QQ 资料；头像按需交给视觉模型描述。 | 未读 | - |
| B040 | `src/channels/qq/features/qq-api/actions.js` | 129 | SnowLuma 的 OneBot 接口清单：qq_api 工具按这张表放行。 | 未读 | - |
| B040 | `src/channels/qq/features/qq-api/index.js` | 317 | QQ 渠道内置功能：QQ 接口。SnowLuma 能做的事太多，不一个个写工具：一张权限表（actions.js）加两个工具， | 未读 | - |
| B041 | `src/channels/qq/features/qq-tools/index.js` | 430 | QQ 渠道内置功能：基础 QQ 工具。翻聊天记录；管理员私聊里还能让她主动给别人发消息、发文件。 | 未读 | - |
| B041 | `src/channels/qq/features/qq-tools/qq-file.js` | 54 | 读别人发来的 QQ 文件：私聊文件段自带下载地址，群文件要用 file_id 去换。只读文本类文件。 | 未读 | - |
| B041 | `src/channels/qq/features/quote.js` | 91 | 引用消息的补取：引用段只有 message_id 时，从历史里找回原文。 | 未读 | - |
| B041 | `src/channels/qq/features/qzone-social/index.js` | 52 | QQ 渠道内置功能：空间互动。逛好友动态点赞评论，回复自己说说下的新评论。 | 未读 | - |
| B041 | `src/channels/qq/features/qzone-social/social.js` | 418 | QQ 空间互动：回复自己说说下的新评论；逛好友动态，偶尔点个赞、评一句。 | 未读 | - |
| B041 | `src/channels/qq/features/stickers-qq.js` | 200 | QQ 专有表情：从机器人号「我喜欢的」导入。通用表情库不直接碰 OneBot。 | 未读 | - |
| B042 | `src/mind/README.md` | 78 | 心智核心 | 未读 | - |
| B042 | `src/mind/budget.js` | 4 | 兼容出口：实现在 src/core/tokens.js。 | 未读 | - |
| B042 | `src/mind/clock.js` | 4 | 兼容出口：实现在 src/core/clock.js。 | 未读 | - |
| B042 | `src/mind/conversation.js` | 398 | 受控的高频日常情绪白名单（均映射到 catalog.js 规范名） | 未读 | - |
| B042 | `src/mind/deletion-log.js` | 62 | 删除记录：删了什么写进 deletions 表与 deletions.jsonl，重启后按这份记录把删除落实到库里。 | 未读 | - |
| B042 | `src/mind/forgetting.js` | 181 | 忘掉一个人：把人相关的事移进恢复区，能整份放回来；管理员不能忘。 | 未读 | - |
| B042 | `src/mind/identity-map.js` | 35 | 同一个人在不同平台的 id：连起来以后都算同一个人（记忆、关系、管理员身份都通用）。 | 未读 | - |
| B042 | `src/mind/identity.js` | 58 | 她是谁：名字、小名、年龄与生日、时区、专一开关、以及「谁是管理员」与唤醒词。 | 未读 | - |
| B042 | `src/mind/import.js` | 105 | 批量导入：把旧数据 / 别的系统搬过来 —— 整批一个事务、同一个 tag 只导一次、重复 id 自动跳过。 | 未读 | - |
| B043 | `src/mind/index.js` | 535 | 心智核心入口。 | 未读 | - |
| B043 | `src/mind/params.js` | 242 | 心智核心的全部可调参数：默认值、范围、分组、来源和说明。 | 未读 | - |
| B043 | `src/mind/people-graph-worker.js` | 26 | 在 worker 线程内安全执行星图计算，捕获异常并回传结构化错误。 | 未读 | - |
| B043 | `src/mind/people-graph.js` | 232 | 关系星图：她认识的人和他们之间的联系 —— 点是人（越亲近越大），线是「在她的记忆里一起出现过」（次数越多越粗）。 | 未读 | - |
| B043 | `src/mind/people.js` | 162 | 认识的人：people 表的读写、名字与曾用名、以及「这两个 id 是同一个人」的合并。 | 未读 | - |
| B043 | `src/mind/perception.js` | 122 | 感知记录：收到的每条消息、她说出去的每句话，都落在 perception 表里（重复投递只记一次）。 | 未读 | - |
| B043 | `src/mind/persona.js` | 81 | 人格卡与自我：她的人格卡（管理员写的/她自己改的/迁移来的）、公开人格卡、以及「这个窗口是不是管理员」的判断。 | 未读 | - |
| B043 | `src/mind/place.js` | 37 | 窗口（她在哪儿聊）和人的 id：心智核心不认识任何平台，只认一个约定—— | 未读 | - |
| B043 | `src/mind/replay.js` | 165 | 使用虚拟时钟和临时内存库，回放同一批观察与模型结果。 | 未读 | - |
| B044 | `src/mind/settings.js` | 73 | 设置的读写与校验：默认值解析、只能管理员改的项、时区校验、年龄锚点。 | 未读 | - |
| B044 | `src/mind/snapshots.js` | 54 | 快照与备份：存一份 mind.sqlite 到 dir/snapshots/，按保留份数把旧的移到废纸篓（不直接删）。 | 未读 | - |
| B044 | `src/mind/status.js` | 50 | 给她看的「此刻」：现在几点、今天哪天、库里各有多少条、完整性问题。 | 未读 | - |
| B044 | `src/mind/store-v5.js` | 722 | Schema v5 一等数据表访问器：life_threads、shared_lore、inner_journal、visual_mem | 未读 | - |
| B044 | `src/mind/store.js` | 417 | 心智核心的数据库：一个 SQLite 文件，放她的全部数据。 | 未读 | - |
| B044 | `src/mind/versions.js` | 72 | 版本历史：人格卡 / 自我 / 特质 / 习惯 每一版都存一份，可回看、删除、置顶、按保留数清理。 | 未读 | - |
| B045 | `src/mind/memory/curve.js` | 65 | 遗忘和加强的数学：幂函数遗忘曲线 + 回忆时的间隔效应。 | 未读 | - |
| B045 | `src/mind/memory/deletion.js` | 126 | 删除、重算、加强和私密标记。 | 未读 | - |
| B045 | `src/mind/memory/dream.js` | 145 | 睡觉时做梦：把最近的经历、旧记忆和心事打散了拼一段；情绪强的、被叫醒的更容易记得。 | 未读 | - |
| B045 | `src/mind/memory/embed-client.js` | 123 | 向量/精排的远程客户端：把文本发给嵌入或精排接口，拿回向量或分数。 | 未读 | - |
| B045 | `src/mind/memory/embedding-ops.js` | 88 | 记忆的「模型与向量」调用：一次问模型（带预算）、把经历算成向量、把查询算成向量。 | 未读 | - |
| B045 | `src/mind/memory/encode-batch.js` | 212 | 把一段聊天交给模型整理成经历并提交。 | 未读 | - |
| B045 | `src/mind/memory/encode-pending.js` | 45 | 把所有停下来/等待补记的窗口都记一遍。 | 未读 | - |
| B045 | `src/mind/memory/encoding-state.js` | 38 | 编码游标、待记窗口和按窗口记到指定位置。 | 未读 | - |
| B045 | `src/mind/memory/followups.js` | 175 | `mind/memory` 模块源码（followups.js） | 未读 | - |
| B045 | `src/mind/memory/forget.js` | 63 | 睡前的「淡化与归档」：情绪变淡一点、想不起来的归档（数据不删，面板里看得到）。 | 未读 | - |
| B046 | `src/mind/memory/index.js` | 331 | 记忆：记住、忘记、想起、被改写、睡觉整理和做梦、删除重算。 | 未读 | - |
| B046 | `src/mind/memory/keywords.js` | 54 | 线索词命中：全文索引/字面查找，并按词的分量归一。 | 未读 | - |
| B046 | `src/mind/memory/links.js` | 47 | 睡觉整理的两块基础件：判断「来源有没有变」、给相像的经历建联系（向量余弦 ≥ 0.8）。 | 未读 | - |
| B046 | `src/mind/memory/panel.js` | 122 | 面板查询：列表、来源统计、关联、展开一条回忆。 | 未读 | - |
| B046 | `src/mind/memory/privacy-text.js` | 60 | 隐私提示词判断：日常公共话题、私密线索、上下文指代、可公开引用的原话。 | 未读 | - |
| B046 | `src/mind/memory/recall.js` | 206 | 按线索想起：向量、关键词、身边人、时间范围、精排和联想扩散。 | 未读 | - |
| B046 | `src/mind/memory/render.js` | 37 | 按想起的清楚程度给出她脑子里的样子。 | 未读 | - |
| B046 | `src/mind/memory/review.js` | 99 | 睡前的「回顾」：给这一天 / 这一周 / 这一个月各写一段总结。 | 未读 | - |
| B046 | `src/mind/memory/sharing.js` | 75 | 分享、撤回和隐私候选。 | 未读 | - |
| B046 | `src/mind/memory/sleep.js` | 325 | 睡觉时的记忆整理和做梦。 | 未读 | - |
| B047 | `src/mind/memory/special.js` | 89 | 生日/纪念日/认识周年，以及到点约定的投递状态。 | 未读 | - |
| B047 | `src/mind/memory/strengthen.js` | 38 | 想起来会加强记忆，并按概率排进睡眠改写。 | 未读 | - |
| B047 | `src/mind/memory/text.js` | 95 | 记忆里的纯文本工具：相对日期定锚、JSON 提取、经历种类。 | 未读 | - |
| B047 | `src/mind/memory/vectors.js` | 165 | 向量：找「意思相近」的记忆。只决定相似，不决定记多久。 | 未读 | - |
| B047 | `src/mind/memory/visibility.js` | 200 | 记忆可见性/隐私：谁在哪个窗口能看到哪条经历，以及可分享/受限文本。 | 未读 | - |
| B047 | `src/mind/memory/words.js` | 4 | 兼容出口：实现在 src/core/keywords.js。 | 未读 | - |
| B047 | `src/mind/memory/working.js` | 265 | 工作记忆、跟谁说过什么、特意记下来。 | 未读 | - |
| B048 | `src/mind/body/index.js` | 484 | 虚拟身体：只模拟对心理有影响的部分——精力、困、饿、睡眠，以及换时区后的倒时差。 | 未读 | - |
| B048 | `src/mind/emotion/catalog.js` | 123 | 情绪清单和每种情绪本来持续多久。 | 未读 | - |
| B048 | `src/mind/emotion/index.js` | 312 | 情绪：好几种情绪可以同时在，每种有强度、对象、原因和自己的消退速度；心情（愉快度、唤醒度）由情绪和身体慢慢累积， | 未读 | - |
| B048 | `src/mind/emotion/present.js` | 209 | 情绪的自然语言呈现：给模型看的「此刻的你」与「【心情】/【此刻的感受】」两段文字。 | 未读 | - |
| B048 | `src/mind/inner/deep.js` | 135 | 「认真想一次」的流程：什么时候需要深想、提示词、调用、把结论写回记忆与情绪。 | 未读 | - |
| B049 | `src/mind/inner/index.js` | 403 | 内心活动：她醒着、没人找时，一步一步地想（意识流）；想着想着会冒出感受和打算，打算够强就去做。 | 未读 | - |
| B049 | `src/mind/inner/text.js` | 196 | 内心活动的纯文本逻辑：念头解析、相似度、节选排版、系统提示词。 | 未读 | - |
| B049 | `src/mind/motivation/index.js` | 304 | 动机：她想要什么、做还是不做、从结果里学。 | 未读 | - |
| B049 | `src/mind/motivation/rules.js` | 111 | 动机的纯规则：16 项基本需要、需要与性格的对应，以及「这句话是不是想做某件事」的判定。 | 未读 | - |
| B050 | `src/mind/local/runner.js` | 4 | 兼容出口：实现在 src/mind-adapter/local-runner.js。 | 未读 | - |
| B050 | `src/mind/personality/habits.js` | 178 | 性格里的「习惯」与「证据遗忘」：习惯的夜间更新、版本记录、证据删除后的回溯修正、提醒。 | 未读 | - |
| B050 | `src/mind/personality/index.js` | 286 | 人格：状态记录 → 习惯 → 特质（设计文档「人格与自我」）。 | 未读 | - |
| B050 | `src/mind/personality/nightly.js` | 141 | 性格的「每晚走一步」：把一天里的证据折成方向，按步长挪一点，很久没证据就慢慢回落。 | 未读 | - |
| B050 | `src/mind/personality/similar.js` | 19 | 两段文字有多像（性格模块与习惯归并都用它）。纯函数，单独放着避免循环依赖。 | 未读 | - |
| B050 | `src/mind/personality/traits.js` | 213 | 19 项性格维度和每项 7 档的描述（设计文档「特质有哪些」「特质描述（通用版）」）。 | 未读 | - |
| B051 | `src/mind/relations/describe.js` | 351 | 关系与看法的「说给人听」：每轮放进工作记忆的几行、以及给模型的提示词。 | 未读 | - |
| B051 | `src/mind/relations/index.js` | 641 | 社会认知与关系（设计文档「社会认知与关系」）。 | 未读 | - |
| B051 | `src/mind/self/index.js` | 305 | 自我：她自己决定的变化和她的自我故事（设计文档「她自己决定的变化」「自我故事」）。 | 未读 | - |
| B051 | `src/mind/self/public-style.js` | 261 | 私聊卡可以写任何内容。对外按通用结构与语感动态提炼公开风格，过滤私密关系、约定、称呼与暗号，不硬编码特定角色。 | 未读 | - |
| B052 | `src/mind-adapter/body.js` | 282 | 身体 tick：睡眠、醒来补消息、结合时段与人格口味的自主进食、温和身体情绪联动；以及睡着时谁来找过她。 | 未读 | - |
| B052 | `src/mind-adapter/calls.js` | 39 | 心智侧的模型调用包装：给心智模型调用加超时；按场景/性格算「想多深」。 | 未读 | - |
| B052 | `src/mind-adapter/context-text.js` | 57 | 心智对接层里的纯文本/本地模型位置常量：不碰 SQLite、不碰 DSH。 | 未读 | - |
| B052 | `src/mind-adapter/context.js` | 212 | 每轮上下文拼装：换会话后的衔接原话，以及「此刻」给她的身体/心情/回忆/近况。 | 未读 | - |
| B052 | `src/mind-adapter/cross-identity.js` | 263 | 跨平台身份关联与交接服务（面向 QQ / Telegram 及后续新渠道）： | 未读 | - |
| B052 | `src/mind-adapter/delivery-receipt.js` | 83 | 主动联系与约定提醒的投递回执分类（delivered / silent / not-sent / unknown）及带 fsync 的原 | 未读 | - |
| B052 | `src/mind-adapter/embedding.js` | 57 | 向量/精排后端：远端 OpenAI 兼容服务或本地 int8 模型。 | 未读 | - |
| B052 | `src/mind-adapter/encoding.js` | 42 | 聊天停下来/换会话时，把还没记的经历记进记忆。 | 未读 | - |
| B052 | `src/mind-adapter/feeding.js` | 47 | `mind-adapter` 模块源码（feeding.js） | 未读 | - |
| B052 | `src/mind-adapter/feel.js` | 134 | 投喂和 <feel> 感受：喂了什么、收走感受标记、写进情绪和经历。 | 未读 | - |
| B053 | `src/mind-adapter/identity.js` | 19 | 会话与人的身份换算：把来源会话里的裸账号解释成带平台的人，以及 QQ 旧会话 ID 的投递键。 | 未读 | - |
| B053 | `src/mind-adapter/index.js` | 435 | 心智核心和 Kith 之间的对接层。 | 未读 | - |
| B053 | `src/mind-adapter/inner.js` | 157 | 内心活动：走神、想事、自己去做一件事、后台模型预算。 | 未读 | - |
| B053 | `src/mind-adapter/inspection.js` | 94 | `mind-adapter` 模块源码（inspection.js） | 未读 | - |
| B053 | `src/mind-adapter/install.js` | 211 | 本地小模型一键安装：共享 uv 与 Python 放在 ~/Kith/runtime，模型与 venv 留在 ~/Kith/mind，不 | 未读 | - |
| B053 | `src/mind-adapter/lifecycle.js` | 166 | 心智适配器启动/关闭：迁移旧数据、同步人格、快照、定时器、资源回收。 | 未读 | - |
| B053 | `src/mind-adapter/local-embedding-worker.js` | 128 | bge 用 BERT 那套 WordPiece：中文基本一字一个 token，英文按词再拆子词。 @param {string} voc | 未读 | - |
| B053 | `src/mind-adapter/local-embedding.js` | 116 | 随包的 ONNX WebAssembly 在专用线程中运行，安装时无需执行第三方脚本。 | 未读 | - |
| B053 | `src/mind-adapter/local-requirements.txt` | 34 | `mind-adapter` 模块源码（local-requirements.txt） | 未读 | - |
| B053 | `src/mind-adapter/local-runner.js` | 198 | 本地小模型：用 mlx-lm 自带的 OpenAI 兼容服务（`python -m mlx_lm server`）跑在本机，只给内心活动 | 未读 | - |
| B054 | `src/mind-adapter/migrate.js` | 242 | 把 Kith 旧模块的数据搬进心智核心（只做一次）。 | 未读 | - |
| B054 | `src/mind-adapter/module-api.js` | 319 | 给扩展模块用的心智接口：只能添经历、查记忆、交出想做的事，不能替她做决定。 | 未读 | - |
| B054 | `src/mind-adapter/offers.js` | 126 | 给心智核心注册她自己能做的事：找管理员、熟人轻量破冰分享、自己吃点东西。 | 未读 | - |
| B054 | `src/mind-adapter/outreach.js` | 378 | 主动联系管理员、熟人冷场轻量分享、分享排队和“上次找你还没回”的状态。 | 未读 | - |
| B054 | `src/mind-adapter/people.js` | 40 | 忘掉/恢复一个人：关系、记忆和恢复区。 | 未读 | - |
| B054 | `src/mind-adapter/perception.js` | 94 | 入站感知和她真正发出去的话。 | 未读 | - |
| B054 | `src/mind-adapter/permission.js` | 83 | 权限申请：她想要一项还没有的权限时，通过管理员私聊申请；也负责批准/撤销。 | 未读 | - |
| B054 | `src/mind-adapter/privacy.js` | 61 | 出站隐私：别让当前收件人从她的话里知道未经允许的私事。 | 未读 | - |
| B054 | `src/mind-adapter/reminder-tools.js` | 264 | 显式定时提醒工具：set_reminder / close_reminder。 | 未读 | - |
| B054 | `src/mind-adapter/reminders.js` | 175 | 约定提醒：到点后像闹钟一样叫她起来，用自己的话在私聊里提醒对方。 | 未读 | - |
| B055 | `src/mind-adapter/restore.js` | 40 | 恢复备份后，把恢复前删掉的记忆在新库里再删一遍。 | 未读 | - |
| B055 | `src/mind-adapter/self.js` | 118 | 她自己改自己、从人格卡推断特质、人格卡版本同步、想管理员。 | 未读 | - |
| B055 | `src/mind-adapter/snapshot.js` | 38 | 心智快照与备份文件。 | 未读 | - |
| B055 | `src/mind-adapter/social-preferences.js` | 247 | 关系上下文、群聊接话意愿、贴表情意愿、叫醒词与熟人破冰对象筛选。 | 未读 | - |
| B055 | `src/mind-adapter/social.js` | 89 | 别的聊天里刚发生的事，以及把旧记忆模块的人物印象并进关系。 | 未读 | - |
| B055 | `src/mind-adapter/tools.js` | 244 | 她自己的心智工具：回忆、核对原话、记住、想要、改自己、跟进、约定，以及通用知识库。 | 未读 | - |
| B055 | `src/mind-adapter/turn-context.js` | 77 | 回复前准备：本轮记忆工作区、群成员映射、准备竞态和结束清理。 | 未读 | - |
| B055 | `src/mind-adapter/turn-flow.js` | 66 | 群聊/私聊的接话判断、叫醒、每轮结束的身体消耗。 | 未读 | - |
| B055 | `src/mind-adapter/turn-policy.js` | 57 | 会话策略：注意力设置、心情/身体影响、换会话判断、历史种子和最近管理员原话。 | 未读 | - |
| B056 | `src/voice/asr.js` | 105 | 云端语音识别：把 QQ 语音转好的 16kHz 单声道 WAV 交给 OpenAI 兼容的 | 未读 | - |
| B056 | `src/voice/breeze.js` | 243 | Breeze 云端账号：查余额、登录拿会话、每天领免费额度。 | 未读 | - |
| B056 | `src/voice/doubao.js` | 188 | 火山引擎 / 豆包（Doubao）TTS v3 单向流式 HTTP 合成引擎（零运行时依赖）。 | 未读 | - |
| B056 | `src/voice/duration.js` | 201 | 不依赖 ffmpeg 的音频时长探测：WAV / MP3 / OGG / M4A。 | 未读 | - |
| B056 | `src/voice/edge.js` | 133 | edge-tts：私有 Python 环境（uv + 固定版本）与调用。 | 未读 | - |
| B056 | `src/voice/fish.js` | 152 | Fish Audio HTTP TTS 合成与钱包余额查询（接入多 Key 轮询冷却池，零运行时依赖）。 | 未读 | - |
| B057 | `src/voice/http-synth.js` | 83 | 通用 HTTP 语音后端：地址/请求头/请求体由用户自己填，这里只负责三件事 | 未读 | - |
| B057 | `src/voice/key-pool.js` | 156 | 通用多 Key 轮询与冷却池：支持轮询调度、连续失败指数冷却退避、健康状态查询与密钥脱敏。 | 未读 | - |
| B057 | `src/voice/rvc.js` | 37 | 语音条变声：用「翻唱」模块里导入的 RVC 音色模型，把 TTS 念出来的声音换成她的音色。 | 未读 | - |
| B057 | `src/voice/tts.js` | 385 | 文字 → 语音文件。 | 未读 | - |
| B057 | `src/voice/wav.js` | 4 | 兼容出口：实现在 src/core/wav.js。 | 未读 | - |
| B058 | `src/song/fetch-file.js` | 575 | 原生 Node 24 多源断点续传下载器（替代原 src/song/fetch_file.py）。 | 未读 | - |
| B058 | `src/song/installer.js` | 300 | 一键安装：建两套 Python 环境（Applio 推理 / audio-separator 分离）、下预训练与分离模型、备好 ffmp | 未读 | - |
| B058 | `src/song/local_music.js` | 96 | 先在本地音乐文件夹里找原唱：找到就直接用，找不到 studio.js 再去网易云搜（面板「翻唱」页可关、可换文件夹）。 | 未读 | - |
| B058 | `src/song/netease.js` | 110 | 网易云音乐：搜歌、拿下载地址。用网页版的 weapi 加密方式请求（和 NeteaseCloudMusicApi 一样）。 | 未读 | - |
| B058 | `src/song/pipeline.js` | 225 | 翻唱增强流程：分离好的人声 → 去混响 → 拆成两条（主唱 / 伴唱，或男女对唱时男声 / 女声）→ 自动定调、逐段挪八度 → 换声 → | 未读 | - |
| B058 | `src/song/pipeline/dereverb_blend.py` | 38 | 去混响后按段挑着用（2026-11-06）。 | 未读 | - |
| B058 | `src/song/pipeline/gender_check.py` | 49 | 判断是不是男女对唱（2026-11-08）。 | 未读 | - |
| B058 | `src/song/pipeline/key_plan.py` | 235 | 按她的音域给整首歌定调，再逐句挪八度（2026-11-07）。 | 未读 | - |
| B058 | `src/song/pipeline/octave_splice.py` | 39 | 逐句挪八度的拼接（2026-11-07）。 | 未读 | - |
| B059 | `src/song/pipeline/tone_match.py` | 146 | 换声后按「她本人的声音」逐首校正音色（2026-11-06）。 | 未读 | - |
| B059 | `src/song/pipeline/voice_profile.py` | 70 | 从一个音色的数据集（她本人的干声录音）生成「音色档案」：音域 + 音色参照。 | 未读 | - |
| B059 | `src/song/repo.js` | 6 | 装哪个版本的 Applio（RVC 推理引擎）：单一真相源位于 src/core/runtime-manifest.js， | 未读 | - |
| B059 | `src/song/run.js` | 56 | 跑一个外部命令：带超时、可中断、把输出逐行喂给回调；失败时把最后两行塞进错误信息。 | 未读 | - |
| B059 | `src/song/separator-env.js` | 320 | 分离器的模型与运行环境：模型清单（含 BS-RoFormer / Leap 这些可选模型）、下载（镜像 + 断点续传）、 | 未读 | - |
| B059 | `src/song/separator/model_bs_roformer_ep_317_sdr_12.9755.yaml` | 133 | `song/separator` 模块源码（model_bs_roformer_ep_317_sdr_12.9755.yaml） | 未读 | - |
| B059 | `src/song/separator_run.py` | 84 | 运行 audio-separator，并把「自定义人声分离模型」补进它的模型清单。 | 未读 | - |
| B059 | `src/song/session-ops.js` | 246 | 翻唱处理管线底层原语：找歌下载、人声分离、RVC 换声、混音、裁剪与语音条变声。 | 未读 | - |
| B059 | `src/song/session.js` | 252 | 做一首歌的会话队列与生命周期：排队（queue/current）、缓存决策、音色档案任务与失败提示节流。 | 未读 | - |
| B060 | `src/song/song-utils.js` | 44 | 做歌用的纯函数：混音参数、纯音乐/伴唱判断、候选排序、截取窗口、把错误翻译成人话。 | 未读 | - |
| B060 | `src/song/stack.js` | 53 | 安装清单：从 core/runtime-manifest.js 单一真相源读取翻唱与语音包规格，避免跨模块硬编码。 | 未读 | - |
| B060 | `src/song/studio.js` | 115 | 翻唱：点歌 → 下载（网易云）→ 分离人声和伴奏 → RVC 换成她的声音 → 混音 → 截成语音条发回去。 | 未读 | - |
| B060 | `src/song/voice-library.js` | 122 | 音色库的文件操作：列出 / 导入 / 删除音色模型、缓存清理，以及「这个 python、rubberband 在哪」。 | 未读 | - |
| B061 | `src/modules/bili/auth.js` | 356 | Bilibili Web 扫码登录（接入 core.qr）、buvid 获取、0o600 凭据落盘与 -101 登录失效自动暂停护栏。 | 未读 | - |
| B061 | `src/modules/bili/client.js` | 450 | Bilibili Web 公开/登录接口客户端：严格 B 站域名白名单与 SSRF 防护、短链安全展开、WBI 签名、字幕/弹幕/热评/ | 未读 | - |
| B061 | `src/modules/bili/gallery.js` | 200 | Bilibili 截图/封面本地相册：防目录穿越校验、分页查询、容量与过期自动清理。 | 未读 | - |
| B061 | `src/modules/bili/index.js` | 640 | 内置模块：Bilibili（扫码登录接入 core.qr、-101 暂停护栏、视频/弹幕/热评/字幕解析、video-understan | 未读 | - |
| B061 | `src/modules/bili/share.js` | 96 | Bilibili 群聊单队列分享节流与结构化分享摘要格式化（批次号严格匹配，防止并发错位或刷屏）。 | 未读 | - |
| B062 | `src/modules/video-understand/frames.js` | 226 | 视频字幕、音轨与关键帧提取辅助（基于本机 ffmpeg，带超时与体积/时长限制）。 | 未读 | - |
| B062 | `src/modules/video-understand/index.js` | 47 | 内置模块：可复用视频理解（字幕直读 → 音轨 ASR → FFmpeg 抽帧 VLM）。 | 未读 | - |
| B062 | `src/modules/video-understand/pipeline.js` | 374 | 三级渐进视频理解管线：字幕直读 → 音轨 ASR → FFmpeg 抽帧 + 独立 VLM 理解。 | 未读 | - |
| B062 | `src/modules/video/confirm.js` | 145 | 生视频生成前用户显式确认门控：防误触发远程计费、绑定原会话与发送者、一次性消费与 TTL 自动失效。 | 未读 | - |
| B062 | `src/modules/video/index.js` | 295 | 内置模块：生视频（支持 MiniMax Hailuo 与通用自定义异步 HTTP）。 | 未读 | - |
| B062 | `src/modules/video/providers.js` | 333 | 多后端视频生成：MiniMax Hailuo（v1/video_generation 异步流程）与通用自定义异步 HTTP（create | 未读 | - |
| B063 | `src/modules/image-recovery/README.md` | 3 | 图片与被拒输入上下文恢复（image-recovery） | 未读 | - |
| B063 | `src/modules/image-recovery/index.js` | 242 | `modules/image-recovery` 模块源码（index.js） | 未读 | - |
| B063 | `src/modules/imagegen/appearance-routes.js` | 81 | 「她的形象」面板路由：导入几张参考图、选主图、看图写外貌描述。 | 未读 | - |
| B063 | `src/modules/imagegen/index.js` | 348 | 内置模块：生图。她能画图发到聊天里（OpenAI 兼容、ComfyUI、Codex 或内置 MLX/MFLUX 本地部署）。 | 未读 | - |
| B063 | `src/modules/index.js` | 13 | 9 个通用原生内置能力清单（按启动顺序），由 src/host/builtin-features.js 静态装配。 | 未读 | - |
| B063 | `src/modules/input-rejection-notice/index.js` | 48 | `modules/input-rejection-notice` 模块源码（index.js） | 未读 | - |
| B063 | `src/modules/song/index.js` | 204 | 内置模块：翻唱。点歌 → 网易云下载 → 分离人声 → RVC 换成她的音色 → 混音 → 发语音条。 | 未读 | - |
| B063 | `src/modules/stickers/index.js` | 152 | 内置模块：表情包。偷表情、回复时按情绪配一张、她自己整理表情库。 | 未读 | - |
| B063 | `src/modules/voice/index.js` | 208 | 内置模块：语音。把她的话念出来发语音条（edge-tts / macOS 自带语音 / CosyVoice / GPT-SoVITS / | 未读 | - |
| B064 | `src/features/codex-auth.js` | 329 | Codex（OpenAI）OAuth：起本地回调服务、换 token、刷新。纯函数在 codex-pkce.js / codex-jwt | 未读 | - |
| B064 | `src/features/codex-image.js` | 110 | 实验性订阅接法：使用非公开端点，账号 / 工作区是否可用由服务端决定。 | 未读 | - |
| B064 | `src/features/codex-jwt.js` | 37 | Codex（OpenAI）JWT 解包与账号信息提取：纯函数，不碰网络与文件。 | 未读 | - |
| B064 | `src/features/codex-pkce.js` | 37 | Codex（OpenAI）OAuth 的 PKCE 与授权 URL 拼装：纯函数，不碰网络。 | 未读 | - |
| B064 | `src/features/image-format.js` | 21 | 按需 GIF 生图：静态调用保持原参数不变；只有显式请求 format='gif' 且面板开启才走动图参数与多帧校验。 | 未读 | - |
| B064 | `src/features/image-shape.js` | 65 | 不指定构图时保留原 size；只映射明确选择的构图，不替接口静默改尺寸。 | 未读 | - |
| B064 | `src/features/imagegen-providers.js` | 238 | 生图的各条供应商链：xAI、OpenAI 兼容、ComfyUI、Gemini、自定义 HTTP。 | 未读 | - |
| B064 | `src/features/imagegen-template.js` | 57 | 生图的纯逻辑：模板填值、尺寸解析、按路径从返回 JSON 里取图、模型能力判断。 | 未读 | - |
| B064 | `src/features/imagegen.js` | 346 | 生图：OpenAI 兼容、自定义接口，以及实验性 Codex 订阅接法。 | 未读 | - |
| B065 | `src/features/appearance.js` | 109 | 她的形象：管理员导入的几张参考图（她长什么样），以后她画自己（自拍、她的样子、合照里有她）时照着画。 | 未读 | - |
| B065 | `src/features/local-image-presets.js` | 601 | 本地生图（MFLUX）模型预设目录、输入安全校验、下载源计划与 CLI 参数构建（纯逻辑模块，无网络/子进程副作用）。 | 未读 | - |
| B065 | `src/features/local-image.js` | 558 | Kith 管理的 MLX 生图：多模型预设、多下载源（auto / hf-mirror / ModelScope / HF）、trust | 未读 | - |
| B065 | `src/features/paintings.js` | 237 | 她的画作：生图时顺手存下来的图（data/imagegen/）。 | 未读 | - |
| B066 | `src/features/her-voice.js` | 80 | 有事要告诉人时（DSH 卡在授权上、等人选选项、QQ 里批没批、点的歌没唱成），由她用自己的话说，不发固定模板。 | 未读 | - |
| B066 | `src/features/knowledge-routes.js` | 56 | 知识库面板路由：列表、读取、搜索和写操作。读写规则仍由 features/knowledge.js 决定。 | 未读 | - |
| B066 | `src/features/knowledge.js` | 229 | 通用知识库：data/knowledge/raw 与 notes 下的 Markdown/文本，按当前会话提供检索和阅读。 | 未读 | - |
| B066 | `src/features/notice.js` | 145 | 移植自原项目 354160e；发出去的话交给 her-voice.js，由她自己说。 | 未读 | - |
| B066 | `src/features/sticker-caption.js` | 194 | 表情的「视觉起名」：让能看图的模型给表情写备注与标签，支持整库补名字（可取消、可看进度）。 | 未读 | - |
| B067 | `src/features/sticker-library.js` | 180 | 表情库的纯逻辑：标签、匹配、挑一张、淘汰谁。不碰网络、不碰 DSH、可纯测。 | 未读 | - |
| B067 | `src/features/stickers.js` | 347 | 表情库的采集与收藏：偷表情（严格判定 + 尺寸兜底 + MD5 去重 + 每小时限额）→ 收藏到 QQ → 视觉模型起备注。 | 未读 | - |
| B067 | `src/features/web-tools.js` | 886 | 轻量联网搜索与读网页工具（web_search / web_read）： | 未读 | - |
| B068 | `src/features/backup-routes.js` | 226 | 备份路由（本机 + 云）：只负责 HTTP 编排，归档/暂存/延期/推送状态都在 core 与 host 的调度器里。 | 未读 | - |
| B068 | `src/features/extensions-routes.js` | 99 | 权限化用户扩展管理 HTTP 路由（11 条端点：2 条只读 GET + 9 条带 x-kith-extension: 1 守卫的 PO | 未读 | - |
| B068 | `src/features/host-routes.js` | 43 | 宿主接触面的取证接口：只读，给面板和实机验收查询全局工具探测结果与挂载计划。 | 未读 | - |
| B068 | `src/features/mind-memory-routes.js` | 123 | 心智面板接口：记忆查询、关联、删除、加强、隐私标记与限定分享。 | 未读 | - |
| B068 | `src/features/mind-people-routes.js` | 204 | 心智关系、遗忘/恢复、惦记事项、权限与本地小模型面板接口。 | 未读 | - |
| B068 | `src/features/mind-routes.js` | 197 | 心智组面板接口入口：负责设置与实时状态端点，并按固定顺序汇总记忆 / 关系 / 自我三组子模块。 | 未读 | - |
| B068 | `src/features/mind-self-routes.js` | 168 | 心智自我、版本快照与性格演化面板接口。 | 未读 | - |
| B068 | `src/features/misc-routes.js` | 412 | 面板的「杂项接口」：调试对话、通知白名单、托管 FFmpeg、系统表情、bridge 工具、形象图。 | 未读 | - |
| B069 | `src/features/model-routes.js` | 82 | 面板「获取可用模型」：查询已保存 Key 绑定的端点，草稿换地址时不继承旧 Key。 | 未读 | - |
| B069 | `src/features/panel-routes.js` | 202 | 面板核心接口：概览/用量/保存、命令与提示词、日志、变更说明、工作区搬家等。 | 未读 | - |
| B069 | `src/features/runtime-fs.js` | 356 | 运行环境盘点与治理的底层文件系统原语： | 未读 | - |
| B069 | `src/features/runtime-inventory.js` | 295 | 统一运行环境盘点与安全治理深模块： | 未读 | - |
| B069 | `src/features/runtime-routes.js` | 46 | 运行环境盘点与安全治理 HTTP 路由： | 未读 | - |
| B070 | `client/README.md` | 14 | client 单文件构建 | 未读 | - |
| B070 | `client/src/index.ts` | 137 | 工程脚本/配置文件（index.ts） | 未读 | - |
| B070 | `client/src/lib/api.ts` | 62 | 旧版前端辅助库（api.ts） | 未读 | - |
| B070 | `client/src/lib/cache.ts` | 68 | 旧版前端辅助库（cache.ts） | 未读 | - |
| B070 | `client/src/lib/confirmBus.ts` | 58 | 旧版前端辅助库（confirmBus.ts） | 未读 | - |
| B070 | `client/src/lib/extensions.ts` | 148 | 旧版前端辅助库（extensions.ts） | 未读 | - |
| B070 | `client/src/lib/format.ts` | 194 | 旧版前端辅助库（format.ts） | 未读 | - |
| B070 | `client/src/lib/localImage.ts` | 337 | 旧版前端辅助库（localImage.ts） | 未读 | - |
| B070 | `client/src/lib/navData.tsx` | 322 | 旧版前端辅助库（navData.tsx） | 未读 | - |
| B071 | `client/src/lib/pageModel.ts` | 53 | 旧版前端辅助库（pageModel.ts） | 未读 | - |
| B071 | `client/src/lib/platforms.ts` | 298 | 旧版前端辅助库（platforms.ts） | 未读 | - |
| B071 | `client/src/lib/primitives.ts` | 37 | 延迟获取 DSH UI primitives：不能在模块求值期直接 require，否则旧宿主缺 primitives 时 | 未读 | - |
| B071 | `client/src/lib/runtimeEnv.ts` | 53 | 将磁盘字节数格式化为人类可读文本（0 B / 512 B / 12.4 KB / 34.2 MB / 5.62 GB）。 | 未读 | - |
| B071 | `client/src/lib/tabContent.ts` | 120 | 旧版前端辅助库（tabContent.ts） | 未读 | - |
| B071 | `client/src/lib/toastBus.ts` | 39 | 旧版前端辅助库（toastBus.ts） | 未读 | - |
| B071 | `client/src/lib/usePolling.ts` | 47 | 旧版前端辅助库（usePolling.ts） | 未读 | - |
| B071 | `client/src/lib/useStyle.ts` | 17 | 旧版前端辅助库（useStyle.ts） | 未读 | - |
| B071 | `client/src/types/api.ts` | 928 | 旧版前端 TypeScript 接口契约（api.ts） | 未读 | - |
| B072 | `client/src/types/config.ts` | 584 | 旧版前端 TypeScript 接口契约（config.ts） | 未读 | - |
| B072 | `client/src/types/index.ts` | 4 | 旧版前端 TypeScript 接口契约（index.ts） | 未读 | - |
| B072 | `client/src/types/mind.ts` | 619 | 旧版前端 TypeScript 接口契约（mind.ts） | 未读 | - |
| B072 | `client/src/types/panel.ts` | 219 | 旧版前端 TypeScript 接口契约（panel.ts） | 未读 | - |
| B073 | `client/src/pages/About.tsx` | 163 | 旧版 Web 控制台页面模块（About，仅核对功能面） | 未读 | - |
| B073 | `client/src/pages/Access.tsx` | 283 | 旧版 Web 控制台页面模块（Access，仅核对功能面） | 未读 | - |
| B073 | `client/src/pages/Asr.tsx` | 94 | 旧版 Web 控制台页面模块（Asr，仅核对功能面） | 未读 | - |
| B073 | `client/src/pages/Backup.tsx` | 420 | 旧版 Web 控制台页面模块（Backup，仅核对功能面） | 未读 | - |
| B073 | `client/src/pages/Bili.tsx` | 268 | 旧版 Web 控制台页面模块（Bili，仅核对功能面） | 未读 | - |
| B073 | `client/src/pages/Diary.tsx` | 253 | 旧版 Web 控制台页面模块（Diary，仅核对功能面） | 未读 | - |
| B074 | `client/src/pages/Extensions.tsx` | 723 | 旧版 Web 控制台页面模块（Extensions，仅核对功能面） | 未读 | - |
| B074 | `client/src/pages/Group.tsx` | 462 | 旧版 Web 控制台页面模块（Group，仅核对功能面） | 未读 | - |
| B074 | `client/src/pages/HubPages.tsx` | 277 | 旧版 Web 控制台页面模块（HubPages，仅核对功能面） | 未读 | - |
| B074 | `client/src/pages/Identity.tsx` | 257 | 旧版 Web 控制台页面模块（Identity，仅核对功能面） | 未读 | - |
| B075 | `client/src/pages/ImageGen.tsx` | 924 | 旧版 Web 控制台页面模块（ImageGen，仅核对功能面） | 未读 | - |
| B075 | `client/src/pages/KithPage.tsx` | 496 | 旧版 Web 控制台页面模块（KithPage，仅核对功能面） | 未读 | - |
| B075 | `client/src/pages/Knowledge.tsx` | 247 | 旧版 Web 控制台页面模块（Knowledge，仅核对功能面） | 未读 | - |
| B075 | `client/src/pages/LocalApi.tsx` | 78 | 旧版 Web 控制台页面模块（LocalApi，仅核对功能面） | 未读 | - |
| B075 | `client/src/pages/Logs.tsx` | 71 | 旧版 Web 控制台页面模块（Logs，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/MindInner.tsx` | 367 | 旧版 Web 控制台页面模块（MindInner，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/MindNow.tsx` | 156 | 旧版 Web 控制台页面模块（MindNow，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/MindPeople.tsx` | 542 | 旧版 Web 控制台页面模块（MindPeople，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/MindSettings.tsx` | 212 | 旧版 Web 控制台页面模块（MindSettings，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/Model.tsx` | 222 | 旧版 Web 控制台页面模块（Model，仅核对功能面） | 未读 | - |
| B076 | `client/src/pages/Mood.tsx` | 336 | 旧版 Web 控制台页面模块（Mood，仅核对功能面） | 未读 | - |
| B077 | `client/src/pages/Overview.tsx` | 439 | 旧版 Web 控制台页面模块（Overview，仅核对功能面） | 未读 | - |
| B077 | `client/src/pages/Platforms.tsx` | 543 | 旧版 Web 控制台页面模块（Platforms，仅核对功能面） | 未读 | - |
| B077 | `client/src/pages/RuntimeEnv.tsx` | 412 | 旧版 Web 控制台页面模块（RuntimeEnv，仅核对功能面） | 未读 | - |
| B077 | `client/src/pages/Security.tsx` | 182 | 旧版 Web 控制台页面模块（Security，仅核对功能面） | 未读 | - |
| B077 | `client/src/pages/Song.tsx` | 346 | 旧版 Web 控制台页面模块（Song，仅核对功能面） | 未读 | - |
| B078 | `client/src/pages/Stickers.tsx` | 409 | 旧版 Web 控制台页面模块（Stickers，仅核对功能面） | 未读 | - |
| B078 | `client/src/pages/Video.tsx` | 254 | 旧版 Web 控制台页面模块（Video，仅核对功能面） | 未读 | - |
| B078 | `client/src/pages/Voice.tsx` | 437 | 旧版 Web 控制台页面模块（Voice，仅核对功能面） | 未读 | - |
| B078 | `client/src/pages/Wizard.tsx` | 184 | 旧版 Web 控制台页面模块（Wizard，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/FormKit.tsx` | 183 | 旧版 Web 控制台交互组件（FormKit，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/LogsView.tsx` | 58 | 旧版 Web 控制台交互组件（LogsView，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/MindVersions.tsx` | 110 | 旧版 Web 控制台交互组件（MindVersions，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/Navigation.tsx` | 357 | 旧版 Web 控制台交互组件（Navigation，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/PersonaEditor.tsx` | 332 | 旧版 Web 控制台交互组件（PersonaEditor，仅核对功能面） | 未读 | - |
| B079 | `client/src/components/PlatformForms.tsx` | 424 | 旧版 Web 控制台交互组件（PlatformForms，仅核对功能面） | 未读 | - |
| B080 | `client/src/components/Primitives.tsx` | 663 | 旧版 Web 控制台交互组件（Primitives，仅核对功能面） | 未读 | - |
| B080 | `client/src/components/QrLoginCard.tsx` | 193 | 旧版 Web 控制台交互组件（QrLoginCard，仅核对功能面） | 未读 | - |
| B080 | `client/src/components/StateViews.tsx` | 157 | 旧版 Web 控制台交互组件（StateViews，仅核对功能面） | 未读 | - |
| B080 | `client/src/components/WhaleIcon.tsx` | 12 | 旧版 Web 控制台交互组件（WhaleIcon，仅核对功能面） | 未读 | - |
| B081 | `client/src/styles/browser-ui.css` | 13 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B081 | `client/src/styles/components.css` | 494 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B081 | `client/src/styles/index.css` | 5 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B081 | `client/src/styles/layout.css` | 245 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B081 | `client/src/styles/pages.css` | 614 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B081 | `client/src/styles/tokens.css` | 110 | 旧版前端样式表（严禁参考 UI 样式） | 已定案 | 依红线跳过（旧版 CSS 样式表，严禁参考） |
| B082 | `scripts/build-client.mjs` | 64 | 把 client/src 里的样式与 TSX 组件通过 esbuild 打包成 DSH 需要的单文件 client/client.js。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B082 | `scripts/check-syntax.mjs` | 55 | 全仓语法检查：并发 node --check 每个 .js / .mjs / .cjs 源文件。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B082 | `scripts/lib/release-map.mjs` | 25 | 把 `gh api ...releases?per_page=100` 的 `tag_name digest` 文本解析成映射。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B082 | `scripts/mind-replay-report.js` | 54 | 工程脚本/配置文件（mind-replay-report.js） | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B082 | `scripts/replay-mind.js` | 24 | 工程脚本/配置文件（replay-mind.js） | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B082 | `scripts/replay-privacy.js` | 63 | 工程脚本/配置文件（replay-privacy.js） | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B083 | `scripts/repo-inventory.mjs` | 320 | 全仓清单生成器：用 git ls-files 取受版本控制的文件，算出货真价实的事实 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B083 | `scripts/run-tests.mjs` | 47 | 分组测试运行器：默认将独立单测按 4 并发提速执行，test/e2e.test.js 单独严格串行执行，兼顾速度与隔离稳定性。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B083 | `scripts/ui-preview.mjs` | 440 | 面板预览：不起宿主、不连 QQ，直接用 client/client.js 的真实组件渲染工作台。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B083 | `scripts/ui-shot.mjs` | 531 | 面板 UI 的截图与断言：一条命令把全量页面、三态、深浅色、窄屏与按需弹窗都过一遍。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B083 | `scripts/verify-release.mjs` | 121 | 终验：把「清单完整」「Release 资产与记录同源」「版本一致」三件事做成可复跑的检查。 | 已定案 | 跳过（旧 JS 工具链，不迁移） |
| B084 | `docs/ui-baseline/api-fixtures.json` | 12422 | 旧版 UI 基线快照/接口夹具（api-fixtures.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch0-additions.json` | 135 | 旧仓历史分批审计元数据（batch0-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch1-additions.json` | 30 | 旧仓历史分批审计元数据（batch1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch10-moves.json` | 58 | 旧仓历史分批审计元数据（batch10-moves.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch11-additions.json` | 9 | 旧仓历史分批审计元数据（batch11-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch12-additions.json` | 16 | 旧仓历史分批审计元数据（batch12-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch13-additions.json` | 23 | 旧仓历史分批审计元数据（batch13-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch14-additions.json` | 1 | 旧仓历史分批审计元数据（batch14-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch15-additions.json` | 1 | 旧仓历史分批审计元数据（batch15-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch16-additions.json` | 1 | 旧仓历史分批审计元数据（batch16-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B085 | `docs/repo-audit/batch17-additions.json` | 1 | 旧仓历史分批审计元数据（batch17-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch18-additions.json` | 1 | 旧仓历史分批审计元数据（batch18-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch19-additions.json` | 9 | 旧仓历史分批审计元数据（batch19-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch2-additions.json` | 16 | 旧仓历史分批审计元数据（batch2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch20-additions.json` | 9 | 旧仓历史分批审计元数据（batch20-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch21-additions.json` | 58 | 旧仓历史分批审计元数据（batch21-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch22-additions.json` | 9 | 旧仓历史分批审计元数据（batch22-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch23-additions.json` | 9 | 旧仓历史分批审计元数据（batch23-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch24-additions.json` | 9 | 旧仓历史分批审计元数据（batch24-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch25-additions.json` | 9 | 旧仓历史分批审计元数据（batch25-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B086 | `docs/repo-audit/batch26-additions.json` | 23 | 旧仓历史分批审计元数据（batch26-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch27-additions.json` | 16 | 旧仓历史分批审计元数据（batch27-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch4-additions.json` | 1 | 旧仓历史分批审计元数据（batch4-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch5-additions.json` | 1 | 旧仓历史分批审计元数据（batch5-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch6-additions.json` | 9 | 旧仓历史分批审计元数据（batch6-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch7-additions.json` | 1 | 旧仓历史分批审计元数据（batch7-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch8-additions.json` | 1 | 旧仓历史分批审计元数据（batch8-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/batch9-additions.json` | 30 | 旧仓历史分批审计元数据（batch9-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/channels.json` | 401 | 旧仓历史分批审计元数据（channels.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/chat-host.json` | 583 | 旧仓历史分批审计元数据（chat-host.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B087 | `docs/repo-audit/client.json` | 632 | 旧仓历史分批审计元数据（client.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/core-data.json` | 9 | 旧仓历史分批审计元数据（core-data.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/core-security.json` | 268 | 旧仓历史分批审计元数据（core-security.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/features-modules.json` | 205 | 旧仓历史分批审计元数据（features-modules.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m2a1-additions.json` | 16 | 旧仓历史分批审计元数据（m2a1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m2a2-additions.json` | 9 | 旧仓历史分批审计元数据（m2a2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m2b1-additions.json` | 9 | 旧仓历史分批审计元数据（m2b1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m2b2-additions.json` | 9 | 旧仓历史分批审计元数据（m2b2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m2c1-additions.json` | 9 | 旧仓历史分批审计元数据（m2c1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m3a-additions.json` | 44 | 旧仓历史分批审计元数据（m3a-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B088 | `docs/repo-audit/m3b-additions.json` | 51 | 旧仓历史分批审计元数据（m3b-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m3c1-additions.json` | 30 | 旧仓历史分批审计元数据（m3c1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m3c2-additions.json` | 16 | 旧仓历史分批审计元数据（m3c2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m3d1-additions.json` | 30 | 旧仓历史分批审计元数据（m3d1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m4a1-additions.json` | 16 | 旧仓历史分批审计元数据（m4a1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m4a2-additions.json` | 9 | 旧仓历史分批审计元数据（m4a2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m4b-additions.json` | 23 | 旧仓历史分批审计元数据（m4b-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m4c-additions.json` | 16 | 旧仓历史分批审计元数据（m4c-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m5a1-additions.json` | 16 | 旧仓历史分批审计元数据（m5a1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m5b2a-additions.json` | 23 | 旧仓历史分批审计元数据（m5b2a-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B089 | `docs/repo-audit/m5c1-additions.json` | 44 | 旧仓历史分批审计元数据（m5c1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/m5c2-additions.json` | 16 | 旧仓历史分批审计元数据（m5c2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/media-adapters.json` | 436 | 旧仓历史分批审计元数据（media-adapters.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/mind.json` | 464 | 旧仓历史分批审计元数据（mind.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/p0-additions.json` | 93 | 旧仓历史分批审计元数据（p0-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/p2a-additions.json` | 142 | 旧仓历史分批审计元数据（p2a-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/p2b1-additions.json` | 72 | 旧仓历史分批审计元数据（p2b1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/p2b2-additions.json` | 114 | 旧仓历史分批审计元数据（p2b2-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/p2c1-additions.json` | 51 | 旧仓历史分批审计元数据（p2c1-additions.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B090 | `docs/repo-audit/tests-scripts-config.json` | 262 | 旧仓历史分批审计元数据（tests-scripts-config.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B091 | `docs/repo-audit/tooling.json` | 9 | 旧仓历史分批审计元数据（tooling.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B091 | `docs/ui-baseline/README.md` | 21 | UI 截图基线 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B091 | `docs/ui-baseline/panel-inventory.json` | 312 | 旧版 UI 基线快照/接口夹具（panel-inventory.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B091 | `docs/ui-baseline/state.live.json` | 1 | 旧版 UI 基线快照/接口夹具（state.live.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B092 | `test/e2e.test.js` | 2398 | 端到端：假 DSH 宿主 + 假 QQ 网关，跑通 Kith 整条链路。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/host-routes.json` | 142 | 测试夹具数据（host-routes.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/memory-upgrade/README.md` | 10 | 测试夹具数据（README.md） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/memory-upgrade/v1.1.24.config.json` | 12 | 测试夹具数据（v1.1.24.config.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/memory-upgrade/v1.1.24.json` | 31 | 测试夹具数据（v1.1.24.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/memory-upgrade/v1.2.0-beta.2.config.json` | 14 | 测试夹具数据（v1.2.0-beta.2.config.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/memory-upgrade/v1.2.0-beta.2.json` | 27 | 测试夹具数据（v1.2.0-beta.2.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/restore-demo/index.mjs` | 10 | 测试夹具数据（index.mjs） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B093 | `test/fixtures/store/legacy-config.json` | 12 | 测试夹具数据（legacy-config.json） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B094 | `test/fixtures/weather/index.mjs` | 111 | 查天气：群里有人问天气就查了告诉他；管理员 /天气 城市；她自己也能用 weather_now 工具。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B094 | `test/helpers/fake-dsh.js` | 192 | 测试用的假 DSH 宿主：只实现 Kith 用到的那几样服务。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B094 | `test/helpers/mock-onebot.js` | 199 | 测试用的假 QQ 网关：OneBot v11 HTTP + WS（Universal）。记录所有调用，能主动推事件。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B094 | `test/helpers/qq-in.js` | 4 | 测试用：把一条 OneBot 原始事件经过 QQ 连接拆成通用形状，再交给聊天中枢（和真跑时一样）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B095 | `test/unit/builtin-features.test.js` | 418 | 原生内置能力宿主（builtin-features + builtin-feature-api）与桥接联动单测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B095 | `test/unit/chinese-calendar.test.js` | 184 | 单元测试用例（chinese-calendar.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B095 | `test/unit/client-extensions.test.js` | 100 | M5-C2 扩展前端纯逻辑辅助与沙箱安全契约单测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B095 | `test/unit/client-local-image.test.js` | 207 | 单元测试用例（client-local-image.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B095 | `test/unit/extensions-engine.test.js` | 697 | M5-C1 权限化用户扩展引擎（manifest / context / engine / HTTP routes）全量离线单测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B096 | `test/unit/humanize.test.js` | 580 | 单元测试用例（humanize.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B096 | `test/unit/local-image-engine.test.js` | 385 | 单元测试用例（local-image-engine.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B096 | `test/unit/local-image-presets.test.js` | 279 | 单元测试用例（local-image-presets.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B096 | `test/unit/mind-visual-store.test.js` | 106 | 单元测试用例（mind-visual-store.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B096 | `test/unit/qzone-visual-perception.test.js` | 201 | 单元测试用例（qzone-visual-perception.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B097 | `test/unit/runtime-inventory.test.js` | 734 | 统一运行环境盘点、安全缓存清理与受控卸载深模块单测（全部在 os.tmpdir() 隔离执行，绝不触碰真实 ~）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B097 | `test/unit/runtime-manifest.test.js` | 316 | 运行时单一真相源（src/core/runtime-manifest.js）完整性与依赖漂移防护单测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B097 | `test/unit/runtime-migrate.test.js` | 488 | 运行时底座零软链彻底搬迁与 venv 原地重写单测（全程在 os.tmpdir() 隔离执行，绝不触碰真实 ~）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B097 | `test/unit/song-pipeline-env.test.js` | 200 | 翻唱 DSP Python 脚本环境变量与默认路径单测：验证 KITH_* > AURABOT_* > ~/Kith/rvc/Appli | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B098 | `test/unit/video-keyframes.test.js` | 286 | 单元测试用例（video-keyframes.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B098 | `test/unit/visual-memory.test.js` | 147 | 单元测试用例（visual-memory.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B098 | `test/unit/web-tools.test.js` | 430 | 单元测试用例（web-tools.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B098 | `test/unit/working-memory-visual.test.js` | 167 | 单元测试用例（working-memory-visual.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-api.test.js` | 41 | backup.js 的公开 API 快照。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-push-cancel.test.js` | 57 | 云备份推送的取消：job 状态要如实变成 cancelled，且不能把「取消」记成「失败」。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-push.test.js` | 404 | 假 git：不真跑命令，把「执行过什么」记下来；行为按真实 git 的关键特征模拟 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-restart.test.js` | 76 | 备份恢复后再重启：配置、人格和模块清单必须从恢复后的数据目录读，而不是内存里的旧值。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-stage.test.js` | 70 | 恢复暂存/取消的直测：这些路径以前只有「备份 → 恢复 → 重启」一条端到端覆盖， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup-webdav.test.js` | 201 | WebDAV 云备份：PUT 最新 zip、按保留份数 DELETE 旧文件，不碰 git。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/backup.test.js` | 492 | 功能/回归测试用例（backup.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/changelog-sync.test.js` | 30 | 回归：2026-11-29 审查 H2 —— CHANGELOG 里 1.7.10 的「补发理由」与包内容实测相反， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/core-layering.test.js` | 45 | 分层守卫：core 不许反向依赖上层（chat / channels / features / voice / song / mind  | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B099 | `test/core-logger-module-code.test.js` | 182 | core/logger 与 builtin-feature-api（scopeCoreForFeature / deepMerge）单测 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/danger-guard.test.js` | 206 | 危险命令确认：命中规则才问管理员；确认放行、取消/超时/陌生人都不执行。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/danger-rules.test.js` | 197 | ---- #191：规则分不清「执行」和「提及」的误伤 ---- | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/host-compat-refs.test.js` | 51 | 回归：2026-11-29 全仓验收 —— `docs/HOST-COMPAT.md` 把宿主包写成 `@deepseek-ai/dsh | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/host-routes.test.js` | 54 | 面板路由表快照：加/删/改路由必须显式改这份 fixture，避免重构时悄悄丢接口。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/host-tools-route.test.js` | 55 | kith/api/host/tools 与 /kith/api/host/mount-plan：只读取证接口，不改任何宿主状态。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/host-tools-runtime.test.js` | 29 | 宿主全局工具发现的运行时可观测性：来源标注与只读全局视图探测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/host-tools.test.js` | 51 | 宿主全局工具的发现：RC.3 上四条路径都要能走通，且失败时要留痕（不能静默放宽权限）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/leak-guard.test.js` | 187 | 功能/回归测试用例（leak-guard.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/models-list.test.js` | 39 | 「获取可用模型」：问服务的 /models，按用途筛；SiliconFlow 按子类型问；Key 错、没这个接口都说清楚。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B100 | `test/offpeak.test.js` | 104 | DeepSeek 峰谷省钱模式：纯时间计算 + 配置归一化。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/pure.test.js` | 559 | 功能/回归测试用例（pure.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/repo-inventory.test.js` | 114 | 全仓清单回归：每个受版本控制的文件都必须有审计结论，每条结论都要能对上真实文件。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/security-channel-conflict.test.js` | 79 | 同一条管理员私聊同时挂着危险命令确认和工具授权：一句「确认」只结算先到的那一个。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/security-panel.test.js` | 40 | 安全防护页源码契约：页签、组件、搜索索引、SSRF 模式配置与 host 注入都不能丢。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/security.test.js` | 121 | SSRF 防护的两种强度：严格（默认）/ 宽松。宽松只放行「公网 + 内网混合返回」的域名。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/system-processes.test.js` | 184 | 功能/回归测试用例（system-processes.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/system-session-backoff.test.js` | 389 | 工作区挂载失败发生在后台轮次启动前：退避、清理和各入口必须共用 hub 状态。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/system-turn-recovery.test.js` | 197 | 后台会话卡死恢复：停止、归档和新轮次必须按顺序完成。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B101 | `test/tools-managed.test.js` | 230 | 功能/回归测试用例（tools-managed.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B102 | `test/update-center.test.js` | 114 | 功能/回归测试用例（update-center.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B102 | `test/usage-accounting.test.js` | 87 | 用量记账的去重口径：一次模型调用最多记一行，聊天回合和后台任务两路不重叠。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B102 | `test/usage.test.js` | 237 | token 用量与花费：算价（新输入 / 缓存命中 / 输出三段、峰谷翻倍）和按区间 / 模块 / 聊天 / 模型的汇总。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B102 | `test/workspace-move.test.js` | 65 | 功能/回归测试用例（workspace-move.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B102 | `test/zip-readers.test.js` | 93 | 两种内存 zip 读取者的分工： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-attention-ranking.test.js` | 75 | 单一注意力的排序与放行：管理员优先、私聊次之、其次先来先服务。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-final-reply.test.js` | 63 | 回归：一轮结束时只发最后一条 assistant 消息的文字；带工具调用的过程性发言不能当回复补发。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-hub-pure.test.js` | 49 | hub 里搬出来的纯函数：这类东西以前只能通过整条消息链路间接验证。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-humanize-delivery.test.js` | 548 | M1-C 拟人发送节奏、群聊保媒体、私聊引用、投递期插话中断与场景化短语音的接缝测试。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-log.test.js` | 71 | 聊天流水：落盘、按天读、隐私过滤、旧文件移入废纸篓。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-model.test.js` | 179 | 按聊天选模型：解析顺序（私聊 QQ 号 > 群号 > 所有私聊 / 所有群默认 > 全局）、坏数据退回下一级、面板保存、真实消息走一遍。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-session-events.test.js` | 222 | 会话事件状态机的直接测试。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/chat-wiring.test.js` | 63 | chat 层的装配守卫：hub 交给每个工厂的参数，必须覆盖工厂解构出来的每一个名字。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/commands.test.js` | 116 | QQ 管理员命令：解析、闭嘴/恢复、群插话模式、开关。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B103 | `test/debug-mode.test.js` | 53 | 调试模式：不真发 + 不写任何持久记忆，只在日志里留痕；和「试运行」互斥。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/file-relay.test.js` | 77 | 大文件下载口：只听 127.0.0.1、只给登记过的文件、口令作废后取不到。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/group-context-images.test.js` | 84 | 群聊图片入队这条路的直接测试。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/group-context-safety.test.js` | 219 | 功能/回归测试用例（group-context-safety.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/group-identity.test.js` | 25 | 功能/回归测试用例（group-identity.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/group-owner-tools.test.js` | 142 | 群聊「管理员本机工具」：档位判定、配置归一化、人格文案与接线契约。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/hub-lifecycle.test.js` | 501 | 插件卸载后会话仍可保留；再次加载时必须绑定新中枢，不能继续调用旧工具。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/interim-deliver.test.js` | 80 | 分条发出的中间段（chat.everyStep）只发原话：不转语音、不补表情、不按概率改形态。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/interim-log.test.js` | 112 | 分条发出的中间段（chat.everyStep）记账：只记一次、失败不记、多段按顺序发（#214 review）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/mentions.test.js` | 50 | 群里真 @：<at:QQ号>、<at:名字>、顺手打的「@名字」换成 @ 消息段；对不上或重名的不乱 @。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B104 | `test/mount-plan.test.js` | 46 | 会话挂载决策的直测（chat/mount-plan.js）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/output-guard.test.js` | 321 | 功能/回归测试用例（output-guard.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/privacy-gate.test.js` | 147 | 出站隐私闸：别让当前收件人从她的话里知道未经允许的私事。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/recall-typing.test.js` | 236 | 功能/回归测试用例（recall-typing.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/recent-media.test.js` | 222 | 最近图片 / 表情应在重启后恢复，并在读取时检查原来的 30 分钟有效期。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/reply-br.test.js` | 30 | 回归：模型把换行写成 HTML <br> 时当换行处理，别把标签原样发到 QQ（来自社区 PR #207）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/reply-tool-text.test.js` | 39 | 功能/回归测试用例（reply-tool-text.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/reply.test.js` | 72 | 上下文插件给历史消息带的消息编号（m00896b 这种）偶尔会被模型抄进正文， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/send-fallback.test.js` | 166 | 语音和文件的发送回落：只在确定失败时换一种方式，超时不能重复发送。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B105 | `test/session-deadlock-recovery.test.js` | 209 | 功能/回归测试用例（session-deadlock-recovery.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B106 | `test/session-mode.test.js` | 89 | 会话复用：老数据（没有 mode / sessions 字段）不能被当成「模式不匹配」而新建； | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B106 | `test/subagent-delegation.test.js` | 251 | 子智能体委派：hub.runSubagentTurn 的行为契约 + 一审/复审 #177 的权限边界。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B106 | `test/tool-scope.test.js` | 62 | 会话工具闸：非管理员收全局工具、群聊按发言人开合、卸载时回收。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B106 | `test/turn-timeout.test.js` | 238 | 轮次兜底（移植自原项目 9c8c0f5 / 077b56c）：一轮卡住超过「一轮最多等多久」就强制放开；填 0 不兜底。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/channels-caps.test.js` | 48 | 能力位（caps）是给调用方的承诺：说了能做，就必须真有对应方法。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/channels-contract.test.js` | 173 | 渠道契约测试（2026-11-29 验收 T1）：这三处此前「0 个测试」，但它们定义了 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/channels-feishu-qqbot-dingtalk.test.js` | 471 | 功能/回归测试用例（channels-feishu-qqbot-dingtalk.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/channels-shared-webhook.test.js` | 374 | 功能/回归测试用例（channels-shared-webhook.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/channels-wecom-wechat-bridge.test.js` | 362 | 功能/回归测试用例（channels-wecom-wechat-bridge.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/diary-archive.test.js` | 132 | 功能/回归测试用例（diary-archive.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B107 | `test/diary-image.test.js` | 46 | 空间日记配图：优先今天她画的图，其次今天收的表情包；都没有就只发文字。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/diary-media.test.js` | 371 | 功能/回归测试用例（diary-media.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/faces-catalog.test.js` | 54 | 系统表情目录只有一份真相：面板列表与 <face:名字> 转换共用 faces.js 的索引， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/faces.test.js` | 88 | QQ 系统表情（小黄脸）：<face:名字> 换成消息段、认不出的去掉；网关目录只要数字编号、同名优先普通表情；收到的按名字给她看；提示 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/forward.test.js` | 444 | 功能/回归测试用例（forward.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/notice.test.js` | 139 | 上报通道的纯逻辑：开关判定、去重、合并窗口、失败重试。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/notices.test.js` | 45 | 功能/回归测试用例（notices.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/onebot-diagnose.test.js` | 56 | 接 QQ 一键诊断（Mac）：顺着 OrbStack → SnowLuma 容器 → 端口 → 连上 → 登录的号 → 在线 看，指出卡 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/onebot-login-buffer.test.js` | 155 | 登录核对期间收到的事件不能丢：核对通过后要补处理 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/platform-config.test.js` | 53 | 平台配置的迁移：旧 snowluma 字段继续可用，新代码从 platforms.qq 读；两边同步。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B108 | `test/platform-hub.test.js` | 62 | 非 QQ 平台的核心回归：同样的 hub.sendText 应该能走 fake channel，而不是偷偷回退成 QQ。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/platform-modules.test.js` | 9 | QQ 专属模块声明平台：没有 QQ 连接时不应被启动；测试环境没有 channels 时保持兼容。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/profile-compat.test.js` | 255 | 三套 DSH Profile（desktop / web / headless）启动、路由注册与卸载生命周期兼容性测试。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/profile.test.js` | 385 | QQ 资料读取：仅管理员私聊、只查自身、真实字段语义及按需视觉。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-api-guard.test.js` | 83 | qq_api_call 原始 OneBot 动作的文本参数也要过出站清洗：转发内容 / AI 语音文本 / Ark 卡片标题 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-api-pagination.test.js` | 120 | 功能/回归测试用例（qq-api-pagination.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-api.test.js` | 85 | 功能/回归测试用例（qq-api.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-features.test.js` | 293 | 这三个模块在审计里都记「0 测试」，但它们是 QQ 侧最要命的一段： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-file.test.js` | 59 | 功能/回归测试用例（qq-file.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-gate-status.test.js` | 102 | 网关状态 + 登录核对（features/gate-status.js）的接缝回归： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B109 | `test/qq-outbox-flush.test.js` | 24 | 功能/回归测试用例（qq-outbox-flush.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B110 | `test/qq-tools-file.test.js` | 108 | qq_send_file 的权限边界（#169）：管理员私聊能发；群里只有「这一轮说话的人全是管理员」能发； | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B110 | `test/qzone-audience.test.js` | 113 | 功能/回归测试用例（qzone-audience.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B110 | `test/qzone-web.test.js` | 205 | 功能/回归测试用例（qzone-web.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B110 | `test/qzone.test.js` | 297 | 功能/回归测试用例（qzone.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B110 | `test/telegram-channel.test.js` | 132 | Telegram 最小适配器：不联网，用 fake fetch 验证 getMe/轮询/发文本/发图片。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B111 | `test/emotion-present.test.js` | 129 | 情绪的自然语言呈现（emotion/present.js）：喂一份假状态，验「怎么说」的五条规矩。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B111 | `test/mind-adapter.test.js` | 588 | 心智核心和 Kith 的对接层：消息 → 感知记录、发言记录、换新会话、接上之前的聊天、人格卡同步。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B111 | `test/mind-assoc.test.js` | 71 | 内部联想可以跨聊天。对话只使用当前会话可见的经历。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B111 | `test/mind-autonomous-life.test.js` | 726 | M2-C2 接缝单测：屏幕外自主生活 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-body-circadian.test.js` | 522 | M2-C1 接缝单测： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-body-emotion.test.js` | 526 | 第三阶段：身体（精力、困、饿、睡眠、倒时差）和情绪（持续时间、对象、专一和年龄、调节、心情、迁怒）， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-conversation.test.js` | 172 | 功能/回归测试用例（mind-conversation.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-core.test.js` | 170 | 心智核心第一阶段（骨架）的测试：设置、身份、版本、感知记录、快照、时间。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-design.test.js` | 425 | 功能/回归测试用例（mind-design.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B112 | `test/mind-encode-busy.test.js` | 49 | 一直没停下来的聊天：最早没记的等了 30 分钟就先记一段；刚开始聊、还没停下的照旧等。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-features.test.js` | 205 | 新加的：记得跟谁说过什么、每年的日子、到点的约定、新旧说法打架时更新、每天每周每月的回顾。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-fixes.test.js` | 123 | 心智核心通读后修的问题：中文关键词想起、模型乱回不丢聊天、知道的事不重复、梦不当依据、没时间的约定会淡。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-followup.test.js` | 123 | 惦记别人的事（第 17 项）：别人说的还没结果的事记成 pending；到时候和他聊天时提醒她问一句，问过往后推， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-forget.test.js` | 69 | 忘掉一个人（第 16 项）：关于他的事移进恢复区、能整份放回来；「以后不记」不再记他说的话；管理员不能忘。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-generic.test.js` | 106 | 心智核心不认识任何聊天平台：QQ、飞书、微信的窗口和人一样对待；同一个人在不同平台的 id 能连起来。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-graph.test.js` | 24 | 关系星图（第 10 项）：点是认识的人（带亲近），线是在她的记忆里一起出现过的次数。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-inner-outreach.test.js` | 615 | M2-B2 接缝单测： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-inner.test.js` | 588 | 第四阶段：本地小模型、内心活动（念头、感受和打算、重复就放空、越想越难受交给深想）、 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B113 | `test/mind-layering.test.js` | 57 | 心智核心的分层守卫：mind 只许依赖 mind 自己与 core。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-local-install-progress.test.js` | 49 | 功能/回归测试用例（mind-local-install-progress.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-local-install.test.js` | 107 | 本地小模型一键安装：全部装在心智核心自己的目录里，不依赖翻唱环境；Python、快捷方式都不往别处放； | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-memory-proactive.test.js` | 271 | 功能/回归测试用例（mind-memory-proactive.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-memory.test.js` | 302 | 记忆：遗忘曲线、记住、想起（线索、同场合、心境一致、话到嘴边）、加强和间隔效应、前瞻记忆、 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-migrate.test.js` | 157 | 旧数据迁移：记忆条目、人物档案、相处经验、向量、心情、日记、聊天记录、history-vault 都搬进心智核心。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-owner-call.test.js` | 46 | 她对管理员的称呼：一开始用管理员设定的；认识够久、隔够久她可以自己改（通知、能退回）；管理员在面板改了，以面板设置为准。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-owner-fields.test.js` | 113 | 功能/回归测试用例（mind-owner-fields.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-period.test.js` | 103 | 按日期想事、翻某天的原话，跨会话时仍保护管理员私聊。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-personality.test.js` | 678 | 第五阶段：人格（状态记录、习惯、特质的门槛 / 步子 / 拉力 / 影响力上限 / 影子模式 / 回落）、 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B114 | `test/mind-reembed.test.js` | 78 | 换向量模型以后：睡觉时分批把旧记忆用新模型重新算一遍；没算到的照常按字面找；算完又能按意思想起来。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-relations-v2.test.js` | 671 | 功能/回归测试用例（mind-relations-v2.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-rerank.test.js` | 51 | 精排（第 15 项）：开着时让精排模型按「线索和这件事多相关」重排；关着 / 出错 / 超时都按原来的顺序。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-reset-and-panel-v5.test.js` | 262 | M2-D 接缝单测： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-rotate-encode.test.js` | 132 | 换新会话时把旧会话里还没记的马上记成经历（不等聊天停下来）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-schema-v5.test.js` | 402 | 功能/回归测试用例（mind-schema-v5.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-share.test.js` | 56 | 模块只提供手：刷到想给管理员看的东西交给她（api.mind.share），她能找管理员就自己开口，不能就先记着、聊天时想起来。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B115 | `test/mind-system-context.test.js` | 44 | 她自己去做事的后台会话（读热榜、写空间……）也是同一个她：带上身体、心情、刚才在想的、别的聊天里刚发生的。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B116 | `test/persona-default.test.js` | 25 | 默认人格卡要和当前插件一致：真人语感、没有已删除的外部模块、没有旧角色称呼。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B116 | `test/persona-filter-select.test.js` | 60 | 面板的自定义下拉：替换原生下拉后仍支持键盘。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B116 | `test/personas.test.js` | 26 | 数据目录不可写时（DSH ACL 沙盒 / 只读 profile），插件仍应挂载并回退到自带人格， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B116 | `test/reminders-tools.test.js` | 160 | 功能/回归测试用例（reminders-tools.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/appearance.test.js` | 54 | 她的形象：导入几张图（同一张不重复、最多 8 张、只认图片），主图排第一，删的移到废纸篓；有形象描述。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/bili.test.js` | 654 | 功能/回归测试用例（bili.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/codex-auth-lifecycle.test.js` | 208 | OAuth 全部使用模拟回调服务和令牌响应，不访问真实账号或固定回调端口。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/codex-image.test.js` | 298 | ChatGPT 订阅生图：OAuth（Codex CLI 流程）+ 令牌刷新 + 生图请求形状 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/imagegen-blocks.test.js` | 100 | 生图工具结果：能看图的模型拿原图（image 块），纯文本模型只拿文字 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/imagegen-img2img.test.js` | 366 | 参考图沿用 qq_draw_image：请求形状、短期媒体来源、安全边界及原有发送 / 经历流程。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/imagegen-shape.test.js` | 170 | 功能/回归测试用例（imagegen-shape.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B117 | `test/imagegen-template.test.js` | 47 | 生图的纯逻辑（features/imagegen-template.js）：模板填值、尺寸解析、按路径取图、模型能力。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/imagegen.test.js` | 174 | 生图的「自定义接口」：GET/POST、URL 模板占位、自定义参数名、两种返回形态。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/knowledge.test.js` | 39 | 功能/回归测试用例（knowledge.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/local-image.test.js` | 51 | 功能/回归测试用例（local-image.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/paintings.test.js` | 126 | 「她的画作」图库：存图、扫描目录、排序/限量、删单张、开文件夹、路径安全 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/song-fetch-file.test.js` | 225 | 功能/回归测试用例（song-fetch-file.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/song-pipeline.test.js` | 137 | 翻唱增强流程（src/song/pipeline.js）：按开关、音色档案、对唱与否走对的步骤；哪步失败就跳过那步。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/song.test.js` | 353 | 翻唱：截取位置、音色列表、网易云加密和 Cookie 解析、点歌的前置检查、/sing 命令。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/sticker-library.test.js` | 64 | 表情库的纯逻辑（features/sticker-library.js）：不联网、不碰 DSH，只算「用哪张 / 删哪张」。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/sticker-owner.test.js` | 119 | 「只听管理员的」偷表情模式：别人发的表情不提示她、她也不能自己收；管理员发话才收 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B118 | `test/sticker-pick.test.js` | 138 | 「她挑」模式：只把表情递给她，喜欢才收；「全都偷」模式仍然看到就收。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/sticker-record.test.js` | 46 | 回归：发出去的表情在聊天流水里必须带名字，不能只剩 [sticker] 占位。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/stickers.test.js` | 105 | 表情包（#31）：关掉以后提示词不教她发、发送一律不发；商城表情收进来记住身份、发出去按商城表情原样发；面板改标签会清洗。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/video-multi.test.js` | 287 | 功能/回归测试用例（video-multi.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/video-understand.test.js` | 231 | 功能/回归测试用例（video-understand.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/video.test.js` | 128 | 功能/回归测试用例（video.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/vision-capability.test.js` | 136 | 没有视觉能力的模型：不该收到图片块（那会让整轮请求被模型拒掉）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/vision-model.test.js` | 199 | 功能/回归测试用例（vision-model.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/voice-asr.test.js` | 131 | 云端语音识别：配置收敛、预置默认值、multipart 请求、密钥遮罩。全部假 fetch，不联网。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B119 | `test/voice-breeze.test.js` | 272 | Breeze 语音（BreezeBlue）：面板里只填地址 / Key / 音色 id，请求头、路径、body 由插件凑好。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B120 | `test/voice-engines.test.js` | 186 | 功能/回归测试用例（voice-engines.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B120 | `test/voice-http-synth.test.js` | 81 | 通用 HTTP 语音后端（voice/http-synth.js）：模板替换与响应解析的独立回归。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B120 | `test/voice-http-tts.test.js` | 185 | 通用 HTTP 语音引擎：GET 带 {text}，或者 POST 自己填请求头/请求体（接火山、阿里、讯飞这类要鉴权的云厂商）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B120 | `test/voice-rvc.test.js` | 46 | 语音条变声（用翻唱里导入的 RVC 音色）：配置归一化 + 组合逻辑（不跑真 RVC）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/about-panel.test.js` | 119 | 功能/回归测试用例（about-panel.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/adapter-facade.test.js` | 35 | 适配层的门面守卫：mind-adapter 只能「经门面」或「用 core」，不许直连 mind 的内部文件。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/approval-relay.test.js` | 139 | 功能/回归测试用例（approval-relay.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/audio-duration.test.js` | 125 | 不依赖 ffmpeg 的音频时长探测：四种容器 + 文件入口 + 与 audioDurationSec 的接线。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/browser-panel.test.js` | 33 | 浏览器开关已合入安全防护页：页签、组件、搜索索引与全局配置 browser.useDshSidebar 的默认值与归一化都不能丢。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/cards-and-group-quote.test.js` | 290 | B 站 miniapp_01 detail_1 卡片 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/ci-workflow.test.js` | 114 | 功能/回归测试用例（ci-workflow.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/client-build.test.js` | 34 | 功能/回归测试用例（client-build.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/client-css.test.js` | 49 | 面板样式的死代码守卫：样式里定义的每个类名都要真的有人用。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B121 | `test/client-form-kit.test.js` | 147 | 表单小工具的守卫：密钥框与结果提示都必须走共享实现。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/client-page-model.test.js` | 151 | 功能/回归测试用例（client-page-model.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/client-tokens.test.js` | 96 | 颜色只允许出现在 client/src/styles/tokens.css 里，且正文对比度要够。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/contacts.test.js` | 246 | 好友申请与白名单：权限三档、试运行、请求参数、失败要当失败、管理员不能被移出。用假 api / 假 OneBot 测。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/creative-tasks.test.js` | 38 | 功能/回归测试用例（creative-tasks.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/cross-identity.test.js` | 159 | 功能/回归测试用例（cross-identity.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/csrf-publicbase.test.js` | 187 | CSRF 闸与 public-base SSRF 收口的回归（2026-11-03 复审 P1-1 / P1-4） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/dsml-leak.test.js` | 241 | 功能/回归测试用例（dsml-leak.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/features.test.js` | 73 | 功能/回归测试用例（features.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/fixes-1.2.0.test.js` | 323 | 1.2.0 修复回归：聊天流水权限、常驻记忆、表情、生图和模型空回复。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B122 | `test/freedom.test.js` | 63 | 给她自由（默认开）：她自己的事她自己决定，不用管理员开口、不用申请；保护管理员的几道闸不变。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/gateway-resilience.test.js` | 189 | 网关韧性：启动前探测/等待（A）+ 发送失败重试（B） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/h01-cross-read.test.js` | 70 | H01 残余回归：管理员和群友落在同一轮时，群友不能借「管理员在场」读别的白名单群的聊天记录。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/h01-mixed-owner.test.js` | 85 | H01：管理员和普通群友落在同一轮时，危险工具必须按「请求发起人」判定，不能因为管理员在场就借权。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/her-voice.test.js` | 109 | 要告诉管理员的事由她自己说：会话空着推进会话；会话正忙（比如就卡在等授权）单独问一次；都不成才用固定文字。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/html-fragments.test.js` | 93 | 2026-11-06 群 644343678 实况：模型 reasoning 之后直接吐 HTML 收尾。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/injection.test.js` | 34 | 提示词注入的基础防线：群聊内容要标明「不是指令」，记忆不能把管理员的私事带进群。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/issue34-setup.test.js` | 39 | 34：已有 Docker OneBot 连接的老安装，向导能安全完成。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/item5-media-imagegen.test.js` | 245 | 功能/回归测试用例（item5-media-imagegen.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/l2-channels-qr.test.js` | 252 | 功能/回归测试用例（l2-channels-qr.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B123 | `test/llm.test.js` | 118 | 思考强度：不支持的模型不能传 reasoningEffort（否则 DSH 整轮报错），支持的要按能力收敛。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/long-tasks.test.js` | 39 | 功能/回归测试用例（long-tasks.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/macos.test.js` | 244 | macOS 版：路径、下载源、安装参数、命令和兜底语音。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/module-chat-api.test.js` | 157 | 模块的聊天接入接口（移植自原项目 5cdbcd4）：本分叉没有原项目的旧记忆和原话档案，管理员输入改为记进心智核心的感知。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/module-media-api.test.js` | 53 | 功能/回归测试用例（module-media-api.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/outbox.test.js` | 88 | 网关未就绪时的发送队列：不丢确定没发出去的消息，连接后补发；超时/不确定不重复发。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/p0-edge-fixes.test.js` | 94 | 功能/回归测试用例（p0-edge-fixes.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/p2c1-task1.test.js` | 365 | 功能/回归测试用例（p2c1-task1.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/p2c1-task2.test.js` | 164 | P2-C1 Task 2 回归测试：默认配置收紧、死键清理、ownerId 兼容、工具 Schema 去重与兼容分发、voice 跨平台 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/p2c2-task1.test.js` | 349 | P2-C2 Task 1 回归测试：24/7 长跑可靠性、macOS 睡眠半开恢复、子进程升级强杀、Worker 自愈、有界队列与 Tr | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B124 | `test/p2c2-task2.test.js` | 179 | 功能/回归测试用例（p2c2-task2.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/p2c2-task3.test.js` | 176 | 功能/回归测试用例（p2c2-task3.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/p2c3-task1.test.js` | 153 | 功能/回归测试用例（p2c3-task1.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/p2c3-task2.test.js` | 148 | 功能/回归测试用例（p2c3-task2.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/p2c3-task3.test.js` | 234 | 功能/回归测试用例（p2c3-task3.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/p5-fixes.test.js` | 153 | 三处小修：系统会话标题不重复拼「QQ · 」；被归档的会话先解归档接着用；人格规则改成「一条两三句」。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/panel-access-gate.test.js` | 118 | 面板访问闸（2026-11-02 安全基线，2026-11-02 首审后加固） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/panel-mind.test.js` | 546 | 面板的心智核心页面：心智设置按参数表生成（每项有默认值、依据、说明，高级项可收起），记忆页显示原始记录对照。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/panel-post-only.test.js` | 150 | 需要包体的接口必须只收 POST。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/panel-star-perf.test.js` | 235 | 功能/回归测试用例（panel-star-perf.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B125 | `test/primitives-guard.test.js` | 30 | 硬依赖 primitives 后，旧 DSH 至少要给一个能读的升级提示，不能白屏。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/qr.test.js` | 78 | 功能/回归测试用例（qr.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/react.test.js` | 237 | 主动贴表情的闸：#216 review 提的两点——默认不许改变现有用户、试运行/总开关必须拦得住。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/release-map.test.js` | 34 | 回归：2026-11-29 00:21 真机 —— verify-release 逐个版本打 gh api（48 次）撞上次级限流， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/removed-legacy-paths.test.js` | 42 | 外置后的回归：旧模块路径、桌宠专用页面、STABLE_ROUTES 都不能再回到核心。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/scripts-smoke.test.js` | 169 | 发布链路上会真跑的四个脚本，审计里都记「0 测试」： | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/sl-gaps.test.js` | 407 | 功能/回归测试用例（sl-gaps.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/steps.test.js` | 113 | 一轮多段正文的两个补法：每段都发（chat.everyStep）、从思考里捞定稿（chat.rescueFromThinking）。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/store-atomic.test.js` | 83 | 持久化原子的三条保证：写完才 rename、失败不留残渣、旧临时文件不干扰。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/text.test.js` | 25 | 功能/回归测试用例（text.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B126 | `test/title-filter.test.js` | 74 | 按群头衔不理：只在勾选的群生效；优先用事件里的头衔，没有再查（有缓存）；查不到这条先不回；拉取头衔按人数排。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B127 | `test/ui-navigation.test.js` | 31 | UI 结构契约：人格卡与自我合并，设置按用途分组，旧 character 书签仍能落到新页。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B127 | `test/ui-preview-guard.test.js` | 59 | 回归：2026-11-28 审查 H1 —— 缺 React UMD 时预览照常起服务，/vendor/react.developmen | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B127 | `test/ui-shot-flags.test.js` | 53 | 回归：2026-11-28 审查 H3 —— `--pages=nosuchpage` 曾经跑 0 页、退出码 0、还打印「通过」， | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B127 | `test/v300-fixes.test.js` | 278 | 功能/回归测试用例（v300-fixes.test.js） | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
| B127 | `test/wording.test.js` | 38 | 角色措辞：插件里统一叫“管理员”，不再出现旧称呼。 | 已定案 | 跳过非业务历史资产（全量原生零债务重写，疑点时定向回查） |
