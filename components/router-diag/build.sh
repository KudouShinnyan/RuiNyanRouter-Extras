#!/bin/sh
# RuiNyanRouter-Extras：router-diag 构建（本地与 GitHub Actions 共用）
# 用法: build.sh <版本如 v0.2.0> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]
# 本组件是本仓自研 C 程序（一键诊断 + 流量），
# 源码就在本目录 main.c，不拉上游。Linux zig cc musl 静态链接，
# Windows zig cc *-windows-gnu（.exe，链 Winsock 等系统库），
# macOS zig cc *-macos（系统 libc 动态链，macOS 不支持全静态）。
# -Os + gc-sections/dead_strip + 链接期 -s 去符号，有 UPX 再压
# （UPX 不支持的架构/平台保留未压缩版）。
# 没 zig 时仅本机同架构可退 musl-gcc / gcc -static（明说，见下），
# 交叉架构必须有 zig。成品直发二进制 + .sha256，资产名无版本号。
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
  windows-amd64) ZIGTARGET=x86_64-windows-gnu; EXT=.exe; LIBS="-lws2_32 -liphlpapi" ;;
  windows-arm64) ZIGTARGET=aarch64-windows-gnu; EXT=.exe; LIBS="-lws2_32 -liphlpapi" ;;
  windows-i386|windows-386) ARCH=windows-i386; ZIGTARGET=x86-windows-gnu; EXT=.exe; LIBS="-lws2_32 -liphlpapi" ;;
  # zig 的 arm-windows-gnu 报 UnsupportedCoffArchitecture；Windows ARM32 本就是 Thumb-2，用 thumb 目标
  windows-arm) ZIGTARGET=thumb-windows-gnu; EXT=.exe; LIBS="-lws2_32 -liphlpapi" ;;
  darwin-amd64) ZIGTARGET=x86_64-macos ;;
  darwin-arm64) ZIGTARGET=aarch64-macos ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips(mipsel 软浮点)/windows-amd64/windows-arm64/windows-i386/windows-arm/darwin-amd64/darwin-arm64：$ARCH" >&2; exit 2 ;;
esac
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
BIN="router-diag-slim-$ARCH$EXT"
CFLAGS="-Os -ffunction-sections -fdata-sections -Wall -Wextra -DROUTER_DIAG_VERSION=\"$VERSION\""
case "$ARCH" in
  windows-*) LDFLAGS="-s -Wl,--gc-sections" ;;
  darwin-*)  LDFLAGS="-s -Wl,-dead_strip" ;;
  *)         LDFLAGS="-s -static -Wl,--gc-sections" ;;
esac

ZIG="${ZIG:-zig}"
if command -v "$ZIG" >/dev/null 2>&1; then
  ZIG="$(command -v "$ZIG")"
  echo "构建 $BIN（zig cc -target $ZIGTARGET）…"
  # shellcheck disable=SC2086
  "$ZIG" cc -target "$ZIGTARGET" $CFLAGS $LDFLAGS -o "$OUT/$BIN" "$SRC/main.c" $LIBS
elif [ "$ARCH" = amd64 ] && [ "$(uname -m)" = x86_64 ] && command -v musl-gcc >/dev/null 2>&1; then
  echo "没找到 zig，退用 musl-gcc -static（仅本机 amd64，非交叉构建）。" >&2
  # shellcheck disable=SC2086
  musl-gcc $CFLAGS $LDFLAGS -o "$OUT/$BIN" "$SRC/main.c"
elif [ "$ARCH" = amd64 ] && [ "$(uname -m)" = x86_64 ] && command -v gcc >/dev/null 2>&1; then
  echo "没找到 zig/musl-gcc，退用 gcc -static（glibc 静态、非 musl，仅本机 amd64 验证用，正式包走 zig）。" >&2
  # shellcheck disable=SC2086
  gcc $CFLAGS $LDFLAGS -o "$OUT/$BIN" "$SRC/main.c"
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
