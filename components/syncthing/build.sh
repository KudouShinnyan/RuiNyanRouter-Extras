#!/bin/sh
# RuiNyanRouter-Extras：Syncthing 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v2.2.0> <架构 arm64|armv7|amd64|i386|mipsle> [输出目录]
# 精简口径（都用上游 build.go 的正式开关，不改源码）：
#   -no-upgrade：砍自升级（路由器上由卡片/Releases 管版本，
#     自升级还会自己下载替换二进制，不适合只读闪存布局）
#   QUIC 传输保留（常用传输，不为小体积砍）；
#     TCP 直连、全局/本地发现、中继（relay）全保留，局域网和
#     一般公网同步不受影响，只是少一条 UDP 传输路径
#   Web GUI 前端保留：它是 Syncthing 的核心管理界面，砍了
#     （noassets 标签）就只剩 API 没法正常用，所以不砍，
#     GUI 资源是体积大头之一，明说。
#   EXTRA_LDFLAGS=-s 补上 build.go 默认只有 -w 缺的那半；
#   有 UPX 再压。源码未修改，对应上游同版本 tag。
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
echo "拉上游 syncthing $VERSION 源码（未修改）…"
git clone --depth 1 --branch "$VERSION" https://github.com/syncthing/syncthing.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="syncthing-slim-$ARCH-$VERSION"
echo "构建 $BIN（GOARCH=$GOARCH，no-upgrade，保留 GUI+QUIC）…"
# build.go 会先把 gui/ 生成内嵌资源（lib/api/auto/gui.files.go）再构建
CGO_ENABLED=0 GOARM="$GOARM" GOMIPS="$GOMIPS" EXTRA_LDFLAGS="-s" \
  go run build.go -goos linux -goarch "$GOARCH" \
    -no-upgrade -version "$VERSION" \
    -build-out "$WORK/$BIN" build syncthing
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
