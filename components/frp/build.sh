#!/bin/sh
# RuiNyanRouter-Extras：frp 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v0.73.0> <架构 arm64|armv7|amd64|i386|mipsle> [输出目录]
# 精简口径：带上游的 noweb 标签，砍掉 frpc/frps 内嵌的 Web
# 管理面板前端（配置全走 toml 文件，面板不是必需；上游 Makefile
# 在 web/*/dist 不存在时也是自动加 noweb）。代理协议、加密压缩、
# STCP/XTCP、visitor 等核心功能全保留。-trimpath -ldflags '-s -w'，
# 有 UPX 再压。源码未修改，对应上游同版本 tag。
# 产出一个包：frp-slim-<架构>-<版本>.gz，里面是 tar 打的
# frpc + frps 两个二进制（gzip -dc 后 tar -xf - 解开），外加 .sha256。
# 成品只进 Releases 不入仓。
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
echo "拉上游 frp $VERSION 源码（未修改，只加 noweb 标签）…"
git clone --depth 1 --branch "$VERSION" https://github.com/fatedier/frp.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
mkdir -p "$WORK/pkg"
for side in frpc frps; do
  echo "构建 $side（GOARCH=$GOARCH，tags=$side,noweb）…"
  CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
    -trimpath -buildvcs=false \
    -tags "$side,noweb" \
    -ldflags "-s -w" \
    -o "$WORK/pkg/$side" "./cmd/$side"
  echo "${side}_raw_bytes=$(wc -c < "$WORK/pkg/$side")"
  if command -v upx >/dev/null 2>&1; then
    upx --best --lzma -q "$WORK/pkg/$side" >/dev/null 2>&1 || echo "$side UPX 失败，保留未压缩版。"
  fi
  echo "${side}_bin_bytes=$(wc -c < "$WORK/pkg/$side")"
done
BIN="frp-slim-$ARCH-$VERSION"
( cd "$WORK/pkg" && tar -cf - frpc frps ) | gzip -9 > "$OUT/$BIN.gz"
( cd "$OUT" && sha256sum "$BIN.gz" > "$BIN.gz.sha256" )
echo "gz_bytes=$(wc -c < "$OUT/$BIN.gz")"
echo "asset=$OUT/$BIN.gz"
cat "$OUT/$BIN.gz.sha256"
