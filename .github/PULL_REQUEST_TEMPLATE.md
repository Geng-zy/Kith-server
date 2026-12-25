## 变更摘要
- 说明本次 PR 解决的问题或实现的目标（对应哪一阶段 / Step）。

## 核心改动清单
- 

## 构建与测试验证
- [ ] Swift 6 严格并发编译零警告
- [ ] 纯逻辑模块单元测试全部通过（实跑用例数 > 0，无空测/假断言）
- [ ] 若改动涉及或间接依赖 MLX / Metal：已通过 `xcodebuild` 门禁，确认实跑用例数 > 0 且产物包含 `mlx-swift_Cmlx.bundle`

## 工程质量与合规自检
- [ ] 单文件行数控制在 ≤ 400–500 行，SPM 分包无循环依赖，SwiftUI 视图层零业务逻辑
- [ ] 无无理由 `try?` 吞错、无理由 `@unchecked Sendable` 或 `asyncAfter`/`Task.sleep` 掩盖竞态
- [ ] 用户可见文案均已纳入 `String Catalogs (.xcstrings)`
- [ ] 接口、配置、Schema 或依赖变更已在本 PR 同 Commit 同步更新相关文档（含 `THIRD_PARTY_NOTICES.md` 与 `AGENTS.md` 进度锚点）
- [ ] 公开仓库脱敏自检通过：零本机绝对路径、零个人隐私、零密钥/模型权重/构建产物
- [ ] 确认本次贡献遵循仓库 `MITNC-1.0`（`LicenseRef-MITNC-1.0`）协议，零 Anthropic / MCP 成分，零 GPL 静态链接
