#!/bin/sh
# RuiNyanRouter-Extras：AdGuard Home 极限精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v1.0.3> <架构 arm64|armv7|amd64|i386|mips> [输出目录]
# 精简口径：砍网页管理界面。官方前端是构建时塞进 build/static 再
# go:embed 进二进制的，这里不跑 npm 构建前端，只放一页占位说明，
# DNS 过滤、DHCP、DoH/DoT/DoQ、过滤规则、查询日志、统计和
# /control/* HTTP API 全部保留，靠预置 AdGuardHome.yaml 配置 +
# API 管理（边界见 README：没有网页界面、首次安装向导也走不了网页）。
# channel 注入 candidate：上游逻辑里 candidate 构建默认关自更新，
# 不会把精简版自更新成官方完整版；version 带 -slim 后缀。
# -trimpath -ldflags '-s -w'，有 UPX 就再压。成品只进 Releases 不入仓，
# 本脚本产出 UPX 二进制（多文件为 .tar）+ .sha256，并打印 raw/upx/asset 字节数。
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
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 AdGuardHome $VERSION 源码（只替换内嵌前端为占位页）…"
git clone --depth 1 --branch "$VERSION" https://github.com/AdguardTeam/AdGuardHome.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
# 内嵌前端换成一页占位说明（官方前端在 build/static，源码仓里只有 gitkeep）
mkdir -p build/static
cat > build/static/index.html <<'HTML'
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<title>AdGuard Home 精简版</title></head><body>
<h1>AdGuard Home 精简版：没有网页管理界面</h1>
<p>这是 RuiNyanRouter-Extras 的精简构建，网页前端被砍掉了，
DNS 过滤等功能和 /control/* HTTP API 都在。
请用预置的 AdGuardHome.yaml 配置文件或 API 管理，
需要网页界面请换官方完整版。</p>
</body></html>
HTML
BIN="adguardhome-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH 无前端）…"
VPKG="github.com/AdguardTeam/AdGuardHome/internal/version"
COMMITTIME="$(git log -1 --pretty=%ct)"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -X $VPKG.version=$VERSION-slim -X $VPKG.channel=candidate -X $VPKG.committime=$COMMITTIME" \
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
