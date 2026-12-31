#!/bin/sh
# RuiNyanRouter-Extras：Hysteria 极限精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v2.14.1> <架构 arm64|armv7|amd64|i386|mips> [输出目录]
# 上游 tag 带 app/ 前缀（app/v2.14.1），版本参数写 v2.14.1 或
# app/v2.14.1 都认，成品名统一用 v2.14.1。
# 精简口径：上游没有功能构建标签（只有 pprof 调试标签，默认就不带），
# 客户端/服务端、salamander 混淆、端口跳跃、masquerade、ACL、
# 流量统计 API 全在一个二进制里，硬砍要改上游代码、跟随新版必碎，
# 所以不砍功能；精简只靠 -trimpath -ldflags '-s -w' + UPX。
# appVersion 注入带 -slim 后缀、appType=slim，自更新检查认不出
# 官方版本号、不会把精简版自更新成官方完整版。
# 成品只进 Releases 不入仓，本脚本产出 UPX 二进制（多文件为 .tar）+ .sha256，
# 并打印 raw/upx/asset 字节数。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  arm64) GOARCH=arm64; GOARM="" ;;
  armv7) GOARCH=arm;   GOARM=7 ;;
  amd64) GOARCH=amd64; GOARM="" ;;
  i386) GOARCH=386; GOARM="" ;;
  mips|mipsle) GOARCH=mipsle; GOARM=""; GOMIPS=softfloat ;;
  *) echo "架构只认 arm64/armv7/amd64：$ARCH" >&2; exit 2 ;;
esac
GOMIPS="${GOMIPS:-}"
VERSION="${VERSION#app/}"
TAG="app/$VERSION"
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 hysteria $TAG 源码（未修改）…"
git clone --depth 1 --branch "$TAG" https://github.com/HyNetworks/hysteria.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="hysteria-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH）…"
PKG="github.com/apernet/hysteria/app/v2/cmd"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -X $PKG.appVersion=$VERSION-slim -X $PKG.appType=slim -X $PKG.appPlatform=linux -X $PKG.appArch=$ARCH" \
  -o "$WORK/$BIN" ./app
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
