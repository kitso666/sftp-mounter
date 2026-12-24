# 故障排查 (Troubleshooting)

## 1. 提示「未找到 rclone」或「未找到 mutagen」

请通过 Homebrew 安装运行时依赖：

```bash
brew install rclone
brew install mutagen-io/mutagen/mutagen
```

确认可执行文件位于 `/opt/homebrew/bin/`（Apple Silicon）或 `/usr/local/bin/`（Intel）。

## 2. 卸载 SFTP 挂载时提示目录被占用 (`Resource busy`)

通常是因为某个终端窗口当前正 `cd` 在 `~/mnt/<名称>` 目录下，或访达正在预览该目录中的文件：

1. 将终端切出该目录（例如执行 `cd ~`）并关闭对应访达窗口后重试「卸载」。
2. 或直接点击底栏右侧出现的 **「强制卸载」**（底层调用 `diskutil unmount force` 并清理对应 `rclone` 进程）。

## 3. 高速本地同步首次拉取较慢

首次同步会把远端项目目录完整拉取到 `~/sync/<名称>`。若工程内包含大体积构建产物、模型权重或 3D 网格文件：

1. 在「选目录」弹窗中点击 **「+ 忽略 3D模型/权重/视频」**。
2. 如不需要在 Mac 本地运行 `git` 命令，取消勾选 **「同步 `.git` 目录」**。
3. 尽量只选择具体的代码子目录（如 `my_workspace/src`），不要同步整个用户主目录。

## 4. 高速同步提示「远端主机未允许公钥登录」

Mutagen 依赖非交互式 SSH 免密通道。应用会自动尝试用已保存密码部署 `~/.ssh/id_ed25519.pub`；若远端 `/etc/ssh/sshd_config` 显式关闭了 `PubkeyAuthentication`，请：
- 在远端开启 `PubkeyAuthentication yes` 并重启 `sshd`；或
- 直接使用无需公钥登录的 **「SFTP 挂载」** 模式。

## 5. 如何查看详细挂载日志

每个主机的挂载日志位于 `~/.cache/rclone/<名称>-mount.log`（超过 1 MB 自动轮转）。挂载失败时底栏也会直接出现 **「查看日志」** 按钮。
