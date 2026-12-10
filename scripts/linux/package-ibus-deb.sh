#!/usr/bin/env bash
# 打 IBus 路线的两个系统包（.deb）：在 Ubuntu 22.04 容器里构建
#   windinput-core —— 服务 + 数据同步 + 设置程序 + 词库数据 + 设置入口与图标；
#   windinput-ibus —— IBus 前端 + IBus 组件注册，依赖同版本的 windinput-core。
# 不包含 Fcitx5 addon、GNOME Shell 扩展、用户级路径或用户配置。
#
#   scripts/linux/package-ibus-deb.sh
#
# 环境变量：
#   DATA_DIR        随包分发的词库/方案目录（默认 <仓库>/build_dev/data）
#   OUT_DIR         产物目录（默认 <仓库>/dist/linux）
#   WORK_DIR        构建缓存（默认 ~/.cache/wi-ibus-deb）
#   DEB_VERSION     deb 版本（默认 docs/VERSION；预发布版本用 ~ 排序）
#   SETTING_REPO    设置程序仓库（默认 <仓库>/../wind-setting）
#   DOCKER_PLATFORM 交叉架构打包用，如 linux/arm64
#   RUST_VERSION    容器里的 Rust 版本（默认取本机 rustc 的版本）
#
# 需要 docker。包内布局：
#   windinput-core:
#     /usr/lib/windinput/{wind_input,wind_input_sync,wind_setting,data/}
#     /usr/share/applications/windinput-setting.desktop
#     /usr/share/icons/hicolor/...
#   windinput-ibus:
#     /usr/lib/windinput/windinput-ibus
#     /usr/share/ibus/component/windinput.xml
#     /usr/share/applications/ibus-setup-windinput.desktop
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VERSION="$(tr -d '[:space:]' <"$REPO/docs/VERSION")"
DEB_VERSION="${DEB_VERSION:-${VERSION/-/"~"}}"
DATA_DIR="${DATA_DIR:-$REPO/build_dev/data}"
OUT_DIR="${OUT_DIR:-$REPO/dist/linux}"
WORK_DIR="${WORK_DIR:-$HOME/.cache/wi-ibus-deb}"
RUST_VERSION="${RUST_VERSION:-$(rustc -V | awk '{print $2}')}"
PLATFORM_ARGS=()
IMAGE_TAG="${RUST_VERSION}"
if [[ -n "${DOCKER_PLATFORM:-}" ]]; then
    PLATFORM_ARGS=(--platform "$DOCKER_PLATFORM")
    IMAGE_TAG="${RUST_VERSION}-${DOCKER_PLATFORM//\//-}"
    WORK_DIR="$WORK_DIR-${DOCKER_PLATFORM//\//-}"
fi
IMAGE="windinput-build-jammy:rust-${IMAGE_TAG}"

SETTING_REPO="$(readlink -f "${SETTING_REPO:-$REPO/../wind-setting}")"

[[ -d "$DATA_DIR/schemas" ]] || { echo "DATA_DIR 不是词库目录（缺 schemas/）: $DATA_DIR" >&2; exit 1; }
[[ -f "$SETTING_REPO/Cargo.toml" ]] || { echo "找不到设置程序仓库: $SETTING_REPO（用 SETTING_REPO 指定）" >&2; exit 1; }
command -v docker >/dev/null || { echo "需要 docker" >&2; exit 1; }
mkdir -p "$WORK_DIR"/{home,cargo-home,stage-core,stage-ibus,shlibs-core,shlibs-ibus,target,target-setting,target-ibus} "$OUT_DIR"

echo "[ibus-deb] 构建镜像 $IMAGE（首次较慢）"
docker build -q "${PLATFORM_ARGS[@]}" -t "$IMAGE" --build-arg "RUST_VERSION=$RUST_VERSION" \
    -f "$REPO/scripts/linux/docker/jammy.Dockerfile" "$REPO/scripts/linux/docker" >/dev/null

echo "[ibus-deb] 容器内构建 → $OUT_DIR"
docker run --rm "${PLATFORM_ARGS[@]}" -u "$(id -u):$(id -g)" \
    -e HOME=/work/home -e CARGO_HOME=/work/cargo-home \
    -e DEB_VERSION="$DEB_VERSION" -e APP_VERSION="$VERSION" \
    -e SRC_DIR=/src -e DATA_DIR=/data -e SETTING_DIR=/ws/wind-setting \
    -e WORK_DIR=/work -e OUT_DIR=/out \
    -e SERVICE_TARGET=/work/target -e SETTING_TARGET=/work/target-setting \
    -e IBUS_TARGET=/work/target-ibus \
    -v "$REPO:/src:ro" -v "$DATA_DIR:/data:ro" -v "$WORK_DIR:/work" -v "$OUT_DIR:/out" \
    -v "$REPO:/ws/WindInput:ro" -v "$SETTING_REPO:/ws/wind-setting:ro" \
    "$IMAGE" bash /src/scripts/linux/build-ibus-deb.sh

echo "[ibus-deb] 完成："
ls -la "$OUT_DIR"/windinput-core_"${DEB_VERSION}"_*.deb "$OUT_DIR"/windinput-ibus_"${DEB_VERSION}"_*.deb
