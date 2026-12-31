#!/bin/sh
# RuiNyanRouter-Extras：OpenList 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v4.2.10> <架构 arm64|armv7|amd64|i386|mipsle> [输出目录]
# 精简口径：Web 前端是 OpenList 的核心（文件浏览/预览/管理全靠它），
# 保留并明说它是体积大头；前端取 OpenList-Frontend 同版本
# release 的 dist 包（可用 OPENLIST_FRONTEND_VERSION 覆盖，
# 上游 build.sh 取的是 latest，这里钉同版本保证可复现）。
# 存储驱动全保留（砍驱动要改 drivers/all.go 导入清单，挂载
# 被砍的网盘会直接报错，所以不改源码）。前端能砍的是可选
# 重型预览资源（monaco/mermaid/字体/libass/libheif/legacy
# 双份构建），核心浏览管理保留，边界见下方注释与 README。后端
# CGO_ENABLED=0（glebarez 纯 Go sqlite）静态构建、tags jsoniter
# （与上游一致）、-trimpath -ldflags '-s -w'，有 UPX 再压。
# 后端源码未修改，对应上游同版本 tag。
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
command -v curl >/dev/null 2>&1 || { echo "没找到 curl，前端 dist 拉不下来。" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 OpenList $VERSION 源码（未修改）…"
git clone --depth 1 --branch "$VERSION" https://github.com/OpenListTeam/OpenList.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
FRONTEND_VERSION="${OPENLIST_FRONTEND_VERSION:-$VERSION}"
FRONTEND_URL="https://github.com/OpenListTeam/OpenList-Frontend/releases/download/$FRONTEND_VERSION/openlist-frontend-dist-$FRONTEND_VERSION.tar.gz"
echo "拉前端 dist $FRONTEND_VERSION（体积大头，核心保留）…"
curl -fsSL "$FRONTEND_URL" -o "$WORK/dist.tar.gz" || {
  echo "前端 dist 拉取失败：$FRONTEND_URL" >&2
  echo "该版本前端可能不存在，用 OPENLIST_FRONTEND_VERSION=<前端版本> 指定。" >&2
  exit 1
}
rm -rf public/dist && mkdir -p public/dist
tar -xzf "$WORK/dist.tar.gz" -C public/dist
# 前端核心（文件浏览/管理）保留，砍可选的重型预览资源：
# monaco 编辑器、mermaid 图、思源黑体字体、libass 字幕、
# libheif 预览、给老浏览器的 legacy 双份构建、sourcemap。
# 砍完的影响：网页内文本编辑/mermaid 渲染/HEIF 预览/ASS
# 字幕渲染不可用或降级，老浏览器打不开；浏览、下载、上传、
# 管理、常规预览不受影响。路径不存在时 rm -rf 不报错，
# 上游改名了顶多是没砍到，不会构建失败。
rm -rf public/dist/static/monaco-editor \
       public/dist/static/mermaid \
       public/dist/static/fonts \
       public/dist/static/libass-wasm \
       public/dist/static/libheif
find public/dist -name '*legacy*' -type f -delete
find public/dist -name '*.map' -delete
echo "frontend_dist_bytes=$(du -sb public/dist | cut -f1)"
BIN="openlist-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH，tags jsoniter）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -tags jsoniter -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= \
    -X 'github.com/OpenListTeam/OpenList/v4/internal/conf.Version=$VERSION-slim' \
    -X 'github.com/OpenListTeam/OpenList/v4/internal/conf.WebVersion=$FRONTEND_VERSION' \
    -X 'github.com/OpenListTeam/OpenList/v4/internal/conf.GitCommit=$(git rev-parse --short HEAD)' \
    -X 'github.com/OpenListTeam/OpenList/v4/internal/conf.BuiltAt=$(date '+%F %T %z')'" \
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
