#!/bin/sh
# RuiNyanRouter-Extras：Xray 极限精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v26.12.22> <架构 arm64|armv7|amd64|i386|mips> [输出目录]
# 精简口径：上游 Xray-core 没有功能构建标签，协议/传输全由 infra/conf
# 直接 import，硬砍要改上游配置层、跟随新版必碎，所以不砍功能；
# 精简只靠 -trimpath -ldflags '-s -w -buildid='（同上游 release 构建，
# 含 -gcflags all=-l=4）+ UPX。geoip.dat/geosite.dat 本来就不打包，
# 需要 geo 规则自己另放。成品只进 Releases 不入仓，
# 本脚本产出 UPX 二进制（多文件为 .tar）+ .sha256，并打印 raw/upx/asset 字节数。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
GCFLAGS="all=-l=4"
case "$ARCH" in
  arm64) GOARCH=arm64; GOARM="" ;;
  armv7) GOARCH=arm;   GOARM=7 ;;
  amd64) GOARCH=amd64; GOARM="" ;;
  i386) GOARCH=386; GOARM="" ;;
  # mipsle 上 -gcflags all=-l=4 激进内联触发 Go 编译器
  # write barrier prohibited by caller（runtime 包），去掉即可
  mips|mipsle) ARCH=mips; GOARCH=mipsle; GOARM=""; GOMIPS=softfloat; GCFLAGS="" ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips：$ARCH" >&2; exit 2 ;;
esac
GOMIPS="${GOMIPS:-}"
command -v go >/dev/null 2>&1 || { echo "没找到 go，先装 Go 再构建。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 Xray-core $VERSION 源码（未修改）…"
git clone --depth 1 --branch "$VERSION" https://github.com/XTLS/Xray-core.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="xray-slim-$ARCH-$VERSION"
echo "构建 $BIN（GOARCH=$GOARCH）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false ${GCFLAGS:+-gcflags="$GCFLAGS"} \
  -ldflags "-s -w -buildid= -X github.com/xtls/xray-core/core.build=slim-$VERSION" \
  -o "$WORK/$BIN" ./main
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
