# 贡献指南 (Contributing Guide)

感谢你考虑为 **SFTP Mounter** 贡献代码与文档！请遵循以下规范以确保协作顺畅。

## 1. 开发环境搭建

1. Fork 本仓库并克隆到本地：
   ```bash
   git clone https://github.com/<your-username>/sftp-mounter.git
   cd sftp-mounter
   ```
2. 确认本机满足开发环境要求：
   - macOS 14.0+ 且已安装 Xcode Command Line Tools（`xcode-select --install`）
   - 已安装运行时工具：`brew install rclone && brew install mutagen-io/mutagen/mutagen`

## 2. 分支与提交规范

- **分支命名**：从 `main` 拉取新分支，命名格式为 `<type>/<issue-id>-<short-desc>`（例如：`feat/12-sync-presets`、`fix/34-orphan-reaper`）。
- **Commit Message**：严格遵循 [Conventional Commits](https://conventionalcommits.org)：
  ```text
  <type>(<scope>): <subject>
  ```
  - 常用类型：`feat`、`fix`、`docs`、`style`、`refactor`、`perf`、`test`、`build`、`chore`
  - 主题使用祈使句、一般现在时、首字母小写、结尾不加句号（例如：`fix(mount): reap orphan rclone daemons on unmount`）。

## 3. 代码风格与本地质量门禁

提交 PR 前，请确保本地通过以下全部检查（与 `docs/ci.yml` 门禁一致）：

1. **Swift 编译零警告检查**：
   ```bash
   swiftc -Osize -parse-as-library -warnings-as-errors \
     -framework SwiftUI -framework AppKit \
     src/SFTPMounter.swift -o /tmp/sftpmounter-check
   rm -f /tmp/sftpmounter-check
   ```
2. **完整构建与代码签名校验**：
   ```bash
   INSTALL_DIR="/tmp/sftp-mounter-ci" ./scripts/build.sh
   rm -rf "/tmp/sftp-mounter-ci"
   ```
3. **敏感信息与硬编码路径检查**：
   - 严禁在源码、脚本或文档中硬编码密码、Token、个人本机绝对路径（如 `/Users/<name>`）或私有内网敏感主机信息。

## 4. Pull Request 提交流程

1. 若涉及新功能或架构调整，请先在 `specs/` 下补充或更新对应的规范文档。
2. 同步更新 `README.md` / `README_EN.md`、`CHANGELOG.md` 及 `docs/`。
3. 推送分支并向 `main` 发起 PR，按 `.github/PULL_REQUEST_TEMPLATE.md` 完整填写变更说明与自测清单。
