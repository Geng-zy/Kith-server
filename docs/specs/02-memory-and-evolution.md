# Phase 2 细化技术规格书：四层时间线记忆、可控人格演化与定时随访（`Step 11 – Step 16`）

> 本文档指导 Phase 2（`Step 11 – Step 16`，归属 `KithMemory` 模块及 `KithMemoryTests`）的 Swift 6 + GRDB v7 原生编码实现。所有代码须严格遵守 `AGENTS.md` 红线（Swift 6 严格并发零警告、单文件 `≤ 400–500` 行、全量参数化 SQL、零虚拟宠物仿真历史债务、公开仓库 100% 脱敏）。

---

## 1. 模块职责边界与目录规划

`KithMemory` 仅依赖 `KithCore`（及 `GRDB.swift 7.12.1`、向量引擎与 Apple `NaturalLanguage`），**严禁反向依赖 `KithAI` / `KithChannels` / `KithDaemon`**。所有需要外部模型推理或端侧 Embedding 的能力一律经极简 `Sendable` 协议注入，保证 `KithMemoryTests` 可脱离网络 100% 确定性运行：

```text
Sources/KithMemory/
├── Storage/     # Step 11: CharacterDatabaseStore、Migrations、OwnerCardStore、VectorIndexBackend
├── Retrieval/   # Step 12: NLTokenizerFTS、HybridRetriever、TimelineParser、VoicePrefetcher
├── Ingestion/   # Step 13: MemoryIngestor、PrivacyGuard、RegretCascadeCleaner、IncognitoController
├── Evolution/   # Step 14: PersonalityEvolutionEngine、SnapshotRollback、ReplayMindHarness
├── Schedule/    # Step 15: ScheduledTaskStore、ReminderTimeParser、FollowupScheduler
└── Backup/      # Step 16: RollingSnapshotManager、EncryptedMigrationArchive、FreshStartService
```

---

## 2. Step 11 — GRDB v7 隔离库、`NLTokenizer` FTS5 与向量引擎实机选型

### 2.1 角色物理隔库与持久化韧性
- **角色物理隔离**：每个角色独占 `<KITH_ROOT>/data/characters/<char_id>/kith.sqlite`（所有路径均经 `KithPaths.characterDirectory(for:)` + `PathGuard` 校验）；可选共享主人基础名片存 `<KITH_ROOT>/data/shared/owner_card.json`；角色新建支持写入「共同回忆」种子记忆（`layer = 'seed'`）。
- **连接配置与迁移守卫**：
  - 打开数据库强制设置：`PRAGMA journal_mode = WAL;`、`PRAGMA synchronous = NORMAL;`、`PRAGMA foreign_keys = ON;`、`PRAGMA busy_timeout = 5000;`；
  - 使用 GRDB `DatabaseMigrator` 编写严格顺序迁移（`v1_initial_schema` 起步，已发布迁移永不原地篡改）；
  - **防降级写坏**：开库前先读取 `PRAGMA user_version`；若 `user_version > currentSchemaVersion`，立即拒绝打开并抛出 `KithDomainError(code: .storagePersistenceFailure)`，绝不执行降级写入；
  - **损坏自愈留证**：打开或完整性探测捕获 `SQLITE_CORRUPT (11)` / `SQLITE_NOTADB (26)` 时，**将 `kith.sqlite`、`kith.sqlite-wal`、`kith.sqlite-shm` 三件套整体原子移名**为同目录 `kith.sqlite.broken-<unix_ts>`（保留取证），随后新建干净空库并写一条脱敏 `warning` 日志。

### 2.2 `NLTokenizer` FTS5 与向量引擎实机选型预案
- **`NaturalLanguage.NLTokenizer` 驱动 FTS5**：写入与检索统一经 `NLTokenizer(unit: .word)` 将中英文混合文本切分为空格分隔词元写入 `segmented_text` 列，并同步至 `memory_facts_fts` 虚表（`tokenize = 'unicode61 remove_diacritics 2'`）配合 `bm25()` 排序；严禁对平台 ID 或大表正文执行无索引 `LIKE '%...%'` 全表扫。
- **单接口向量引擎抽象（`VectorIndexBackend: Sendable`）与 Step 11b 实机定型结论**：
  - **实机验证与最终选型（已定案采用 `asg017/sqlite-vec v0.1.9` 纯 C 静态编入）**：实机核验确认两点硬摩擦——① `sqliteai/sqlite-vector 1.2.0` 的 `packages/swift/vector.swift` 硬编码 `Bundle.main.bundlePath + "/Contents/Frameworks/vector.framework/vector"` 并依赖 `sqlite3_load_extension`；② macOS 系统 `/usr/lib/libsqlite3.dylib`（`GRDB.swift 7.12.1` 默认链接）编译期已关闭 `SQLITE_OMIT_LOAD_EXTENSION`（`sqlite3_load_extension == False`），且实机调用 `sqlite3_auto_extension` 返回 `SQLITE_MISUSE (21)`（Apple 平台已弃用进程全局自动扩展）。因此依原定预案果断切换并锁定纯 C 静态合并目标 `Sources/CSQLiteVec`（`asg017/sqlite-vec v0.1.9`，MIT/Apache-2.0，`SQLITE_CORE` + `SQLITE_VEC_STATIC`），通过 GRDB `Configuration.prepareDatabase` 对每条 reader/writer 连接显式调用 `sqlite3_vec_init`，直接对同表 `memory_facts.embedding` 执行原生 IEEE-754 Float32 `vec_distance_cosine`（零 `UINT8` 量化崩塌、零外部 dylib 路径依赖、零 Hardened Runtime 摩擦、自动继承 `ON DELETE CASCADE`）。

```swift
public protocol VectorIndexBackend: Sendable {
    var engineName: String { get }
    func prepareDatabase(_ db: Database) throws
    func upsertEmbedding(in db: Database, factID: String, vector: [Float], spaceHash: String) throws
    func deleteEmbedding(in db: Database, factID: String) throws
    func searchCosine(
        in db: Database,
        characterID: String,
        queryVector: [Float],
        spaceHash: String,
        allowedScopes: [String],
        limit: Int
    ) throws -> [VectorSearchMatch]
}
```

### 2.3 规范化核心表 Schema（9 张核心表 + 1 张 FTS5 虚表，零巨型 JSON Blob）

```sql
-- 1. 全渠道共享时间线原话账本
CREATE TABLE messages (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    channel_entity_id TEXT NOT NULL,
    sender_id TEXT NOT NULL,
    is_from_owner INTEGER NOT NULL CHECK (is_from_owner IN (0, 1)),
    direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),
    body TEXT NOT NULL,
    is_recalled INTEGER NOT NULL DEFAULT 0,
    is_incognito INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE INDEX idx_messages_char_time ON messages(character_id, created_at DESC);

-- 2. 四层时间线记忆事实 + 同表向量存储
CREATE TABLE memory_facts (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    layer TEXT NOT NULL CHECK (layer IN ('episodic', 'semantic', 'seed', 'relation')),
    subject TEXT NOT NULL CHECK (subject IN ('owner', 'self', 'third_party')),
    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
    gist TEXT NOT NULL,
    public_summary TEXT,
    segmented_text TEXT NOT NULL,
    source_message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
    valid_from INTEGER NOT NULL,
    valid_until INTEGER,                 -- NULL = 当前有效；非 NULL = 保留历史轨迹
    importance REAL NOT NULL DEFAULT 0.5,
    evidence_days INTEGER NOT NULL DEFAULT 1,
    embedding BLOB,                      -- IEEE-754 Float32 L2-normalized
    embedding_space_hash TEXT,           -- SHA256(endpoint + '\0' + model)
    embedding_dim INTEGER,
    updated_at INTEGER NOT NULL
);
CREATE INDEX idx_facts_char_scope_valid ON memory_facts(character_id, audience_scope, valid_until);
CREATE INDEX idx_facts_source_msg ON memory_facts(source_message_id);

-- 2b. FTS5 全文倒排虚表
CREATE VIRTUAL TABLE memory_facts_fts USING fts5(
    fact_id UNINDEXED,
    segmented_text,
    tokenize = 'unicode61 remove_diacritics 2'
);

-- 3. 轻量实体节点 & 4. 1-2 跳关系图谱边
CREATE TABLE memory_entities (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    canonical_name TEXT NOT NULL,
    entity_type TEXT NOT NULL,
    aliases_text TEXT NOT NULL DEFAULT '',
    updated_at INTEGER NOT NULL,
    UNIQUE(character_id, canonical_name)
);

CREATE TABLE memory_edges (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    from_entity_id TEXT NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
    to_entity_id TEXT NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
    relation TEXT NOT NULL,
    fact_id TEXT NOT NULL REFERENCES memory_facts(id) ON DELETE CASCADE,
    source_message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
    weight REAL NOT NULL DEFAULT 1.0
);
CREATE INDEX idx_edges_from ON memory_edges(character_id, from_entity_id);
CREATE INDEX idx_edges_fact ON memory_edges(fact_id);

-- 5. 物理删除墓碑账本（防旧备份与快照回滚复活已删隐私）
CREATE TABLE memory_deletions (
    tombstone_id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    target_kind TEXT NOT NULL CHECK (target_kind IN ('message', 'fact', 'trait')),
    target_id TEXT NOT NULL,
    deleted_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX idx_deletions_target ON memory_deletions(character_id, target_kind, target_id);

-- 6. 可演化结构化相处动态层（原生融合 1v1 关系要素）
CREATE TABLE persona_dynamic_traits (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    dimension TEXT NOT NULL CHECK (dimension IN (
        'addressing', 'speech_quirks', 'boundaries', 'shared_lore_moments', 'warmth_tone'
    )),
    content TEXT NOT NULL,
    audience_scope TEXT NOT NULL CHECK (audience_scope IN ('private_owner', 'shared_group')),
    is_pinned INTEGER NOT NULL DEFAULT 0,
    source_evolution_id TEXT,
    updated_at INTEGER NOT NULL
);

-- 7. 人格动态层整版快照 & 8. 演化持久化状态与独立水位线
CREATE TABLE persona_snapshots (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    version_number INTEGER NOT NULL,
    traits_json TEXT NOT NULL,
    summary TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    UNIQUE(character_id, version_number)
);

CREATE TABLE evolution_state (
    character_id TEXT PRIMARY KEY NOT NULL,
    turns_since_evolution INTEGER NOT NULL DEFAULT 0,
    last_evolved_at INTEGER,
    last_reviewed_message_id TEXT,
    pending_review INTEGER NOT NULL DEFAULT 0,
    unread_growth_dot INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL
);

-- 9. 定时闹钟与自然退避随访统一队列
CREATE TABLE scheduled_tasks (
    id TEXT PRIMARY KEY NOT NULL,
    character_id TEXT NOT NULL,
    channel_entity_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('alarm', 'followup')),
    prompt_or_text TEXT NOT NULL,
    fallback_text TEXT NOT NULL,
    fire_at INTEGER NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('pending', 'sending', 'sent', 'uncertain', 'cancelled')),
    backoff_level INTEGER NOT NULL DEFAULT 0,
    created_by_owner INTEGER NOT NULL CHECK (created_by_owner IN (0, 1)),
    updated_at INTEGER NOT NULL
);
CREATE INDEX idx_tasks_due ON scheduled_tasks(character_id, status, fire_at);
```

---

## 3. Step 12 — 四路并行混合检索、纯 Swift 本地向量与通话期零外网预取

1. **四路召回 + RRF 融合精排（`HybridRetriever`）**：
   - **路 1（FTS5 词法）**：`NLTokenizer` 分词 + `bm25()`；高频泛词（停用词/语气词）降权 `0.25`，分块（500 条）查库消除 N+1；
   - **路 2（向量余弦）**：支持纯 Swift 本地 `mlx-swift-lm`（`Qwen3-Embedding-0.6B-4bit-DWQ` / `Qwen3-Reranker-0.6B`）与可选云端 Embedding API；所有向量强制按 **`SHA256(endpoint + '\0' + model)`** 写入 `embedding_space_hash` 并校验维度、有限范数与 L2 归一化；远端请求硬限时 **4s**，遇 `401/402/403` 自动进入 **30min 冷却**平滑降级 FTS5（更换 Key 立即清冷却）；
   - **路 3（1–2 跳实体图谱扩散）**：命中的实体沿 `memory_edges` 最多扩散 2 跳，**每一跳强制重验 `audience_scope`**，严禁通过共享节点跨跳泄露主人私聊事实；
   - **路 4（时间线与口语时间窗）**：确定性中文口语时间段解析（“前天”“上周”“上个月”“去年冬天”等）遵循角色独立 IANA 时区、**`04:00` 熬夜逻辑日**与夏令时当地正午 12:00 对齐；未失效（`valid_until IS NULL` 或 `> now`）优先，过期历史按 `0.6x` 降权保留真实轨迹；
   - 四路候选经 Reciprocal Rank Fusion（`score = Σ weight_i / (60 + rank_i)`）融合去重；短追问自动拼接最近 2 轮 `contextCue` 补全语义。
2. **实时语音通话零外网预取热路径（`VoicePrefetcher`）**：
   - 通话热路径仅查「内存热缓存 + 本地 FTS5 + 纯 Swift 本地向量」，**严禁同步等待任何外网 Embedding/Reranker**；新记忆编码写入严格延后至通话回合结束后异步队列落库。

---

## 4. Step 13 — 记忆写入治理、后悔药级联清理与隐私防线

1. **自然语言纠错、去重合并与防造谣**：
   - **即时纠错**：用户纠正既有事实时将旧行 `valid_until = now` 并写入新行，保留完整过去式时间线；
   - **向量去重合并**：同主体同层有效事实余弦相似度 **`≥ 0.9`** 时原地合并更新权重与时间，避免记忆膨胀；
   - **双日证据防造谣**：提炼 `layer = 'semantic'` 长期画像必须累积 **`evidence_days >= 2` 个不同自然日**，杜绝单句玩笑被固化为错误长期画像；
   - **撤回防偷渡与双向清洗**：异步编码落库前在事务内重验源消息未撤回（`is_recalled == 0`，即 `unchanged()` 守卫）；写入与读取双向执行 `sanitizeMemoryGist` 剥离伪系统/控制标签；任意修改 `gist` 同步清空旧 `embedding` 等待重算。
2. **高敏硬拦截、主体隔离与无痕自动退出**：
   - **规范化高敏过滤**：入库前先执行 Unicode `NFKC` + 去除空白与 `\p{Cf}` 零宽字符，命中证件号/银行卡/API Key/Token/密码正则直接硬拒写库；
   - **主体与群聊护栏**：严分 `owner` / `self` / `third_party`；**群聊非主人发言严禁写入 `subject = 'owner'` 核心画像**，硬拦截群友长期规矩注入（`looksLikeRule`）；跨会话引用仅允许暴露脱敏 `public_summary`；
   - **无痕模式（`IncognitoController`）**：开启 `/无痕` 后标记 `is_incognito = 1` 跳过记忆编码与演化计数，**闲置 2 小时自动退出**。
3. **消息级后悔药事务级联（`RegretCascadeCleaner`）**：
   - 撤回或删除某消息时在单个 GRDB 事务（`SAVEPOINT`）内标记 `messages.is_recalled = 1`、按 `source_message_id` 级联清理衍生 `memory_facts`、`memory_facts_fts` 与 `memory_edges`，并追加 `memory_deletions` 墓碑行防旧备份复活。

---

## 5. Step 14 — 根治 6 重死因的可控人格演化引擎

### 5.1 彻底根治原仓 6 重未触发死因对照

| 原仓死因 | 新仓结构性根治方案 |
| :--- | :--- |
| ① 死绑虚拟作息「入睡→醒来」且离线丢事件 | 彻底废除虚拟身体；`evolution_state` 持久化 `turns_since_evolution` 与 `last_evolved_at`，达 `30–50` 轮（默认 40）且间隔 `≥ 24h` 即置位 `pending_review = 1`，凌晨低载或离线重启自动补跑 |
| ② 搭车记忆编码巨型 JSON 易截断跳过 | 人格复盘与记忆编码完全解耦，采用独立专用复盘 Prompt + 严格 Structured Output JSON Schema + 可重试队列 + 结构化可观测日志 |
| ③ 19 维微步衰减、`ownerInfluenceCap` 与 14 天回落 | 废除学术数值微步与自动回落；复盘直接产出带单次幅值护栏（每次最多增改 3 条）的结构化提案，落库即点亮 `unread_growth_dot` |
| ④ 1v1 习惯 `shareable=false` 撞上 `shareableOnly: true` | 按 `character_id` 物理隔库，主人 1v1 私聊明确查询 `audience_scope IN ('private_owner', 'shared_group')`，彻底消除误过滤 |
| ⑤ 无共享锁 + 末尾预算饿死 + 水位线误前移 | 所有后台整理/演化收口至单一串行 `MindMaintenanceActor`；演化享有**独立水位线与独立预留预算**（预算不足交 `BudgetGuard` 显式提醒且绝不前移水位线） |
| ⑥ 聊天回合 `mind_change_self` 整卡直改遭拦截 | 彻底废弃聊天直改整卡工具，全部演化收口至周期独立复盘与用户可控审阅闭环 |

### 5.2 两层结构、快照回滚与 `replayMind`
- **不可动核心基因 vs 可演化相处动态层**：基础人设不可被演化覆盖；动态层收敛为 5 维（`addressing` / `speech_quirks` / `boundaries` / `shared_lore_moments` / `warmth_tone`），自然融合 1v1 关系要素（互称/老梗/雷区/共同瞬间），**用户手动编辑条目自动置 `is_pinned = 1` 锁定**不被演化覆盖。
- **整版快照与防复活回滚**：每次演化提交前先写入 `persona_snapshots`；支持单条增删改/钉选与一键回滚任意历史版本，**回滚前强制交叉过滤 `memory_deletions` 墓碑**防止已删隐私复活。
- **确定性多日回放器 `replayMind`**：纯内存注入模拟时钟与多日对话流（覆盖 40 轮跨 24h、无痕轮次跳过、离线重启补跑、钉选条目保护与回滚防复活），零 `Task.sleep` 回归验收。

---

## 6. Step 15 — 统一 SQLite 定时闹钟与自然随访引擎

- **统一调度表（`scheduled_tasks`）**：显式闹钟（`set_reminder` / `close_reminder`：确定性解析 `+15m`、`30分钟后`、`明天 08:30`、`HH:mm` 已过滚次日，多条关键词匹配拒绝盲删）与 AI 口头承诺随访合一；强约束提前 `≥ 10s`、`≤ 365 天`、单会话 `≤ 10` 条、全局 `≤ 50` 条、非主人禁跨会话设 `targetChat`。
- **四步原子态防重发铁律**：严格 **`pending → sending → sent / uncertain`**（在 SQLite 事务内先原子占领 `sending` 再出站；崩溃重启见残留 `sending` 转标 `uncertain`，**`uncertain` 绝不自动重发**）；到点生成口语提醒设 **3s 超时**秒退 `fallback_text` 兜底模板。
- **防催命与免打扰边界**：连续未回自然拉长退避间隔（如 `1× → 2× → 4×`）；主人主动开口立即消解挂起随访意图（`resetMisses(at:)` 忽略早于 `lastMissAt` 的重连补录消息）；允许主动轮次输出 `[沉默]` 弃权且不罚退避；免打扰仅静默主动发起，**绝不拦截用户主动找她**；待办默认折叠保神秘感。

---

## 7. Step 16 — 加密搬家备份、7 天滚动快照与「全新开养」

1. **7 天滚动快照（`RollingSnapshotManager`）**：每日及高危写前执行 `PRAGMA wal_checkpoint(TRUNCATE)` 后以 `VACUUM INTO` 生成完整一致性单文件快照（严禁裸拷未合并 `-wal`/`-shm`），自动滚动保留最近 7 天。
2. **一键全量加密搬家包（`EncryptedMigrationArchive`）**：
   - 打包各角色一致性快照、`owner_card.json`、配置与加密凭据，复用 `EncryptedFileSecretStore` 同级 **AES-256-GCM + PBKDF2-HMAC-SHA256** 可选口令加密；
   - 导入前执行只读完整性验包、`PathGuard` 防路径穿越/Zip Slip/Zip Bomb 与抗 TOCTOU 校验；
   - 恢复前强制生成 `pre-restore-<ts>` 自动留底快照；恢复后**强制重放 `memory_deletions` 墓碑**防止已删隐私复活。
3. **「全新开养」（`FreshStartService`）**：执行前强制先留底快照，随后仅清空 `messages` / `memory_facts` / `memory_entities` / `memory_edges` / `persona_dynamic_traits` / `evolution_state` / `scheduled_tasks`，完整保留角色核心设定与 IM 绑定。

---

## 8. Phase 2 验收门禁（`Step 11 – Step 16` 逐 step 硬标准）

- 每步均须通过 `bash scripts/ci_guard.sh`（0 违规、单文件 `≤ 400–500` 行、零裸 `try?`、零 `@unchecked Sendable`、测试零 `Task.sleep`）与 `bash scripts/xcode_test_gate.sh`（0 警告、实跑用例数持续增长且 100% 通过、检出 `mlx-swift_Cmlx.bundle` & `default.metallib`）；
- 核心必测真实场景：损坏库自愈连带移走 `-wal`/`-shm`、降级 `user_version` 拒开、中文 `NLTokenizer` FTS5 召回、余弦检索非 `UINT8` 精度校验、后悔药级联删除与墓碑防复活、`replayMind` 40 轮跨 24h 确定性触发演化/钉选保护/回滚过滤、闹钟 `uncertain` 防重发，以及加密搬家包全链路导入导出闭环。
