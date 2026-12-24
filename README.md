<div align="center">

# SFTP Mounter

**免费、原生、免 macFUSE 的 macOS 局域网远程文件系统双模式客户端（SFTP 挂载 + Mutagen 高速本地同步）**

[![Release](https://img.shields.io/github/v/release/kitso666/sftp-mounter?include_prereleases)](https://github.com/kitso666/sftp-mounter/releases)
[![macOS](https://img.shields.io/badge/macOS-14%2B-blue)](./scripts/build.sh)
[![License](https://img.shields.io/github/license/kitso666/sftp-mounter)](./LICENSE)

[English](./README_EN.md) | 简体中文

</div>

---

## 核心特性 (Features)

- **双模式按需切换（同一主机自由选择）**：
  - **SFTP 直接挂载（`~/mnt/<名称>`）**：基于 `rclone nfsmount`（原生用户态 NFS 桥接，**无需安装 macFUSE 内核扩展、无需重启或降低 macOS 安全性**），适合零拷贝浏览大文件与临时编辑。
  - **高速本地同步（`~/sync/<名称>`，推荐本机 Coding Agent 开发）**：基于 `mutagen` + `zstandard` 压缩与 `accelerated` 扫描，读写 100% 走 Mac 本地 NVMe SSD（全仓 `rg` / `git` / `find` 毫秒级响应、断网不卡死），后台事件驱动毫秒级双向增量同步。
- **极简图形化接入（只需 IP + 账号 + 密码）**：
  - 支持直接粘贴 `user@ip:port` 自动拆解；密码栏支持「同用户名」快捷填充；凭据通过 `rclone` 加密持久化保存，重启 Mac 无需重新配置。
  - 首次启用高速同步时，若远端尚未配置 SSH 免密，自动使用已保存密码完成 `~/.ssh/id_ed25519.pub` 公钥部署，远端零手工配置。
- **显式手动连接 + 实时断连提醒**：
  - 绝不安装后台自启项、绝不自动偷连，所有连接历史持久化保留，需要时手动点选连接。
  - 应用运行期间基于 macOS 原生 `getfsstat()` 系统调用 + 纯 Swift INI 读取 + 并发非阻塞 TCP 探测监测状态，断网或进程异常退出时立即发送 macOS 系统通知与顶部警告条。
- **面向工程与资源的极限克制**：
  - SFTP 挂载启用 1GB 有界读写缓存、3 分钟目录热缓存、跳过远端校验、255k 局域网窗口与 15 秒防卡死超时；卸载或巡检时自动回收孤儿 `rclone` 进程，停止全部同步后自动退出 `mutagen daemon`（空闲 0 MB 内存）。
  - 使用 SwiftUI 和 AppKit 构建原生界面。

## 快速开始 (Quick Start)

适用于 macOS 14.0 及以上版本。

### 方式一：下载 DMG 直接安装（推荐）

1. 从 [GitHub Releases](https://github.com/kitso666/sftp-mounter/releases) 下载 `.dmg`。优先选 `universal`（支持 Apple Silicon 和 Intel）。单架构版本中，Apple Silicon 选 `arm64`，Intel 选 `x86_64`。
2. 双击打开镜像，把 **SFTP Mounter.app** 拖到 **Applications（应用程序）**，然后推出镜像。
3. 用 Homebrew 安装运行时依赖，再从「应用程序」启动。保存主机和挂载需要 rclone，高速同步还需要 Mutagen。
   ```bash
   brew install rclone
   brew install mutagen-io/mutagen/mutagen
   ```

应用使用临时签名，未经 Apple 公证。首次启动若被 macOS 拦截，请先确认下载来源可信。可将同一版本的 `SHA256SUMS.txt` 和 DMG 放在同一目录，在该目录运行 `shasum -a 256 -c SHA256SUMS.txt` 核对文件。确认无误后，右键点按应用并选择「打开」。若仍被拦截，可仅对已安装的应用运行以下命令，再次打开。

```bash
xattr -dr com.apple.quarantine "/Applications/SFTP Mounter.app"
```

### 方式二：从源码编译与打包 DMG

构建需要 Xcode Command Line Tools。运行应用还需安装方式一中的依赖。

```bash
git clone https://github.com/kitso666/sftp-mounter.git
cd sftp-mounter

# 编译并安装到 /Applications
./scripts/build.sh
open "/Applications/SFTP Mounter.app"

# 也可在克隆后直接打包，无需先安装应用
./scripts/package-dmg.sh
```

若无系统安装权限，可用 `INSTALL_DIR="$HOME/Applications" ./scripts/build.sh` 安装到用户目录。

打包脚本自动读取 `resources/Info.plist` 的版本号，支持用 `VERSION=1.0.0 ./scripts/package-dmg.sh` 覆盖文件名中的版本。脚本优先构建通用版，无法交叉编译时生成本机架构版。镜像和 `SHA256SUMS.txt` 位于 `.build/dist/`。脚本完成挂载校验并卸载后会打印 `DMG_OK`。

## 基本用法 (Usage)

1. 打开 **SFTP 挂载器**，在右侧输入局域网 IP（或直接粘贴 `ubuntu@sftp.example.com:22`）、用户名和密码，选择默认模式：
   - **SFTP 挂载**：点击「保存并立即挂载」，挂载完成后点击卡片上的「终端」或「访达」即可直接进入 `~/mnt/<名称>`。
   - **高速本地同步**：点击「保存并启动高速同步」并在弹窗中点选远端项目目录（支持一键忽略构建产物/3D 模型/权重与 `.git` 开关），同步就绪后即可用本机终端或 Coding Agent 在 `~/sync/<名称>` 高速开发。
2. Mac 重启后打开应用，所有历史主机均保留在左侧列表中，按需点击「一键挂载」或「启动高速同步」即可二次连接。

更多架构细节与排障说明，请参阅 [架构设计](./docs/architecture.md)、[故障排查](./docs/troubleshooting.md) 与 [功能规范](./specs/001-dual-mode-sftp-sync.md)。

## 目录结构 (Project Structure)

```text
sftp-mounter/
├── src/
│   └── SFTPMounter.swift               # 原生 macOS SwiftUI + AppKit 主源码
├── scripts/
│   ├── build.sh                        # 一键编译、裁剪、图标生成、签名与安装脚本
│   ├── package-dmg.sh                  # 生成并挂载校验 DMG，输出 SHA-256 校验值
│   └── make-icon.swift                 # SF Symbols 原生多分辨率 .iconset 生成器
├── resources/
│   └── Info.plist                      # macOS 应用包元数据配置
├── docs/
│   ├── architecture.md                 # 双模式架构、零子进程监测与调优原理
│   ├── troubleshooting.md              # 常见问题排查与性能调优手册
│   └── ci.yml                          # macOS 编译、签名与 DMG 校验 CI 模板
├── specs/
│   └── 001-dual-mode-sftp-sync.md      # Spec-Driven 接口契约、边界条件与验收标准
├── .github/
│   ├── ISSUE_TEMPLATE/bug_report.md    # Bug 反馈模板
│   └── PULL_REQUEST_TEMPLATE.md        # PR 变更说明与自测清单模板
├── CHANGELOG.md                        # 版本变更日志（Keep a Changelog）
├── CONTRIBUTING.md                     # 贡献指南与提交规范
└── LICENSE                             # MIT 开源协议
```

## 参与贡献 (Contributing)

欢迎提交 Issue 或 Pull Request！在提交代码前，请先阅读 [CONTRIBUTING.md](./CONTRIBUTING.md) 了解分支规范、Conventional Commits 约定及本地质量门禁。

## 开源协议 (License)

本项目基于 [MIT](./LICENSE) 协议开源。
