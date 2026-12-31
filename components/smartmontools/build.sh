#!/bin/sh
# RuiNyanRouter-Extras：smartmontools 精简构建（本地与 GitHub Actions 共用）
# 用法: build.sh <上游版本> <arm64|armv7|amd64|i386|mips> [输出目录]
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/smartmontools.XXXXXX")"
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
SLUG="smartmontools"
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
  BIN="$SLUG-slim-$ARCH"
  ( cd "$PKGDIR" && tar -cf "$OUT/$BIN.tar" "$@" )
  ( cd "$OUT" && sha256sum "$BIN.tar" > "$BIN.tar.sha256" )
  echo "raw_bytes=$raw_size"; echo "bin_bytes=$bin_size"
  echo "asset_bytes=$(wc -c < "$OUT/$BIN.tar")"; echo "asset=$OUT/$BIN.tar"
  cat "$OUT/$BIN.tar.sha256"
}

# 精简口径：smartctl+smartd+drivedb.h 全留（ATA/SATA/SCSI/NVMe 健康、
# 自检、JSON 输出不砍）；砍 libcap-ng/SELinux/systemd 集成（路由器
# 没有这些，smartd 前台/脚本拉起照常），不装 init 脚本与
# update-smart-drivedb（drivedb.h 随包发，要更新手动换到配置目录）。

echo "拉上游 smartmontools $VERSION 源码（未修改）…"
VER="$(printf '%s' "$VERSION" | sed 's/^v//')"
TAG="RELEASE_$(printf '%s' "$VER" | tr '.' '_')"
curl -fsSL -o "$WORK/smart.tar.gz" \
  "https://github.com/smartmontools/smartmontools/releases/download/$TAG/smartmontools-$VER.tar.gz"
mkdir -p "$WORK/src" && tar -xzf "$WORK/smart.tar.gz" -C "$WORK/src" --strip-components=1
cd "$WORK/src"
./configure --host="$HOST" --prefix="$PREFIX" \
  --sysconfdir=/data/ruinyan-router/config/extras/smartmontools \
  --with-drivedbdir=/data/ruinyan-router/config/extras/smartmontools \
  --with-libcap-ng=no --with-libsystemd=no --with-selinux=no \
  --with-initscriptdir=no --with-systemdsystemunitdir=no \
  --with-update-smart-drivedb=no >/dev/null
make -j"$JOBS" >/dev/null
mkdir -p "$WORK/pkg"
cp smartctl smartd drivedb.h "$WORK/pkg/"
pack_tar "$WORK/pkg" smartctl smartd drivedb.h
