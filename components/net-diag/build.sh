#!/bin/sh
# RuiNyanRouter-Extras：net-diag 构建（本地与 GitHub Actions 共用）
# 用法: build.sh <版本如 v0.1.0> <arm64|armv7|amd64|i386|mips> [输出目录]
# 本组件是本仓自研 C 程序（NAT 类型测试 + PPPoE 服务器扫描），
# 源码就在本目录 main.c，不拉上游。zig cc musl 静态链接，
# -Os + gc-sections + 链接期 -s 去符号，有 UPX 再压。
# 没 zig 时仅本机同架构可退 musl-gcc / gcc -static（明说，见下），
# 交叉架构必须有 zig。成品直发二进制 + .sha256，资产名无版本号。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  amd64) ZIGTARGET=x86_64-linux-musl ;;
  arm64) ZIGTARGET=aarch64-linux-musl ;;
  armv7) ZIGTARGET=arm-linux-musleabihf ;;
  i386)  ZIGTARGET=x86-linux-musl ;;
  mips)  ZIGTARGET=mipsel-linux-musleabi ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips(mipsel 软浮点)：$ARCH" >&2; exit 2 ;;
esac
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
BIN="net-diag-slim-$ARCH"
CFLAGS="-Os -ffunction-sections -fdata-sections -Wall -Wextra -DNET_DIAG_VERSION=\"$VERSION\""
LDFLAGS="-s -static -Wl,--gc-sections"

ZIG="${ZIG:-zig}"
if command -v "$ZIG" >/dev/null 2>&1; then
  ZIG="$(command -v "$ZIG")"
  echo "构建 $BIN（zig cc -target $ZIGTARGET，musl 静态）…"
  # shellcheck disable=SC2086
  "$ZIG" cc -target "$ZIGTARGET" $CFLAGS $LDFLAGS -o "$OUT/$BIN" "$SRC/main.c"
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
