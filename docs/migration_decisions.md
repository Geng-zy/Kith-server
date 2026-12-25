# 原仓功能迁移决策台账（Migration Decisions）

> **最高原则**：仅提取功能清单，**绝不照搬旧实现与 UI**，所有保留功能须重新联网查最新正式版最优解。
>
> - **脱敏铁律**：本文件一律仅记录旧仓内的相对路径（如 `src/xxx.js`），严禁写入任何本机绝对路径、个人隐私或硬件信息。
> - **状态约束**：当前为 Phase 0 / Step 2（波次 1 与 49 批非业务资产已定案，波次 2 精读完毕待拍板）。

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
