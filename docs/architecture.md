# 架构设计与性能调优说明

## 1. 整体架构

**SFTP Mounter** 是一个零第三方 Swift 依赖的原生 macOS（SwiftUI + AppKit）桌面客户端，将两种互补的远端文件系统接入能力统一到同一张主机卡片下：

```text
+-------------------------------------------------------------------+
|                     SFTP Mounter.app (SwiftUI)                    |
|  - 纯 Swift INI 配置读取（~/.config/rclone/rclone.conf）            |
|  - 原生 Darwin.getfsstat() 内核挂载表监测                            |
|  - 并发 POSIX 非阻塞 TCP 断连探测 + macOS 系统通知                   |
|  - 孤儿 rclone 进程巡检回收 + 自适应进度轮询（1.5s / 8s / 0）        |
+-------------------------+----------------------+------------------+
                          |                      |
            模式 A：SFTP 挂载            模式 B：高速本地同步
                          v                      v
         +------------------------+    +-------------------------+
         |   rclone nfsmount      |    |    mutagen sync         |
         |  (用户态 NFSv3 桥接)    |    | (FSEvents ⇄ inotify)    |
         |  -> ~/mnt/<name>       |    | -> ~/sync/<name>        |
         +------------------------+    +-------------------------+
                          \                      /
                           v                    v
                 +--------------------------------------+
                 |     局域网远端 Linux 主机 (SSH/SFTP)  |
                 +--------------------------------------+
```

## 2. 为什么需要「双模式」？

实测在 67 ms Wi-Fi RTT 的局域网机器人开发机上（约 6,200 文件 / 524 MB 工程）：

| 场景 | SFTP 挂载（`~/mnt/`） | 高速本地同步（`~/sync/`） |
| --- | --- | --- |
| 首次接入 | ~1.5 秒（零拷贝） | 需首拉代码文件（支持忽略构建产物/3D 模型/权重） |
| 全仓目录遍历 / `rg` / `git` | 冷扫十几秒，热缓存 ~13 ms | **56 ms 恒定本地 NVMe SSD 速度** |
| 断网容错 | 读缓存可用，冷读/写等待 15s 超时 | **完全不卡死**，恢复联网后增量对齐 |
| 适用场景 | 临时浏览、直接查看大文件/日志/视频 | 本机 Mac Coding Agent / IDE 重度开发 |

## 3. 关键底层优化

1. **零子进程状态监测**：
   - 不再在定时轮询中派生 91 MB 的 `rclone config dump` 或 `/sbin/mount`，改用纯 Swift 解析 INI 与 macOS 原生 `Darwin.getfsstat()`，后台轮询子进程开销降低 >90%。
2. **SFTP 挂载参数面向 Agent 开发调优**：
   - `--vfs-cache-mode full --vfs-cache-max-size 1G --vfs-cache-max-age 1h`：重复读代码命中本地 SSD，同时防止缓存无限膨胀。
   - `--dir-cache-time 3m --attr-timeout 5s`：避免 Agent 思考间隙目录缓存失效重新冷扫。
   - `--vfs-fast-fingerprint --no-checksum --sftp-chunk-size 255k`：跳过远端 SSH `md5sum` 计算并增大局域网分片窗口。
   - `--daemon-timeout 15s`：将 macOS 默认 10 分钟 NFS 挂起超时压缩至 15 秒。
3. **Mutagen 高速同步优化**：
   - 启用 `--hash xxh128 --compression zstandard --scan-mode accelerated --symlink-mode posix-raw`。
   - 刷新采用 `mutagen sync flush --skip-wait`，彻底避免大文件同步期间阻塞界面。
   - 所有会话停止后自动执行 `mutagen daemon stop`，后台 0 MB 内存驻留。
4. **管道死锁与孤儿进程防护**：
   - 外部命令执行时并发读取 `stdout` / `stderr`，彻底规避 >64 KB 管道缓冲区死锁。
   - 卸载时强制 `SIGTERM -> SIGKILL` 回收对应 `rclone` 进程，且状态刷新时自动清理已脱离内核挂载表的孤儿进程。
