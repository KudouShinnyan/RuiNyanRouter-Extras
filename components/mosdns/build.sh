#!/bin/sh
# RuiNyanRouter-Extras：mosdns 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v5.3.4> <架构 arm64|armv7|amd64|i386|mipsle> [输出目录]
# 精简口径：上游没有可砍功能的构建标签，插件全保留（mosdns 的
# 插件就是它的配置语言，砍任何一个都会让对应配置直接报错）；
# 精简只靠 CGO_ENABLED=0 静态构建、-trimpath -ldflags '-s -w'
# 去符号表，有 UPX 再压一层。源码未修改，对应上游同版本 tag。
# 成品只进 Releases 不入仓；本脚本产出 UPX 二进制（多文件为 .tar）+ .sha256。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mipsle> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mipsle> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  arm64) GOARCH=arm64; GOARM=""; GOMIPS="" ;;
  armv7) GOARCH=arm;   GOARM=7;  GOMIPS="" ;;
  amd64) GOARCH=amd64; GOARM=""; GOMIPS="" ;;
  i386|386) ARCH=i386; GOARCH=386; GOARM=""; GOMIPS="" ;;
  # 路由器 mips 多为小端软浮点：mips 入参归一成 mipsle + softfloat
  mipsle|mips) ARCH=mips; GOARCH=mipsle; GOARM=""; GOMIPS=softfloat ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mipsle：$ARCH" >&2; exit 2 ;;
esac
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 mosdns $VERSION 源码（未修改）…"
git clone --depth 1 --branch "$VERSION" https://github.com/IrineSistiana/mosdns.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="mosdns-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -X main.version=$VERSION-slim" \
  -o "$WORK/$BIN" .
raw_size="$(wc -c < "$WORK/$BIN")"
if command -v upx >/dev/null 2>&1; then
  echo "UPX 压缩…"
  upx --best --lzma -q "$WORK/$BIN" >/dev/null 2>&1 || echo "UPX 失败，保留未压缩版。"
fi
upx_size="$(wc -c < "$WORK/$BIN")"
cp "$WORK/$BIN" "$OUT/$BIN"; chmod +x "$OUT/$BIN"
( cd "$OUT" && sha256sum "$BIN" > "$BIN.sha256" )
asset_size="$(wc -c < "$OUT/$BIN")"
echo "raw_bytes=$raw_size"
echo "bin_bytes=$upx_size"
echo "asset_bytes=$asset_size"
echo "asset=$OUT/$BIN"
cat "$OUT/$BIN.sha256"
