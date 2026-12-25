# 原仓功能迁移决策台账（Migration Decisions）

> **最高统筹原则**：**脱离旧仓碎片、立足 macOS 终版架构、联网查最新正式版最优解、以全局系统合理性与高内聚为最高准则，绝不逐条堆补丁。**
> **审计口径**：仅提取功能清单与实战防坑规则，**绝不照搬旧实现与 UI**，所有保留功能须重新联网查最新正式版最优解。
>
> - **脱敏铁律**：本文件一律仅记录旧仓内的相对路径（如 `src/xxx.js`），严禁写入任何本机绝对路径、个人隐私或硬件信息。
> - **状态约束**：**Phase 0 全部收官冻结（Step 2 127/127 批定案 + Step 3 DeepSeek Harness 增量对齐 + Step 4 全局瘦身终审落地）**。

---

## Phase 0 终审全局瘦身裁决（最高效力，覆盖下文历史波次冲突项）

> 以下 5 记瘦身终审裁决具备**最高效力**；下文各波次历史逐批记录予以保留备查，凡与本节冲突者一律以本节终审裁决及新版 `kith_build_blueprint.md` 为准。

### 一、5 记瘦身大刀（彻底删除 / 移出 v1.0）
1. **彻底删除第三方外部插件框架与「7 项插件专项标准」外壳**：不做第三方外部插件动态加载/卸载/热更新/多宿主版本兼容/TOFU 目录指纹/插件中心 UI/独立插件测试套件。仅保留真正实用的轻量解耦：① 极简 Swift `protocol` 内部抽象（`ChannelAdapter` / `LLMProvider` / `AvatarRenderer`）；② 子进程级故障隔离（按需 Python `uv` 生图/翻唱/抠图与 `ffmpeg` 子进程或外部 IM 断连绝不拖垮主守护进程）；③ 前后端分离、配置强校验与安全存储、最小权限隔离直接并入 12 维度通用工程标准。
2. **移出 v1.0（留待未来自研移动端）**：`Hummingbird` Web 运维控制台 + 远程 TLS/Token + 配对二维码 + 设备吊销 + 本地 HTTP 抗 DNS Rebinding / CSRF。**v1.0 无头守护进程 100% 仅走纯本机 Unix Domain Socket（UDS）供 Mac 桌面端直连**，零网络端口暴露面（代码结构保持清晰无头协议分层，为未来自研移动端预留扩展口）。
3. **移出 v1.0（砍掉 8 波扫漏中过度精细的小功能）**：
   - 整套 IM 私聊双向审批中继 / 编号审批 / 双路角色口吻转述 / 8s 合批与撤销告警；
   - 复杂群聊治理细项——**群聊仅保留 3 条硬规矩**：白名单群 + 默认 `@`/点名触发 + 非主人禁写核心画像；
   - FSRS 装忘三级模糊渲染、`toldTo` 复述去重账本、日/周/月分层回顾、4 个额外记忆核对/内省工具、`pendingShares` 48h 暂存、跨新渠道首次交接摘要、TTS→ASR 闭环一键自检、模型 Ping/测速面板、`configOnly` 轻备份区分。
4. **移出 v1.0（归 v1.1）**：SillyTavern 角色卡导入、纯角色卡分享包、人格分节 AI 润色与双版本 Diff。
5. **再次确认长期边界**：QQ 空间与长尾 IM（飞书 / 钉钉 / 企微 / QQ 官方 Bot / 微信）归 v1.1；Bilibili / 抖音刷视频平台无限期搁置；RVC / 本地与云端生视频 / Codex OAuth / 虚拟身体 / 66 情绪 / 闲时意识流彻底废弃。

### 二、v1.0 锁定保留的纯粹 6 大核心支柱
1. **原生 Mac 桌面端 + 2 个平等免公网 IM 渠道（`OneBot v11/Milky` + `Telegram`）+ 24h 纯本机 UDS 无头守护进程**（活人感拆条/防抖/插话中止/撤回轻吐槽/引用/合并转发/后悔药、6 步出站防泄漏与 `thinkingGuard`、4 个应急口令 `/无痕 /暂停 /恢复 /状态`、`BudgetGuard` 每日硬熔断暂停提醒 + DeepSeek 错峰 5 折窗口 + Step 3 精选 3 条防坑）。
2. **四层时间线记忆 + 根治 6 重死因的可控人格演化 + 定时闹钟/随访**（GRDB v7 + `NLTokenizer` FTS5 + `sqlite-vector`/`sqlite-vec` + 纯 Swift 本地向量精排 + `valid_until` 时间线 + 删消息联动清脏记忆 + 1v1 关系要素融入结构化相处动态层 + 成长蓝点与一键时光回滚 + 一键加密搬家备份与 7 天滚动快照）。
3. **100% 纯 Swift 实时语音通话 + 异步语音条**（`mlx-audio-swift` 本地 `Qwen3-ASR/TTS` + `SpeechAnalyzer` + 云端流式 TTS 下一句热切换 + 蓝牙放音/Mac 麦分离路由 + 悬浮胶囊与通话记录卡片 + 零外网记忆预取）。
4. **唯美 Liquid Glass 原生桌面端 + 桌面透明小人**（4 套浅/深高彩预设 + 自由调色板 + WCAG 对比度 + `.xcstrings` 国际化 + 双形态窗口[关主窗切 `.accessory`、悬浮小窗默认失焦收起可图钉] + 温柔卡片式大脑透视抽屉 + 手动框选截屏预览 + 5 槽位 HEVC with Alpha 透明小人 + 默认免下载 Vision/Metal 抠图）。
5. **按需共享 Python `uv` 多模态三件套 + Google Colab + 原生本地短视频理解**（本地 `mflux` + 云端生图 + `google-colab-cli` 远程 GPU 生图；新一代零样本翻唱[双段 RoFormer + `SoulX-Singer`/`YingMusic-SVC` + 5 项 DSP 原语]；高精度视频抠图 `MatAnyone 2` 独立子进程；本地/IM 短视频走 Apple 原生 `AVFoundation` 快路径 + `Qwen3-ASR`）。
6. **三档硬件自适应内存调度（`≤16GB` / `24–36GB` / `≥48GB`）+ 统一模型与外接 SSD 存储中心 + 脱敏诊断包 + 24h 供电感知保活**。

### 三、全量隐形安全/防崩/防重发工程不变式保留说明
- 8 波审计提炼的隐形底层防坑约束（如改 URL 清旧 Key、抗 TOCTOU 备份恢复、SSRF 放行 `198.18.0.0/15` 并拦 IPv6 变种、4096B 静音 WAV 检测、投递四态 `uncertain` 不重试、UTF-16 截断防代理符、APFS 大小写绕过、`setpgid` 强杀进程组、三档动态计算 `mflux` 显存、CJK `isComposing` 防误发、显式三态清密等）全部归档至对应 Phase 的 `docs/specs/` 工程规范，零 UI 负担。

---

## Step 3：DeepSeek Harness（`0.2.2-rc.3 → 0.4.0-alpha.1`）增量对齐终审结论

- **实查版本基线**：`deepseek-ai/deepseek-harness`（`@deepseek-ai/dsh`）截至 2026-12 全部 52 个 Release 均标注为 Pre-release（`latest=0.3.0-rc.4`、`next=0.3.0-rc.5`、`alpha=0.4.0-alpha.1`），强化本仓彻底独立、绝不引入 `dsh` 依赖的战略正确性。
- **全部忽略**：DSH 宿主插件框架、多 Agent/终端/文件/浏览器编码接管、生产力 Agent 工作流、MCP 及外部桥接更新。
- **精选纳入 v1.0 的 3 条纯陪伴向 / 模型兼容 / macOS 原生防坑**：
  1. **DeepSeek 原生视觉与思考强度兼容**：支持 DeepSeek 原生图像输入、长截图按比例缩放防超限与精确图片 Token 估算，以及可配置思考强度参数（按模型能力收敛防 400）。
  2. **自适应上下文压缩与配额降级韧性**：触发上下文超限时支持逐步缩容重试、超长输出触发 `max_tokens` 降档重试、切换小上下文模型时自动摘要压缩防硬崩。
  3. **macOS 原生桌面交互 3 项防坑**：货币符号 `\$` 与 LaTeX 数学公式区分防误渲染、全屏/分屏侧边栏不透明背景防穿帮与 `acceptsFirstMouse` 点击响应、凭据失效精准诊断复位与存在在途后台任务时退出前确认提醒。

---

## 批量跳过归档说明（已获批准，共 49 批 / 349 文件）

- **`B081`（旧版前端样式表，6 文件）**：**已定案（跳过）** — 依绝对红线严禁参考旧版 UI 样式，直接归档不读取。
- **`B082–B083`（旧仓工程构建、回放与验收脚本，11 文件）**：**已定案（跳过）** — 旧 JS/Node 工具链脚本，不迁移。
- **`B003`、`B006`、`B084–B091`、`B092–B127`（共 46 批，332 文件）**：**已定案（跳过）** — 本项目采用全量原生 Swift 零历史债务重写，跳过历史超长变更/验收日志（`CHANGELOG.md`、`docs/ACCEPTANCE-LOG.md`）、旧版 UI 基线夹具与历史分批审计 JSON（`docs/ui-baseline/`、`docs/repo-audit/`）以及旧 JS 测试集与夹具（`test/`）；仅在后续排查特定业务疑点时定向回查。

---

## 决策分类口径（待后续批次启用）

- **保留（全新原生重实现）**：确认纳入 `Kith-server` v1.0 功能范围，须按最新正式版技术栈与 `kith_build_blueprint.md` 规范从零设计实现。
- **延后至 v1.1**：保留需求记录并挂入 v1.1 预留扩展位，v1.0 不实现。
- **废弃 / 剔除**：属于历史宿主耦合（如旧版 DSH 宿主适配）、旧版 Web UI 样式或已被新架构替代的模块，明确不迁移。
- **待拍板（Ask-First）**：存在产品规则、许可协议或架构边界歧义，需暂停并由维护者明确拍板。

---

## 按批次追加记录模板

```markdown
### Bxxx — <模块主题>

- **涉及文件**：`<relative/path/1>`, `<relative/path/2>`
- **提取功能清单**：
  1. ...
- **迁移决策**：
  - [ ] 保留（全新原生重实现） / 延后 v1.1 / 废弃 / 待拍板
- **最新正式版方案与边界备注**：
  - 对应 `kith_build_blueprint.md` 章节：...
  - 需联网核实的最新正式版依赖/API：...
- **待拍板歧义（如有）**：无
```

---

## 批次决策记录

### 波次 1 瘦身定案（`B001–B002`、`B004–B005`、`B007–B020`，共 18 批 / 128 文件）+ `B082–B083`（跳过）

> **核心裁决原则**：**全 IM 平台彻底平等零偏科、严防 v1.0 臃肿**；所有保留项均按 Swift 6 原生最优解全新设计实现，不改架构、不膨胀 UI，不照搬旧实现。

#### 1. 保留进 v1.0（全新 Swift 6 原生最优解重实现）
1. **全链路出站 6 步防泄漏与协议清洗**（`B017: src/security/outbound-clean.js, leak-guard.js, tool-text-guard.js, html-fragments.js`）：System Prompt 复读指纹拦截、系统/时间注入与伪流水剥离、跨会话私密记忆硬拦截、思考标签/伪工具调用剥离、落单 HTML 残片清理、出站字数上限截断与洗空转静默。
2. **0ms 去人机味规则清洗 + `thinkingGuard` + 群聊 `[沉默]`**（`B007: src/persona/personas.js`；`B009: src/core/config-normalize-chat.js`）：仅保留零延迟规则清洗、思考模型纯思考无正文兜底与群聊/非主人 `[沉默]` 机制（主人不可沉默）。
3. **统一渠道能力矩阵（`ChannelCaps`）与跨平台 ID 规范**（`B007: types/kith-channels.d.ts`；`B012: src/core/ids.js`；`B009: src/core/config-normalize.js`）：18 项渠道能力标志、`platform:kind:id` 统一 ID、移除平台时原子清零密钥与登录态，坚持全 IM 平台平等无特判。
4. **L2 外部动作的 IM 私聊双向审批与桌面双端竞态**（`B017: src/security/approval.js, danger.js`；`B019: src/host/safety-lifecycle.js`）：IM 私聊排队确认（自然口吻转述）与桌面弹窗竞态收口；L3 严守红线彻底不对 LLM 开放。
5. **白名单群聊通用防社死阀**（`B012: src/core/group-policy.js, member-filter.js`；`B009: src/core/config-normalize-chat.js`）：机器人头衔过滤、成员 `ignore/observe` 分级、反恶意 `@` 硬上限（主人免疫）、热聊熔断、单群覆写、同屏重名防串人提醒。
6. **4 个极简 IM 应急口令 + 交互防抢话与慢工具安抚**（`B004: docs/DESIGN.md`；`B015: src/core/tasks.js, tools.js`）：仅保留 `/无痕`、`/暂停`、`/恢复`、`/状态` 四个应急口令；私聊 `typing` 顺延防抖；慢工具 >1.5s 自然安抚；群聊取消后台任务校验原发起者鉴权。
7. **角色独立时区与确定性时间段解析**（`B012: src/core/clock.js`）：角色独立 IANA 时区、`04:00` 熬夜逻辑日界线、生日（2/29 兼容）自动长岁、确定性中文口语时间段解析器（服务于四层时间线记忆检索）。
8. **记忆生命周期核心保障**（`B001: README.md`；`B008: types/kith-mind.d.ts`；`B014: src/core/persona-limits.js`）：「全新开养」自动前置快照、删除账本防旧备份复活、`publicSummary` 跨会话脱敏摘要、人格卡字数硬上限。
9. **主人跨平台身份自动归一**（`B001: README.md`；`B005: docs/USER-MANUAL.md`）：确保主人在桌面与各 IM 渠道归属同一实体。
10. **精简多模型路由与容错闭环**（`B012: src/core/chat-model.js`；`B013: src/core/llm.js, input-rejection.js`；`B014: src/core/models-list.js`）：保持「主力脑 + 群聊可选省钱脑 + 1 个备用引擎 + 桌面临时切换胶囊」精简架构；保留独立识图降级代理、第三方 `/models` 自动探测分类、精准区分「敏感图剥图重试」vs「整轮文本拒收禁入记忆」。
11. **模块花费明细账单 + 后台独立日预算 + DeepSeek 错峰 5 折窗口**（`B012: src/core/offpeak.js`；`B015: src/core/tokens.js`；`B016: src/core/usage.js, usage-pricing.js`）：按模块/会话/模型透明账单（含 Prompt Cache 命中统计）、后台反思/演化任务独立每日 Token 软上限与并发预占（绝不抢主聊天额度）、保留 DeepSeek 错峰 5 折窗口调度。
12. **本地 HTTP 安全加固与授权修订号**（`B009: src/core/config.js`；`B018–B019: src/host/http.js, routes.js, web-routes.js`）：本地回环管理面抗 DNS Rebinding（Host 白名单）+ 本地 CSRF 防护 + 管理员身份变更刷新 `ownerAuthorizationRevision` 使在途旧授权失效。
13. **外部插件安全信任模型**（`B008: types/kith-extensions.d.ts`；`B020: src/extensions/*`）：UDS + JSON-RPC 2.0 架构下落地 TOFU SHA-256 目录指纹锁、全局一键 `safeMode` 熔断、原生 SwiftUI 声明式 Settings/Actions 表单。
14. **本地备份生命周期闭环**（`B010–B011: src/core/backup*.js`）：支持 `configOnly` 轻备份、导入只读完整性验包、恢复前自动留底 `pre-restore-*` 并滚动轮转清理。
15. **无头运维与多平台基础设施**（`B014: src/core/qr.js`；`B018–B019: src/host/config-reactions.js, disconnect-alert.js, panel-save.js, web-routes.js`）：配置差量热生效引擎、24h 断线告警补充 HTTPS + HMAC Webhook 与「曾连上+防抖+冷却」状态机、多平台统一扫码会话池。
16. **国内网络加速与受管环境磁盘治理**（`B013: src/core/github-mirror.js`；`B014: src/core/python.js, runtime-manifest.js`；`B015: src/core/tools-managed.js`；`B019: src/host/routes.js`）：GitHub 多镜像自动回退、PyPI/Python 源测速、托管 Apple Silicon 静态 `ffmpeg` 经 SHA-256 与自检原子安装、受管运行环境磁盘占用盘点与安全缓存白名单清理。
17. **三级递进视频理解管线**（`B001: README.md`；`B005: docs/USER-MANUAL.md`；`B016: src/core/video-frames.js`）：字幕直读 → 音轨 ASR → 最后才 FFmpeg 抽帧 VLM，并按内容哈希缓存。
18. **音视频极简体验细节**（`B015: src/core/tags.js`；`B009: src/core/config-normalize-media.js`）：语音条自动剥离 Emoji 补文字防 TTS 朗读符号；翻唱自动副歌截取。
19. **全量 10 条 C 类细颗粒度防坑不变式**（后续固化至 `docs/specs/` 工程约束）：
    - 改服务 `provider`/`baseUrl` 未传新 Key 时强制清旧 Key；映射字典保存整表替换；损坏 JSON 备份 `.broken-<ts>` 抛错不覆盖；新增对外主动能力走 `OPT_IN_ON_UPDATE`。
    - 备份恢复抗 TOCTOU 祖先链 `dev:ino` + `O_NOFOLLOW`；SQLite 在线快照禁打裸 `-wal`/`-shm`、启动开库前整套挪旧 WAL、写事务日志支持断电回滚；**恢复旧备份强制剥离历史远程授权 Token 防重放吊销**；防 Zip Slip/Zip Bomb；搬家禁源软链并校验总数/总字节全等。
    - SSRF **放行代理 Fake-IP `198.18.0.0/15`**、全拦 IPv6 变种（mapped/translated/NAT64/6to4/Teredo/CGNAT）、跨源重定向剥 `Authorization`/`Cookie`、流式字节限容；HTTP 反代 XFF fail-closed 且 IPv6 Host **先剥 `:port` 再剥 `[` `]`**。
    - 出站防泄漏跨段拼合扫描反推原文坐标、清零宽字符、解析平衡括号设 DoS 预算、HTML 残片整行剥空吸附空行、`Authorization: Bearer` 脱敏优先于通用 `key=value`。
    - 审批拒收重连补拉历史消息（`!msg.recovered`）与等待期 TOCTOU 复核；群聊防抖合批必须全员主人（`allOwner`）防群友插句借权限。
    - 音频容器头原生解析时长（不强依赖 `ffmpeg`）+ **4096B 全零采样静音 WAV 检测**降级文字；TTS 清洗 `@昵称(ID)` 避开邮箱并剥纯数字串。
    - 出站投递四态回执（`uncertain` 绝不自动重试）；崩溃恢复区分任务 `interrupted` 与 `unconfirmed` 防重发。
    - 文本截断防孤立 UTF-16 代理符引发 API 400；`reasoningEffort` 被拒去参重试 1 次；纯思考耗尽配额放大 `maxTokens` 重试 1 次；短视频抽帧避首尾黑帧并优雅降级 `[视频]`。
    - macOS APFS 大小写变体软链绕过防线；Python `uv` 设 `UV_PYTHON_PREFERENCE=only-managed` + `truststore` 注入系统根证书 + 半截权重校验；发版批量查 Release 哈希防限流；CI 强检生成物零漂移与双主题 WCAG 对比度。
    - 跨时区夏令时 23h/25h 日计算对齐当地正午 12:00 防偏日。

#### 2. 延后至 v1.1
- **QQ 空间互动全套（含 5 档可见范围防误公开门禁）**（`B012: src/core/qzone-audience.js`）：以独立可选 UDS 插件形态于 v1.1 交付，保障 v1.0 全 IM 平台彻底平等。
- **拟人生物节律、12 种定向情绪复合半衰期、内心日记与后台视觉记忆库**（`B001: README.md`；`B008: types/kith-mind.d.ts`）。
- **原生联网搜索 `web_search` 与 24 节气/农历算法**（`B001: README.md`；`B012: src/core/chinese-calendar.js`）。
- **第 3 层模型二次口语改写与百条自定义屏蔽词 UI**（`B005: docs/USER-MANUAL.md`；`B009: src/core/config-normalize-chat.js`）。
- **复杂 4 级级联模型路由表、多 API Key 冷却池与多云商复杂节假日峰谷表**（`B012: src/core/chat-model.js`；`B016: src/core/usage-pricing.js`）。
- **记忆扩展项**：按联系人「以后不记他」、30 天回收站、`shared_lore`/`life_threads` 独立实体（`B005: docs/USER-MANUAL.md`；`B008: types/kith-mind.d.ts`）。
- **多模态与互动扩展项**：角色多参考图、画完 VLM 自检、最近 6 图/`#1` 短期槽位、表情包收集与顺手贴表情 React、Bilibili 插件、Sparkle 版本检查（`B004: docs/DESIGN.md`；`B009: src/core/config-normalize-media.js`；`B013: src/core/image-info.js`；`B015: src/core/update.js`）。
- **运维与生态扩展项**：其余复杂 IM 管理员命令、`dryRun`/`debug` 模式、多好友跨平台绑定码、WebDAV 定时云备份、Open Bridge 与 QQ 改资料/群管/传话 L2 扩展（`B005: docs/USER-MANUAL.md`；`B011: src/core/backup-webdav.js`；`B013: src/core/bridge.js`；`B018: src/host/backup-schedule.js`）。

#### 3. 彻底废弃
- **云端生视频后端**（`B009: src/core/config-normalize-media.js`）。
- **D 类 7 大历史债务**：
  1. DSH / Cordis 寄生宿主全套耦合（`B002`、`B004`、`B007`、`B013`、`B018–B019`）；
  2. Node.js / React TSX / esbuild / JS 工具链、`Proxy` 隔离壳、`POST_ONLY` 补丁表、`MIND_OFF` 降级壳及 `B082–B083` 旧 JS 脚本；
  3. 进程内 JS 动态扩展模型（`import()`）与 HTML iframe 插件 UI（`B004`、`B008`、`B020`）；
  4. 通用生产力电脑接管残留（`tool-bash`/`tool-fs`/`spawn_teammate`、Windows PowerShell/cmd 危险命令规则，`B007`、`B009`、`B017`）；
  5. Anthropic / Claude 残留条目（旧价目表与旧协议标签硬编码，绝对红线，`B016–B017`）；
  6. 随仓 ONNX/WASM 权重、`CC BY-NC-SA` 默认头像、Python MLX/`edge-tts` venv、GPL `Rubber Band CLI`、BreezeBlue 模拟登录与非公开 Codex 端点（`B001`、`B009`、`B014`）；
  7. Gitee 95MB 分卷强推、旧版配置别名迁移补丁（`snowluma`/`freeWill`/QQ 纯数字硬编码/`win32`）、手写 ZIP32/QR-SVG/线性插值 WAV/JSON 全量账本与旧目录软链迁移（`B009–B012`、`B014–B016`）。

---

### 波次 2 瘦身定案（对话中枢 `B021–B030`，共 10 批 / 79 文件）

> **核心裁决原则**：立足 macOS 终版统一架构与高内聚原则，零新 UI 负担，全 IM 平台平等零偏科。

#### 1. 保留进 v1.0（融入统一架构原生重实现，零新 UI 负担）
1. **投递期插话即刻中止与后台互斥锁**（`B021: deliver-turn.js`；`B022: hub-runtime.js`；`B023: attention.js`；`B030: turn-helpers.js`）：多气泡慢发期收到用户新消息立即 `interruptDelivery` 取消剩余旧气泡；定时随访/主动消息发送前须过 `turnSendLocks` 互斥锁，防插队打散多条回复。
2. **三层确定性自愈状态机与后台轮次单飞退避**（`B026: run-system-turn.js`；`B030: turn-state.js`）：整轮空回无工具补问 1 次、审校判泄密 ≤20s 无工具重写、超时卡死取消后纯文本恢复或轮换会话重试；后台系统轮次单飞互斥 + 指数退避（`[2,5,15,30,60,120]min`）+ 关机快退。
3. **结构层文本守卫与代码块全链路保护**（`B021: hub-pure.js`；`B024: output-guard.js, reply.js, reply-style.js`；`B025: send-text.js`）：含工具调用块的过程旁白直接置空；代码块全程占位保护（防洗 Markdown、防 TTS 念代码、防误展开 `@Decorator`）；连续短串重复 ≥6 次（豁免 base64）复读熔断；用户要求原样复述时豁免口语清洗；洗空强回退原文绝不吞消息。
4. **跨受众隐私版本隔离与撤回原文纯内存即焚**（`B022: hub-runtime.js`；`B023: notify-events.js, on-message.js`；`B024: privacy-cleaning.js`；`B025: send-segments.js, send-voice.js`；`B029: recall-cache.js`）：非主人出站前校验 `audienceRevision` 与私密 10-gram/口令，触密拦截并轮换上下文；重连 outbox 重放复检隐私版本；撤回原文纯内存单次消费即焚、持久化日志绝不落盘。
5. **会话级工具白名单闸门与按轮次全员主人动态开合**（`B027: session-ownership.js`；`B029: privileged-tools.js`；`B030: tool-scope.js`）：工具表未知默认空集全关（fail-closed）；群聊防抖合批一旦混入非主人即收紧高敏工具，且执行入口二次核验发言人。
6. **结构化拆条、合批引用、平台无关真 `@` 与锚点降级**（`B021: deliver-turn.js`；`B023: attention.js`；`B024: reply.js`；`B025: send-text.js`；`B028: mentions.js`）：拆条保持代码块与列表块完整、单轮文本 ≤5 泡、群聊保末尾媒体压缩 ≤3 条与拟真打字节奏；私聊合批编号引用；按群名片最长前缀展开真 `@`（重名不乱 `@`）；过期引用/`@` 锚点确败时剥离重发正文。
7. **出站输入态心跳、显式求语音兜底与应急口令保护**（`B021: deliver-turn.js`；`B023: typing-indicator.js, commands.js`；`B024: reply.js`）：按 `ChannelCaps.typing` 每 15s 续约输入态（6min 硬顶）；识别显式求语音（排除否定词）自动兜底短口语气泡转语音；`/暂停 <分钟>` 持久化到期且 4 个内置应急口令绝对优先防插件劫持。
8. **上下文连贯隐形细节**（`B023: on-message.js`；`B024: reply-journal.js`；`B028: context-notes.js, group-context.js, history-seed.js`）：一次性“读后即删”事件与异处代发备注；新会话/重启首轮经隐私过滤的历史接续；本号手动发言回声入群上下文防串戏；看图纠错 5 分钟窗口自动回捞唯一原图。
9. **多模态与运行态保底**（`B022: hub-runtime.js`；`B025: file-policy.js, send-file.js`；`B026: model-target.js`；`B028: images.js, image-admission.js`）：动图多帧提示防误判静图；多图超限降级保首图（全败退文字）；`reasoningEffort` 按目标模型能力收敛防 400；常驻缓存全有界 LRU 防 24/7 泄漏；非主人本机文件外泄白名单与文件名出站清洗。
10. **全部 5 组 C 类实战防坑细则**（纳入后续 `docs/specs/` 工程约束）：
    - 回合并发 Epoch Token 校验 + `pending*` 双缓冲防元数据踩踏 + `st.text` 含空串覆盖防误发过渡语 + 调工具即清重试 + `flushing` 仅锁装配临界区 + 权限指纹不变保护 Prompt Cache。
    - 出站严格顺序（先洗工具/提示词复读 → 再剥模型特殊 Token → 先识列表块再剥 Markdown → 最后解析 `@mention`/表情段）+ 插件改写二次重洗 + TTS 合成前完成隐私校验 + 异步返回复检 `audienceRevision` + `definiteFailure` 与 `uncertain` 严格分流禁重发。
    - 群聊用 `fed` 标记切新旧（非时间戳）+ 昵称与正文逐行 `\n│ ` 防伪造 + 伪造系统卡片降权 + `withoutImageBlocks` 同步删除前置图片来源标记防看图幻觉 + 识图代理透传来源/防自环/禁执行图内指令 + 合并转发按 `forwardRefKey` 去重懒展开。
    - 引用缓存键 `chatId|replyId` + 绝对时间戳与历史声明；撤回缓存纯内存分桶 + `seq` 防误删；重连 `recovered` 跳命令；内容拒收撤回 `lastInputMessageId` 防毒化；头衔过滤出错保守拦截 5s；`[沉默]` 立即清参与态。
    - 防抖 `maxSec` 硬顶与 `typing` 顺延上限 6s；退避期回灌 `pending`；文件白名单先 `resolvingSymlinksInPath` 防软链逃逸；插件身份由宿主注入；`dispose()` 按确定性顺序清理释放。

#### 2. 延后至 v1.1
- 跨聊天「单一注意力」全局排队与插队（`B023: attention.js`）。
- 群聊便宜模型「秘书闸」（`B023: attention.js`）。
- 推理中实时 `steer` 热插话注入（`B021: hub-push.js`；`B023: attention.js`）。
- 多步工具中途抢先吐泡（`everyStep`/`takeInterim`）、思考区捞稿（`rescueFromThinking`）与 `⟦REPLY⟧` 外框重写回路（`B024: output-guard.js`；`B027: session-events.js`；`B029: steps.js`）。
- 近 6 轮句首防复读 LRU 追踪与 `beforeTurn` 动态自动提档思考深度（`B021: hub-push.js`；`B024: humanize-rules.js`）。
- 大文件回环临时 HTTP 下载中继（`B025: file-relay.js, send-file.js`）。

#### 3. 彻底废弃
- 进程内 JS 回调钩子链（`hooks.*`，`B021/B023`）。
- 虚拟宠物式装死拒回与饥饿播报（`dislikeSilence`、`mind.gate` 睡眠拒回、`replyFeed`、`HUNGER_REPORT`，`B023/B024`）。
- 机器人群内管理角色查询与群管执行（`B028: group-roles.js`）。
- 其余 13 个非应急 IM 斜杠命令、按天 JSONL 流水与 `receiveOwnerMessage` 正则直通桥（`B023/B024`）。
- D 类全部 4 项历史债务：6 个纯兼容 re-export 空壳（`B024/B028/B030`）、DSH/MCP 宿主挂载与子智能体残留（`B021–B022/B026–B028/B030`）、QQ/OneBot 硬编码偏科（`B021–B025/B028–B030`）、散落状态 JSON/`AsyncLocalStorage`/上帝文件与空 `catch {}` 吞错（`B022–B025/B028–B030`）。

---

### 波次 3 瘦身定案（IM 通道 `B031–B041`，共 11 批 / 71 文件）

> **核心裁决原则**：全 IM 平台彻底平等、零单平台偏科、聚焦统一 `KithChannels` 底座与真实协议防坑。

#### 1. 保留进 v1.0（全新 Swift 6 原生最优解重实现）
1. **统一平等底座 `KithChannels` 5 大核心原语**：
   - **多账号实例化 `ChannelAdapter` 协议与单一强类型能力矩阵**（`B031: index.js, manager.js, registry.js`；`B035: contract.js`）：破除单平台单例限制，改为 `channelInstanceId = (platform, accountId)` 1:1 绑定 `character_id`，声明支持即必有实现，缺能力抛 `FeatureUnavailableError` 优雅降级。
   - **三大通用传输驱动**（`B032: ws-client.js, webhook-crypto.js`；`B033–B034`；`B037: transport.js`）：WS 长连（动态 URL/Header、世代号、服务端动态心跳、**macOS 休眠时钟跳变探活**与僵尸踢除）、长轮询游标驱动（代次防重入、仅成功/明确丢弃推游标、启动窗防历史风暴）、Webhook 安全网关（1MB `413`、300s 防重放、定长摘要常量时间比对、毫秒级 200 ACK 异步解耦）。
   - **跨平台共享原语 `ChannelSharedKit`**（`B032: adapter-helpers.js, audio-transcode.js`；`B033–B034`；`B041: qq-file.js`）：单飞 `TokenCache`（提前刷新 + 401/业务过期码主动失效）、双键滑窗去重（`eventId + messageId`）、短期被动回复上下文 `EphemeralReplyContext`、fail-closed 白名单、彻底去 Base64 的 `KithPaths` 临时文件流式 SSRF 媒体管线、魔数嗅探 + 托管 `ffmpeg` 转码降级、平台无关只读文本附件安全读取（白名单/2MB/NUL 嗅探/UTF-8→GB18030/防注入包裹）。
   - **账号核对门禁、三态错误、GRDB Outbox 与双窗补拉 Inbox**（`B035–B037: inbox.js, outbox.js, transport.js`；`B039–B040: gate-status.js, login.js, lifecycle.js, outbound.js, outbox-*.js`）：登录号核对缓冲（上限 200）与 `wrongAccount` 冻结看门狗防错号代回；`transport`/`uncertain`/`business` 三态错误语义；GRDB 持久化 Outbox（先删后发 At-most-once + 分级 TTL + `beforeSend` 屏障 + 5 重冲刷闸）；Inbox 重启 30s / 断连 120s 双窗限并发补拉。
   - **线性防 ReDoS 卡片、有界递归转发、分步链路诊断与统一 `QRAuthProvider`**（`B031: forward-format.js`；`B034: wechat-clawbot`；`B035: cards.js, forward.js, diagnose.js`；`B041: quote.js`）。
2. **v1.0 首批内置 2 个免公网标准平等参考适配器**：
   - **`OneBot v11 / Milky` 通用适配器**（`B035–B037`）：仅含标准消息收发、引用、转发、撤回、拍一拍、输入态、语音；329 条系统表情严格收口适配器内部，零核心偏科。
   - **`Telegram Long-Polling` 适配器**（`B034: telegram/index.js`）：免公网 IP、协议规范，与 OneBot 共享同一套 `KithChannels` 底座验证平等性。
3. **全部 C 类跨平台与各平台协议实机硬坑教训**（纳入后续 `docs/specs/` 工程规范）：
   - 通用：macOS 休眠 WS 跳变主动探活与 `generation + socket === ws` 防竞态；`uncertain` 绝不重试入队与 Outbox 先删后发；SILK 双魔数头/Ogg `OpusHead`/AMR-NB 8kHz 单声道强制参数；长耗时异步 TOCTOU 复查与按 `message_id` 查引用核对 `self_id`/`chatId` 防串线；Webhook 常量时间比对与 `redirect: 'error'`。
   - 分平台留档：Telegram 游标推进与 1024 字 caption 拆条/`multipart` 上传；OneBot 合并转发三形态/NapCat `is_add` 差异/`sub_type === 7` 排除/`join_time > 0` 真成员校验/卡片强弱信号优先级；飞书 PBBP2 先 ACK 再异步拉图/双 ID 去重；钉钉动态 Ticket/`sessionWebhook` TTL 与 `*.dingtalk.com` 白名单/Base64 签名；QQBot `READY` 就绪/`msg_seq` 递增/5min 窗/`op=13` 防签名预言机；企微 32B PKCS#7/5s 快返/HTTP 200 JSON 错包检测；微信 `-14` 停轮询与 `context_token`；QZone 实例串行限速/非标 JS 禁 `eval`/分页防截断。

#### 2. 延后至 v1.1
- **更多官方 IM 渠道适配器**：飞书（PBBP2 WS）、钉钉（Stream）、QQ 官方 Bot（Gateway）、企业微信（公网 HTTPS Webhook）（`B033–B034`）。
- **第三方/自定义外部桥接（统一走独立 UDS + JSON-RPC 2.0 外部插件）**：微信 ClawBot / iLink 与通用外部 Bridge（`B031: bridge/index.js`；`B034: wechat-clawbot/index.js`）。
- **QQ 空间与 QQ 专属扩展全量外置为 v1.1 可选 UDS 插件**：QQ 空间日记/浏览图归档/空间社交互动（`B036–B039/B041`）、QQ 群管（`B039`）、好友/加群审批（`B038`，不含白名单变更）、QQ 资料查改（`B040`）、QQ 收藏/市场表情同步（`B041`）、QQ 专属卡片与跨会话代发（`B041`）。

#### 3. 彻底废弃
- OneBot 裸接口元工具 `qq-api`（110+ 私有动作）与无类型 `call(action, params)` 逃生口（`B031/B040`）。
- 让 LLM 修改系统白名单的 `qq_whitelist` 工具（属 L3 高敏配置，`B038`）。
- 企业微信非标自创 WS 中继模式（`B034`）、双轨重复能力常量 `CAPS + L2_CAPS`（`B031/B033/B034`）、适配器私写明文凭据文件 `clawbot-auth.json`（`B034`）。
- D 类全部 5 项历史债务与旧仓实机协议 Bug：SnowLuma/Docker/`6081`/`ownerQQ`/`botQQ` 单号偏科与 `isLegacyDirectRecord`；全平台 Base64 媒体驻留内存与 `resolveMediaBuffer` 路径穿越漏洞；飞书先处理后 ACK/PBBP2 早退/企微 JSON 当图片/Telegram 漏 SSRF/钉钉 `isInAtList ?? true`/QQBot 丢多附件/微信虚假 `quote` 声明；WS Query 明文 Token、`24×500ms` 轮询重连、同步文件写与空 `catch {}` 吞错；纯兼容空壳与 JS 轮子（`B031–B041`）。

---

### 波次 4 瘦身定案（心智核心 `B042–B051`，共 10 批 / 70 文件）

> **核心裁决原则**：立足 macOS 终版蓝图，彻底砍除虚拟宠物数值仿真与过度工程化，聚焦真正提升日常陪伴体感的记忆/演化硬核底座。

#### 0. 🔍 原仓人格自动更新未触发 6 重代码级根因诊断与新仓根治清单
1. **死绑虚拟身体「整夜入睡→醒来」事件且离线补算静默丢弃 `woke`，核心无轮次计数与内置调度**（`src/mind/index.js:372-386, 399-406`、`src/mind/conversation.js:209-357`、`src/mind/store.js:18-172`、`src/mind-adapter/body.js:240-260`、`src/mind/body/index.js:14, 158-213, 234`、`src/mind-adapter/lifecycle.js:137-138`）：SQLite 无轮次表；离线/Mac 合盖 `≥24h` 走 `advance()` 补算时 `wakeUp()` 返回的 `woke` 被丢弃；午睡/熬夜未入眠均跳过 `mind.sleep()`。
   - **新仓根治**：彻底砍除虚拟作息耦合；GRDB 持久化 `turns_since_evolution` 与 `last_evolved_at`，达 `30–50` 轮且间隔 `≥24h` 即置位待复盘标记，由独立调度器在凌晨低载或空闲期强制执行，离线跨夜重启自动补跑。
2. **证据采集搭车在记忆编码巨型 JSON 请求（`maxTokens=2500`）+ 补记队列显式跳过 + 苛刻校验静默丢弃**（`src/mind/index.js:304-308`、`src/mind/memory/encode-batch.js:65-72, 95-122, 187-191`、`src/mind/personality/index.js:158-206`）：19 项特质基线被标为“可选”挤在同一编码请求里易截断省略；连续 3 次解析失败直接推游标永久跳批；补记队列跳过 `getEncodeExtra()`/`onEncoded()`；`observe()` 强校 1-based 行号、`dir === 'out'` 与英文 `TRAIT_IDS`，稍偏即静默 `continue` 零日志。
   - **新仓根治**：人格复盘与记忆编码彻底解耦，采用独立专用复盘 Prompt + 严格 Structured Output JSON Schema + 可重试队列 + 全链路结构化可观测日志，直接消费已落库对话切片。
3. **五重数值门禁叠加 + 1v1 遭 `ownerInfluenceCap=0.6` 与 `pull=0.65` 双重打折 + `0.14–0.15` 宽档边界才注入 Prompt**（`src/mind/personality/nightly.js:36-64, 91-122`、`src/mind/personality/index.js:230-241`、`src/mind/personality/traits.js:198-206`、`src/mind/params.js:136-156`）：14 天 ≥3 个不同自然日同向证据 + 步进打折剩 `0.006–0.012`/步 + 走一步清空旧证据冷却 3 天 + 跨 `0.14–0.15` 宽档边界才进 Prompt + 14 天无新证据自动回落基线，1v1 需数月才可能现身。
   - **新仓根治**：废除 19 维微步衰减、`ownerInfluenceCap` 暴力压折与 14 天回落反噬；独立复盘直接产出结构化维度增量提案（带单次幅值护栏），新演化即亮「成长印记蓝点」供审阅、锁定与整版回滚。
4. **私聊习惯致命可见性自杀 Bug：`shareable=false` 撞上 `selfPrompt` 硬传 `shareableOnly: true`**（`src/mind/index.js:301, 306, 381-393`、`src/mind/personality/index.js:244-250`、`src/mind/personality/habits.js:154-169`）：所有 1v1 私聊习惯均标 `shareable = false`，但主人私聊调 `selfPrompt({ publicOnly: false })` 竟硬传 `shareableOnly: true`（群聊 `publicOnly: true` 又整行跳过），导致私聊习得习惯双端 100% 永不可见；叠加 2-gram `similar >= 0.5` 碎片化难激活。
   - **新仓根治**：按 `character_id` 物理隔离，1v1 主私聊严禁误用 `shareableOnly` 过滤；习惯合并改由独立复盘 LLM 语义归并。
5. **无共享并发锁 + `sleep.js` 末尾预算饿死 + 水位线无条件前移 + 内存态防重入丢失**（`src/mind-adapter/encoding.js:14-21`、`src/mind/memory/sleep.js:29, 262-317`、`src/mind/memory/embedding-ops.js:27-35`、`src/mind/self/index.js:206-226`、`src/mind/index.js:367-376, 383`、`src/mind-adapter/lifecycle.js:101-118`）：`encodeTick()` 与 `sleep.js` 不共享锁致并发触发 `unchanged() === false` 整批作废；`nightly()` 排在 `encode/reembed/review(≤17)/reconsolidate(≤20)/recompute(≤20)/dream` 最末位遭共用预算饿死并被吞成 `'预算用完'`，且 `sleep.lastAt = now()` 仍无条件前移永久漏失窗口；`updateStory` 另卡 7 天高分阈值；`inferTraits` 仅重试 1 次 15s 失败即永久卡 0.5；内存 `let sleeping = false` 重启丢失。
   - **新仓根治**：所有后台整理/复盘统一经 SQLite 持久化状态机 + 单一串行 Actor 锁调度；人格演化享有**独立水位线与独立预留预算**（受 `BudgetGuard` 显式告警而非静默吞错），优先于低优批量整理。
6. **自主改卡工具 `mind_change_self` 无反思驱动且多重硬拦截**（`src/mind-adapter/tools.js:40, 197-210`、`src/mind/self/index.js:27-37, 104-169`、`src/mind-adapter/inner.js`）：仅挂主人私聊且描述劝阻改动、无后台反思调用通路、命中正则即拒收。
   - **新仓根治**：废弃聊天回合整卡直改工具，全部演化收口至周期独立复盘结构化提案闭环。

#### 1. 保留进 v1.0（融入统一 Swift 6 + GRDB v7 原生架构最优解重实现）
1. **彻底根治人格自动演化的全套新仓机制**（见上 §0，零虚拟作息依赖、独立复盘、独立预算与水位线）。
2. **FSRS-4.5 遗忘曲线 + 三级清晰度渲染 + 软归档与夜间情绪淡化**（`B045: curve.js, forget.js`；`B046: render.js, recall.js`；`B047: strengthen.js`）：按留存率渲染 `clear / vague / tip`，过期事实 `0.6x` 降权保留轨迹。
3. **相对日期自动定锚（引号内豁免）+ `toldTo` 防复读机 + 生日/相识周年提前 3 天提醒**（`B047: text.js, working.js, special.js`）。
4. **约定（`intention`）与牵挂（`pending`）双轨语义 + 核对少量原话防脑补 + 日/周/月分层回顾直出**（`B045: encode-batch.js, followups.js`；`B046: review.js, recall.js`；`B047: special.js, working.js`）：代码层强制主客降级（他人转述降为 `hearsay`）；长时段无线索词直出月/周回顾省 Token。
5. **显式记忆向量去重合并（sim ≥ 0.9）+ 夜间语义提炼 ≥2 自然日双日证据门槛防造谣 + 极简 1–2 跳联想扩散 + 短追问 `contextCue` 补全**（`B042: conversation.js`；`B046: links.js, recall.js, sleep.js`；`B047: working.js`）。
6. **SQLite 损坏自愈留证 + `VACUUM INTO` 快照 + `SAVEPOINT` 嵌套事务 `onRollback` LIFO 内存撤销 + 删记忆级联清除衍生证据/墓碑防复活**（`B042: deletion-log.js`；`B044: store.js, snapshots.js`；`B045: deletion.js`；`B050: habits.js`；`B051: self/index.js`）。
7. **角色卡冷启动维度推导 + 零 LLM `publicPersonaStyle` 对外脱敏提炼 + 仅注入跨档自然变化句**（`B050: personality/index.js`；`B051: self/public-style.js, relations/describe.js`）。
8. **纯内存确定性多日回放测试器 `replayMind`**（`B043: replay.js`）：作为 Swift 端记忆衰减与人格演化的确定性回归测试底座。
9. **1v1 极简关系卡直接融合进 v1.0 结构化「相处动态层」**（`B044: store-v5.js`；`B051: relations/index.js`）：将「互称 / 共同老梗 / 雷区 / 共同瞬间（手改自动锁定）」直接融入既有结构化相处动态层，零新增概念、零新增页面，与可控人格演化浑然一体。
10. **全部 C 类 5 组记忆/存储/演化防坑细则**（纳入后续 `docs/specs/` 工程规范）：
    - 编码防撤回偷渡（LLM 返回落库前重验 `unchanged()`）、活跃群 30min 防饿死、400 敏感拒收标 `skipped` 推游标、读写双向 `sanitizeMemoryGist`、改 `gist` 立即失效旧向量；
    - SQLite 虚拟生成列回放过滤、损坏自愈连带移走 `-wal`/`-shm`、拦 `user_version > SCHEMA_VERSION`、`VACUUM INTO`/关库前 `TRUNCATE` checkpoint、历史分批小事务裁剪、禁 `LIKE` 查平台 ID、禁 UUID `MAX(id)` 缓存版本键；
    - Embedding `401/402/403` 30min 冷却降级 FTS5（换 Key 即清）、4s 超时防卡首字、严格 `(model, dim)` 隔离、泛词降权 `0.25`、500 分块消 N+1、定时提醒禁截断「最近 200 条」、遗忘豁免未到期约定、提醒 `sending → sent / uncertain` 原子锁、`workingMemory` 异步验 `isCurrent()`；
    - 派生记忆完整祖先血缘 fail-closed + 环检测、联想每跳重验可见性、高敏正则先 `NFKC + 去空白与 \p{Cf}`、20min 前后句连坐、**群聊严禁解开私聊心结**且和好继承更严作用域、无来源条目 fail-closed 至私密、`< 2` 字称呼禁全局子串替换、引号括号深度感知拆句、版本回滚前交叉过滤已删经历防复活；
    - （v1.1 情绪/日记防坑留档）禁直灌情绪名与数值、混合情绪防抵消、反思日记禁将脑补当事实入库、预算熔断不扣冷却。

#### 2. 延后至 v1.1
- 轻量化连续情绪余韵（6–8 核心情绪/二维连续态 + 行为语气翻译器，`B048`）。
- 凌晨反思日记 & 夜间做梦（`B045/B048/B049`）。
- 单窗轻量 `visual_memories` 后台视觉记忆库（`B044`）。
- 远端 Reranker 精排与私聊摘录跨群授权分享/撤回工作流（`B045–B046`）。
- 多人群像社会认知引擎（非主人 7 级关系/`tom.knowledge`/`rivalry`/`debt`/`flirts`/30 天衰减）、McAdams 自我故事自传、分场合动态特质微提示（`B050–B051`）。
- 非主人跨平台身份合并/解绑、共现关系星图及后台布局线程、忘掉某人 30 天回收站、旧仓数据导入器（`B042–B043`）。

#### 3. 彻底放弃
- 纯时钟时段微氛围提示（`B048: body/index.js` L429–438）。
- 虚拟身体全套数值仿真（饥饿值/投喂/精力/Borbély 睡眠/强制入睡/午睡/倒时差 7 天补算，`B048`）。
- 66 种情绪大辞典、成人情绪枚举与随机迁怒/疲劳拖慢回复 2.5 倍（`B048`）。
- 全天候闲时意识流轮询 + 16 项需求缺口 + Steel TMT + Rescorla–Wagner 强化学习（`B048–B049`）。
- 记忆再巩固故意篡改/串味（`reconsolidate`，`B046–B047`）。
- BFI-2 19 维学术特质非线性衰减、Sternberg 爱情三角数值化、`traitSteps` 倒推覆写历史表、聊天回合 `mind_change_self` 整卡直改与 2-gram 习惯归并（`B050–B051`）。
- 每轮回复前同步阻塞的 6 维 CPM 评价 + Levelt 计划拆分 + 主回复强套 JSON 壳 + 100+ 学术微参数表（`B042–B043`）。
- D 类全部历史债务：反范式巨型 `episodes.json` 全表扫、`protectedText LIMIT 250` 漏检、`kv` 大 Blob 覆盖、`ORDER BY random()`、JS 内存向量轮子、短词 `LIKE` 扫表、双轨随访并存、巨型惰性闭包胶水与 600+ 行上帝文件、透传空壳与 `Math.random`/空 `catch {}` 吞错（`B042–B051`）。

---

### 波次 5 瘦身定案（心智适配层 `B052–B055`，共 4 批 / 39 文件）+ `B061`（无限期搁置）

#### 1. 波次 5（`B052–B055`）保留进 v1.0（融入统一 Swift 6 原生架构最优解重实现）
1. **显式定时闹钟 / 提醒工具闭环**（`B054: reminder-tools.js, reminders.js`）：与 SQLite 定时随访引擎合一，支持 `+15m`/`30分钟后`/`明天 08:30`/`HH:mm`（已过滚次日）自然语言解析、列表查询、ID/关键词消歧取消与到点 3s 超时秒退兜底模板的口语提醒。
2. **记忆“原话溯源核对”工具 + L0 受众隔离只读内省工具**（`B053: inspection.js`；`B055: tools.js`）：`mind_recall_more` / `mind_read_day`（单次上限 31 天 / 80 句，**主人私聊原话绝对禁止跨窗读取**）；L0 只读内省（`mind_relationship` / `mind_check_self`）按受众降权，群聊/非主人仅查当前说话人极简标签。
3. **非主人入站规则注入硬拦截 + 出站隐私复审双向防线**（`B052: context-text.js`；`B054: privacy.js`；`B055: tools.js`）：`looksLikeRule` 拦截群友向记忆注入长期规矩；`checkOutgoingPrivacy` 仅在存在受限私密候选时触发复审（无候选零开销、8s 超时/非严格 `false` 一律 fail-closed）。
4. **主动搭话防尴尬四件套**（`B054: outreach.js, offers.js`；`B055: self.js, turn-flow.js`）：主动发起允许 `[沉默]` 弃权（不扣日上限/不罚退避）；主人开口立即 `resolveOwnerAbsence` 消解挂起意图；`mustReplyOwner` 防主人发言被静默策略误吞；因勿扰/上限未发出的分享 `pendingShares` 暂存 48h。
5. **跨平台新渠道首聊一次性交接 + IM 编号审批**（`B052: cross-identity.js`；`B054: permission.js`）：首次在新 IM 渠道私聊时 `takeHandoverContext` 一次性衔接过往熟人印象防重复耗 Token；IM 端 L2 审批支持 `同意 #n` / `不同意 #n`（否定词优先匹配防误批）。
6. **全部 C 类 5 组实战防坑细则**（纳入后续 `docs/specs/` 工程规范）：
   - Prompt Cache `carryOver` 以 `lastOutIdx` + `strippedIn` 为界防误删历史短反应；回捞按 `${at}:${dir}:${who}:${body}` 去重且 ≤ 1/3 预算；`beforeTurn` 唯一 `ticket` 守卫（3s 超时）；内部控制标签正则同步剥离未闭合截断尾部；`shouldRotate` 兼顾比例 `[0.1, 0.9]` 与 6h 长静默。
   - 待发原子标记四步落盘（`0o600 tmp -> fsync(fd) -> rename -> fsync(parentDir)`）；`unknown/uncertain` 严禁重启补发且区分 `silent` 与失败；`resetMisses(at)` 忽略 `at < lastMissAt` 的补录旧消息；提醒限提前 ≥10s、≤365 天、单会话 ≤10 / 全局 ≤50，禁非主人跨会话设 `targetChat`。
   - 跨会话读取原话加防注入围栏；关键词消歧多条拒盲删；审批正则否定词优先且 `msg.recovered` 禁触发审批；入站时间取 `min(receivedAt, eventAt)`；改人格卡写盘失败立即回滚 SQLite。
   - 后台模型调用强制超时；编码单飞 `while` 等待后复检态；后台反思快照 `activityVersion` 乐观锁与前台 15s 协作让路；`BudgetGuard` 两阶段预占/按实核销；端侧轻筛选绝不偷调远程计费 API。
   - 向量空间以 `SHA256(endpoint + '\0' + model)` 指纹隔离并验维/范数/L2 归一；模型就绪解析 `model.safetensors.index.json` 验全分片与文件名白名单；端侧加载/卸载维护 `generation` 与在途 `requests` 计数、强制 `HF_HUB_OFFLINE=1`、重负载主动让路；关机幂等 `closing` + `5s` 有界排空。

#### 2. 波次 5 延后至 v1.1
- 本地 Markdown 个人知识库工具（`knowledge_search`/`read`/`note_create`，`B055: tools.js`）。
- 72-bit 高熵多好友自助跨平台绑定码与跨平台派生记忆递归血缘校验（`B052: cross-identity.js`）。
- 17 场景自动思考深度矩阵（`B052: calls.js`）、群聊主动插话每小时上限、跨会话近期余光 `elsewhere`、熟人破冰与贴表情语境硬抑制（`B054–B055`）。

#### 3. 波次 5 彻底废弃
- 心智后台自发定时拉起画图/翻唱（`creativeIdea`）与聊天调用 `mind_want` 驱动内部愿望引擎（`B054–B055`）。
- 隐藏 `<feel>…</feel>` 协议、虚拟投喂识别（`feeding.js`）、睡眠叫醒/扣体力胶水与闲时随机走神调度（`B052–B053`）。
- D 类全部 5 项历史债务：虚拟身体/投喂/66情绪/意识流/16需求 RL 胶水、Python `mlx_lm` 与随仓 ONNX/WASM 嵌入轮子、旧版数据迁移（`migrate.js`/`importLegacySocial`）、单平台 `qq:`/`moduleId` 硬编码与默认角色名残留、全局 `freedom !== false` 越权开关与聊天直改人格卡（`B052–B055`）。

#### 4. Bilibili 与抖音等第三方刷视频平台功能（含 `B061` 全套，5 文件）裁决
- **无限期搁置（既不排入 v1.0，也不排入 v1.1 路线图）**（`B061: src/modules/bili/*`）：彻底规避第三方视频平台反爬、WBI 签名变更与风控维护负担；v1.0 短视频理解与零样本翻唱仅处理用户直接发送或拖入的本地/IM 音视频文件。

---

### 波次 6 瘦身定案（语音/翻唱/视频理解/模块入口 `B056–B060`、`B062–B063`，共 7 批 / 48 文件）

#### 1. 保留进 v1.0（融入统一 Swift 6 + 按需 Python `uv` 架构最优解重实现）
1. **上下文审核毒化自愈与连续拒收告警**（`B063: image-recovery/*, input-rejection-notice/index.js`）：上游因违规图或敏感内容拒收时，仅在 **LLM 投影层** `offload` 问题图或以安全占位替换零输出被拒输入，完整保留原始聊天记录与附件、绝不自动重试；每会话连续拒收 ≥2 次异步向主人告警。
2. **草稿未保存即时试听、TTS→ASR 一键自检与失败拟人洗句**（`B063: voice/index.js, song/index.js`）：改语音配置无需先保存即可合并草稿试听（**切端点严禁沿用旧 Key**）；ASR 一键自检用合成测试句转 16k WAV 实测返回 `{ said, heard, ms }`；异步多模态失败用角色口语播报并过硬正则拦截技术堆栈/Token/路径泄漏。
3. **零 `ffmpeg` 原生音频容器头时长解析 + 静音/HTML 伪装拦截**（`B056: duration.js`；`B057: tts.js`）：纯字节解析 WAV/MP3(ID3v2+VBR)/OGG(Opus 48kHz)/M4A 时长；叠加 4096B 全零采样 WAV 与 200 OK 伪装 HTML 错误页拦截（裸 PCM16 自动封 WAV 头）。
4. **新版零样本翻唱 5 项通用 DSP 与工程原语**（`B058–B060: pipeline.js, dereverb_blend.py, session-ops.js, session.js, song-utils.js, fetch-file.js, voice-library.js`）：
   - 先裁 RMS 能量副歌高潮窗 → 双段 RoFormer + 零样本 SVC（`SoulX-Singer`/`YingMusic-SVC`）→ 片段淡入淡出；
   - 去混响「频谱平坦度逐帧回退」保护（`dereverb_blend`），零 RVC 依赖防 Mel-Band RoFormer 偶发 +15~20 dB 噪点被放大；
   - 分离后人声轨 `volumedetect < -50 dB` 纯音乐早筛门禁；
   - 母带混音 `amix=inputs=2:duration=longest:normalize=0` + 相对 LUFS 响度对齐 + `alimiter=limit=0.95` + `320k`（清唱直出）；
   - 非必选增强步优雅降级、Python 末行单行 JSON 协议、清唱干声槽联动缓存失效、多镜像断点续传与离线拖入 SHA-256 校验。
5. **本地/IM 短视频理解统一走 Apple 原生 `AVFoundation` 快路径**（`B062: video-understand/*`）：
   - 双轨合一：MP4/MOV 优先走 `AVAsset`（零进程测时长）+ `AVAssetImageGenerator`（硬件抽帧 + `appliesPreferredTrackTransform = true` 修正竖屏旋转），仅 MKV/WebM/内嵌字幕回退托管 `ffmpeg`；
   - 护栏固化（`≤100MB` / `≤300s` / 默认 6 帧硬顶 12 帧 / **最长边 ≤768** / 文本早退 ≥8 字 / 软截断 6000 字 / 总超时 45s）+ 帧时间戳锚点 + 未配 ASR 跳过音轨提取；
   - 三项修补：缓存键仅绑视频内容哈希（GRDB LRU 64 条，不绑死 Prompt）、ASR 极短/用户问画面或含视觉指代时补抽 2–4 帧联合送 VLM、静音检测防 Whisper 幻觉“感谢观看”误跳 VLM、完整 `.srt/.vtt/.ass` 清洗。
6. **工具前置探能与通用 L2 审批不变式**（`B062: video/index.js`；`B063: imagegen/index.js, song/index.js`）：耗时任务前先查 `ChannelCaps` 能力防白算；无视觉/禁看成品不回传本地路径；仅命中意图才注入指南；**群聊防抖合批含 `>1` 位不同发言人时拒建 L2 确认单并要求单独发起**。
7. **全部 C 类 4 组实机防坑细则**（纳入后续 `docs/specs/` 工程规范）：
   - 语音：草稿切端点严清旧 Key、4096B 0 采样 WAV 与 HTML 伪装页拦截、豆包 v3 资源 ID 按后缀映射防 `55000000`、ASR/TTS `baseUrl` 自动剥离误贴后缀、固定音色禁混传自由 `instructions`、系统音色探测失败 5min 冷却重试；
   - 翻唱与 Python `uv`：macOS `audio-separator[cpu]` 仍走 MPS、`librosa 1.0` 须显式补装 `audioread`、预缓存 `download_checks.json` 防断网直连 GitHub 卡死、torch 冲突共享 `UV_CACHE_DIR` 拆独立子 venv、**Swift 用 `setpgid` 强杀整组 `-pgid` 防 GB 级 Python 孤儿进程**、4KB 滑动窗口防 tqdm `\r` OOM、每步独立子目录防 stem 碰撞、全量劫持环境变量至 `KithPaths`、单 worker 串行 + 低内存档卸载 MLX 辅助模型 + 10min 失败节流 + 发前复核 `isCurrent()`；
   - 短视频：竖屏 9:16 强制最长边 ≤768、**`ffmpeg` 必加 `-hide_banner -nostdin -protocol_whitelist file`** 与双向字节封顶（帧 4MB/WAV 24MB/stderr 64KB）、无 `Duration` 畸形容器降级 `min(12s, capSec)`、剩余截止时间与取消贯穿全链路、按 `fileHash` 单飞去重 + 全局并发 ≤2 + `BudgetGuard` 前置预检 + `defer` 清理与启动扫孤儿；
   - 上下文与多模态安全：零输出才撤回被拒输入且规划与原子落盘间禁 `await`、禁把原图 Base64 塞入工具返回、checkpoint 重验 `ownerAuthorizationRevision`、云端生图 Prompt 须过 `containsProtectedText` 防隐私外泄。

#### 2. 延后至 v1.1
- 通用多 Key 指数冷却池（维持波次 1 瘦身决议，不进 v1.0，`B056–B057: key-pool.js, fish.js`）。
- 翻唱和声/伴唱拆轨（`bs_roformer_karaoke`）与无伴奏变调的纯八度自动定调（`0 / ±12`）（`B058`）。
- 超长视频（`>300s`）分段章节摘要与场景切换（Scene Change）自适应抽帧（`B062`）。
- 角色多参考图形象库/画作编号图库、表情包库与批量视觉起名、自主创作动机挂钩（`B063`）。

#### 3. 彻底废弃
- 传统训练型 **RVC / Applio / GPL `Rubber Band`** 全家桶及专属后处理（`rvc.js`、`repo.js`、`stack.js`、`voice-library.js` `.pth/.index`、`voice_profile.py`、`tone_match.py`、`key_plan.py` 伴奏移调、`octave_splice.py`、`gender_check.py`、`convertSpeech`、`voiceConverters`、`AURABOT_*`，`B057–B060`, `B063`）。
- 本地与云端 **生视频全套**（MiniMax Hailuo、自定义异步生视频、4 帧自检与宽松确认词门控，`B062: video/*`）。
- 过时语音/灰产/搜歌爬虫：`edge-tts` 私有 venv、BreezeBlue 灰产登录领额度、网易云 `netease.js` 爬虫、`local_music.js` 全盘扫歌、`.no-vocals.json`、Codex 生图 OAuth、Pollinations 中文转译特判与旧 `BUILTINS`（含已搁置 `bili`）（`B056–B060`, `B063`）。
- 旧仓工程债务：双轨重复抽帧代码、散落 `~/Kith/rvc` 与 `.Trash` 路径、同步非原子 JSON 缓存、Base64 帧驻留内存、`wav.js` 空壳、DSH `speechToText`/OneBot 专属自检、`ffmpeg -i` 靠退出码 1 测时长与空 `catch {}` 吞错（`B056–B060`, `B062–B063`）。

---

### 波次 7 瘦身定案（特性层 `B064–B069`，共 6 批 / 34 文件）

#### 1. 保留进 v1.0（融入统一 Swift 6 原生架构最优解重实现）
1. **云端生图防幻觉与厂商兼容细节**（`B064: imagegen.js, imagegen-providers.js, image-shape.js`）：模型无视觉/未自看时显式禁止按提示词瞎编画面细节；火山方舟 Seedream 显式 `watermark: false` 关默认水印；OpenAI 兼容端点 400 拒收 `response_format`/`image_size` 时动态剥参重试；按宽高比优先对齐厂商离散尺寸。
2. **双路角色口吻转述与桌面即时撤回防过时告警**（`B066: her-voice.js, notice.js`）：空闲走主会话、会话正忙（如等 L2 确认防死锁）切独立短问并校验 `must` 关键词（缺失重试 1 次、再败退模板）；突发告警 8s 合批（上限 8 条），用户在桌面处理完后即时 `cancel(id)` 撤回缓冲防手机收到过时审批提醒。
3. **本地 `mflux` 系统证书注入、国内双源回退与参考图安全降级**（`B065: local-image-presets.js, local-image.js`）：注入 `truststore` 复用 macOS 系统根证书解决代理 SSL 断连；`hf-mirror`/ModelScope 自动回退；非编辑模型收到参考图安全降级为文生图并记日志。
4. **4 项高频刚需运维/审阅闭环**（`B068–B069: mind-self-routes.js, mind-memory-routes.js, misc-routes.js, model-routes.js`）：
   - 模型连通性 Ping 延迟与首字测速；
   - 人格快照双版本 Diff + 范围清理非钉选旧版 + 成长蓝点已读确认；
   - 向量索引回填进度查询 + 单条记忆仅主人私聊锁；
   - 人格卡分节 AI 润色预览（传入他节标题防串写，仅返预览不自动保存）。
5. **全部 C 类 5 组实战防坑细则**（纳入后续 `docs/specs/` 工程规范）：
   - 本地 `mflux` 必带 `--low-ram` 并**按三档硬件内存（`≤16GB` / `24–36GB` / `≥48GB`）动态计算 `--mlx-cache-limit-gb`**（严禁写死 4GB），严格串行队列（上限 4），`--prompt=${prompt}` 等号传参防选项注入，宽高对齐 32 倍数，下载设 `HF_HUB_DISABLE_XET=1` + 锁 `revision`，推理强制 `HF_HUB_OFFLINE=1`，每预设挂 `licenseUrl` 接许可弹窗；
   - 云端生图命中违禁审核强制 `fallbackable = false` 禁走备用链，CDN 下载超时放宽至 **120s**（20MB 上限 + 真实 `image/*` 校验），**Gemini 改用 `x-goog-api-key` 头**（禁用 `?key=` Query），`resolveDrawImage` 禁接模型传入任意路径/URL；
   - `web_read` 补齐 **GBK/GB18030 中文编码探测**与 **Apple 原生 `PDFKit`**（加体积/页数/字数软截断），逐跳重定向校验真实 IP，O(N) 线性清洗配等长 ASCII 小写与拦截 `0xD800–0xDFFF` 代理区码点，外文用**每次随机 Nonce 围栏**防 Prompt 注入并做会话限流；
   - 运行环境盘点与防误删：macOS APFS 大小写不敏感路径护栏 + 硬封个人目录与核心数据/模型权重 + 逐段 `lstat`/`realpath` 双保险 + `rm` 前二次复核 `pyvenv.cfg` 与忙碌锁 + `mutating` 全局互斥 + `dev:ino` 硬链与嵌套路径去重 + **`scanEpoch` 版本号**防旧扫描覆盖清理后新态；
   - 运维/REST 接口：草稿切 `baseUrl` 拉 `/models` 仅归一化端点一致才复用旧 Key，高危写操作强制 POST + 自定义头守卫 + `confirm === true`，禁删当前启用人格，头像上传按解码字节（5MB）+ 魔数双检，人格回滚同步落盘防库卡分裂。

#### 2. 延后至 v1.1
- `ComfyUI` 工作流直连、自定义 HTTP 模板生图、按需多帧 GIF 生图（`B064`）。
- 本地多 LoRA 挂载与自定义模型路径（`B065`）。

#### 3. 彻底废弃
- Codex OAuth 非公开端点生图与明文 Token（`B064`）。
- Gemini `?key=` URL Query 传密钥、写死 `--mlx-cache-limit-gb 4` 与 `1024` 上限、散落 `<HOME>/Kith/imagegen` / `.dsh/qwen-studio` / 系统 `tmpdir()`、5 套碎片 Python venv 拓扑（`B064–B065`, `B069`）。
- DSH 宿主探针（`host-routes.js`）与工作区审批开关（`notice.js`）、QQ 单平台专属路由（`/onebot/*`/头衔/OrbStack）、拟人投喂/哄睡接口、手写 Node 路由胶水与空 `catch {}` 吞错（`B066`, `B068–B069`）。

---

### 波次 8 收官定案（旧版前端纯业务交互扫漏 `B070–B080`，共 11 批 / 62 文件）

> **核心裁决原则**：零参考旧版 UI 样式/布局/React 实现，仅提取极轻交互防呆与契约防坑沉淀至原生 SwiftUI + ViewModel 层。

#### 1. 保留进 v1.0（融入原生 SwiftUI + ViewModel 顺手内置，零新增页面）
1. **B1–B6 极轻交互防呆细节**：
   - **输入与保存防呆**（`B070/B071/B075`）：CJK 输入法组字态回车拦截（`isComposing`）防选词误发；`⌘S` 保存持写锁并递增状态修订号防止后台轮询覆写未保存草稿；窗口不可见自动暂停轮询、切回补拉；超小额费用（`< 0.01`）保留 4 位有效小数防误显 `0.00`。
   - **60 秒冷启动防呆**（`B078: Wizard.tsx`）：初始化前直接提供「从备份恢复」直达入口；账号预校验要求 Bot 号与主人号均合法且**不可相同**；检测到已有可用且身份匹配的连接时一键跳过剩余引导。
   - **人格分节编辑保护**（`B070/B079: PersonaEditor.tsx`）：开场段锁定不可删/不可移；分节标题剥离 `【】\n` 与零宽字符（`\u200B–\u200D\uFEFF`）；存在未决 AI 润色对比节时硬拦截「保存」；当前启用人格隐藏「删除」；本地草稿先与服务端比对不同才提示恢复。
   - **渠道与群聊防呆**（`B074/B077: Platforms.tsx, Group.tsx`）：新增渠道未保存前无痕「取消添加」；移除平台先登出远端并明确声明**保留白名单与记忆**；群成员屏蔽名单前置禁止添加主人本人。
   - **高危操作并发与自救防呆**（`B070/B073/B077/B079–B080`）：全局确认单活（新确认自动取消旧未决态）+ 异步期禁用防连点；导入备份遇未完成 `deferredSessions` 追加覆盖警告；运行环境 `busy` 禁修复/卸载、空缓存 `0 B` 禁清理；按日清理结束日自动 `+1 天 00:00` 覆盖当日全天；崩溃自动复位至首页防重启崩溃死循环。
   - **部署前自动保存 & 诊断日志增强**（`B075/B078`）：本地生图部署/试画前若草稿未保存自动先保存；语音试听明确提示草稿仅试听生效；新版运维/诊断日志补齐关键词搜索与导出能力。
2. **C1–C3 前后端契约防坑细则**（纳入 `docs/specs/`）：
   - **显式三态密钥**：原生表单提供「保持不变 / 覆写新值 / 明确清除（`null`）」三态，移除平台必须显式提交 `null` 清密。
   - **修复旧前端 4 个真实 Bug**：向导自测经单次参数放行严禁篡改持久化 `dryRun`；二次确认取消必须立即 `return`；扫码登录改为单一 Actor/Task 串行状态机（刷新前取消旧会话、终态停轮询防双触发 `onLoggedIn`）；切换角色即时 flush 草稿防丢末次输入 + 硬校验 `keepRatio < triggerRatio`。
   - **契约去硬编码与防乱序**：筛选/分页/轮询使用递增请求序号 + `Cancellation` 丢弃过期回包（取消错静默）；写接口附来源校验头并禁缓存；后端直接返回 `hasMore`/`nextCursor` 与日志单调 `seqId`；前端同源做路径/扩展 ID 安全前置校验并杜绝未知平台 ID 落入错误默认分支。

#### 2. 彻底废弃
- 旧版 React/TSX/esbuild/DSH 前端全量 **62 个文件**（`B070–B080`）：含 `@deepseek-ai/dsh-client-ui-primitives`、`0.2.2-rc.3` 门禁、`slots` 注入、`localStorage` 散落状态、DOM/FileReader/MutationObserver 与 `setTimeout` 轮询、18 条 `LEGACY_TAB_MAP` 旧路由、QQ-only 冷启动、硬编码 `~/Kith/*` 与默认名、外链资源、超标上帝文件与硬编码中文文案。

---

## Step 2 全仓盘点收官总表（127 / 127 批，885 / 885 文件 100% 定案）

| 波次 / 归档类别 | 批次范围 | 批次数 | 文件数 | 最终状态 | 核心裁决去向 |
| :--- | :--- | ---: | ---: | :--- | :--- |
| 获批跳过：旧版 CSS | `B081` | 1 | 6 | 已定案 | 依红线绝对跳过（严禁参考旧 UI 样式） |
| 获批跳过：旧 JS 脚本与历史日志/基线/测试 | `B003`、`B006`、`B082–B127` | 48 | 343 | 已定案 | 全量原生零债务重写，跳过非业务历史资产 |
| 无限期搁置：第三方刷视频平台 | `B061` | 1 | 5 | 已定案 | Bilibili/抖音等无限期搁置（不入 v1.0/v1.1） |
| 波次 1：文档、契约、核心、安全、宿主、扩展 | `B001–B002`、`B004–B005`、`B007–B020` | 18 | 128 | 已定案 | 保留极轻底座+10组防坑；QQ空间归v1.1插件；清DSH/Claude/JS栈 |
| 波次 2：对话中枢 | `B021–B030` | 10 | 79 | 已定案 | 保留9项极轻底座+5组防坑；弃虚拟宠物装死/群管/DSH/QQ偏科 |
| 波次 3：多渠道 IM 网关 | `B031–B041` | 11 | 71 | 已定案 | 统一`KithChannels`+v1.0内置OneBot/Telegram；余渠道与QQ专属归v1.1插件 |
| 波次 4：心智核心（+人格演化6根因诊断） | `B042–B051` | 10 | 70 | 已定案 | 根治人格演化6死因+FSRS/定锚/1v1关系卡融入相处层；彻底弃虚拟身体/66情绪/RL |
| 波次 5：心智适配层 | `B052–B055` | 4 | 39 | 已定案 | 留显式闹钟/原话核对/双向防注入隐私/防尴尬主动/编号审批；弃Python MLX/ONNX |
| 波次 6：语音、翻唱、视频理解与模块入口 | `B056–B060`、`B062–B063` | 7 | 48 | 已定案 | 留毒化自愈/零样本翻唱5项DSP/原生AVFoundation短视频快路径；弃RVC/生视频/爬虫 |
| 波次 7：生图、网页抓取、运行环境与路由 | `B064–B069` | 6 | 34 | 已定案 | 留三档动态mflux/120s拉图/web_read补GBK与PDFKit/APFS防误删；弃Codex/5套venv |
| 波次 8：旧版前端纯业务交互扫漏 | `B070–B080` | 11 | 62 | 已定案 | 留B1–B6极轻交互防呆与三态密钥/单通道扫码契约；全量废弃React/DSH前端 |
| **总计** | **`B001–B127`** | **127** | **885** | **100% 已定案** | **`未读 = 0`、`讨论中 = 0`、100% 脱敏收官** |
