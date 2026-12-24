## 变更说明 (Description)
<!-- 简述本次 PR 解决的问题或实现的功能 -->
Closes #<issue_number>

## 变更类型 (Type of Change)
- [ ] `feat`: 新功能
- [ ] `fix`: Bug 修复
- [ ] `perf`: 性能优化
- [ ] `refactor`: 代码重构（无功能变更）
- [ ] `docs`: 文档或 Spec 更新
- [ ] `chore`: 构建、CI 或依赖配置调整

## 自测清单 (Checklist)
- [ ] 已通过 `swiftc -Osize -parse-as-library -warnings-as-errors` 零警告检查
- [ ] 已通过 `./scripts/build.sh` 完整打包与 `codesign --verify --deep --strict` 校验
- [ ] 已同步更新相关文档（`README.md` / `README_EN.md` / `CHANGELOG.md` / `docs/` / `specs/`）
- [ ] 无硬编码的密钥、Token、私有 IP 或本地绝对路径
