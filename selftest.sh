#!/bin/sh
# RuiNyanRouter-Extras 自测：结构/口径/脚本语法（不真构建）
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
pass=0; fail=0
ok(){ pass=$((pass+1)); echo "ok - $1"; }
bad(){ fail=$((fail+1)); echo "FAIL - $1"; }
grep -q 'RuiNyanRouter-Extras' "$ROOT/README.md" && grep -q '按需拉取' "$ROOT/README.md" \
  && grep -q '不用可删' "$ROOT/README.md" && ok "README 组件仓口径" || bad "README 组件仓口径"
! grep -rq 'RuiNyanRouter-Components' "$ROOT" --exclude=selftest.sh \
  && ok "无 Components 旧名" || bad "无 Components 旧名"
grep -q 'Copyright © KudouShinnyan (RuiNyan / 锐喵)' "$ROOT/NOTICE" \
  && grep -q 'Brand notice' "$ROOT/NOTICE" && ok "署名与品牌声明" || bad "署名与品牌声明"
grep -q 'GPL-3.0' "$ROOT/components/clash-mihomo/README.md" \
  && grep -q 'MetaCubeX/mihomo' "$ROOT/components/clash-mihomo/README.md" \
  && ok "mihomo 上游与许可证" || bad "mihomo 上游与许可证"
[ "$(ls "$ROOT/components" | wc -l)" -ge 27 ] \
  && grep -qi 'qbittorrent-nox' "$ROOT/README.md" \
  && ok "27 组件目录与状态表" || bad "27 组件目录与状态表"
for f in "$ROOT"/components/*/build.sh; do sh -n "$f" || bad "build.sh 语法 $f"; done
ok "全部 build.sh 语法"
! grep -q 'features full' "$ROOT/components/shadowsocks-rust/build.sh" \
  && grep -q 'no-default-features' "$ROOT/components/shadowsocks-rust/build.sh" \
  && grep -q 'local-http-rustls' "$ROOT/components/shadowsocks-rust/build.sh" \
  && ok "shadowsocks 不带 local-tun/full，local-http 带 rustls 后端" || bad "shadowsocks local-tun 漏砍或 local-http 缺 TLS 后端"
sh -n "$ROOT/scripts/build-mihomo-slim.sh" \
  && grep -q 'no_tailscale' "$ROOT/scripts/build-mihomo-slim.sh" \
  && ! grep -q 'tags "with_gvisor' "$ROOT/scripts/build-mihomo-slim.sh" \
  && ok "精简构建脚本语法与标签" || bad "精简构建脚本语法与标签"
grep -q 'workflow_dispatch' "$ROOT/.github/workflows/build-extras.yml" \
  && grep -q 'extras-\*' "$ROOT/.github/workflows/build-extras.yml" \
  && grep -q 'schedule' "$ROOT/.github/workflows/build-extras.yml" \
  && ! grep -A3 '^on:' "$ROOT/.github/workflows/build-extras.yml" | grep -q 'branches' \
  && ok "Actions 手动/tag/上游检查触发，不每次 push 跑" || bad "Actions 触发口径"
WF="$ROOT/.github/workflows/build-extras.yml"
grep -q 'setup-zig' "$WF" && grep -q 'rust-toolchain' "$WF" \
  && grep -q 'setup-node' "$WF" \
  && ok "Actions 补 zig/Rust/Node 工具链" || bad "Actions 补 zig/Rust/Node 工具链"
grep -q 'if: always()' "$WF" \
  && ok "release always() 单点失败不拖垮发布" || bad "release always()"
grep -q 'pinned_version' "$WF" && grep -q 'version_source' "$ROOT/components.json" \
  && ok "锁定版兜底（非 GitHub/无 Release 组件）" || bad "锁定版兜底"
grep -q 'version#app/' "$WF" \
  && ok "hysteria app/ 前缀归一化" || bad "hysteria app/ 前缀归一化"
python3 - "$ROOT/components.json" <<'PY' && ok "components.json 字段齐全" || bad "components.json 字段齐全"
import json,sys
d=json.load(open(sys.argv[1]))
for c in d["components"]:
    if c["status"]!="available": continue
    assert c.get("pinned_version"), c["slug"]
    assert c.get("toolchain") in ("go","zig","rust","node"), c["slug"]
    assert c.get("arches") and "arm64" in c["arches"] and "amd64" in c["arches"], c["slug"]
PY
! grep -rq 'gzip -9' "$ROOT/components" "$ROOT/scripts" "$WF" \
  && ok "成品不打包 gz（直发二进制/多文件 tar）" || bad "成品不打包 gz"
! grep -rq 'gz_size' "$ROOT/components" "$ROOT/scripts" \
  && ok "无 gz_size 残留变量（set -u 下会挂）" || bad "gz_size 残留"
python3 - "$ROOT" <<'PYEOF' && ok "pack_tar 收尾引用 .tar 资产" || bad "pack_tar 收尾引用"
import pathlib,sys
for p in pathlib.Path(sys.argv[1]).glob('components/*/build.sh'):
    lines=p.read_text().splitlines()
    for i,l in enumerate(lines):
        if 'tar -cf "$OUT/$BIN.tar"' in l:
            tail='\n'.join(lines[i:i+6])
            assert '"$OUT/$BIN")' not in tail and 'cat "$OUT/$BIN.sha256"' not in tail, p
PYEOF
grep -q 'melf' "$ROOT/components/easytier/build.sh" && grep -q 'melf' "$ROOT/components/webdav/build.sh" \
  && grep -q 'melf' "$ROOT/components/shadowsocks-rust/build.sh" \
  && ok "Rust i386 链接 -Wl,-melf_i386 过滤" || bad "Rust i386 melf 过滤"
grep -q 'CARGO_FEATURE_PURE=1' "$ROOT/components/shadowsocks-rust/build.sh" \
  && ok "shadowsocks i386 blake3 关 AVX512" || bad "shadowsocks i386 blake3"
grep -q 'GCFLAGS=""' "$ROOT/components/xray/build.sh" \
  && ok "xray mips 去激进内联 gcflags" || bad "xray mips gcflags"
grep -q 'CGO_ENABLED=1' "$ROOT/components/syncthing/build.sh" \
  && grep -q '"slug": "syncthing"' "$ROOT/components.json" \
  && ok "syncthing mips 走 CGO sqlite" || bad "syncthing mips CGO"
grep -q 'atomic_shim' "$ROOT/components/transmission/build.sh" \
  && ok "transmission mips atomic shim" || bad "transmission mips shim"
! grep -rq 'BIN="[^"]*\$VERSION"' "$ROOT/components" "$ROOT/scripts" \
  && ! grep -rq 'slim-<[^>]*>-<版本>' "$ROOT/README.md" "$ROOT/components" \
  && ok "资产名无版本号（组件-slim-架构，版本号只在 Release 标题/Tag）" || bad "资产名带版本号"
grep -q '"slug": "mihoyo-helper"' "$ROOT/components.json" \
  && grep -q '自动兑换登记' "$ROOT/components/mihoyo-helper/mail.go" \
  && grep -q 'mihoyo-helper' "$ROOT/README.md" \
  && ok "mihoyo-helper 自研组件登记+邮件登记+README 行" || bad "mihoyo-helper 组件登记"
grep -q '"slug": "wos-redeem"' "$ROOT/components.json" \
  && grep -q '自动兑换登记' "$ROOT/components/wos-redeem/mail.go" \
  && grep -q 'wos-redeem' "$ROOT/README.md" \
  && ok "wos-redeem 自研组件登记+邮件登记+README 行" || bad "wos-redeem 组件登记"
grep -q '"slug": "subscribe-watch"' "$ROOT/components.json" \
  && grep -q '"slug": "stock-watch"' "$ROOT/components.json" \
  && grep -q '只提醒不下单' "$ROOT/components/stock-watch/main.go" \
  && grep -q 'subscribe-watch' "$ROOT/README.md" \
  && grep -q 'stock-watch' "$ROOT/README.md" \
  && ok "subscribe-watch/stock-watch 自研组件登记+README 行" || bad "subscribe-watch/stock-watch 组件登记"
for s in wos-redeem mihoyo-helper subscribe-watch stock-watch; do
  grep -q '"windows-arm"' "$ROOT/components.json" \
    && grep -q '"darwin-amd64"' "$ROOT/components.json" \
    && [ -f "$ROOT/components/$s/lock_windows.go" ] \
    && [ -f "$ROOT/components/$s/lock_unix.go" ] \
    && grep -q 'Windows / macOS 跑法' "$ROOT/components/$s/README.md" \
    && ok "$s Windows四架构+macOS双架构登记+锁拆分+README" || bad "$s Windows/macOS 版"
done
grep -q 'darwin-amd64' "$WF" && grep -q 'windows-arm' "$WF" \
  && ok "Actions release 解析 windows/darwin 资产名" || bad "Actions windows/darwin 解析"
grep -q '"slug": "smartmontools"' "$ROOT/components.json" \
  && grep -q '"slug": "hdparm"' "$ROOT/components.json" \
  && grep -q 'smartmontools' "$ROOT/README.md" && grep -q 'hdparm' "$ROOT/README.md" \
  && grep -q 'with-libcap-ng=no' "$ROOT/components/smartmontools/build.sh" \
  && grep -q 'downloads.sourceforge.net/hdparm' "$ROOT/components/hdparm/build.sh" \
  && ok "smartmontools/hdparm 组件登记+README 行" || bad "smartmontools/hdparm 组件登记"
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]

grep -q '"slug": "router-diag"' components.json && [ -f components/router-diag/main.go ] && ok "router-diag 组件登记" || bad "router-diag"
grep -q '"slug": "udp-relay"' components.json && [ -f components/udp-relay/main.go ] && [ -f components/udp-relay/build.sh ] && ok "udp-relay 组件登记" || bad "udp-relay"
grep -q '"slug": "opkg"' components.json && [ -f components/opkg/build.sh ] && ok "opkg 组件登记" || bad "opkg"
