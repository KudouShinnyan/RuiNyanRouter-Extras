#!/bin/sh
# RuiNyanRouter-Extras：SmartDNS 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 Release48.5> <arm64|armv7|amd64|i386|mips> [输出目录]
# # 精简口径：WITH_UI=0 不带 Web UI 插件（smartdns-ui），只出
# smartdns 主程序；DoH/DoT/DoQ 上游、测速、分流、缓存全保留。
# OpenSSL+zlib 静态编入（DoH/DoT 靠它）。
# 交叉编译：zig cc -target <arch>-linux-musl 静态链接（musl），
# -Os -ffunction-sections + --gc-sections + 链接期 -s 去符号，
# 有 UPX 再压一层。需要本机有 zig（或 ZIG=/path/to/zig）、git；
# 成品只进 Releases 不入仓，产出 UPX 二进制（多文件为 .tar）+ .sha256 并打印
# raw_bytes（strip 后、UPX 前）/bin_bytes（UPX 后）/asset_bytes。
# EXTRAS_DEPS_PREFIX 可指向同架构预构建的依赖 prefix 复用
# （含 include/ 与 lib/ 的静态库），不设则现场从源码编依赖。
set -eu
VERSION="${1:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
ARCH="${2:?用法: build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]}"
OUT="${3:-dist}"
case "$ARCH" in
  amd64) ZIGTARGET=x86_64-linux-musl;  HOST=x86_64-linux-musl;  BITS=64 ;;
  arm64) ZIGTARGET=aarch64-linux-musl; HOST=aarch64-linux-musl; BITS=64 ;;
  armv7) ZIGTARGET=arm-linux-musleabihf; HOST=arm-linux-musleabihf; BITS=32 ;;
  i386)  ZIGTARGET=x86-linux-musl;     HOST=i686-linux-musl;    BITS=32 ;;
  mips)  ZIGTARGET=mipsel-linux-musleabi; HOST=mipsel-linux-musl; BITS=32 ;;
  *) echo "架构只认 arm64/armv7/amd64/i386/mips(mipsel 软浮点)：$ARCH" >&2; exit 2 ;;
esac

ZIG="${ZIG:-zig}"
command -v "$ZIG" >/dev/null 2>&1 || { echo "没找到 zig，先装 zig 或设 ZIG=/path/to/zig。" >&2; exit 1; }
ZIG="$(command -v "$ZIG")"
command -v git >/dev/null 2>&1 || { echo "没找到 git。" >&2; exit 1; }
JOBS="${JOBS:-2}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/smartdns.XXXXXX")"
trap 'if [ -n "${KEEP_DEPS_PREFIX:-}" ]; then mkdir -p "${KEEP_DEPS_PREFIX}"; cp -a "$PREFIX/." "$KEEP_DEPS_PREFIX/" 2>/dev/null || true; fi; rm -rf "$WORK"' EXIT
PREFIX="$WORK/prefix"; mkdir -p "$PREFIX/include" "$PREFIX/lib" "$WORK/wrap"
if [ -n "${EXTRAS_DEPS_PREFIX:-}" ]; then
  echo "复用预构建依赖 prefix：$EXTRAS_DEPS_PREFIX（须与 $ARCH 同架构）"
  cp -a "$EXTRAS_DEPS_PREFIX/." "$PREFIX/"
  for pc in "$PREFIX"/lib/pkgconfig/*.pc "$PREFIX"/lib64/pkgconfig/*.pc; do
    [ -f "$pc" ] && sed -i "s|^prefix=.*|prefix=$PREFIX|" "$pc"
  done
fi
for t in cc c++ ar ranlib; do
  case "$t" in
    cc)  printf '#!/bin/sh\nexec "%s" cc -target %s "$@"\n' "$ZIG" "$ZIGTARGET" > "$WORK/wrap/cc" ;;
    c++) printf '#!/bin/sh\nexec "%s" c++ -target %s "$@"\n' "$ZIG" "$ZIGTARGET" > "$WORK/wrap/c++" ;;
    ar)  printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$ZIG" > "$WORK/wrap/ar" ;;
    ranlib) printf '#!/bin/sh\nexec "%s" ranlib "$@"\n' "$ZIG" > "$WORK/wrap/ranlib" ;;
  esac
  chmod +x "$WORK/wrap/$t"
done
export CC="$WORK/wrap/cc" CXX="$WORK/wrap/c++" AR="$WORK/wrap/ar" RANLIB="$WORK/wrap/ranlib"
export CFLAGS="-Os -ffunction-sections -fdata-sections -Wno-error=date-time -I$PREFIX/include"
export CXXFLAGS="$CFLAGS"
export CPPFLAGS="-I$PREFIX/include"
export LDFLAGS="-s -static -Wl,--gc-sections -L$PREFIX/lib"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/lib64/pkgconfig"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
SLUG="smartdns"
pack_one() {
  BIN="$SLUG-slim-$ARCH-$VERSION"
  cp "$1" "$WORK/$BIN"; chmod +x "$WORK/$BIN"
  raw_size="$(wc -c < "$WORK/$BIN")"
  if command -v upx >/dev/null 2>&1; then
    upx --best --lzma -q "$WORK/$BIN" >/dev/null 2>&1 || echo "UPX 失败（该架构可能不支持），保留未压缩版。"
  fi
  bin_size="$(wc -c < "$WORK/$BIN")"
  cp "$WORK/$BIN" "$OUT/$BIN"; chmod +x "$OUT/$BIN"
  ( cd "$OUT" && sha256sum "$BIN.tar" > "$BIN.tar.sha256" )
  echo "raw_bytes=$raw_size"; echo "bin_bytes=$bin_size"
  echo "asset_bytes=$(wc -c < "$OUT/$BIN.tar")"; echo "asset=$OUT/$BIN.tar"
  cat "$OUT/$BIN.tar.sha256"
}
pack_tar() {
  # $1=包目录，其余=包内文件（相对路径）；逐个 UPX 后 tar 打包（不 gzip）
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
  BIN="$SLUG-slim-$ARCH-$VERSION"
  ( cd "$PKGDIR" && tar -cf "$OUT/$BIN.tar" "$@" )
  ( cd "$OUT" && sha256sum "$BIN.tar" > "$BIN.tar.sha256" )
  echo "raw_bytes=$raw_size"; echo "bin_bytes=$bin_size"
  echo "asset_bytes=$(wc -c < "$OUT/$BIN.tar")"; echo "asset=$OUT/$BIN.tar"
  cat "$OUT/$BIN.tar.sha256"
}

build_zlib() {
  [ -f "$PREFIX/lib/libz.a" ] && return 0
  echo "构建依赖 zlib ${ZLIB_VERSION:-v1.3.1}（静态）…"
  git clone -q --depth 1 --branch "${ZLIB_VERSION:-v1.3.1}" https://github.com/madler/zlib.git "$WORK/zlib"
  ( cd "$WORK/zlib" && ./configure --prefix="$PREFIX" --static >/dev/null \
    && make -j"$JOBS" >/dev/null && make install >/dev/null )
}

build_openssl() {
  [ -f "$PREFIX/lib/libssl.a" ] && return 0
  echo "构建依赖 OpenSSL ${OPENSSL_VERSION:-openssl-3.5.10}（静态、精简）…"
  git clone -q --depth 1 --branch "${OPENSSL_VERSION:-openssl-3.5.10}" https://github.com/openssl/openssl.git "$WORK/openssl"
  ( cd "$WORK/openssl" \
    && ./Configure "linux-generic$BITS" --prefix="$PREFIX" --openssldir=/etc/ssl \
         no-shared no-tests no-apps no-docs no-ssl3 no-tls1 no-tls1_1 \
         no-comp no-idea no-seed no-rc2 no-bf no-cast no-md4 no-rmd160 \
         -Os -ffunction-sections -fdata-sections >/dev/null \
    && make -j"$JOBS" build_libs >/dev/null \
    && make install_dev >/dev/null )
  # install_dev 在部分版本装到 lib64，统一挪到 lib 方便链接
  if [ -d "$PREFIX/lib64" ]; then cp -a "$PREFIX/lib64/." "$PREFIX/lib/" 2>/dev/null || true; fi
}

build_zlib; build_openssl
echo "拉上游 smartdns $VERSION 源码（未修改）…"
git clone -q --depth 1 --branch "$VERSION" https://github.com/pymumu/smartdns.git "$WORK/src"
# 上游 Makefile 的 STATIC 模式带 -rdynamic（插件加载用），无 UI 插件时
# 去掉它才能全静态；其余不改源码。用 EXTRA_LDFLAGS 无法删掉已加的
# -rdynamic，所以这里只在构建副本里 sed 掉这一处。
sed -i 's/ -rdynamic//g' "$WORK/src/src/Makefile"
make -C "$WORK/src" -j"$JOBS" WITH_UI=0 STATIC=1 NO_GIT_VER=1 VER="$VERSION-slim" \
  CC="$CC" AR="$AR" RANLIB="$RANLIB" \
  CFLAGS="-Os -ffunction-sections -fdata-sections -Wno-error=date-time -I$PREFIX/include" \
  EXTRA_LDFLAGS="-L$PREFIX/lib -s -Wl,--gc-sections -lunwind"
pack_one "$WORK/src/src/smartdns"
