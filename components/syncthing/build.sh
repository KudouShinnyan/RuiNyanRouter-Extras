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
#   mips 例外走 CGO：纯 Go 的 modernc.org/sqlite 没有 mipsle
#   实现（build constraints exclude all Go files），上游官方
#   linux-mipsle 包也是 CGO+mattn/go-sqlite3；这里用 zig cc
#   -target mipsel-linux-musleabi 静态链接（需 zig，Actions
#   里 toolchain=zig 会装），其余架构仍 CGO_ENABLED=0。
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
# build.go 会先把 gui/ 生成内嵌资源（lib/api/auto/gui.files.go）再构建。
# 先把 build.go 编成宿主机工具再跑：mips 时 CGO/CC 是交叉的，
# 直接 go run build.go 会把宿主机工具也按交叉环境编、直接挂。
CGO_ENABLED=0 go build -o "$WORK/buildtool" build.go
if [ "$ARCH" = mips ]; then
  ZIG="${ZIG:-zig}"
  command -v "$ZIG" >/dev/null 2>&1 || { echo "mips 构建需要 zig（作 CGO 交叉编译器），先装 zig 或设 ZIG=/path/to/zig。" >&2; exit 1; }
  ZIG="$(command -v "$ZIG")"
  # zig/clang mipsel compiler-rt 缺 __atomic_* 运行时，补小 shim
  cat > "$WORK/atomic_shim.c" <<'SHIM_EOF'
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
  "$ZIG" cc -target mipsel-linux-musleabi -Os -c "$WORK/atomic_shim.c" -o "$WORK/atomic_shim.o"
  CGO_ENABLED=1 CC="$ZIG cc -target mipsel-linux-musleabi" \
    GOARM="$GOARM" GOMIPS="$GOMIPS" \
    EXTRA_LDFLAGS="-s -linkmode external -extldflags '-static $WORK/atomic_shim.o'" \
    "$WORK/buildtool" -goos linux -goarch "$GOARCH" \
      -no-upgrade -version "$VERSION" \
      -build-out "$WORK/$BIN" build syncthing
else
  CGO_ENABLED=0 GOARM="$GOARM" GOMIPS="$GOMIPS" EXTRA_LDFLAGS="-s" \
    "$WORK/buildtool" -goos linux -goarch "$GOARCH" \
      -no-upgrade -version "$VERSION" \
      -build-out "$WORK/$BIN" build syncthing
fi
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
