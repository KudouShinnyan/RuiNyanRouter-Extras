#!/bin/sh
# RuiNyanRouter-Extras：opkg 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]
# 上游 OpenWrt 的 opkg-lede（GPL-2.0），zig cc musl 静态链接。
# 精简口径：关 usign 签名校验（源走 https + 包 sha256 校验）、关测试；
# libubox 只编 opkg 真用到的 blob/md5/utils 三个文件（ISC），
# 不拉整个 libubox/json-c/lua。-Os + gc-sections + strip + UPX。
# 成品直发二进制 + .sha256，资产名无版本号。
# UPSTREAM_COMMIT 可选: 精确构建该上游 commit（巡查自动出包用）；
# 不带则构建上游 HEAD 并打印实际 commit。实际 commit 写进
# 输出目录 upstream-commit.txt，Release job 读它写进 notes 标记、
# 不作为资产发布。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  amd64) ZIGTARGET=x86_64-linux-musl;  CPU=x86_64 ;;
  arm64) ZIGTARGET=aarch64-linux-musl; CPU=aarch64 ;;
  armv7) ZIGTARGET=arm-linux-musleabihf; CPU=arm ;;
  i386)  ZIGTARGET=x86-linux-musl;     CPU=i686 ;;
  mips)  ZIGTARGET=mipsel-linux-musleabi; CPU=mipsel ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips：$ARCH" >&2; exit 2 ;;
esac
ZIG="${ZIG:-zig}"; command -v "$ZIG" >/dev/null 2>&1 || { echo "没找到 zig。" >&2; exit 1; }
ZIG="$(command -v "$ZIG")"
command -v git >/dev/null 2>&1 || { echo "没找到 git。" >&2; exit 1; }
command -v cmake >/dev/null 2>&1 || { echo "没找到 cmake。" >&2; exit 1; }
JOBS="${JOBS:-2}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/opkg.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
echo "拉上游 opkg-lede + libubox（未修改，只取三文件）…"
GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 https://git.openwrt.org/project/opkg-lede.git "$WORK/src"
if [ -n "${UPSTREAM_COMMIT:-}" ]; then
  case "$UPSTREAM_COMMIT" in
    *[!0-9a-f]*|'') echo "UPSTREAM_COMMIT 不认，只认 40 位小写 hex。" >&2; exit 2 ;;
  esac
  [ "${#UPSTREAM_COMMIT}" = 40 ] || { echo "UPSTREAM_COMMIT 长度不认。" >&2; exit 2; }
  if [ "$(git -C "$WORK/src" rev-parse HEAD)" != "$UPSTREAM_COMMIT" ]; then
    # 先试按 sha 拉（服务端允许时最省），不行就补全历史再 checkout
    GIT_TERMINAL_PROMPT=0 git -C "$WORK/src" fetch -q --depth 1 origin "$UPSTREAM_COMMIT" 2>/dev/null \
      || GIT_TERMINAL_PROMPT=0 git -C "$WORK/src" fetch -q --unshallow origin
    git -C "$WORK/src" checkout -q "$UPSTREAM_COMMIT"
  fi
fi
ACTUAL_COMMIT="$(git -C "$WORK/src" rev-parse HEAD)"
echo "upstream_commit=$ACTUAL_COMMIT"
printf '%s\n' "$ACTUAL_COMMIT" > "$OUT/upstream-commit.txt"
GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 https://git.openwrt.org/project/libubox.git "$WORK/ubox"
echo "libubox_commit=$(git -C "$WORK/ubox" rev-parse HEAD)"
rm -rf "$WORK/src/.git" "$WORK/ubox/.git"
# 本仓 patch：拉上游后逐个打（多分区跨根依赖复用等），打不上直接失败不静默
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
for patch in "$SCRIPT_DIR"/patches/*.patch; do
  [ -f "$patch" ] || continue
  echo "apply patch: $(basename "$patch")"
  if ! ( cd "$WORK/src" && patch -p1 < "$patch" ); then
    echo "patch 不适配上游 commit $ACTUAL_COMMIT：$(basename "$patch") 打不上，不出新版，旧版保留。需人工重新适配 patch 后再出包。" >&2
    exit 1
  fi
done
mkdir -p "$WORK/shim/libubox" "$WORK/wrap"
cp "$WORK/ubox/blob.h" "$WORK/ubox/md5.h" "$WORK/ubox/utils.h" "$WORK/shim/libubox/"
cp "$WORK/ubox/blob.c" "$WORK/ubox/md5.c" "$WORK/ubox/utils.c" "$WORK/src/libopkg/"
sed -i 's|#include "blob.h"|#include <libubox/blob.h>|; s|#include "md5.h"|#include <libubox/md5.h>|; s|#include "utils.h"|#include <libubox/utils.h>|' \
  "$WORK/src/libopkg/blob.c" "$WORK/src/libopkg/md5.c" "$WORK/src/libopkg/utils.c"
sed -i 's|void_list.c xregex.c xsystem.c|void_list.c xregex.c xsystem.c blob.c md5.c utils.c|' "$WORK/src/libopkg/CMakeLists.txt"
sed -i '/FIND_LIBRARY(ubox/d; s|TARGET_LINK_LIBRARIES(opkg-cl opkg bb ${ubox})|TARGET_LINK_LIBRARIES(opkg-cl opkg bb)|' "$WORK/src/src/CMakeLists.txt"
printf '#!/bin/sh\nexec "%s" cc -target %s "$@"\n' "$ZIG" "$ZIGTARGET" > "$WORK/wrap/cc"
printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$ZIG" > "$WORK/wrap/ar"
printf '#!/bin/sh\nexec "%s" ranlib "$@"\n' "$ZIG" > "$WORK/wrap/ranlib"
chmod +x "$WORK/wrap/cc" "$WORK/wrap/ar" "$WORK/wrap/ranlib"
mkdir -p "$WORK/b"
CC="$WORK/wrap/cc" AR="$WORK/wrap/ar" RANLIB="$WORK/wrap/ranlib" cmake -S "$WORK/src" -B "$WORK/b" \
  -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_C_LINKER_DEPFILE_SUPPORTED=OFF \
  -DCMAKE_C_FLAGS="-Os -ffunction-sections -fdata-sections -I$WORK/shim" \
  -DCMAKE_EXE_LINKER_FLAGS="-s -static -Wl,--gc-sections" \
  -DBUILD_TESTS=OFF -DENABLE_USIGN=OFF -DVERSION="opkg-lede-$VERSION" \
  -DHOST_CPU="$CPU" -DBUILD_CPU="$CPU" >/dev/null
cmake --build "$WORK/b" -j"$JOBS" --target opkg-cl >/dev/null
BIN="opkg-slim-$ARCH"
cp "$WORK/b/src/opkg-cl" "$OUT/$BIN"; chmod +x "$OUT/$BIN"
raw_size="$(wc -c < "$OUT/$BIN")"
if command -v upx >/dev/null 2>&1; then upx --best --lzma -q "$OUT/$BIN" >/dev/null 2>&1 || echo "UPX 失败，保留未压缩版。"; fi
( cd "$OUT" && sha256sum "$BIN" > "$BIN.sha256" )
echo "raw_bytes=$raw_size"; echo "asset_bytes=$(wc -c < "$OUT/$BIN")"; echo "asset=$OUT/$BIN"; cat "$OUT/$BIN.sha256"
