# todesk-update

[中文](README.md) | [English](README.en.md)

在 Arch/Manjaro 上用官方 ToDesk `.deb` 重新打包并更新 `todesk-bin` 的小工具。

## 为什么需要它

- AUR 的 `todesk-bin` 通常落后于官网（例如 AUR 5.2.4.0 vs 官网 5.2.5.0）。
- 官网下载现在接入了腾讯验证码，`makepkg` 自动下载可能拿到 JS 校验页，导致校验失败。
- 直接把 deb 解压覆盖到 `/opt/todesk` 会让 pacman 的文件数据库和实际文件不一致，后续更新容易冲突。

本脚本走的是 AUR 评论里推荐的路线：**本地 deb + AUR PKGBUILD + makepkg -si**，这样仍然由 pacman 管理，依赖、systemd 服务和 `todesk.install` 的安装后处理都会保留。

## 用法

```bash
chmod +x update-todesk.sh

# 自动探测官网最新通用 amd64 版并更新
./update-todesk.sh

# 下载并安装指定版本
./update-todesk.sh -v 5.2.5.0

# 使用已经下载好的 deb
./update-todesk.sh -d ~/Downloads/todesk-v5.2.5.0-amd64.deb

# 强制使用 UOS/麒麟等专用版（不推荐，兼容性自负）
./update-todesk.sh -d ~/Downloads/todesk-v5.2.5.0-uos-amd64.deb --allow-variant

# AUR 的 package() 与新版 deb 目录结构不兼容时
./update-todesk.sh --repack -d ~/Downloads/todesk-v5.2.5.0-amd64.deb
```

其他选项：

| 选项 | 说明 |
| --- | --- |
| `-y, --yes` | 非交互，`makepkg`/`pacman` 使用 `--noconfirm` |
| `-k, --keep` | 保留构建目录，便于排查失败 |
| `-f, --force` | 允许同版本或降级重建 |
| `--repack` | 不按 AUR 的 `package()` 布局，按 deb 原始目录重打包 |
| `--allow-variant` | 允许 UOS/麒麟/中标等专用版 |
| `-h, --help` | 显示帮助 |

## 它做了什么

1. 校验输入是不是有效的 deb（`!<arch>`）。
2. 克隆/更新 AUR 的 `todesk-bin` PKGBUILD 到 `~/.cache/todesk-update/aur-todesk-bin`。
3. 复制一份到 `~/.cache/todesk-update/build`，修改 `pkgver`、`source_x86_64`、`sha256sums_x86_64`。
4. 运行 `makepkg -si` 构建并安装（安装阶段会调用 `sudo`）。
5. 执行 `systemctl enable --now todeskd.service`。
6. 把构建出的包备份到 `~/.cache/todesk-update/packages/`，并提示旧包回滚路径。

构建缓存目录可以用环境变量覆盖：

```bash
TODESK_UPDATE_WORKDIR=/path/to/work ./update-todesk.sh -d ~/Downloads/xxx.deb
```

## 依赖

- **AUR [`todesk-bin`](https://aur.archlinux.org/packages/todesk-bin)**：脚本每次运行都会 clone/fetch 它的 `PKGBUILD`（以及 `todesk.install`），并在其基础上修改 `pkgver`、`source_x86_64`、`sha256sums_x86_64`；`--repack` 也会先同步该仓库（拉取失败时使用本地缓存）。本仓库不内置也不分发 `todesk-bin` 的 PKGBUILD 或 ToDesk 的二进制/deb。
- **构建工具**：`base-devel`（`makepkg`、`fakeroot`）、`pacman`、`git`、`curl`、`wget`、`tar`。
- **打包依赖**（随 `PKGBUILD` 声明并安装）：`gtk3`、`libappindicator-gtk3`、`noto-fonts-cjk`、`nss`、`libpulse`。
- **运行时**：需要联网访问 AUR 与官网页面 / `https://dl.todesk.com`；`wayland-watcher` 依赖 `todesk-bin` 安装的 `/opt/todesk/bin/ToDesk_Session` 和 `todeskd.service`。

## 附带：Wayland 被控卡 100% 的 watcher（`wayland-watcher/`）

在 GNOME Wayland 下，ToDesk 被控端可能卡在 100%：`ToDesk_Service`（root 系统服务）通过 `runuser` 拉起的 `ToDesk_Session` 属于系统服务上下文，无法完成 XDG Desktop Portal 的 ScreenCast 授权，helper 会秒退。在用户会话里启动同一个 helper 则可以正常完成授权和 PipeWire 采集。

`wayland-watcher/todesk-wayland-watcher` 监听 `todeskd` 的 `runuser` 日志，在服务尝试建立视频会话时从用户会话启动 helper。ToDesk 5.2.5 起 helper 会校验 logind 的当前会话 ID，脚本通过 `loginctl` 动态获取。

### 安装

```bash
install -Dm755 wayland-watcher/todesk-wayland-watcher ~/.local/bin/todesk-wayland-watcher
install -Dm644 wayland-watcher/todesk-wayland-watcher.service \
  ~/.config/systemd/user/todesk-wayland-watcher.service
systemctl --user daemon-reload
systemctl --user enable --now todesk-wayland-watcher.service

# 可选：故障诊断 / 证据采集脚本（只读）
install -Dm755 wayland-watcher/todesk-wayland-diag ~/.local/bin/todesk-wayland-diag
install -Dm755 wayland-watcher/todesk-capture-run ~/.local/bin/todesk-capture-run
```

### 卸载

```bash
systemctl --user disable --now todesk-wayland-watcher.service
rm -f ~/.local/bin/todesk-wayland-watcher \
      ~/.config/systemd/user/todesk-wayland-watcher.service
```

说明：

- 这是针对闭源 ToDesk 的 workaround。ToDesk 更新后如果端口或日志格式变化，可能需要同步调整。
- 默认按 GNOME Wayland 环境启动 helper；可用环境变量覆盖 `TODESK_HELPER`、`TODESK_LOCAL_PORT`、`WAYLAND_DISPLAY`。
- `todesk-wayland-diag [时间窗口]` 输出会话环境、库链接、portal 日志等诊断信息；`todesk-capture-run [秒数]` 抓取一次被控失败过程的证据到 `~/todesk-capture/`。

## 注意

- **不要用 `sudo` 运行本脚本**。`makepkg` 拒绝以 root 运行，脚本会在安装阶段自己调用 `sudo`。
- 官网通用版文件名是 `todesk-v<版本>-amd64.deb`；`-uos-`、`-kylin-`、`-nfschina-` 是国产系统适配版，Arch/Manjaro 不建议用。
- ToDesk Linux 不支持 Wayland，远控异常时请切换到 X11。
- 回滚：

```bash
sudo pacman -U ~/.cache/yay/todesk-bin/todesk-bin-<旧版本>-1-x86_64.pkg.tar.zst
```

或者使用脚本备份的包：

```bash
sudo pacman -U ~/.cache/todesk-update/packages/todesk-bin-<版本>-1-x86_64.pkg.tar.zst
```

## 许可证

MIT，见 [LICENSE](LICENSE)。

本仓库只包含脚本，不包含 ToDesk 的二进制或 `.deb` 安装包；ToDesk 是其各自权利人的产品与商标。重打包 PKGBUILD 的生成参考了 AUR `todesk-bin` 的包结构。
