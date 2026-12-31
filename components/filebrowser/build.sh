#!/bin/sh
# RuiNyanRouter-Extras：FileBrowser 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v2.63.23> <架构 arm64|armv7|amd64|i386|mipsle> [输出目录]
# 注意：上游 filebrowser/filebrowser 仓库已归档（archived），
# 不再有新版本和安全更新；本脚本只是把最后一个版本精简构建，
# 跟随方式就是钉住该版本，要不要用自行权衡（见 README）。
# 精简口径：Web 前端是 FileBrowser 的核心（它就是个网页文件
# 管理器），保留并明说它是体积大头；前端在构建时用 pnpm +
# vite 现场构建（上游仓库里 frontend/dist 只有占位文件），
# 需要 Node >= 24 和 pnpm >= 10（没有 pnpm 时试 corepack pnpm）。
# 只删 dist 里的 *.map sourcemap。后端 CGO_ENABLED=0、
# -trimpath -ldflags '-s -w'，有 UPX 再压。源码未修改，
# 对应上游同版本 tag。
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
command -v node >/dev/null 2>&1 || { echo "没找到 node，前端构建需要 Node >= 24。" >&2; exit 1; }
if command -v pnpm >/dev/null 2>&1; then
  PNPM="pnpm"
elif command -v corepack >/dev/null 2>&1; then
  PNPM="corepack pnpm"
else
  echo "没找到 pnpm/corepack，前端构建需要 pnpm >= 10。" >&2; exit 1
fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "拉上游 FileBrowser $VERSION 源码（未修改；上游已归档）…"
git clone --depth 1 --branch "$VERSION" https://github.com/filebrowser/filebrowser.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src/frontend"
echo "构建前端（体积大头，核心保留）…"
$PNPM install --frozen-lockfile
# 上游 pnpm run build 还带 typecheck；产出只看 vite build，
# 跳过类型检查省时间内存，dist 内容一致
$PNPM exec vite build
find dist -name '*.map' -delete
test -f dist/index.html || { echo "前端构建没产出 dist/index.html" >&2; exit 1; }
echo "frontend_dist_bytes=$(du -sb dist | cut -f1)"
cd "$WORK/src"
BIN="filebrowser-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= \
    -X 'github.com/filebrowser/filebrowser/v2/version.Version=${VERSION#v}-slim' \
    -X 'github.com/filebrowser/filebrowser/v2/version.CommitSHA=$(git rev-parse --short HEAD)'" \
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
