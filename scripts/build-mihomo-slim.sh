#!/bin/sh
# RuiNyanRouter-Extras：mihomo 极限精简构建（本地与 GitHub Actions 共用）
# 用法: build-mihomo-slim.sh <上游版本如 v1.19.36> <架构 arm64|armv7|amd64|i386|mips> [输出目录]
# 精简口径：不带 with_gvisor（砍 gVisor TUN 栈），加 no_tailscale /
# no_zerotier / no_easytier / no_naive / no_fake_tcp（要 raw socket）/ with_low_memory；
# 保留 ss/vmess/vless/trojan/hysteria2/tuic 等常用协议、规则/策略组/
# external-controller API。-trimpath -ldflags '-s -w'，有 UPX 就再压。
# 成品只进 Releases 不入仓；本脚本产出 UPX 二进制（多文件为 .tar）+ .sha256。
set -eu
VERSION="${1:?用法: build-mihomo-slim.sh <版本> <arm64|armv7|amd64> [输出目录]}"
ARCH="${2:?用法: build-mihomo-slim.sh <版本> <arm64|armv7|amd64> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  arm64) GOARCH=arm64; GOARM="" ;;
  armv7) GOARCH=arm;   GOARM=7 ;;
  amd64) GOARCH=amd64; GOARM="" ;;
  i386) GOARCH=386; GOARM="" ;;
  mips) GOARCH=mipsle; GOARM=""; GOMIPS=softfloat ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips(mipsle)：$ARCH" >&2; exit 2 ;;
esac
GOMIPS="${GOMIPS:-}"
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 mihomo $VERSION 源码（未修改，只减构建标签）…"
git clone --depth 1 --branch "$VERSION" https://github.com/MetaCubeX/mihomo.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="clash-mihomo-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH 精简标签）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -tags "no_tailscale,no_zerotier,no_easytier,no_naive,no_fake_tcp,with_low_memory" \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -X \"github.com/metacubex/mihomo/constant.Version=$VERSION-slim\" -X \"github.com/metacubex/mihomo/constant.BuildTime=$(date '+%Y-%m-%d')\"" \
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
