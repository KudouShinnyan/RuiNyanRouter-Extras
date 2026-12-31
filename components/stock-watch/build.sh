#!/bin/sh
# RuiNyanRouter-Extras：stock-watch 构建（本地与 GitHub Actions 共用）
# 用法: build.sh <版本如 v0.2.0> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]
# 本组件是本仓自研 C 程序（股票盯盘，只提醒不下单），源码就在本目录
# main.c。HTTPS 用 BearSSL：build 时拉 BearSSL 0.6 源码静态编入，
# trust anchors build 时拉 Mozilla CA bundle（curl.se cacert.pem）
# 用 gen_anchors.py 生成内置，不依赖系统根证书。
# 可用环境变量复用本地文件（离线/本地测试）：BEARSSL_TARBALL、
# CACERT_PEM 指向已下载文件就不联网拉。
# Linux zig cc musl 静态链接，Windows zig cc *-windows-gnu
# （.exe，链 Winsock/CryptoAPI 系统库），macOS zig cc *-macos
# （系统 libc 动态链，macOS 不支持全静态）。
# -Os + gc-sections/dead_strip + 链接期 -s 去符号，有 UPX 再压
# （UPX 不支持的架构/平台保留未压缩版）。
# 没 zig 时仅本机同架构可退 musl-gcc / gcc -static（明说，见下），
# 交叉架构必须有 zig。需要 python3 生成 anchors。
# 成品直发二进制 + .sha256，资产名无版本号（版本号只在 Release 标题/Tag）。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]}"
OUT="${3:-dist}"
EXT=""; LIBS=""
case "$ARCH" in
  amd64) ZIGTARGET=x86_64-linux-musl ;;
  arm64) ZIGTARGET=aarch64-linux-musl ;;
  armv7) ZIGTARGET=arm-linux-musleabihf ;;
  i386)  ZIGTARGET=x86-linux-musl ;;
  mips)  ZIGTARGET=mipsel-linux-musleabi ;;
  windows-amd64) ZIGTARGET=x86_64-windows-gnu; EXT=.exe; LIBS="-lws2_32 -ladvapi32" ;;
  windows-arm64) ZIGTARGET=aarch64-windows-gnu; EXT=.exe; LIBS="-lws2_32 -ladvapi32" ;;
  windows-i386|windows-386) ARCH=windows-i386; ZIGTARGET=x86-windows-gnu; EXT=.exe; LIBS="-lws2_32 -ladvapi32" ;;
  # zig 的 arm-windows-gnu 报 UnsupportedCoffArchitecture；Windows ARM32 本就是 Thumb-2，用 thumb 目标
  windows-arm) ZIGTARGET=thumb-windows-gnu; EXT=.exe; LIBS="-lws2_32 -ladvapi32" ;;
  darwin-amd64) ZIGTARGET=x86_64-macos ;;
  darwin-arm64) ZIGTARGET=aarch64-macos ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips(mipsel 软浮点)/windows-amd64/windows-arm64/windows-i386/windows-arm/darwin-amd64/darwin-arm64：$ARCH" >&2; exit 2 ;;
esac
case "$ARCH" in
  windows-*) BRDEFS="-DBR_USE_WIN32_RAND=1 -DBR_USE_WIN32_TIME=1" ;;
  *)         BRDEFS="-DBR_USE_URANDOM=1 -DBR_USE_UNIX_TIME=1" ;;
esac
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
BIN="stock-watch-slim-$ARCH$EXT"
CFLAGS="-Os -ffunction-sections -fdata-sections -DSTOCK_WATCH_VERSION=\"$VERSION\" $BRDEFS"
case "$ARCH" in
  windows-*) LDFLAGS="-s -Wl,--gc-sections" ;;
  darwin-*)  LDFLAGS="-s -Wl,-dead_strip" ;;
  *)         LDFLAGS="-s -static -Wl,--gc-sections" ;;
esac

command -v python3 >/dev/null 2>&1 || { echo "没找到 python3，生成 anchors 需要它。" >&2; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/stock-watch.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

fetch() { # $1=url $2=dest
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --max-time 180 -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$2" "$1"
  else
    echo "没找到 curl/wget，拉不了构建依赖。" >&2; exit 1
  fi
}

# ---- BearSSL 源码（固定 0.6，校验 sha256） ----
BEARSSL_VERSION="0.6"
BEARSSL_SHA256="6705bba1714961b41a728dfc5debbe348d2966c117649392f8c8139efc83ff14"
if [ -n "${BEARSSL_TARBALL:-}" ] && [ -f "$BEARSSL_TARBALL" ]; then
  cp "$BEARSSL_TARBALL" "$WORK/bearssl.tar.gz"
  echo "复用本地 BearSSL 包：$BEARSSL_TARBALL"
else
  echo "拉 BearSSL $BEARSSL_VERSION 源码…"
  fetch "https://bearssl.org/bearssl-$BEARSSL_VERSION.tar.gz" "$WORK/bearssl.tar.gz"
fi
if command -v sha256sum >/dev/null 2>&1; then
  echo "$BEARSSL_SHA256  $WORK/bearssl.tar.gz" | sha256sum -c - >/dev/null \
    || { echo "BearSSL 包 sha256 对不上，停。" >&2; exit 1; }
fi
tar xzf "$WORK/bearssl.tar.gz" -C "$WORK"
BEAR="$WORK/bearssl-$BEARSSL_VERSION"

# ---- trust anchors：Mozilla CA bundle 生成 ----
if [ -n "${CACERT_PEM:-}" ] && [ -f "$CACERT_PEM" ]; then
  cp "$CACERT_PEM" "$WORK/cacert.pem"
  echo "复用本地 CA bundle：$CACERT_PEM"
else
  echo "拉 Mozilla CA bundle…"
  fetch "https://curl.se/ca/cacert.pem" "$WORK/cacert.pem"
fi
python3 "$SRC/gen_anchors.py" "$WORK/cacert.pem" "$WORK/anchors.h"

# shellcheck disable=SC2086
SOURCES="$SRC/main.c $BEAR/src/settings.c $BEAR/src/*/*.c"
INCLUDES="-I$BEAR/inc -I$BEAR/src -I$WORK"

ZIG="${ZIG:-zig}"
if command -v "$ZIG" >/dev/null 2>&1; then
  ZIG="$(command -v "$ZIG")"
  echo "构建 $BIN（zig cc -target $ZIGTARGET，BearSSL 静态编入）…"
  # main.c 开警告，BearSSL 源码关警告：分开编再链
  # shellcheck disable=SC2086
  "$ZIG" cc -target "$ZIGTARGET" $CFLAGS -Wall -Wextra $INCLUDES \
    -c "$SRC/main.c" -o "$WORK/main.o"
  # shellcheck disable=SC2086
  "$ZIG" cc -target "$ZIGTARGET" $CFLAGS -w $INCLUDES \
    $LDFLAGS -o "$OUT/$BIN" "$WORK/main.o" \
    "$BEAR/src/settings.c" "$BEAR"/src/*/*.c $LIBS
elif [ "$ARCH" = amd64 ] && [ "$(uname -m)" = x86_64 ] && command -v musl-gcc >/dev/null 2>&1; then
  echo "没找到 zig，退用 musl-gcc -static（仅本机 amd64，非交叉构建）。" >&2
  # shellcheck disable=SC2086
  musl-gcc $CFLAGS -Wall -Wextra $INCLUDES -c "$SRC/main.c" -o "$WORK/main.o"
  # shellcheck disable=SC2086
  musl-gcc $CFLAGS -w $INCLUDES $LDFLAGS -o "$OUT/$BIN" "$WORK/main.o" \
    "$BEAR/src/settings.c" "$BEAR"/src/*/*.c
elif [ "$ARCH" = amd64 ] && [ "$(uname -m)" = x86_64 ] && command -v gcc >/dev/null 2>&1; then
  echo "没找到 zig/musl-gcc，退用 gcc -static（glibc 静态、非 musl，仅本机 amd64 验证用，正式包走 zig）。" >&2
  # shellcheck disable=SC2086
  gcc $CFLAGS -Wall -Wextra $INCLUDES -c "$SRC/main.c" -o "$WORK/main.o"
  # shellcheck disable=SC2086
  gcc $CFLAGS -w $INCLUDES $LDFLAGS -o "$OUT/$BIN" "$WORK/main.o" \
    "$BEAR/src/settings.c" "$BEAR"/src/*/*.c
else
  echo "没找到 zig，先装 zig 或设 ZIG=/path/to/zig（交叉架构没有 zig 编不了）。" >&2
  exit 1
fi
chmod +x "$OUT/$BIN"
raw_size="$(wc -c < "$OUT/$BIN")"
# 注意：UPX 环境变量是 upx 自己的选项变量，不能拿它传路径，用 UPX_BIN
UPXBIN="${UPX_BIN:-upx}"
if command -v "$UPXBIN" >/dev/null 2>&1; then
  env -u UPX "$UPXBIN" --best --lzma -q "$OUT/$BIN" >/dev/null 2>&1 || echo "UPX 失败（该架构可能不支持），保留未压缩版。"
fi
bin_size="$(wc -c < "$OUT/$BIN")"
( cd "$OUT" && sha256sum "$BIN" > "$BIN.sha256" )
echo "raw_bytes=$raw_size"
echo "bin_bytes=$bin_size"
echo "asset_bytes=$(wc -c < "$OUT/$BIN")"
echo "asset=$OUT/$BIN"
cat "$OUT/$BIN.sha256"
