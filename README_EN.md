<div align="center">

# SFTP Mounter

**A free, native, macFUSE-free macOS dual-mode remote filesystem client (SFTP Mount + Mutagen High-Speed Bidirectional Sync)**

[![Release](https://img.shields.io/github/v/release/kitso666/sftp-mounter?include_prereleases)](https://github.com/kitso666/sftp-mounter/releases)
[![macOS](https://img.shields.io/badge/macOS-14%2B-blue)](./scripts/build.sh)
[![License](https://img.shields.io/github/license/kitso666/sftp-mounter)](./LICENSE)

English | [简体中文](./README.md)

</div>

---

## Features

- **Dual-Mode Per Host (Switch Anytime)**:
  - **SFTP Direct Mount (`~/mnt/<name>`)**: Uses `rclone nfsmount` over macOS's native user-space NFS bridge — **no macFUSE kernel extension, no reboot, no reduced macOS security**. Ideal for zero-copy browsing and large files.
  - **High-Speed Local Sync (`~/sync/<name>`, Recommended for Local Coding Agents)**: Uses `mutagen` with `zstandard` compression and `accelerated` scanning. Your local terminal, IDE, and AI coding agents read/write native local NVMe SSD files with zero hangs while changes sync bidirectionally in the background.
- **Zero-Friction LAN Onboarding (IP + User + Password Only)**:
  - Paste `user@ip:port` directly into the host field; credentials are stored encrypted via `rclone` and persist across macOS reboots.
  - On first High-Speed Sync setup, automatically provisions `~/.ssh/id_ed25519.pub` to remote `authorized_keys` using the saved password when key auth is not yet configured.
- **Manual-Only Connections + Live Disconnect Alerts**:
  - No hidden LaunchAgents and no silent auto-reconnects. Reconnect saved hosts explicitly from history whenever needed.
  - Monitors active connections using native `Darwin.getfsstat()`, direct Swift INI parsing, and parallel non-blocking TCP probes; sends macOS system notifications and an in-app banner upon unexpected disconnects.
- **Resource-Conscious Engineering**:
  - Bounded 1 GB VFS cache, 3-minute hot directory cache, 255 KB SFTP chunks, 15-second anti-hang daemon timeout, automatic orphan `rclone` daemon reaping, and automatic `mutagen daemon` shutdown when no sync session remains active.
  - Native SwiftUI + AppKit bundle (< 800 KB).

## Quick Start

### Prerequisites
- macOS 14.0+ with Xcode Command Line Tools (`swiftc`, `iconutil`, `codesign`)
- Homebrew dependencies: `rclone` and `mutagen`

### Build & Run

```bash
# 1. Install dependencies
brew install rclone
brew install mutagen-io/mutagen/mutagen

# 2. Clone and build into /Applications/SFTP Mounter.app
git clone https://github.com/kitso666/sftp-mounter.git
cd sftp-mounter
./scripts/build.sh

# 3. Launch
open "/Applications/SFTP Mounter.app"
```

> To install into your user Applications folder instead, run `INSTALL_DIR="$HOME/Applications" ./scripts/build.sh`.

## Documentation

- [Architecture & Performance Tuning](./docs/architecture.md)
- [Troubleshooting Guide](./docs/troubleshooting.md)
- [Feature Specification](./specs/001-dual-mode-sftp-sync.md)

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md) for branch naming, Conventional Commits, and local verification gates.

## License

Released under the [MIT License](./LICENSE).
