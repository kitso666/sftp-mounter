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
  - Native interface built with SwiftUI and AppKit.

## Quick Start

Requires macOS 14.0 or later.

### Option 1. Download and install the DMG (recommended)

1. Download the `.dmg` from [GitHub Releases](https://github.com/kitso666/sftp-mounter/releases). Choose `universal` for either Apple Silicon or Intel. For single-architecture builds, choose `arm64` for Apple Silicon or `x86_64` for Intel.
2. Double-click the DMG, drag **SFTP Mounter.app** into **Applications**, then eject the disk image.
3. Install the runtime tools with Homebrew and launch the app from Applications. Saving hosts and mounting require rclone. For high-speed sync, also install Mutagen.
   ```bash
   brew install rclone
   brew install mutagen-io/mutagen/mutagen
   ```

The app has an ad hoc signature and has not been notarized by Apple. If macOS blocks the first launch, confirm that you trust the download source. To check the file, put the release’s `SHA256SUMS.txt` next to the DMG and run `shasum -a 256 -c SHA256SUMS.txt` in that directory. Once verified, right-click the installed app and choose **Open**. If macOS still blocks it, you can remove the quarantine attribute from this app and try again.

```bash
xattr -dr com.apple.quarantine "/Applications/SFTP Mounter.app"
```

### Option 2. Build from source and package a DMG

Install Xcode Command Line Tools to build the app. To run it, install the runtime tools from Option 1.

```bash
git clone https://github.com/kitso666/sftp-mounter.git
cd sftp-mounter

# Build and install into /Applications
./scripts/build.sh
open "/Applications/SFTP Mounter.app"

# Or package directly after cloning, without installing the app
./scripts/package-dmg.sh
```

To install in your user Applications folder, run `INSTALL_DIR="$HOME/Applications" ./scripts/build.sh`.

The packaging script reads the version from `resources/Info.plist`. To override the version in the filename, run `VERSION=1.0.0 ./scripts/package-dmg.sh`. It builds a universal binary when possible and falls back to the host architecture if cross-compilation fails. It writes the DMG and `SHA256SUMS.txt` to `.build/dist/` and prints `DMG_OK` after verifying and detaching the mounted image.

## Project Structure

```text
sftp-mounter/
├── src/SFTPMounter.swift       # SwiftUI and AppKit client
├── scripts/
│   ├── build.sh                # Build and sign the app bundle
│   ├── package-dmg.sh          # Create and verify the DMG and write its checksum
│   └── make-icon.swift         # Generate the app icon
├── resources/Info.plist        # Bundle metadata and minimum macOS version
├── docs/                       # Architecture, troubleshooting and CI template
├── specs/                      # Feature specifications
├── .github/                    # Issue and pull request templates
├── CHANGELOG.md
├── CONTRIBUTING.md
└── LICENSE
```

## Documentation

- [Architecture & Performance Tuning](./docs/architecture.md)
- [Troubleshooting Guide](./docs/troubleshooting.md)
- [Feature Specification](./specs/001-dual-mode-sftp-sync.md)

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md) for branch naming, Conventional Commits, and local verification gates.

## License

Released under the [MIT License](./LICENSE).
