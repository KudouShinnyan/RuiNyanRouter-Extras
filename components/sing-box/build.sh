#!/bin/sh
# RuiNyanRouter-Extras：sing-box 极限精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v1.14.12> <架构 arm64|armv7|amd64|i386|mips> [输出目录]
# 精简口径：上游默认标签（release/DEFAULT_BUILD_TAGS_OTHERS）只保留
# with_quic（Hysteria2/TUIC/HTTP3 DNS）、with_utls（uTLS + REALITY 客户端）、
# with_clash_api（控制器 API）、with_wireguard（WG endpoint 常用）、
# with_acme（自动证书常用），外加上游的技术性
# 标签 http2legacy/badlinkname/tfogo_checklinkname0；
# 砍 with_gvisor（gVisor TUN 栈，TUN 入站走系统栈）、with_dhcp、
# with_tailscale、with_cloudflared、with_naive_outbound、with_usbip、
# with_openvpn、with_openconnect。
# 核心协议（ss/vmess/vless/trojan/hysteria2/tuic/anytls/shadowtls 等）
# 和 v2ray 传输（ws/grpc-lite/httpupgrade 等）不靠标签，照常保留。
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
echo "拉上游 sing-box $VERSION 源码（未修改，只减构建标签）…"
git clone --depth 1 --branch "$VERSION" https://github.com/SagerNet/sing-box.git "$WORK/src" 2>&1 | tail -2
cd "$WORK/src"
BIN="sing-box-slim-$ARCH"
echo "构建 $BIN（GOARCH=$GOARCH 精简标签）…"
CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" GOARM="$GOARM" GOMIPS="$GOMIPS" go build \
  -tags "with_quic,with_utls,with_clash_api,with_wireguard,with_acme,http2legacy,badlinkname,tfogo_checklinkname0" \
  -trimpath -buildvcs=false \
  -ldflags "-s -w -buildid= -checklinkname=0 -X runtime.godebugDefault=multipathtcp=0,tlssha1=1 -X github.com/sagernet/sing-box/constant.Version=$VERSION-slim" \
  -o "$WORK/$BIN" ./cmd/sing-box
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
