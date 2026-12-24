# Spec-001: macOS 双模式局域网远程文件系统客户端（SFTP 挂载 + Mutagen 双向同步）

- **状态**：Implemented
- **负责人**：@kitso666
- **关联版本**：v1.0.0

## 1. 背景与目标 (Context & Goals)

### 要解决的问题
- macOS 访达原生 `⌘ + K` 不支持 SFTP 挂载；传统 `sshfs` 依赖 `macFUSE` 内核扩展，在 Apple Silicon 上部署成本高。
- 面向局域网 Linux / 机器人开发机，开发者常需用本机 Mac 终端与 AI Coding Agent 直接操作远程目录：
  - 浏览与临时编辑需要**零拷贝挂载**（`~/mnt/<name>`）；
  - 重度代码检索（`rg`、`git`、`find`）需要**本地 NVMe SSD 速度与断网防卡死**（`~/sync/<name>`）。
- 仅知道局域网 IP、用户名和密码时，需要一个免费、轻量、开箱即用的原生 macOS 图形化入口。

### 非目标 (Non-Goals)
- **不做后台自动重连 / 开机自启偷连**：所有连接必须由用户显式手动触发，重启后保留历史记录供二次一键连接。
- **不充当通用 FTP/S3 云盘管理器**：仅聚焦局域网 SSH/SFTP 开发主机。
- **不在远端主机强制部署 Samba/NFS 服务**：两种模式均仅依赖远端已有的 SSH/SFTP 服务。

## 2. 接口契约与数据结构 (API & Data Contract)

### 持久化配置位置
- **凭据存储**：`~/.config/rclone/rclone.conf`（由 `rclone` 加密保存密码，应用层通过纯 Swift 只读 INI 解析，修改时调用 `rclone config create/update/delete`）。
- **扩展元数据与历史**：`~/.config/sftp-mounter/meta.json`（ISO-8601 时间戳）：

```json
{
  "<profile_name>": {
    "remotePath": "",
    "mountPath": "/Users/<user>/mnt/<profile_name>",
    "syncRemotePath": "my_workspace",
    "syncLocalPath": "/Users/<user>/sync/<profile_name>",
    "syncIgnores": "build/, install/, log/, ...",
    "syncIncludeVCS": true,
    "preferredMode": "mount | sync",
    "lastConnectedAt": "2026-12-24T08:21:28Z",
    "connectCount": 1
  }
}
```

### 连接状态机
- **SFTP 挂载 (`MountState`)**：
  - `mounted`：内核挂载表（`getfsstat`）存在 + 对应 `rclone nfsmount` 进程存活 + TCP 端口可达。
  - `disconnected`：内核挂载存在但进程死亡（僵尸挂载）或远端 TCP 不可达。
  - `unmounted`：未挂载；若残留孤儿 `rclone` 进程则自动回收。
- **高速本地同步 (`SyncState`)**：
  - `watching`：Mutagen 会话连接正常且已完成同步，处于事件监听态。
  - `syncing`：扫描/传输/写入中，携带 `SyncProgress` 实时进度。
  - `conflict`：连接正常但存在双向编辑冲突。
  - `disconnected`：远端离线或会话错误。
  - `inactive`：无活跃同步会话；全局无活跃会话时停止 `mutagen daemon`。

## 3. 边界条件与错误处理 (Edge Cases & Error Handling)

- **管道死锁防护**：所有外部命令执行均采用并发线程排空 `stdout` / `stderr`，禁止在读取管道前阻塞等待进程退出。
- **密码直连转免密**：启用高速同步前先以 `ssh -o BatchMode=yes` 探测免密；若失败，使用 `rclone reveal` 解密凭据并通过环境变量传入 `expect`（不出现在命令行参数中），幂等写入远端 `~/.ssh/authorized_keys`。
- **目录占用卸载失败**：普通 `umount` 失败时不静默强杀，向用户展示「强制卸载」按钮（调用 `diskutil unmount force`）并兜底终止残留 `rclone` 进程。
- **断连提醒防误报**：区分用户主动卸载/停止同步与意外断线；仅对后者弹出 macOS 系统通知与窗口顶部橙色警告条。
- **本地副本安全清理**：仅允许在同步停止后删除 `~/sync/<name>`，且强制经过二次确认弹窗，绝不影响远端文件。

## 4. 验收标准 (Acceptance Criteria)

- [x] `swiftc -Osize -parse-as-library -warnings-as-errors` 零警告通过编译
- [x] `./scripts/build.sh` 生成完整 `.app` 并通过 `codesign --verify --deep --strict`
- [x] 无任何硬编码个人路径、私钥、密码或私有测试 IP
- [x] SFTP 挂载与 Mutagen 双向同步均可在已知 IP + 用户名 + 密码条件下完成接入与断开
- [x] 卸载/停止同步后无孤儿 `rclone` 进程滞留，无活跃同步时 `mutagen daemon` 自动释放
- [x] 同步更新中英文 `README`、`CHANGELOG.md` 与 `docs/`
