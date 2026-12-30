# Third-Party Notices

## 许可证声明

- `Kith-server` 项目自身原创源代码、文档与原创资源遵循仓库根目录 `LICENSE` 文件中的 **`MIT + No Capture License (MITNC-1.1)`**（SPDX 标识：`LicenseRef-MITNC-1.1`）。
- **`MITNC-1.1` 不覆盖、不替代任何第三方组件、开源库、预训练模型权重或外部可执行工具原有的上游许可证。** 使用、分发或二次开发第三方组件时，须独立遵守其各自上游许可证条款。
- **静态链接红线**：本项目严格禁止将任何 **GPL / AGPL** 许可的代码或库以静态链接或合入主二进制的方式引入 SwiftPM Target 或主应用产物。涉及上游 LGPL / GPL 的外部工具（如 `ffmpeg`）仅允许作为独立外部子进程通过参数数组隔离调用，并严格保留上游版权与源码获取声明。

---

## 一、默认商用友好核心组件清单（SwiftPM / 纯 Swift 实时核心）

以下为本项目纯 Swift 常驻核心的精确锁版开源依赖登记表（严禁引入任何 `alpha`/`beta`/`rc`/`nightly` 预览版）：

| 组件名称 | 锁定正式版本 | 用途定位 | 集成方式 | 上游许可证 | 备注 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `ml-explore/mlx-swift` | `0.33.1` | Apple Silicon 端侧张量与 Metal 加速引擎 | SwiftPM | MIT | MLX 全家桶统一锁版基线 |
| `ml-explore/mlx-swift-lm` | `3.33.0` | 端侧大语言与轻量多模态辅助模型推理 | SwiftPM | MIT | 精确对齐 `mlx-swift 0.33.1` |
| `Neywa-Labs/mlx-audio-swift` | `v0.2.2` | 端侧语音识别（ASR）与语音合成（TTS） | SwiftPM | MIT | 精确对齐 `mlx-swift 0.33.1` |
| `groue/GRDB.swift` | `v7.12.1` | SQLite 结构化持久化、FTS5 与顺序 Migration | SwiftPM | MIT | 全量参数化查询防 SQL 注入 |
| `asg017/sqlite-vec` | `v0.1.9` (`e9f598ab`) | 本地嵌入式 Float32 向量余弦检索扩展（最终实机选定） | 静态 C 合并目标（`Sources/CSQLiteVec` + GRDB `prepareDatabase` 连接级 `sqlite3_vec_init`） | MIT OR Apache-2.0 | 规避 macOS 系统 `libsqlite3` 禁用 `sqlite3_load_extension` / 弃用 `sqlite3_auto_extension` 与 `.app/Contents/Frameworks` 硬编码路径摩擦 |
| `sqliteai/sqlite-vector` | `1.2.0` | 原评估主选向量扩展（已弃用，未接入） | 未引入 | Apache-2.0 | 实测其 Swift 包硬编码 `.app/Contents/Frameworks/vector.framework` 且依赖 macOS 系统 SQLite 缺失的 `sqlite3_load_extension` |

### SwiftPM 传递依赖与内嵌组件（与 `Package.resolved` 15 项精确锁版 100% 对账）

以下全部 11 项传递依赖均由上述 4 个直连 SwiftPM 包拉入，全部精确锁定稳定正式版（0 预览版、0 GPL/AGPL 静态链接）：

| `Package.resolved` Identity | 上游仓库 | 锁定正式版本 | 上游许可证 | 备注 |
| :--- | :--- | :--- | :--- | :--- |
| `eventsource` | `mattt/EventSource` | `1.6.1` | MIT | `swift-huggingface` 传递依赖 |
| `swift-asn1` | `apple/swift-asn1` | `1.8.1` | Apache-2.0（含 Swift Runtime Library Exception） | `swift-crypto` 传递依赖 |
| `swift-collections` | `apple/swift-collections` | `1.7.8` | Apache-2.0（含 Swift Runtime Library Exception） | MLX / Transformers 集合数据结构传递依赖 |
| `swift-crypto` | `apple/swift-crypto` | `4.5.2` | Apache-2.0（含 Swift Runtime Library Exception） | `swift-transformers` / `mlx-swift-lm` 传递依赖 |
| `swift-huggingface` | `huggingface/swift-huggingface` | `1.0.2` | Apache-2.0 | `mlx-swift-lm` / `mlx-audio-swift` 模型拉取元数据传递依赖 |
| `swift-jinja` | `huggingface/swift-jinja` | `3.4.0` | Apache-2.0 | `swift-transformers` 对话模板引擎传递依赖 |
| `swift-numerics` | `apple/swift-numerics` | `1.1.1` | Apache-2.0（含 Swift Runtime Library Exception） | `mlx-swift` 数值类型传递依赖 |
| `swift-syntax` | `swiftlang/swift-syntax` | `603.0.2` | Apache-2.0（含 Swift Runtime Library Exception） | 编译期 Swift 宏传递依赖 |
| `swift-transformers` | `huggingface/swift-transformers` | `1.4.0` | Apache-2.0 | `mlx-swift-lm` / `mlx-audio-swift` 分词器传递依赖 |
| `yyjson` | `ibireme/yyjson` | `0.13.0` | MIT | `mlx-swift-lm` 高性能 JSON C 传递依赖 |
| `zstd` | `facebook/zstd` | `1.6.0` | BSD-3-Clause（双许可中选用 BSD-3-Clause，零 GPL 静态链接） | `mlx-swift` / 模型权重压缩传递依赖 |

---

## 二、按需外部下载与独立进程隔离组件清单

以下组件**不包含**在核心代码仓库或默认安装包中，均采用**桌面端显式确认按需下载 + 独立子进程隔离**方式运行；涉及非商用或受限上游许可的模型在首次下载/启用前，须由用户在桌面端显式阅读并确认上游许可证条款：

| 组件 / 模型名称 | 基线版本 | 用途定位 | 分发与隔离方式 | 上游许可证 | 合规边界约束 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `astral-sh/uv` | `0.14.0` | 托管 Python 与 5 槽任务级独立子 venv 管理器（`venv-mflux`/`venv-sep`/`venv-svc`/`venv-colab`/`venv-matanyone2`） | 按需外部独立二进制（绝不捆绑入库或静态链接），经 `ProcessGroupRunner`（`setpgid`）与 `KithPaths` 环境变量劫持隔离调用 | Apache-2.0 OR MIT | 共享 `UV_CACHE_DIR`（`<KITH_ROOT>/cache/uv`）与 `UV_PYTHON_INSTALL_DIR`（`<KITH_ROOT>/runtime/uv/python`），锁死 `UV_PYTHON_PREFERENCE=only-managed` / `UV_NO_CONFIG=1` 与 `uv.lock` 零预览门禁，严禁污染宿主目录 |
| `mflux` | `0.25.0` | Apple Silicon 本地 MLX 图像生成引擎 | 按需 `uv` 子 venv（`Python 3.14.11`）独立子进程 | MIT | 严禁 IM 端静默下载；强制 `--low-ram`、三档动态 `--mlx-cache-limit-gb`、`HF_HUB_OFFLINE=1` 与 `truststore` 隔离 |
| `FLUX 3 Image Klein` | 上游官方版 | 进阶本地图像生成模型权重 | 按需外部下载，不入仓库 | 上游专属/非商业或特定权重许可（以官方页为准） | 首次启用前桌面端强制许可确认弹窗 |
| `Qwen-Image 2.1` | 上游官方版 | 进阶本地图像生成与编辑模型权重 | 按需外部下载，不入仓库 | 上游 Qwen 模型许可（以官方页为准） | 首次启用前桌面端强制许可确认弹窗 |
| `google-colab-cli` | `0.8.1` | Google Colab 远程 GPU 生图卸载工具 | 按需 `uv` 子 venv（`Python 3.14.11`）独立子进程（绝不捆绑入库，经 `-pgid` 回收） | Apache-2.0 | 仅经用户授权后触发远程执行；正常结束、报错或取消均无条件销毁远端 VM 防费用泄漏 |
| `audio-separator` | `0.49.2` | 翻唱双段 RoFormer 人声/伴奏/混响分离 | 按需 `uv` 子 venv（`Python 3.14.11`）独立子进程 | MIT | 仅作为独立子进程运行 |
| `Soul-AILab/SoulX-Singer` | 上游锁 Commit | 零样本歌声转换（SVC 模式） | 按需 `uv` 子 venv（`Python 3.12.16` 兼容隔离）独立子进程 | Apache-2.0 | 不入仓库；与现代栈子 venv 隔离防依赖冲突 |
| `GiantAILab/YingMusic-SVC` | 上游锁 Commit | 零样本歌声转换（SVC 备选引擎） | 按需 `uv` 子 venv（`Python 3.12.16` 兼容隔离）独立子进程 | MIT | 不入仓库；与现代栈子 venv 隔离防依赖冲突 |
| `pq-yang/MatAnyone2` | `v1.0.0` | 进阶高精度视频/人像透明通道抠图 | 按需 `uv` 独立子 venv 与独立子进程 | **S-Lab License 1.0（仅限非商用）** | **非商用许可**；首次启用前桌面端强制弹窗确认 |
| `FFmpeg` | `9.1 "Gauss"` | 唯一托管外部音视频编解码与格式转换二进制 | 外部独立二进制，SHA-256 校验原子安装，参数数组调用 | LGPL-2.1+ / GPL-2.0+（视构建配置） | **严禁静态链接进入任何 Swift Target**；保留上游版权声明 |

---

## 三、维护规范

每当新增、升级或移除任何第三方 SwiftPM 依赖、Python 包、预训练模型权重或外部二进制工具时，必须在**同一 Commit** 中更新本文件，确保开源合规信息持续准确可追溯。
