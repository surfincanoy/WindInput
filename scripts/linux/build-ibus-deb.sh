#!/usr/bin/env bash
# 在 Ubuntu 22.04（glibc 2.35）环境里构建并组装两个 IBus 路线系统包：
#   windinput-core —— 核心服务、数据同步进程、设置程序、词库数据、设置入口与图标；
#   windinput-ibus —— IBus 前端二进制、IBus 组件注册文件、GNOME「首选项」入口。
# 不包含 Fcitx5 addon、GNOME Shell 扩展、用户级安装路径或用户配置。
#
# 两处调用，不要在别的发行版上直接跑（会引入更高版本的 glibc 符号）：
#   - scripts/linux/package-ibus-deb.sh：本机 docker 容器里；
#   - CI 的 ubuntu-22.04 / ubuntu-22.04-arm 原生 runner。
#
# 环境变量：
#   DEB_VERSION    必填，deb 的 Version 字段
#   APP_VERSION    必填，产品版本（docs/VERSION 口径）
#   SRC_DIR        WindInput 仓库根（/src）
#   DATA_DIR       随包分发的词库/方案目录（/data）
#   SETTING_DIR    设置程序仓库（/ws/wind-setting）
#   WORK_DIR       构建缓存与暂存（/work）
#   OUT_DIR        产物目录（/out）
#   SERVICE_TARGET / SETTING_TARGET / IBUS_TARGET  三份 cargo target 目录
set -euxo pipefail

export PATH=/opt/cargo/bin:$PATH
: "${DEB_VERSION:?}" "${APP_VERSION:?}"
SRC_DIR="${SRC_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DATA_DIR="${DATA_DIR:-$SRC_DIR/build_dev/data}"
SETTING_DIR="${SETTING_DIR:-$SRC_DIR/../wind-setting}"
WORK_DIR="${WORK_DIR:-/tmp/windinput-ibus-deb-work}"
OUT_DIR="${OUT_DIR:-$WORK_DIR/out}"
SERVICE_TARGET="${SERVICE_TARGET:-$WORK_DIR/target}"
SETTING_TARGET="${SETTING_TARGET:-$WORK_DIR/target-setting}"
IBUS_TARGET="${IBUS_TARGET:-$WORK_DIR/target-ibus}"
CORE_STAGE="${CORE_STAGE:-$WORK_DIR/stage-core/pkg}"
IBUS_STAGE="${IBUS_STAGE:-$WORK_DIR/stage-ibus/pkg}"
ARCH="$(dpkg --print-architecture)"
mkdir -p "$WORK_DIR" "$OUT_DIR"

# 服务与设置程序的构建方式与现有 stage-linux.sh 保持一致；IBus 前端单独一份 target，
# 避免与服务路径依赖的 feature 集合互相影响缓存。
(cd "$SRC_DIR/wind_input" && CARGO_TARGET_DIR="$SERVICE_TARGET" \
    cargo build --release -p wind_service --features linux-host \
    && cargo build --release -p wind_sync_host)
(cd "$SETTING_DIR" && WIND_APP_VERSION="$APP_VERSION" CARGO_TARGET_DIR="$SETTING_TARGET" \
    cargo build --release)
(cd "$SRC_DIR/wind_ibus" && CARGO_TARGET_DIR="$IBUS_TARGET" \
    cargo build --release)

# ── windinput-core：服务 + 同步 + 设置 + 数据 ──
C="$CORE_STAGE"
rm -rf "$C"
install -Dm755 "$SERVICE_TARGET/release/wind_input" "$C/usr/lib/windinput/wind_input"
install -Dm755 "$SERVICE_TARGET/release/wind_input_sync" "$C/usr/lib/windinput/wind_input_sync"
install -Dm755 "$SETTING_TARGET/release/wind_setting" "$C/usr/lib/windinput/wind_setting"

mkdir -p "$C/usr/lib/windinput/data"
cp -a "$DATA_DIR/." "$C/usr/lib/windinput/data/"
# 平台专属的应用兼容规则不能随 Linux 包带；换成零内置规则的 Linux 版。
bash "$SRC_DIR/scripts/lib/gen-compat.sh" linux "$DATA_DIR/compat.toml" \
    "$C/usr/lib/windinput/data/compat.toml"

install -Dm644 "$SRC_DIR/scripts/linux/pkg/windinput-setting.desktop" \
    "$C/usr/share/applications/windinput-setting.desktop"
mkdir -p "$C/usr/share/icons"
cp -a "$SRC_DIR/wind_linux/data/icons/hicolor/." "$C/usr/share/icons/hicolor/"

install -Dm644 "$SRC_DIR/README.md" "$C/usr/share/doc/windinput-core/README.md"
install -Dm644 "$SRC_DIR/scripts/linux/pkg/copyright-windinput" \
    "$C/usr/share/doc/windinput-core/copyright"

# ── windinput-ibus：IBus 前端 + 组件注册 ──
I="$IBUS_STAGE"
rm -rf "$I"
install -Dm755 "$IBUS_TARGET/release/windinput-ibus" "$I/usr/lib/windinput/windinput-ibus"

# IBus 组件：系统包固定使用 /usr 下的可执行文件路径，不生成任何用户级路径。
COMPONENT_XML="$I/usr/share/ibus/component/windinput.xml"
mkdir -p "$(dirname "$COMPONENT_XML")"
sed -e "s|@EXEC@|/usr/lib/windinput/windinput-ibus|g" \
    -e "s|@SETUP@|/usr/lib/windinput/wind_setting|g" \
    -e "s|<version>0.1.0</version>|<version>${APP_VERSION}</version>|" \
    "$SRC_DIR/wind_ibus/data/windinput.xml.in" >"$COMPONENT_XML"
if grep -q '@[A-Z_]*@' "$COMPONENT_XML"; then
    echo "组件 XML 仍有未替换的占位符: $COMPONENT_XML" >&2
    exit 1
fi

# GNOME「首选项」按 ibus-setup-<引擎>.desktop 查找设置程序。
install -Dm644 "$SRC_DIR/scripts/linux/pkg/ibus-setup-windinput.desktop" \
    "$I/usr/share/applications/ibus-setup-windinput.desktop"
install -Dm644 "$SRC_DIR/wind_ibus/README.md" "$I/usr/share/doc/windinput-ibus/README.md"
install -Dm644 "$SRC_DIR/scripts/linux/pkg/copyright-windinput" \
    "$I/usr/share/doc/windinput-ibus/copyright"

# 权限归一：目录 755；带执行位的文件 755、其余 644（符号链接不动）。
for S in "$C" "$I"; do
    find "$S" -type d -exec chmod 755 {} +
    find "$S" -type f -perm /111 -exec chmod 755 {} +
    find "$S" -type f ! -perm /111 -exec chmod 644 {} +
done

# 链接期依赖由 dpkg-shlibdeps 按真实 ELF 符号计算，避免手写 libc/libxcb 版本表。
shlibs_for() {
    local name="$1"; shift
    local dir="$WORK_DIR/shlibs-$name"
    rm -rf "$dir"; mkdir -p "$dir/debian"
    printf 'Source: %s\n\nPackage: %s\nArchitecture: any\n' "$name" "$name" >"$dir/debian/control"
    (cd "$dir" && dpkg-shlibdeps -O "$@" | sed -n 's/^shlibs:Depends=//p')
}

CORE_SHLIBS="$(shlibs_for core \
    -e"$C/usr/lib/windinput/wind_input" \
    -e"$C/usr/lib/windinput/wind_input_sync" \
    -e"$C/usr/lib/windinput/wind_setting")"
[[ -n "$CORE_SHLIBS" ]] || { echo "dpkg-shlibdeps 没有算出 windinput-core 的依赖" >&2; exit 1; }

IBUS_SHLIBS="$(shlibs_for ibus \
    -e"$I/usr/lib/windinput/windinput-ibus")"
[[ -n "$IBUS_SHLIBS" ]] || { echo "dpkg-shlibdeps 没有算出 windinput-ibus 的依赖" >&2; exit 1; }

# ── windinput-core 元数据 ──
mkdir -p "$C/DEBIAN"
SIZE=$(du -sk --apparent-size "$C" | cut -f1)
cat >"$C/DEBIAN/control" <<CONTROL
Package: windinput-core
Version: $DEB_VERSION
Architecture: $ARCH
Maintainer: WindInput <noreply@windinput.com>
Section: utils
Priority: optional
Installed-Size: $SIZE
Depends: $CORE_SHLIBS, libfontconfig1, fonts-noto-cjk | fonts-wqy-microhei | fonts-wqy-zenhei, procps
Recommends: xdg-utils, xdg-desktop-portal, zenity | kdialog, fonts-noto-color-emoji
Conflicts: windinput
Breaks: windinput-ibus (<< $DEB_VERSION)
Replaces: windinput-ibus (<< $DEB_VERSION)
Homepage: https://windinput.com
Description: 清风输入法 (WindInput) —— 核心服务与设置
 清风输入法的 Linux 核心组件：Rust 服务负责输入逻辑，另带数据同步进程、
 图形设置程序与词库数据。它本身不提供输入法前端，请配合 windinput-ibus
 （IBus）使用。
CONTROL

cat >"$C/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
    fi
    # 升级后旧服务仍占着 socket；结束它，前端下次连接时会拉起新二进制。
    if command -v pkill >/dev/null 2>&1; then
        pkill -x -f '/usr/lib/windinput/wind_input( --restarted)?' 2>/dev/null || true
    fi
    echo "清风输入法核心组件已安装。"
fi
exit 0
POSTINST
chmod 755 "$C/DEBIAN/postinst"

cat >"$C/DEBIAN/postrm" <<'POSTRM'
#!/bin/sh
set -e
if [ "$1" = remove ] && command -v pkill >/dev/null 2>&1; then
    pkill -x -f '/usr/lib/windinput/wind_input( --restarted)?' 2>/dev/null || true
fi
exit 0
POSTRM
chmod 755 "$C/DEBIAN/postrm"

# ── windinput-ibus 元数据 ──
mkdir -p "$I/DEBIAN"
SIZE=$(du -sk --apparent-size "$I" | cut -f1)
cat >"$I/DEBIAN/control" <<CONTROL
Package: windinput-ibus
Version: $DEB_VERSION
Architecture: $ARCH
Maintainer: WindInput <noreply@windinput.com>
Section: utils
Priority: optional
Installed-Size: $SIZE
Depends: $IBUS_SHLIBS, ibus, windinput-core (= $DEB_VERSION)
Recommends: xdg-utils
Homepage: https://windinput.com
Description: 清风输入法 (WindInput) —— IBus 前端
 清风输入法的 IBus 前端：把 IBus 的按键与状态转发给 windinput-core 的
 服务进程，候选由 IBus panel 绘制。
 安装后重启 IBus 或重新登录，在输入源中添加「清风输入法」即可使用。
CONTROL

cat >"$I/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
    fi
    echo "清风输入法 IBus 前端已安装。重启 IBus 或重新登录后，在输入源中添加「清风输入法」。"
fi
exit 0
POSTINST
chmod 755 "$I/DEBIAN/postinst"

dpkg-deb --root-owner-group --build "$C" "$OUT_DIR/windinput-core_${DEB_VERSION}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$I" "$OUT_DIR/windinput-ibus_${DEB_VERSION}_${ARCH}.deb"
