# Phase 9 细化技术规格书：Hardened Runtime 打包、Homebrew Tap Cask 自动化与 v1.0.0 正式发布（`Step 43 – Step 44`）

> 本文档指导 Phase 9（`Step 43 – Step 44`，拆分为 4 个轻量原子子步 `Step 43a/b`、`Step 44a/b`）的工程落地。严格遵守 `AGENTS.md` 与 `kith_build_blueprint.md` 全部红线：**零第三方新依赖、零预览版依赖、零 GPL/AGPL 静态链接、关闭 App Sandbox + 开启 Hardened Runtime、彻底去 XPC / 去 `SMAppService.daemon`、Swift 文件 `≤ 400` 行、Swift 6 严格并发零警告、`KithApp` 严守仅依赖 `KithContracts` + `KithCore`、测试零 `Task.sleep`/`asyncAfter`、公开仓库 100% 脱敏**。

---

## 1. 已实查宿主机打包/签名工具链与 `Release` 产物拓扑基线（零脑补）

以下工具链路径、配置文件与 `Release` 真实编译产物均已在 `main`（`922ba2b`）上通过本机 Apple Silicon 实测核验：

- **系统打包与签名工具链（零外部 Homebrew 打包依赖）**：
  - `/usr/bin/codesign`、`/usr/bin/hdiutil`、`/usr/bin/plutil`、`/usr/bin/shasum`、`/usr/bin/lipo`、`/usr/bin/otool`、`/usr/bin/ditto`、`/usr/bin/ruby`（`2.6.10p210`）、`Xcode 27.3`（`Build 27C47`）。
- **已验证签名与清单基线（`plutil -lint` 全部 `OK`）**：
  - `Config/Info.plist`：`CFBundleExecutable = KithApp`、`CFBundleIdentifier = com.kith.desktop`、`CFBundleShortVersionString = 1.0.0`、`LSMinimumSystemVersion = 15.0`、`LSUIElement = true`，及 3 项最小化 TCC 用途说明（麦克风、语音识别、屏幕录制）；
  - `Config/Entitlements/KithApp.entitlements`：`com.apple.security.app-sandbox = false`、`network.client = true`、`device.audio-input = true`；
  - `Config/Entitlements/KithDaemon.entitlements`：`com.apple.security.app-sandbox = false`、`network.client = true`（零 XPC、零 `SMAppService.daemon`、零监听网络端口）。
- **实测 `xcodebuild -scheme KithServer-Package -configuration Release -destination 'platform=macOS,arch=arm64'` 产物布局**：
  - `KithApp`（~3.26 MB，`arm64`）：仅链接 macOS 系统 Framework 与 `/usr/lib/swift/*`，零第三方动态库；
  - `KithDaemon`（~71.34 MB，`arm64`）：静态链接 `MLX`、`Cmlx`、`GRDB`、`CSQLiteVec`、`mlx-audio-swift`；对 `FoundationModels` 与 `Speech` 采用弱链接（兼容 macOS 15）；链接 `@rpath/libswiftCompatibilitySpan.dylib`（在 macOS 26+ 为系统 `/usr/lib/swift/` 符号链接，为保障 macOS 15 Sequoia 零 `dyld` 缺库，打包时须从当前 Xcode 工具链 `usr/lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib` 拷入 `Kith.app/Contents/Frameworks/` 并为 `KithDaemon` 补充 `@executable_path/../Frameworks` rpath）；
  - 6 个 SwiftPM 资源束（全部拷入 `Kith.app/Contents/Resources/`）：
    - `KithServer_KithApp.bundle`（内含已编译的 `Contents/Resources/en.lproj` 与 `zh-Hans.lproj`）；
    - `mlx-swift_Cmlx.bundle`（内含已编译 `Contents/Resources/default.metallib`；经源码核验 `Cmlx` `device.cpp` 会自可执行目录按 `../Resources/mlx-swift_Cmlx.bundle` 精确寻址）；
    - `MLXAudio_MLXAudioTTS.bundle`、`GRDB_GRDB.bundle`、`swift-crypto_Crypto.bundle`、`swift-transformers_Hub.bundle`。
- **官方 Homebrew Cask DSL 核验（`docs.brew.sh/Cask-Cookbook`）**：
  - 最低系统声明采用 `depends_on macos: ">= :sequoia"`，芯片架构采用 `depends_on arch: :arm64`，配合 `uninstall quit: "com.kith.desktop"`、`zap trash:` 与 `caveats` 无公证首次打开指引。

---

## 2. 严格 7 层无环 DAG 与 Phase 9 文件拓扑

Phase 9 **不新增任何跨层依赖边**，严守 `KithContracts -> KithCore -> KithMemory -> KithAI -> KithChannels -> KithDaemon` 及 `KithApp -> KithContracts + KithCore`：

```text
Sources/
└── KithCore/Release/
    └── ReleaseUpdateChecker.swift               # Step 43a: 轻量 GitHub Release SemVer 提醒（SSRFGuard + 可注入传输）
Tests/
├── KithCoreTests/
│   └── ReleaseUpdateCheckerTests.swift          # Step 43a: 零外网离线单元测试（SemVer/预发布过滤/SSRF 重定向拦截）
└── KithDaemonTests/
    └── ReleaseReadinessRegressionTests.swift    # Step 43b: 冷启动→多角色记忆→AES-256-GCM 搬家包导出→清库→恢复闭环
scripts/
├── package_dmg.sh                               # Step 43a: arm64 Release 组装 Kith.app + Hardened Runtime 签名 + UDZO DMG + SHA256
└── verify_release_bundle.sh                     # Step 43b: 全自动校验签名/无沙盒/Hardened Runtime/arm64/metallib/lproj/DMG SHA256
packaging/homebrew/
└── kith.rb                                      # Step 44a: 标准 Homebrew Tap Cask 模板（ruby -c 验真）
.github/workflows/
└── release.yml                                  # Step 44a: v*.*.* 标签全自动构建、校验、GitHub Release 与 Homebrew Tap 同步
README.md / CHANGELOG.md / docs/UPGRADING.md     # Step 44b: v1.0.0 终版纯软件文档、变更日志与活文档收口
```

---

## 3. 分步核心规格（`Step 43 – Step 44`）

### 3.1 Step 43 — 无公证兼容 Hardened Runtime 打包、轻量更新提醒与发布级验收

#### Step 43a：`ReleaseUpdateChecker` + 自动化打包脚本 `scripts/package_dmg.sh`
- **`ReleaseUpdateChecker`（`Sources/KithCore/Release/ReleaseUpdateChecker.swift`，`≤ 220` 行）**：
  - 定义纯 `Sendable` 类型：`SemanticVersion`（严格 `MAJOR.MINOR.PATCH` 解析与比较，拒绝含 `-alpha`/`-beta`/`-rc` 预发布后缀）、`ReleaseUpdateNotice`（`currentVersion`、`latestVersion`、`releaseURL`、`upgradeCommand = "brew upgrade --cask kith"`）、`ReleaseUpdateStatus`（`.upToDate` / `.updateAvailable(ReleaseUpdateNotice)`）及 `ReleaseUpdateTransport` 协议；
  - 默认 `URLSessionReleaseUpdateTransport` 经 `SSRFGuard` 校验 `https://api.github.com/repos/Geng-zy/Kith-server/releases/latest` 及任意重定向跳点，设置 `Accept: application/vnd.github+json` 与短超时；
  - 仅在用户主动点击或低频后台检查时提示更新（**不引入 Sparkle，不静默下载执行任何远端二进制**）；自动忽略 `draft == true` 或 `prerelease == true` 的发布项。
  - `ReleaseUpdateCheckerTests.swift`（`≤ 200` 行）：零外网 Mock 传输全覆盖新版本提醒、同版本/旧版本忽略、预发布/草稿过滤、畸形 JSON/非 200 错误及重定向至环回地址的 SSRF 硬拦截。
- **`scripts/package_dmg.sh`（`≤ 260` 行，纯 Bash，`bash -n` 零错）**：
  - 参数：`--version <MAJOR.MINOR.PATCH>`（默认读取 `Config/Info.plist`）、`--output-dir <dir>`（默认 `dist`）、可选 `--products-dir <dir>`（支持复用既有 `Release` 产物避免重复编译）；
  - 未传 `--products-dir` 时调用 `xcodebuild build -scheme KithServer-Package -configuration Release -destination 'platform=macOS,arch=arm64'`；
  - 按标准 macOS Bundle 组装 `Kith.app`：
    - `Contents/Info.plist`（经 `plutil` 写入目标 `CFBundleShortVersionString` 与 `CFBundleVersion`）；
    - `Contents/MacOS/KithApp` 与 `Contents/MacOS/KithDaemon`（`0755`）；
    - `Contents/Frameworks/libswiftCompatibilitySpan.dylib`（自当前 Xcode 工具链复制，并对 `KithDaemon` 幂等补齐 `@executable_path/../Frameworks` rpath，确保 macOS 15 Sequoia 零缺库）；
    - `Contents/Resources/` 完整拷入 6 个 SwiftPM 资源束（含 `mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib` 与 `KithServer_KithApp.bundle`）；
  - **由内而外 Hardened Runtime 签名（严禁 App Sandbox）**：
    - 签名身份读取 `KITH_SIGN_IDENTITY`（默认 ad-hoc `-`；配置了 `Developer ID Application: ...` 时自动启用 `--timestamp`，否则使用 `--timestamp=none`）；
    - 严格按顺序签名：`Contents/Frameworks/*.dylib` → `Contents/Resources/*.bundle` → `Contents/MacOS/KithDaemon`（绑定 `Config/Entitlements/KithDaemon.entitlements` + `--options runtime`）→ 外层 `Kith.app`（绑定 `Config/Entitlements/KithApp.entitlements` + `--options runtime`）；
  - 制作带 `/Applications` 软链的临时卷目录，执行 `hdiutil create -volname "Kith" -srcfolder ... -ov -format UDZO` 生成 `Kith-<version>-arm64.dmg`，并输出相对文件名的 `SHA256SUMS.txt`（`shasum -a 256`）。

#### Step 43b：产物自检脚本 `scripts/verify_release_bundle.sh` + 发布前核心闭环回归测试
- **`scripts/verify_release_bundle.sh`（`≤ 180` 行，纯 Bash）**：
  - 接收 `--app <Kith.app>`、`--dmg <Kith-<ver>-arm64.dmg>`、`--checksums <SHA256SUMS.txt>`，逐项硬门禁失败即非零退出：
    1. `shasum -a 256 -c` 校验 `.dmg` 哈希一致，且 `hdiutil verify` 镜像完整；
    2. `lipo -archs` 验证 `KithApp` 与 `KithDaemon` 均为 `arm64`；
    3. `codesign --verify --deep --strict --verbose=2` 校验整包签名链完好，且 `codesign -dvv` 对 `Kith.app` 与 `KithDaemon` 均命中 `runtime`（Hardened Runtime）；
    4. `codesign -d --entitlements :-` 解析 XML 权限表，强断言 `Kith.app` 与 `KithDaemon` 均满足 `com.apple.security.app-sandbox == false`（零沙盒残留）；
    5. 校验 `Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib`（`> 1 MB`）、`Contents/Resources/KithServer_KithApp.bundle/Contents/Resources/{en,zh-Hans}.lproj`、`Contents/Frameworks/libswiftCompatibilitySpan.dylib` 及 `plutil -lint Contents/Info.plist`。
- **`Tests/KithDaemonTests/ReleaseReadinessRegressionTests.swift`（`≤ 220` 行，零 `Task.sleep`）**：
  - 端到端离线验证 v1.0.0 关键用户旅程：60 秒冷启动热配置解锁（真实 `LocalUDSServer` + `LocalUDSClient` 下发 `RuntimeConfigPatch`）→ 写入双角色隔离 SQLite WAL 记忆、主人卡与动态相处层 + 执行 1 条墓碑删除 → `EncryptedMigrationArchive.exportArchive` 生成 AES-256-GCM 加密搬家包 → 全库清零模拟新机 → `verifyArchive` 只读验包 + `importArchive` 恢复 → 断言双角色记忆与主人卡 100% 复原、已删墓碑绝不复活。

---

### 3.2 Step 44 — Homebrew Tap Cask、Release 工作流与 v1.0.0 终版文档发布准备

#### Step 44a：`packaging/homebrew/kith.rb` + `.github/workflows/release.yml`
- **`packaging/homebrew/kith.rb`（标准 Homebrew Cask 模板）**：
  - 声明 `cask "kith"`、`version "1.0.0"`、`sha256 :no_check`（发布工作流渲染实际 64 位 SHA-256 后推送 Tap）、`url "https://github.com/Geng-zy/Kith-server/releases/download/v#{version}/Kith-#{version}-arm64.dmg"`、`name "Kith"`、`desc`、`homepage "https://github.com/Geng-zy/Kith-server"`；
  - 平台约束：`depends_on macos: ">= :sequoia"`、`depends_on arch: :arm64`；
  - 产物与清理：`app "Kith.app"`、`uninstall quit: "com.kith.desktop"`、`zap trash:` 列出 `~/Library/Application Support/Kith`、`~/Library/Caches/com.kith.desktop`、`~/Library/Preferences/com.kith.desktop.plist`；
  - `caveats` 明确给出无公证首次打开指引（右键打开 / 系统设置「隐私与安全性 → 仍要打开」或 `xattr -dr com.apple.quarantine /Applications/Kith.app`）；
  - 本机实跑 `ruby -c packaging/homebrew/kith.rb` 语法零错。
- **`.github/workflows/release.yml`**：
  - 触发：`push.tags: ["v*.*.*"]`（严禁 `-alpha`/`-beta`/`-rc` 预发布标签进入正式 Tap）与 `workflow_dispatch`（支持 `version` 与 `dry_run` 演练）；
  - 运行环境：沿用 `ci.yml` 已实证的 `runs-on: xcode-27` + 稳定正式版 Xcode（Swift >= 6.3）与 Metal Toolchain 自动探测脚本；
  - 流水线步骤：`scripts/ci_guard.sh`（10/10）→ `scripts/xcode_test_gate.sh` → `scripts/package_dmg.sh --version "$VERSION"` → `scripts/verify_release_bundle.sh` → 校验通过后由 `gh release create/upload` 发布 `Kith-<version>-arm64.dmg` 与 `SHA256SUMS.txt`；
  - Homebrew Tap 自动同步：基于 `packaging/homebrew/kith.rb` 替换精确 `version` 与 `sha256` 并执行 `ruby -c` 验真；若仓库已配置 `secrets.HOMEBREW_TAP_TOKEN`，自动克隆并提交至 `Geng-zy/homebrew-tap` 的 `Casks/kith.rb`；若未配置该 Secret，则打印清晰指引并上传渲染好的 `kith.rb` 为 Workflow Artifact（优雅降级不阻断 GitHub Release 发布）。

#### Step 44b：v1.0.0 终版 `README.md`、`CHANGELOG.md` 封版与全套门禁复检
- **`README.md` 终版重构（纯软件视角，100% 脱敏）**：
  - 突出核心特性（原生 Apple Silicon Liquid Glass 桌面 + 纯本机 UDS 守护进程、四层时间线记忆与后悔药、可控人格演化、纯 Swift 端侧语音、OneBot/Telegram 平等多渠道、按需隔离多模态）；
  - 提供 `.dmg` 直装与 Homebrew Tap（`brew tap Geng-zy/tap && brew install --cask kith`）双安装路径；
  - 明确提供无公证 macOS 首次启动 3 步指引、三档统一内存硬件自适应表（`≤16GB` / `24–36GB` / `≥48GB`，引用 `docs/BENCHMARKS.md`）、`Open in Colab` 零本地算力生图入口、安全隐私防线说明，以及 13 份治理与活文档完整导航。
- **`CHANGELOG.md` 与活文档最终对齐**：
  - 在 `CHANGELOG.md` 保留 `## [Unreleased]` 并在其下正式归档 `## [1.0.0]`（汇总 Phase 0–9 完整里程碑）；
  - 同步刷新 `docs/UPGRADING.md` 第 5 节（将已完成的 `RollingSnapshotManager` / `EncryptedMigrationArchive` 状态由规划改为已实装）与 `AGENTS.md` 进度锚点；
  - 全量复跑四重门禁（`ci_guard.sh` 10/10、`SwiftFormat --lint`、`SwiftLint --strict`、`xcode_test_gate.sh`）加本机实跑 `package_dmg.sh` + `verify_release_bundle.sh` 验真。
  - **发布红线**：Step 44b 完成后停留在 `feat/phase9-release` 供终审；**严禁未经维护者明确拍板自行打 `v1.0.0` Tag 或提前推 Release**。

---

## 4. 四个轻量原子子步拆分与验证门禁矩阵

| 子步 | 核心交付（Swift 单文件 `≤ 400` 行，脚本 `≤ 260` 行） | 确定性验证门禁（零外网 / 零 `Task.sleep`） |
| :--- | :--- | :--- |
| **Step 43a** | `ReleaseUpdateChecker.swift` + `ReleaseUpdateCheckerTests.swift` + `scripts/package_dmg.sh` | 离线单测覆盖 SemVer/预发布过滤/SSRF 重定向拦截；本机 `bash -n` + 实跑 `package_dmg.sh` 产出真实 `Kith.app`、`Kith-1.0.0-arm64.dmg` 与 `SHA256SUMS.txt` |
| **Step 43b** | `scripts/verify_release_bundle.sh` + `ReleaseReadinessRegressionTests.swift` | 实跑 `verify_release_bundle.sh` 通过签名/Hardened Runtime/无沙盒/`arm64`/`default.metallib`/`lproj`/DMG 哈希全检；冷启动→加密搬家→清库→恢复回归测试全绿 |
| **Step 44a** | `packaging/homebrew/kith.rb` + `.github/workflows/release.yml` | `ruby -c packaging/homebrew/kith.rb` 零错；Python YAML 解析校验 `release.yml` 结构与 Tap 优雅降级分支；四门禁全绿 |
| **Step 44b** | `README.md` 终版 + `CHANGELOG.md` `[1.0.0]` + `docs/UPGRADING.md` 同步 | `ci_guard.sh` 10/10 + `SwiftFormat --lint` + `SwiftLint --strict` + `xcode_test_gate.sh` + 本地打包验收全绿，待终审合入 `main` 后再由维护者确认触发 `v1.0.0` |
