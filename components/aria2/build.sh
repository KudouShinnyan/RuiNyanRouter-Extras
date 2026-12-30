#!/bin/sh
# RuiNyanRouter-Extras：aria2 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 1.37.0 或 release-1.37.0> <arm64|armv7|amd64|i386|mips> [输出目录]
# # 精简口径：保留 HTTP/HTTPS（OpenSSL）、FTP、BitTorrent、
# Metalink、XML-RPC/JSON-RPC（WebSocket）与 zlib；砍 SFTP
# （libssh2）、c-ares 异步 DNS、sqlite3（cookie 持久化）、
# libxml2/libexpat（Metalink 改走内置解析需二选一时保留 expat
# 见下）、GnuTLS/Nettle/GMP/GCrypt 等重复加密库、NLS。
# CA 包路径指 /etc/ssl/certs/ca-certificates.crt，固件没有时
# HTTPS 校验会失败，需自己放一份或关校验（边界见 README）。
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/aria2.XXXXXX")"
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
SLUG="aria2"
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
if [ ! -f "$PREFIX/lib/libexpat.a" ]; then
  echo "构建依赖 expat ${EXPAT_VERSION:-2.7.5}（静态，Metalink 解析）…"
  curl -fsSL "https://github.com/libexpat/libexpat/releases/download/R_$(echo "${EXPAT_VERSION:-2.7.5}" | tr . _)/expat-${EXPAT_VERSION:-2.7.5}.tar.xz" -o "$WORK/expat.tar.xz"
  mkdir -p "$WORK/expat" && tar -xf "$WORK/expat.tar.xz" -C "$WORK/expat" --strip-components=1
  ( cd "$WORK/expat" && ./configure --host="$HOST" --prefix="$PREFIX" \
      --disable-shared --without-docbook --without-examples --without-tests >/dev/null \
    && make -j"$JOBS" >/dev/null && make install >/dev/null )
fi
if [ ! -f "$PREFIX/lib/libsqlite3.a" ]; then
  echo "构建依赖 sqlite ${SQLITE_VERSION:-3550000} amalgamation（静态，cookie 持久化）…"
  curl -fsSL "https://sqlite.org/2026/sqlite-amalgamation-${SQLITE_VERSION:-3550000}.zip" -o "$WORK/sqlite.zip"
  mkdir -p "$WORK/sqlite" && python3 -m zipfile -e "$WORK/sqlite.zip" "$WORK/sqlite"
  SQLITE_DIR="$(echo "$WORK"/sqlite/sqlite-amalgamation-*)"
  ( cd "$SQLITE_DIR" && "$CC" -Os -ffunction-sections -fdata-sections \
      -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_DEPRECATED -c sqlite3.c -o sqlite3.o \
    && "$AR" rcs "$PREFIX/lib/libsqlite3.a" sqlite3.o \
    && cp sqlite3.h "$PREFIX/include/" )
  printf 'prefix=%s\nexec_prefix=${prefix}\nlibdir=${exec_prefix}/lib\nincludedir=${prefix}/include\n\nName: sqlite3\nDescription: SQL database engine\nVersion: 3.55.0\nLibs: -L${libdir} -lsqlite3\nLibs.private: -ldl -lpthread -lm\nCflags: -I${includedir}\n' "$PREFIX" > "$PREFIX/lib/pkgconfig/sqlite3.pc"
fi
if [ ! -f "$PREFIX/lib/libssh2.a" ]; then
  echo "构建依赖 libssh2 ${LIBSSH2_VERSION:-1.11.1}（静态，SFTP）…"
  curl -fsSL "https://libssh2.org/download/libssh2-${LIBSSH2_VERSION:-1.11.1}.tar.gz" -o "$WORK/libssh2.tar.gz"
  mkdir -p "$WORK/libssh2" && tar -xzf "$WORK/libssh2.tar.gz" -C "$WORK/libssh2" --strip-components=1
  ( cd "$WORK/libssh2" && ./configure --host="$HOST" --prefix="$PREFIX" \
      --disable-shared --with-crypto=openssl --with-libssl-prefix="$PREFIX" \
      --with-libz --disable-examples-build >/dev/null \
    && make -j"$JOBS" >/dev/null && make install >/dev/null )
fi
TAG="$VERSION"; case "$TAG" in release-*) ;; *) TAG="release-$TAG" ;; esac
VER="${TAG#release-}"
echo "拉上游 aria2 $VER 源码（未修改）…"
curl -fsSL "https://github.com/aria2/aria2/releases/download/$TAG/aria2-$VER.tar.xz" -o "$WORK/aria2.tar.xz"
mkdir -p "$WORK/src" && tar -xf "$WORK/aria2.tar.xz" -C "$WORK/src" --strip-components=1
cd "$WORK/src"
# Metalink 用 expat 解析（不用 libxml2）；sqlite3 给 cookie
# 持久化，libssh2 给 SFTP，常用功能都拿回，只砍 c-ares
# 异步 DNS 与重复加密库。
./configure --host="$HOST" --prefix="$PREFIX" \
  --enable-static --disable-shared --disable-nls \
  --without-libxml2 --with-libexpat --without-libcares \
  --with-sqlite3 --with-libssh2 --without-gnutls \
  --without-libnettle --without-libgmp --without-libgcrypt \
  --with-openssl --with-libz \
  --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt \
  >/dev/null
make -j"$JOBS" >/dev/null
pack_one "$WORK/src/src/aria2c"
