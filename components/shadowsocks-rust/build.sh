#!/bin/sh
# RuiNyanRouter-Extras：shadowsocks-rust 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 v1.25.0> <arm64|armv7|amd64|i386|mips> [输出目录]
# # 精简口径：只出 sslocal + ssserver，不带 ssmanager/ssservice/
# ssurl。features 用 basic（local+server+aead-cipher+
# hickory-dns+logging）再加 aead-cipher-2022、local-redir、
# local-tunnel、local-dns、local-http-rustls（路由器透明代理
# 常用；local-http 单独开编不过——上游 http_client 无条件调
# ProxyHttpStream::connect_https/negotiated_http2，而该实现
# 只在 native-tls/rustls 后端下存在，须带 rustls 后端）；
# 砍 stream-cipher（旧加密）、local-tun、DoH/DoT DNS、
# online-config、socks4。需要这些请用上游 full 版。
# 交叉编译：cargo + musl target，链接器用 zig cc（需 zig 在 PATH
# 或 ZIG=/path/to/zig）；有 rustup 时自动 rustup target add。
# mips 的 musl target 是 tier 3、没有预编译 std，编不出明说。
# 成品只进 Releases 不入仓，产出 UPX 二进制（多文件 .tar）+ .sha256 并打印
# raw_bytes（strip 后、UPX 前）/bin_bytes/asset_bytes。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  amd64) RUSTTARGET=x86_64-unknown-linux-musl;  ZIGTARGET=x86_64-linux-musl ;;
  arm64) RUSTTARGET=aarch64-unknown-linux-musl; ZIGTARGET=aarch64-linux-musl ;;
  armv7) RUSTTARGET=armv7-unknown-linux-musleabihf; ZIGTARGET=arm-linux-musleabihf ;;
  i386)  RUSTTARGET=i686-unknown-linux-musl;    ZIGTARGET=x86-linux-musl ;;
  mips)  echo "mips 编不出：Rust mipsel-unknown-linux-musl 是 tier 3，没有预编译 std；换 arm64/armv7/amd64/i386。" >&2; exit 2 ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips：$ARCH" >&2; exit 2 ;;
esac
command -v cargo >/dev/null 2>&1 || { echo "没找到 cargo，先装 Rust 工具链。" >&2; exit 1; }
ZIG="${ZIG:-zig}"
command -v "$ZIG" >/dev/null 2>&1 || { echo "没找到 zig（作链接器），先装 zig 或设 ZIG=/path/to/zig。" >&2; exit 1; }
ZIG="$(command -v "$ZIG")"
JOBS="${JOBS:-2}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/shadowsocks-rust.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/wrap"
cat > "$WORK/wrap/cc" <<EOF
#!/bin/sh
# cc-rs 会再传 --target=<rust triple>，zig 认不出 unknown-linux，
# 过滤掉它（真正的 target 已在下面写死）
out=""
for a in "\$@"; do
# rustc i386 链接还传 -m32 -Wl,-melf_i386，zig 不认，一并过滤
  case "\$a" in --target=*unknown*|-mfix-cortex-*|-Wl,-melf_*|-m32|-m64) ;; *) out="\$out '\$a'" ;; esac
done
eval exec "$ZIG" cc -target $ZIGTARGET -static \$out
EOF
chmod +x "$WORK/wrap/cc"
# cargo 链接器环境变量名：CARGO_TARGET_<TRIPLE 大写下划线>_LINKER
LINKER_VAR="CARGO_TARGET_$(echo "$RUSTTARGET" | tr 'a-z-' 'A-Z_')_LINKER"
export "$LINKER_VAR=$WORK/wrap/cc"
export CC="$WORK/wrap/cc"
export CARGO_BUILD_JOBS="$JOBS"
# 关掉 rust 自带 crt-static（它会传 rcrt1.o 与 zig 的 crt1.o 撞
# _start），静态链接改由上面的 zig cc -static 完成
export RUSTFLAGS="-C target-feature=-crt-static ${RUSTFLAGS:-}"
export CARGO_PROFILE_RELEASE_OPT_LEVEL=z
export CARGO_PROFILE_RELEASE_LTO=true
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
export CARGO_PROFILE_RELEASE_PANIC=abort
export CARGO_PROFILE_RELEASE_STRIP=true
# i386：blake3 的 AVX512 C intrinsics 在 zig/clang 交叉编译下
# evex512 target feature 对不上直接挂，32 位路由器也用不上
# AVX512。blake3 的 pure feature 只影响其 build.rs（认
# CARGO_FEATURE_PURE 环境变量），置上后不编 AVX512 C 代码，
# SSE2/SSE4.1/AVX2 仍走 Rust intrinsics 运行时探测。
if [ "$ARCH" = i386 ]; then export CARGO_FEATURE_PURE=1; fi
SLUG="shadowsocks-rust"
pack_one() {
  BIN="$SLUG-slim-$ARCH"
  cp "$1" "$WORK/$BIN"; chmod +x "$WORK/$BIN"
  raw_size="$(wc -c < "$WORK/$BIN")"
  if command -v upx >/dev/null 2>&1; then
    upx --best --lzma -q "$WORK/$BIN" >/dev/null 2>&1 || echo "UPX 失败（该架构可能不支持），保留未压缩版。"
  fi
  bin_size="$(wc -c < "$WORK/$BIN")"
  cp "$WORK/$BIN" "$OUT/$BIN"; chmod +x "$OUT/$BIN"
  ( cd "$OUT" && sha256sum "$BIN" > "$BIN.sha256" )
  echo "raw_bytes=$raw_size"; echo "bin_bytes=$bin_size"
  echo "asset_bytes=$(wc -c < "$OUT/$BIN")"; echo "asset=$OUT/$BIN"
  cat "$OUT/$BIN.sha256"
}
pack_tar() {
  PKGDIR="$1"; shift
  raw_size=0; bin_size=0
  for f in "$@"; do
    chmod +x "$PKGDIR/$f" 2>/dev/null || true
    if [ -L "$PKGDIR/$f" ]; then sz=0; elif [ -d "$PKGDIR/$f" ]; then sz="$(du -sb "$PKGDIR/$f" | cut -f1)"; else sz="$(wc -c < "$PKGDIR/$f")"; fi; raw_size=$((raw_size+sz))
    echo "${f}_raw_bytes=$sz"
    if [ ! -L "$PKGDIR/$f" ] && [ ! -d "$PKGDIR/$f" ] && [ "$(head -c 4 "$PKGDIR/$f" 2>/dev/null | tail -c 3)" = "ELF" ] && command -v upx >/dev/null 2>&1; then
      upx --best --lzma -q "$PKGDIR/$f" >/dev/null 2>&1 || echo "$f UPX 失败，保留未压缩版。"
    fi
    if [ -L "$PKGDIR/$f" ]; then sz=0; elif [ -d "$PKGDIR/$f" ]; then sz="$(du -sb "$PKGDIR/$f" | cut -f1)"; else sz="$(wc -c < "$PKGDIR/$f")"; fi; bin_size=$((bin_size+sz))
    echo "${f}_bin_bytes=$sz"
  done
  BIN="$SLUG-slim-$ARCH"
  ( cd "$PKGDIR" && tar -cf "$OUT/$BIN.tar" "$@" )
  ( cd "$OUT" && sha256sum "$BIN.tar" > "$BIN.tar.sha256" )
  echo "raw_bytes=$raw_size"; echo "bin_bytes=$bin_size"
  echo "asset_bytes=$(wc -c < "$OUT/$BIN.tar")"; echo "asset=$OUT/$BIN.tar"
  cat "$OUT/$BIN.tar.sha256"
}
add_target() {
  if command -v rustup >/dev/null 2>&1; then
    rustup target add "$RUSTTARGET" >/dev/null 2>&1 || \
      echo "rustup target add $RUSTTARGET 失败，继续试构建（可能已装）。"
  fi
}

echo "拉上游 shadowsocks-rust $VERSION 源码（未修改）…"
git clone -q --depth 1 --branch "$VERSION" https://github.com/shadowsocks/shadowsocks-rust.git "$WORK/src"
cd "$WORK/src"
add_target
cargo build --locked --release --target "$RUSTTARGET" \
  --no-default-features \
  --features "basic,aead-cipher-2022,local-redir,local-tunnel,local-dns,local-http-rustls" \
  --bin sslocal --bin ssserver
mkdir -p "$WORK/pkg"
cp "target/$RUSTTARGET/release/sslocal" "$WORK/pkg/"
cp "target/$RUSTTARGET/release/ssserver" "$WORK/pkg/"
pack_tar "$WORK/pkg" sslocal ssserver
