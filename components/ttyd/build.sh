#!/bin/sh
# RuiNyanRouter-Extras：ttyd 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 1.7.7> <arm64|armv7|amd64|i386|mips> [输出目录]
# # 精简口径：ttyd 本体全保留（Web 终端、SSL、认证、只读
# 模式）；依赖 libwebsockets/json-c/libuv/mbedTLS/zlib 现场
# 静态编。libwebsockets 只开 libuv+OpenSSL+permessage-deflate，
# 砍其他协议插件与测试。版本可用环境变量覆盖：
# LWS_VERSION/LIBUV_VERSION/JSONC_VERSION/MBEDTLS_VERSION。
# TLS 用 mbedTLS 而非 OpenSSL：体积小得多，https/wss 功能同等。
# 交叉编译：zig cc -target <arch>-linux-musl 静态链接（musl），
# -Os -ffunction-sections + --gc-sections + 链接期 -s 去符号，
# 有 UPX 再压一层。需要本机有 zig（或 ZIG=/path/to/zig）、git；
# 成品只进 Releases 不入仓，产出 UPX 二进制（多文件 .tar）+ .sha256 并打印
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ttyd.XXXXXX")"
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
SLUG="ttyd"
pack_one() {
  BIN="$SLUG-slim-$ARCH-$VERSION"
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

write_toolchain() {
  cat > "$WORK/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_C_COMPILER "$CC")
set(CMAKE_CXX_COMPILER "$CXX")
set(CMAKE_AR "$AR")
set(CMAKE_RANLIB "$RANLIB")
set(CMAKE_FIND_ROOT_PATH "$PREFIX")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(BUILD_SHARED_LIBS OFF)
# CMake 4 默认生成链接依赖文件 --dependency-file，zig ld 不认
set(CMAKE_C_LINKER_DEPFILE_SUPPORTED FALSE)
set(CMAKE_CXX_LINKER_DEPFILE_SUPPORTED FALSE)
EOF
}

build_zlib
command -v cmake >/dev/null 2>&1 || { echo "没找到 cmake。" >&2; exit 1; }
write_toolchain
build_cmake_dep() {
  # $1=目录名 $2=仓库 $3=tag，其余=cmake 参数
  name="$1"; repo="$2"; tag="$3"; shift 3
  echo "构建依赖 $name $tag（静态）…"
  git clone -q --depth 1 --branch "$tag" "$repo" "$WORK/$name"
  git -C "$WORK/$name" submodule update -q --init --depth 1 2>/dev/null || true
  cmake -S "$WORK/$name" -B "$WORK/$name-build" \
    -DCMAKE_TOOLCHAIN_FILE="$WORK/toolchain.cmake" \
    -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DBUILD_SHARED_LIBS=OFF "$@" >/dev/null
  cmake --build "$WORK/$name-build" -j"$JOBS" >/dev/null
  cmake --install "$WORK/$name-build" >/dev/null
}
[ -f "$PREFIX/lib/libuv.a" ] || build_cmake_dep libuv https://github.com/libuv/libuv.git "${LIBUV_VERSION:-v1.53.0}" -DBUILD_TESTING=OFF -DLIBUV_BUILD_SHARED=OFF
[ -f "$PREFIX/lib/libjson-c.a" ] || build_cmake_dep json-c https://github.com/json-c/json-c.git "${JSONC_VERSION:-json-c-0.19-20260627}" -DBUILD_TESTING=OFF -DDISABLE_WERROR=ON -DBUILD_APPS=OFF
[ -f "$PREFIX/lib/libmbedtls.a" ] || build_cmake_dep mbedtls https://github.com/Mbed-TLS/mbedtls.git "${MBEDTLS_VERSION:-v3.6.8}" \
  -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DUSE_SHARED_MBEDTLS_LIBRARY=OFF
[ -f "$PREFIX/lib/libwebsockets.a" ] || build_cmake_dep libwebsockets https://github.com/warmcat/libwebsockets.git "${LWS_VERSION:-v4.3.10}" \
  -DLWS_WITH_SHARED=OFF -DLWS_WITH_STATIC=ON -DLWS_WITH_LIBUV=ON -DLWS_WITH_SSL=ON -DLWS_WITH_MBEDTLS=ON \
  -DLWS_MBEDTLS_INCLUDE_DIRS="$PREFIX/include" \
  -DLWS_MBEDTLS_LIBRARIES="$PREFIX/lib/libmbedtls.a;$PREFIX/lib/libmbedx509.a;$PREFIX/lib/libmbedcrypto.a" \
  -DLWS_WITH_ZLIB=ON \
  -DLWS_WITHOUT_TESTAPPS=ON -DLWS_WITHOUT_TEST_SERVER=ON \
  -DLWS_WITHOUT_TEST_CLIENT=ON -DLWS_WITHOUT_TEST_PING=ON \
  -DLWS_WITHOUT_EXTENSIONS=OFF -DLWS_WITH_LEJP=OFF -DLWS_WITH_CGI=OFF \
  -DLWS_WITH_LWSWS=OFF -DLWS_WITH_PLUGINS=OFF -DLWS_WITHOUT_DAEMONIZE=ON \
  -DZLIB_ROOT="$PREFIX"
# libwebsockets 的 cmake config 写死了 websockets_shared，
# 静态构建时去掉；顺手删掉依赖装进来的 .so，避免误链动态库
sed -i 's/ websockets_shared//' "$PREFIX/lib/cmake/libwebsockets/libwebsockets-config.cmake" 2>/dev/null || true
sed -i 's| "\/[^"]*\/prefix\/include"|""|' "$PREFIX/lib/cmake/libwebsockets/libwebsockets-config.cmake" 2>/dev/null || true
rm -f "$PREFIX"/lib/*.so "$PREFIX"/lib/*.so.*
echo "拉上游 ttyd $VERSION 源码（未修改）…"
git clone -q --depth 1 --branch "$VERSION" https://github.com/tsl0922/ttyd.git "$WORK/src"
cmake -S "$WORK/src" -B "$WORK/build" -DCMAKE_TOOLCHAIN_FILE="$WORK/toolchain.cmake" \
  -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_EXE_LINKER_FLAGS="-s -static -Wl,--gc-sections" >/dev/null
cmake --build "$WORK/build" -j"$JOBS" >/dev/null
pack_one "$WORK/build/ttyd"
