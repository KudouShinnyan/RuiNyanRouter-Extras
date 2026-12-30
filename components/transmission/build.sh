#!/bin/sh
# RuiNyanRouter-Extras：Transmission 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本如 4.1.5> <arm64|armv7|amd64|i386|mips> [输出目录]
# # 精简口径：出 transmission-daemon + transmission-remote +
# Web UI 静态资源（打包成 tar 再 gzip）；砍 GTK/Qt 桌面端、
# create/edit/show 工具、NLS、测试。µTP/DHT/PEX/端口映射
# （miniupnpc+natpmp 内置）保留。外部依赖只有 curl+OpenSSL+
# zlib，现场静态编；curl 只留 HTTP/HTTPS（tracker/webseed），
# 砍 FTP/邮件/字典等协议与 HTTP/2、IDN、PSL。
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/transmission.XXXXXX")"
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
ATOMIC_SHIM_OBJ=""
CMAKE_EXTRA_FLAGS=""
if [ "$ARCH" = mips ]; then
  # zig/clang mipsel compiler-rt 缺 __atomic_* 运行时，Transmission
  # 的 CheckAtomic 检测和最终链接都挂（undefined
  # __atomic_is_lock_free）；补小 shim（全局锁实现 libatomic
  # 接口），并预置检测结果跳过那步试编译。
  cat > "$WORK/atomic_shim.c" <<'SHIM_EOF'
// zig/clang mipsel compiler-rt 缺 __atomic_* 运行时（64 位 atomic
// 链接报 undefined __atomic_is_lock_free 等），用一把全局锁补齐
// libatomic 接口：语义正确，只是非 lock-free。通用名是 clang
// builtin，定义时用 asm 标签改名绕开。
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <pthread.h>
static pthread_mutex_t shim_lock = PTHREAD_MUTEX_INITIALIZER;
#define LOCK() pthread_mutex_lock(&shim_lock)
#define UNLOCK() pthread_mutex_unlock(&shim_lock)
_Bool shim_is_lock_free(size_t, const volatile void *) __asm__("__atomic_is_lock_free");
_Bool shim_is_lock_free(size_t s, const volatile void *p) { (void)s; (void)p; return 0; }
#define GEN(N, T) \
T __atomic_load_##N(const volatile void *p, int m) { (void)m; LOCK(); T v; memcpy(&v, (const void *)p, sizeof v); UNLOCK(); return v; } \
void __atomic_store_##N(volatile void *p, T v, int m) { (void)m; LOCK(); memcpy((void *)p, &v, sizeof v); UNLOCK(); } \
T __atomic_exchange_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); memcpy((void *)p, &v, sizeof v); UNLOCK(); return o; } \
_Bool __atomic_compare_exchange_##N(volatile void *p, void *e, T d, _Bool w, int s, int f) { (void)w; (void)s; (void)f; LOCK(); T o, ev; memcpy(&o, (void *)p, sizeof o); memcpy(&ev, e, sizeof ev); _Bool ok = (o == ev); if (ok) memcpy((void *)p, &d, sizeof d); else memcpy(e, &o, sizeof o); UNLOCK(); return ok; } \
T __atomic_fetch_add_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); T n = o + v; memcpy((void *)p, &n, sizeof n); UNLOCK(); return o; } \
T __atomic_fetch_sub_##N(volatile void *p, T v, int m) { return __atomic_fetch_add_##N(p, (T)-v, m); } \
T __atomic_fetch_and_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); T n = o & v; memcpy((void *)p, &n, sizeof n); UNLOCK(); return o; } \
T __atomic_fetch_or_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); T n = o | v; memcpy((void *)p, &n, sizeof n); UNLOCK(); return o; } \
T __atomic_fetch_xor_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); T n = o ^ v; memcpy((void *)p, &n, sizeof n); UNLOCK(); return o; } \
T __atomic_fetch_nand_##N(volatile void *p, T v, int m) { (void)m; LOCK(); T o; memcpy(&o, (void *)p, sizeof o); T n = ~(o & v); memcpy((void *)p, &n, sizeof n); UNLOCK(); return o; } \
T __atomic_add_fetch_##N(volatile void *p, T v, int m) { return __atomic_fetch_add_##N(p, v, m) + v; } \
T __atomic_sub_fetch_##N(volatile void *p, T v, int m) { return __atomic_fetch_sub_##N(p, v, m) - v; } \
T __atomic_and_fetch_##N(volatile void *p, T v, int m) { return __atomic_fetch_and_##N(p, v, m) & v; } \
T __atomic_or_fetch_##N(volatile void *p, T v, int m) { return __atomic_fetch_or_##N(p, v, m) | v; } \
T __atomic_xor_fetch_##N(volatile void *p, T v, int m) { return __atomic_fetch_xor_##N(p, v, m) ^ v; } \
T __atomic_nand_fetch_##N(volatile void *p, T v, int m) { return ~(__atomic_fetch_nand_##N(p, v, m) & v); }
GEN(1, uint8_t)
GEN(2, uint16_t)
GEN(4, uint32_t)
GEN(8, uint64_t)
void shim_load(size_t, const volatile void *, void *, int) __asm__("__atomic_load");
void shim_load(size_t size, const volatile void *p, void *r, int m) { (void)m; LOCK(); memcpy(r, (const void *)p, size); UNLOCK(); }
void shim_store(size_t, volatile void *, void *, int) __asm__("__atomic_store");
void shim_store(size_t size, volatile void *p, void *v, int m) { (void)m; LOCK(); memcpy((void *)p, v, size); UNLOCK(); }
void shim_exchange(size_t, volatile void *, void *, void *, int) __asm__("__atomic_exchange");
void shim_exchange(size_t size, volatile void *p, void *v, void *r, int m) { (void)m; LOCK(); memcpy(r, (void *)p, size); memcpy((void *)p, v, size); UNLOCK(); }
_Bool shim_compare_exchange(size_t, volatile void *, void *, void *, _Bool, int, int) __asm__("__atomic_compare_exchange");
_Bool shim_compare_exchange(size_t size, volatile void *p, void *e, void *d, _Bool w, int s, int f) { (void)w; (void)s; (void)f; LOCK(); _Bool ok = memcmp((void *)p, e, size) == 0; if (ok) memcpy((void *)p, d, size); else memcpy(e, (void *)p, size); UNLOCK(); return ok; }
void shim_thread_fence(int) __asm__("__atomic_thread_fence");
void shim_thread_fence(int m) { (void)m; __sync_synchronize(); }
void shim_signal_fence(int) __asm__("__atomic_signal_fence");
void shim_signal_fence(int m) { (void)m; }
_Bool shim_test_and_set(volatile void *, int) __asm__("__atomic_test_and_set");
_Bool shim_test_and_set(volatile void *p, int m) { return __atomic_exchange_1(p, 1, m); }
void shim_clear(volatile void *, int) __asm__("__atomic_clear");
void shim_clear(volatile void *p, int m) { __atomic_store_1(p, 0, m); }
SHIM_EOF
  "$CC" -Os -c "$WORK/atomic_shim.c" -o "$WORK/atomic_shim.o"
  ATOMIC_SHIM_OBJ="$WORK/atomic_shim.o"
  CMAKE_EXTRA_FLAGS="-DHAVE_CXX_ATOMICS_WITHOUT_LIB=TRUE"
fi
SLUG="transmission"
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

build_zlib; build_openssl
if [ ! -f "$PREFIX/lib/libcurl.a" ]; then
  echo "构建依赖 curl ${CURL_VERSION:-curl-8_24_0}（静态、只留 http/https）…"
  CURL_VER="$(echo "${CURL_VERSION:-curl-8_24_0}" | sed 's/^curl-//; s/_/./g')"
  curl -fsSL "https://curl.se/download/curl-$CURL_VER.tar.xz" -o "$WORK/curl.tar.xz"
  mkdir -p "$WORK/curl" && tar -xf "$WORK/curl.tar.xz" -C "$WORK/curl" --strip-components=1
  ( cd "$WORK/curl" && ./configure --host="$HOST" --prefix="$PREFIX" \
      --disable-shared --enable-static --with-openssl="$PREFIX" --with-zlib="$PREFIX" \
      --without-libpsl --without-libidn2 --without-nghttp2 --without-ngtcp2 \
      --without-nghttp3 --without-brotli --without-zstd --without-librtmp \
      --disable-ldap --disable-ldaps --disable-rtsp --disable-dict \
      --disable-telnet --disable-tftp --disable-pop3 --disable-imap \
      --disable-smtp --disable-gopher --disable-mqtt --disable-ftp \
      --disable-file --disable-manual --disable-docs --disable-curldebug \
      --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt >/dev/null \
    && make -j"$JOBS" >/dev/null && make install >/dev/null )
fi
command -v cmake >/dev/null 2>&1 || { echo "没找到 cmake。" >&2; exit 1; }
echo "拉上游 transmission $VERSION 源码（未修改）…"
curl -fsSL "https://github.com/transmission/transmission/releases/download/$VERSION/transmission-$VERSION.tar.xz" -o "$WORK/tr.tar.xz"
mkdir -p "$WORK/src" && tar -xf "$WORK/tr.tar.xz" -C "$WORK/src" --strip-components=1
# zig cc 是 clang，捆绑 libdeflate 的 AVX512 GCC target 属性
# 少 evex512 编译失败（amd64/i386 挂）；补上 evex512
grep -rl 'avx512' "$WORK/src/third-party/libdeflate/lib" 2>/dev/null | while read -r f; do
  sed -i 's/_target_attribute("\([^"]*avx512[^"]*\)")/_target_attribute("evex512,\1")/g; s/__target__("\([^"]*avx512[^"]*\)")/__target__("evex512,\1")/g' "$f"
done
write_toolchain
cmake -S "$WORK/src" -B "$WORK/build" -DCMAKE_TOOLCHAIN_FILE="$WORK/toolchain.cmake" $CMAKE_EXTRA_FLAGS \
  -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DENABLE_DAEMON=ON -DENABLE_UTILS=ON -DENABLE_CLI=OFF -DENABLE_TESTS=OFF \
  -DENABLE_NLS=OFF -DENABLE_GTK=OFF -DENABLE_QT=OFF -DINSTALL_WEB=ON \
  -DUSE_SYSTEM_EVENT2=OFF -DUSE_SYSTEM_DEFLATE=OFF -DUSE_SYSTEM_DHT=OFF \
  -DUSE_SYSTEM_MINIUPNPC=OFF -DUSE_SYSTEM_NATPMP=OFF -DUSE_SYSTEM_UTP=OFF \
  -DUSE_SYSTEM_B64=OFF -DUSE_SYSTEM_PSL=OFF \
  -DWITH_CRYPTO=openssl -DOPENSSL_ROOT_DIR="$PREFIX" \
  -DCURL_LIBRARY="$PREFIX/lib/libcurl.a" -DCURL_INCLUDE_DIR="$PREFIX/include" \
  -DCMAKE_EXE_LINKER_FLAGS="-s -static -Wl,--gc-sections -L$PREFIX/lib -Wl,--start-group -lcurl -lssl -lcrypto -lz -Wl,--end-group -ldl -lpthread $ATOMIC_SHIM_OBJ" >/dev/null
cmake --build "$WORK/build" -j"$JOBS" --target transmission-daemon transmission-remote >/dev/null
mkdir -p "$WORK/pkg/web"
cp "$WORK/build/daemon/transmission-daemon" "$WORK/pkg/"
cp "$WORK/build/utils/transmission-remote" "$WORK/pkg/"
cp -a "$WORK/src/web/public_html/." "$WORK/pkg/web/"
find "$WORK/pkg/web" -name '*.map' -delete
# Web UI 资源单独计入 raw/bin（不 UPX），与两个二进制一起 tar
WEB_BYTES="$(du -sb "$WORK/pkg/web" | cut -f1)"
echo "web_assets_bytes=$WEB_BYTES"
pack_tar "$WORK/pkg" transmission-daemon transmission-remote web
