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
  - 纯 SwiftUI + AppKit 原生构建，整包体积 < 800 KB。

## 快速开始 (Quick Start)

### 环境依赖
- macOS 14.0+（Apple Silicon / Intel，需安装 Xcode Command Line Tools）
- Homebrew 依赖：`rclone`（SFTP 挂载必需）与 `mutagen`（高速本地同步按需安装）

### 安装与运行

```bash
# 1. 安装运行时依赖
brew install rclone
brew install mutagen-io/mutagen/mutagen

# 2. 克隆仓库并构建全局应用（默认安装到 /Applications/SFTP Mounter.app）
git clone https://github.com/kitso666/sftp-mounter.git
cd sftp-mounter
./scripts/build.sh

# 3. 启动应用
open "/Applications/SFTP Mounter.app"
```

> 若无 `/Applications` 写权限，可通过 `INSTALL_DIR="$HOME/Applications" ./scripts/build.sh` 安装到用户目录。

## 基本用法 (Usage)

1. 打开 **SFTP 挂载器**，在右侧输入局域网 IP（或直接粘贴 `ubuntu@192.168.1.100:22`）、用户名和密码，选择默认模式：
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
│   └── make-icon.swift                 # SF Symbols 原生多分辨率 .iconset 生成器
├── resources/
│   └── Info.plist                      # macOS 应用包元数据配置
├── docs/
│   ├── architecture.md                 # 双模式架构、零子进程监测与调优原理
│   ├── troubleshooting.md              # 常见问题排查与性能调优手册
│   └── ci.yml                          # macOS 自动编译、零警告门禁与签名验证 CI 模板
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
