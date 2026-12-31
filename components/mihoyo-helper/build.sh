#!/bin/sh
# RuiNyanRouter-Extras：mihoyo-helper 构建（本地与 GitHub Actions 共用）
# 用法: build.sh <版本如 v0.1.0> <架构 arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]
# 本组件是本仓自研 Go 程序（米哈游四款自动兑换一个二进制四款），
# 源码就在本目录 main.go，不拉上游。纯标准库、CGO_ENABLED=0 静态，
# -trimpath -ldflags '-s -w'，有 UPX 再压。成品直发二进制 + .sha256，
# 资产名无版本号（版本号只在 Release 标题/Tag）。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips|windows-amd64|windows-arm64|windows-i386|windows-arm|darwin-amd64|darwin-arm64> [输出目录]}"
OUT="${3:-dist}"
GOOS=linux; EXT=""
case "$ARCH" in
  arm64) GOARCH=arm64; GOARM=""; GOMIPS="" ;;
  armv7) GOARCH=arm;   GOARM=7;  GOMIPS="" ;;
  amd64) GOARCH=amd64; GOARM=""; GOMIPS="" ;;
  i386|386) ARCH=i386; GOARCH=386; GOARM=""; GOMIPS="" ;;
  mipsle|mips) ARCH=mips; GOARCH=mipsle; GOARM=""; GOMIPS=softfloat ;;
  windows-amd64) GOOS=windows; EXT=.exe; GOARCH=amd64; GOARM=""; GOMIPS="" ;;
  windows-arm64) GOOS=windows; EXT=.exe; GOARCH=arm64; GOARM=""; GOMIPS="" ;;
  windows-i386|windows-386) ARCH=windows-i386; GOOS=windows; EXT=.exe; GOARCH=386; GOARM=""; GOMIPS="" ;;
  windows-arm) GOOS=windows; EXT=.exe; GOARCH=arm; GOARM=7; GOMIPS=""
    # 新版 Go 已移除 windows/arm，借旧工具链编（go.mod 是 1.21，兼容）
    GOTOOLCHAIN=go1.21.13; export GOTOOLCHAIN ;;
  darwin-amd64) GOOS=darwin; GOARCH=amd64; GOARM=""; GOMIPS="" ;;
  darwin-arm64) GOOS=darwin; GOARCH=arm64; GOARM=""; GOMIPS="" ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips/windows-amd64/windows-arm64/windows-i386/windows-arm/darwin-amd64/darwin-arm64：$ARCH" >&2; exit 2 ;;
esac
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
BIN="mihoyo-helper-slim-$ARCH$EXT"
echo "构建 $BIN（GOARCH=$GOARCH）…"
cd "$SRC"
CGO_ENABLED=0 GOOS="$GOOS" GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -X main.version=$VERSION" \
  -o "$OUT/$BIN" .
raw_size="$(wc -c < "$OUT/$BIN")"
if command -v upx >/dev/null 2>&1; then
  echo "UPX 压缩…"
  upx --best --lzma -q "$OUT/$BIN" >/dev/null 2>&1 || echo "UPX 失败，保留未压缩版。"
fi
chmod +x "$OUT/$BIN"
( cd "$OUT" && sha256sum "$BIN" > "$BIN.sha256" )
echo "raw_bytes=$raw_size"
echo "asset_bytes=$(wc -c < "$OUT/$BIN")"
echo "asset=$OUT/$BIN"
cat "$OUT/$BIN.sha256"
