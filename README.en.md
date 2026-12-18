# todesk-update

[中文](README.md) | [English](README.en.md)

A small tool for Arch/Manjaro that repackages the official ToDesk `.deb` to update `todesk-bin`.

## Why is it needed

- The AUR `todesk-bin` often lags behind the official site (e.g. AUR 5.2.4.0 vs official 5.2.5.0).
- The official download page now uses Tencent Captcha, so `makepkg`'s automatic download may receive a JS challenge page and fail checksum verification.
- Extracting the deb directly over `/opt/todesk` desynchronizes pacman's file database from the actual files, leading to conflicts on later updates.

This script follows the approach recommended in the AUR comments: **local deb + AUR PKGBUILD + makepkg -si**. The package is still managed by pacman, and dependencies, the systemd service, and `todesk.install` post-install handling are all preserved.

## Usage

```bash
chmod +x update-todesk.sh

# Auto-detect the latest generic amd64 build from the official site and update
./update-todesk.sh

# Download and install a specific version
./update-todesk.sh -v 5.2.5.0

# Use an already downloaded deb
./update-todesk.sh -d ~/Downloads/todesk-v5.2.5.0-amd64.deb

# Force a vendor-specific build (UOS/Kylin, etc.; not recommended, use at your own risk)
./update-todesk.sh -d ~/Downloads/todesk-v5.2.5.0-uos-amd64.deb --allow-variant

# When the AUR package() is incompatible with the new deb layout
./update-todesk.sh --repack -d ~/Downloads/todesk-v5.2.5.0-amd64.deb
```

Other options:

| Option | Description |
| --- | --- |
| `-y, --yes` | Non-interactive; passes `--noconfirm` to `makepkg`/`pacman` |
| `-k, --keep` | Keep the build directory for troubleshooting |
| `-f, --force` | Allow rebuilding the same or an older version |
| `--repack` | Repackage using the original deb layout instead of the AUR `package()` |
| `--allow-variant` | Allow vendor-specific builds (UOS/Kylin/NFSC etc.) |
| `-h, --help` | Show help |

## What it does

1. Validates that the input is a valid deb (`!<arch>`).
2. Clones/updates the AUR `todesk-bin` PKGBUILD into `~/.cache/todesk-update/aur-todesk-bin`.
3. Copies it to `~/.cache/todesk-update/build` and updates `pkgver`, `source_x86_64`, and `sha256sums_x86_64`.
4. Runs `makepkg -si` to build and install (the install phase invokes `sudo`).
5. Runs `systemctl enable --now todeskd.service`.
6. Backs up the built package to `~/.cache/todesk-update/packages/` and prints the rollback path for the old package.

The build cache directory can be overridden with an environment variable:

```bash
TODESK_UPDATE_WORKDIR=/path/to/work ./update-todesk.sh -d ~/Downloads/xxx.deb
```

## Dependencies

- **AUR [`todesk-bin`](https://aur.archlinux.org/packages/todesk-bin)**: on every run the script clones/fetches its `PKGBUILD` (and `todesk.install`) and modifies `pkgver`, `source_x86_64`, and `sha256sums_x86_64` on top of it; `--repack` also syncs that repo first (falling back to the local cache if fetching fails). This repository neither bundles nor redistributes the `todesk-bin` PKGBUILD or ToDesk binaries/debs.
- **Build tools**: `base-devel` (`makepkg`, `fakeroot`), `pacman`, `git`, `curl`, `wget`, `tar`.
- **Package dependencies** (declared in the `PKGBUILD` and installed): `gtk3`, `libappindicator-gtk3`, `noto-fonts-cjk`, `nss`, `libpulse`.
- **Runtime**: network access to AUR and the official page / `https://dl.todesk.com` is required; `wayland-watcher` depends on `/opt/todesk/bin/ToDesk_Session` and `todeskd.service` installed by `todesk-bin`.

## Included: watcher for incoming connections stuck at 100% on Wayland (`wayland-watcher/`)

On GNOME Wayland, an incoming ToDesk session may hang at 100%: `ToDesk_Session`, launched by `ToDesk_Service` (a root system service) via `runuser`, runs in the system-service context and cannot complete XDG Desktop Portal's ScreenCast authorization, so the helper exits immediately. Launching the same helper inside the user session completes authorization and PipeWire capture normally.

`wayland-watcher/todesk-wayland-watcher` watches `todeskd`'s `runuser` log lines and launches the helper from the user session whenever the service attempts to establish a video session. Starting with ToDesk 5.2.5, the helper validates the current logind session ID; the script obtains it dynamically via `loginctl`.

### Install

```bash
install -Dm755 wayland-watcher/todesk-wayland-watcher ~/.local/bin/todesk-wayland-watcher
install -Dm644 wayland-watcher/todesk-wayland-watcher.service \
  ~/.config/systemd/user/todesk-wayland-watcher.service
systemctl --user daemon-reload
systemctl --user enable --now todesk-wayland-watcher.service

# Optional: diagnostics / evidence capture scripts (read-only)
install -Dm755 wayland-watcher/todesk-wayland-diag ~/.local/bin/todesk-wayland-diag
install -Dm755 wayland-watcher/todesk-capture-run ~/.local/bin/todesk-capture-run
```

### Uninstall

```bash
systemctl --user disable --now todesk-wayland-watcher.service
rm -f ~/.local/bin/todesk-wayland-watcher \
      ~/.config/systemd/user/todesk-wayland-watcher.service
```

Notes:

- This is a workaround for the closed-source ToDesk client. If a ToDesk update changes the port or log format, it may need to be adjusted.
- By default the helper is launched with a GNOME Wayland environment; override with `TODESK_HELPER`, `TODESK_LOCAL_PORT`, and `WAYLAND_DISPLAY`.
- `todesk-wayland-diag [window]` prints diagnostics such as the session environment, library linkage, and portal logs; `todesk-capture-run [seconds]` captures evidence of one failed incoming session into `~/todesk-capture/`.

## Notes

- **Do not run this script with `sudo`.** `makepkg` refuses to run as root; the script calls `sudo` itself during the install phase.
- The official generic package is named `todesk-v<version>-amd64.deb`; `-uos-`, `-kylin-`, and `-nfschina-` are builds for Chinese domestic OSes and are not recommended on Arch/Manjaro.
- ToDesk for Linux does not support Wayland; switch to X11 if remote control misbehaves.
- Rollback:

```bash
sudo pacman -U ~/.cache/yay/todesk-bin/todesk-bin-<old-version>-1-x86_64.pkg.tar.zst
```

Or use the package backed up by the script:

```bash
sudo pacman -U ~/.cache/todesk-update/packages/todesk-bin-<version>-1-x86_64.pkg.tar.zst
```

## License

MIT, see [LICENSE](LICENSE).

This repository contains only scripts, not ToDesk binaries or `.deb` packages; ToDesk is a product and trademark of its respective owners. The generated repack PKGBUILD is based on the package layout of the AUR `todesk-bin`.
