# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com),
and this project adheres to [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added
- `scripts/package-dmg.sh` builds a compressed, read-only DMG with a signed app and an Applications shortcut. It targets both Apple Silicon and Intel when supported and labels single-architecture builds explicitly.
- The packaging script signs the image, writes `SHA256SUMS.txt`, then mounts the image to verify its contents and the app signature. The CI template and contributor checks cover these steps.

### Changed
- Builds in custom installation directories leave the running app alone. The compiler now uses the minimum macOS version from `Info.plist`.

## [v1.0.0] - 2026-12-24

### Added
- Native macOS SwiftUI + AppKit client (`SFTP Mounter.app`) with procedural SF Symbol `.icns` app icon generation.
- Dual-mode per-host support:
  - **SFTP Mount** (`~/mnt/<name>`) via `rclone nfsmount` without macFUSE or kernel extensions.
  - **High-Speed Bidirectional Sync** (`~/sync/<name>`) via `mutagen` with `zstandard` compression, `accelerated` scan mode, live transfer progress bar, and remote directory picker.
- Persistent connection history (`lastConnectedAt`, `connectCount`, `preferredMode`) surviving macOS reboots.
- Automatic one-shot SSH public key provisioning (`~/.ssh/id_ed25519.pub`) for password-only hosts when enabling High-Speed Sync.
- Manual-only connection lifecycle with live disconnect detection (macOS system notification + top warning banner).
- Safe local VFS cache cleanup and local sync copy cleanup with confirmation dialog.
- One-click build, strip, icon packaging, and ad-hoc code signing script (`scripts/build.sh`) plus GitHub Actions macOS CI workflow.

### Performance
- Tuned SFTP mount flags for local AI coding agents (1 GB bounded VFS cache, 3m directory cache, 5s attr timeout, 255k SFTP chunk size, `--vfs-fast-fingerprint`, `--no-checksum`, 15s daemon timeout).
- Replaced periodic `rclone config dump` and `/sbin/mount` subprocess polling with direct Swift INI parsing and native `Darwin.getfsstat()`.
- Parallelized multi-host TCP reachability probes and added adaptive polling (1.5s during active sync transfer, 8s when steady, idle when disconnected).
- Automatic orphan `rclone nfsmount` daemon reaping and automatic `mutagen daemon` shutdown when no sync sessions remain.
