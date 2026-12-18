#!/usr/bin/env bash
# update-todesk.sh — 用官方 .deb 重新打包并更新 Arch/Manjaro 上的 ToDesk (todesk-bin)
#
# 背景：AUR 的 todesk-bin 常落后于官网；官网下载有腾讯验证码，makepkg 直接下载
# 可能拿到 JS 校验页。本脚本固定使用「本地 deb + AUR PKGBUILD」打包，保留
# pacman 管理、依赖关系和 todesk.install 的安装后处理。
#
# 用法:
#   ./update-todesk.sh                          # 自动探测官网最新通用 amd64 版
#   ./update-todesk.sh -v 5.2.5.0               # 下载指定版本的通用 amd64 deb
#   ./update-todesk.sh -d ~/Downloads/xxx.deb   # 使用本地 deb
#   ./update-todesk.sh -d ~/Downloads/xxx-uos-amd64.deb --allow-variant
#
# 选项:
#   -d, --deb PATH        使用本地 deb
#   -v, --version VER     从官网下载指定版本（通用 amd64）
#   -y, --yes             非交互（makepkg/pacman 使用 --noconfirm）
#   -k, --keep            保留构建目录
#   -f, --force           允许同版本或降级重建
#       --repack          按 deb 原始目录重打包（AUR package() 不兼容时用）
#       --allow-variant   允许 UOS/麒麟/中标等专用版（不推荐）
#   -h, --help            显示帮助
#
# 环境变量:
#   TODESK_UPDATE_WORKDIR 构建缓存目录（默认 ~/.cache/todesk-update）

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK_DIR="${TODESK_UPDATE_WORKDIR:-${XDG_CACHE_HOME:-$HOME/.cache}/todesk-update}"
AUR_CACHE="$WORK_DIR/aur-todesk-bin"
BUILD_DIR="$WORK_DIR/build"
DL_DIR="$WORK_DIR/downloads"
PKG_OUT_DIR="$WORK_DIR/packages"
AUR_URL="https://aur.archlinux.org/todesk-bin.git"
OFFICIAL_PAGE="https://www.todesk.com/linux.html"
DL_BASE="https://dl.todesk.com/linux"
UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"

if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_CYA=$'\e[36m'; C_RST=$'\e[0m'
else
  C_RED=; C_GRN=; C_YEL=; C_CYA=; C_RST=
fi

info() { printf '%s[*]%s %s\n' "$C_CYA" "$C_RST" "$*" >&2; }
ok()   { printf '%s[+]%s %s\n' "$C_GRN" "$C_RST" "$*" >&2; }
warn() { printf '%s[!]%s %s\n' "$C_YEL" "$C_RST" "$*" >&2; }
die()  { printf '%s[x]%s %s\n' "$C_RED" "$C_RST" "$*" >&2; exit 1; }

usage() {
  cat >&2 <<'EOF'
update-todesk.sh — 用官方 .deb 重新打包并更新 Arch/Manjaro 上的 ToDesk

用法:
  ./update-todesk.sh                          自动探测官网最新通用 amd64 版
  ./update-todesk.sh -v 5.2.5.0               下载指定版本的通用 amd64 deb
  ./update-todesk.sh -d ~/Downloads/xxx.deb   使用本地 deb

选项:
  -d, --deb PATH        使用本地 deb
  -v, --version VER     从官网下载指定版本（通用 amd64）
  -y, --yes             非交互（makepkg/pacman 使用 --noconfirm）
  -k, --keep            保留构建目录
  -f, --force           允许同版本或降级重建
      --repack          按 deb 原始目录重打包（AUR package() 不兼容时用）
      --allow-variant   允许 UOS/麒麟/中标等专用版（不推荐）
  -h, --help            显示帮助

说明:
  * 不要用 sudo 运行本脚本；安装阶段脚本会自动调用 sudo。
  * 构建缓存在 ~/.cache/todesk-update（可用 TODESK_UPDATE_WORKDIR 覆盖）。
  * 新构建的安装包会备份到缓存目录的 packages/ 下，便于回滚。
EOF
}

FORCE=0
ASSUME_YES=0
KEEP=0
ALLOW_VARIANT=0
REPACK=0
DEB_PATH=""
VERSION=""
VER=""
VARIANT=""
DEB_ARCH=""
OLD_VER=""

parse_args() {
  while (($#)); do
    case "$1" in
      -d|--deb)
        [[ $# -ge 2 ]] || die "$1 需要一个路径参数"
        DEB_PATH=$2; shift 2 ;;
      -v|--version)
        [[ $# -ge 2 ]] || die "$1 需要一个版本号"
        VERSION=$2; shift 2 ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      -k|--keep) KEEP=1; shift ;;
      -f|--force) FORCE=1; shift ;;
      --repack) REPACK=1; shift ;;
      --allow-variant) ALLOW_VARIANT=1; shift ;;
      -h|--help) usage; exit 0 ;;
      --) shift; break ;;
      -*) die "未知选项: $1（-h 查看帮助）" ;;
      *)
        if [[ -z $DEB_PATH ]]; then
          DEB_PATH=$1; shift
        else
          die "多余参数: $1"
        fi ;;
    esac
  done
  if (($#)); then
    if [[ -z $DEB_PATH ]]; then
      DEB_PATH=$1
    else
      die "多余参数: $1"
    fi
  fi
}

is_deb() {
  [[ -f $1 && $(head -c 8 -- "$1" 2>/dev/null) == '!<arch>' ]]
}

parse_deb_name() {
  local base=$1 core n
  local parts=()
  [[ $base == todesk-v*.deb ]] || die "文件名格式不认识: $base"
  core=${base#todesk-v}
  core=${core%.deb}
  IFS='-' read -r -a parts <<< "$core"
  ((${#parts[@]} >= 2)) || die "文件名格式不认识: $base"
  VER=${parts[0]}
  DEB_ARCH=${parts[${#parts[@]}-1]}
  [[ $VER =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "无法从文件名解析版本: $base"
  if ((${#parts[@]} == 2)); then
    VARIANT=generic
  else
    n=$((${#parts[@]} - 2))
    VARIANT=$(IFS='-'; printf '%s' "${parts[*]:1:n}")
  fi
  case "$DEB_ARCH" in
    amd64|arm64|armv7l) ;;
    *) die "不支持的架构: $DEB_ARCH" ;;
  esac
}

check_arch() {
  local host
  host=$(uname -m)
  [[ $host == x86_64 ]] || die "本脚本目前只支持 x86_64（当前: $host）"
  [[ $DEB_ARCH == amd64 ]] || die "deb 架构是 $DEB_ARCH，与本机 x86_64 不匹配"
}

check_variant() {
  if [[ $VARIANT != generic ]]; then
    warn "这是 '$VARIANT' 专用版（官网给统信 UOS / 麒麟等适配的），Arch/Manjaro 应使用通用 amd64 版。"
    if (( ! ALLOW_VARIANT )); then
      die "已拒绝。用 -v ${VER} 自动下载通用版，或加 --allow-variant 强制继续。"
    fi
    warn "按 --allow-variant 继续，兼容性自负。"
  fi
}

installed_version() {
  pacman -Q todesk-bin 2>/dev/null | awk '{print $2}' | sed -E 's/-[0-9]+$//' || true
}

check_installed() {
  local inst cmp
  inst=$(installed_version)
  OLD_VER=$inst
  if [[ -n $inst ]]; then
    cmp=$(vercmp "$VER" "$inst" 2>/dev/null || true)
    [[ -n $cmp ]] || cmp=0
    if ((cmp <= 0)) && (( ! FORCE )); then
      die "已安装 todesk-bin ${inst}，目标 ${VER} 不比它新。要强制重建请加 --force。"
    fi
    info "已安装 ${inst}，准备更新到 ${VER}"
  else
    info "未检测到已安装的 todesk-bin，准备安装 ${VER}"
  fi
}

download_version() {
  local ver=$1 base url dest
  base="todesk-v${ver}-amd64.deb"
  url="${DL_BASE}/${base}"
  mkdir -p -- "$DL_DIR"
  dest="$DL_DIR/$base"
  if is_deb "$dest"; then
    ok "使用已缓存: $dest"
  else
    rm -f -- "$dest"
    info "下载: $url"
    if ! curl -fL --retry 3 --connect-timeout 20 -A "$UA" -o "$dest" "$url"; then
      rm -f -- "$dest"
      die "下载失败: $url"
    fi
    if ! is_deb "$dest"; then
      rm -f -- "$dest"
      die "下载内容不是 deb（可能被验证码拦截）。请用浏览器下载后通过 -d 指定。"
    fi
    ok "已下载: $dest"
  fi
  DEB_PATH=$dest
}

detect_latest_version() {
  local page ver
  info "从官网页面探测最新通用 amd64 版本..."
  page=$(curl -fsSL --max-time 30 -A "$UA" "$OFFICIAL_PAGE") || die "无法访问 $OFFICIAL_PAGE"
  ver=$(printf '%s\n' "$page" \
    | grep -oE 'todesk-v[0-9]+(\.[0-9]+)+-amd64\.deb' \
    | sed -E 's/^todesk-v//; s/-amd64\.deb$//' \
    | sort -Vu | tail -n1 || true)
  [[ -n $ver ]] || die "未能从官网页面解析出版本，请用 -v <版本> 指定"
  printf '%s\n' "$ver"
}

use_local_deb() {
  local base
  [[ -f $DEB_PATH ]] || die "找不到 deb: $DEB_PATH"
  DEB_PATH=$(readlink -f -- "$DEB_PATH")
  base=$(basename -- "$DEB_PATH")
  is_deb "$DEB_PATH" || die "不是有效的 deb 文件: $DEB_PATH"
  parse_deb_name "$base"
  ok "本地 deb: $DEB_PATH"
}

sync_aur() {
  mkdir -p -- "$WORK_DIR"
  if [[ -e $AUR_CACHE && ! -d $AUR_CACHE/.git ]]; then
    rm -rf -- "$AUR_CACHE"
  fi
  if [[ -d $AUR_CACHE/.git ]]; then
    info "同步 AUR 仓库缓存..."
    if git -C "$AUR_CACHE" fetch --depth=1 origin >/dev/null 2>&1; then
      git -C "$AUR_CACHE" reset --hard FETCH_HEAD >/dev/null
    else
      warn "AUR 拉取失败，继续使用本地缓存"
    fi
  else
    info "克隆 AUR 仓库..."
    git clone --depth=1 "$AUR_URL" "$AUR_CACHE"
  fi
  [[ -f $AUR_CACHE/PKGBUILD ]] || die "AUR 缓存中找不到 PKGBUILD"
  rm -rf -- "$BUILD_DIR"
  cp -a -- "$AUR_CACHE" "$BUILD_DIR"
  rm -rf -- "$BUILD_DIR/.git"
}

write_repack_pkgbuild() {
  local base=$1 sum
  sum=$(sha256sum -- "$BUILD_DIR/$base" | awk '{print $1}') || die "计算 sha256 失败"
  cat > "$BUILD_DIR/PKGBUILD" <<'EOF'
pkgname=todesk-bin
pkgver=@VER@
pkgrel=1
pkgdesc="Remote control and team work"
arch=('x86_64')
url="https://www.todesk.com/"
license=('LicenseRef-proprietary')
depends=('gtk3' 'libappindicator-gtk3' 'noto-fonts-cjk' 'nss' 'libpulse')
makedepends=('tar')
provides=('todesk')
conflicts=('todesk')
options=('!strip' 'emptydirs')
install=todesk.install
source=("@BASE@")
sha256sums=('@SUM@')

build() {
  mkdir -p "$srcdir/build"
  local f
  for f in "$srcdir"/data.tar.*; do
    tar -xf "$f" -C "$srcdir/build"
  done
}

package() {
  cp -a "$srcdir/build/." "$pkgdir/"

  # deb 里是 /usr/local/bin/todesk，这里并入 /usr/bin
  if [[ -d "$pkgdir/usr/local/bin" ]]; then
    install -dm755 "$pkgdir/usr/bin"
    cp -a "$pkgdir/usr/local/bin/." "$pkgdir/usr/bin/"
  fi
  rm -rf "$pkgdir/usr/local"

  # systemd unit 放到 Arch 惯用的 /usr/lib/systemd/system
  if [[ -f "$pkgdir/etc/systemd/system/todeskd.service" ]]; then
    install -Dm644 "$pkgdir/etc/systemd/system/todeskd.service" \
      "$pkgdir/usr/lib/systemd/system/todeskd.service"
    rm -f "$pkgdir/etc/systemd/system/todeskd.service"
  fi

  install -dm755 "$pkgdir/opt/todesk/config"

  if [[ -d "$pkgdir/opt/todesk/bin" ]]; then
    find "$pkgdir/opt/todesk/bin" -maxdepth 1 -type f -exec chmod 755 {} +
  fi
}
EOF
  sed -i "s/@VER@/${VER}/g; s/@BASE@/${base}/g; s/@SUM@/${sum}/g" "$BUILD_DIR/PKGBUILD"
  if [[ ! -f "$BUILD_DIR/todesk.install" ]]; then
    warn "AUR 缓存里没有 todesk.install，移除 PKGBUILD 的 install 行"
    sed -i '/^install=/d' "$BUILD_DIR/PKGBUILD"
  fi
  grep -qxF "pkgver=${VER}" "$BUILD_DIR/PKGBUILD" || die "生成 PKGBUILD 失败"
  grep -qF -- "$base" "$BUILD_DIR/PKGBUILD" || die "生成 PKGBUILD 失败"
  grep -qF -- "$sum" "$BUILD_DIR/PKGBUILD" || die "生成 PKGBUILD 失败"
}

patch_pkgbuild() {
  local base=$1 sum
  [[ $base =~ ^[A-Za-z0-9._-]+$ ]] || die "deb 文件名含特殊字符，拒绝处理: $base"
  cp -f -- "$DEB_PATH" "$BUILD_DIR/$base"
  if (( REPACK )); then
    write_repack_pkgbuild "$base"
    ok "已生成通用重打包 PKGBUILD (pkgver=$VER)"
    return 0
  fi
  (
    cd "$BUILD_DIR"
    sed -i -E "s/^pkgver=.*/pkgver=${VER}/" PKGBUILD
    sed -i -E "s/^pkgrel=.*/pkgrel=1/" PKGBUILD
    sed -i -E "s|^source_x86_64=.*|source_x86_64=(\"${base}\")|" PKGBUILD
    sum=$(sha256sum -- "$base" | awk '{print $1}') || die "计算 sha256 失败"
    sed -i -E "s|^sha256sums_x86_64=.*|sha256sums_x86_64=('${sum}')|" PKGBUILD
    grep -qE "^pkgver=${VER}$" PKGBUILD || die "修改 pkgver 失败"
    grep -qF -- "$base" PKGBUILD || die "修改 source_x86_64 失败"
    grep -qF -- "$sum" PKGBUILD || die "修改 sha256sums_x86_64 失败"
  )
  ok "PKGBUILD 已指向 $base (pkgver=$VER)"
}

confirm() {
  printf '\n' >&2
  printf '  目标版本 : %s\n' "$VER" >&2
  printf '  deb 文件 : %s\n' "$DEB_PATH" >&2
  printf '  构建目录 : %s\n' "$BUILD_DIR" >&2
  printf '\n' >&2
  (( ASSUME_YES )) && return 0
  local ans
  read -r -p "继续构建并通过 pacman 安装? [y/N] " ans || ans=""
  [[ $ans =~ ^[Yy]([Ee][Ss])?$ ]] || { info "已取消"; exit 0; }
}

run_makepkg() {
  local opts=(-si)
  (( ASSUME_YES )) && opts+=(--noconfirm)
  info "运行: makepkg ${opts[*]}"
  if ! (cd "$BUILD_DIR" && makepkg "${opts[@]}"); then
    cat >&2 <<EOF

构建或安装失败。
如果错误集中在 package()（例如找不到 opt/todesk/bin/ToDesk、opt/todesk/lib、
usr/local/bin/todesk 等），说明新 deb 的目录结构与 AUR PKGBUILD 不一致。
先查看 deb 实际内容：
  cd "$BUILD_DIR"
  tar -tf src/data.tar.xz | head -80
然后按实际路径修改 PKGBUILD 的 package()，或用 -k 保留构建目录后排查。
如果不想手工改，直接加 --repack 重新运行：脚本会按 deb 原始目录生成一个
通用 PKGBUILD，不再依赖 AUR 的 package() 路径假设。
EOF
    exit 1
  fi
}

post_install() {
  local pkgfile oldpkg
  pkgfile=$(find "$BUILD_DIR" -maxdepth 1 -type f -name 'todesk-bin-*.pkg.tar.*' -print -quit 2>/dev/null || true)
  if [[ -n $pkgfile ]]; then
    mkdir -p -- "$PKG_OUT_DIR"
    cp -f -- "$pkgfile" "$PKG_OUT_DIR/"
    ok "安装包已备份: $PKG_OUT_DIR/$(basename -- "$pkgfile")"
  fi

  if command -v systemctl >/dev/null 2>&1; then
    if sudo systemctl enable --now todeskd.service; then
      ok "todeskd.service 已启用并运行"
    else
      warn "todeskd.service 启动失败，请检查: journalctl -u todeskd -b"
    fi
  fi

  printf '\n' >&2
  pacman -Q todesk-bin 2>/dev/null || true

  if [[ -n ${OLD_VER:-} ]]; then
    oldpkg=$(find "$HOME/.cache/yay/todesk-bin" /var/cache/pacman/pkg \
      -maxdepth 1 -type f -name "todesk-bin-${OLD_VER}-*.pkg.tar.*" \
      -print -quit 2>/dev/null || true)
    if [[ -n $oldpkg ]]; then
      printf '\n' >&2
      info "旧版安装包: $oldpkg"
      info "回滚命令: sudo pacman -U '$oldpkg'"
    fi
  fi

  cat >&2 <<'EOF'

注意：ToDesk Linux 不支持 Wayland，远控异常时请切换到 X11。
EOF
}

cleanup() {
  if (( KEEP )); then
    info "构建目录保留: $BUILD_DIR"
  else
    rm -rf -- "$BUILD_DIR"
  fi
}

main() {
  parse_args "$@"
  (( EUID != 0 )) || die "不要用 root/sudo 运行本脚本；makepkg 会拒绝，安装阶段会自动调用 sudo。"

  local c
  for c in makepkg git curl wget tar find fakeroot sha256sum vercmp pacman sudo awk sed grep sort; do
    command -v "$c" >/dev/null 2>&1 || die "缺少命令: $c"
  done

  if [[ -n $DEB_PATH ]]; then
    use_local_deb
  else
    if [[ -z $VERSION ]]; then
      VERSION=$(detect_latest_version)
    fi
    [[ $VERSION =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "版本号格式不对: $VERSION"
    download_version "$VERSION"
    parse_deb_name "$(basename -- "$DEB_PATH")"
    [[ $VER == "$VERSION" ]] || warn "文件名解析出的版本 $VER 与请求的 $VERSION 不一致"
  fi

  check_arch
  check_variant
  check_installed

  local base
  base=$(basename -- "$DEB_PATH")
  sync_aur
  patch_pkgbuild "$base"
  confirm
  run_makepkg
  post_install
  cleanup
}

main "$@"
