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
    assert c.get("language") in ("Go","C","C++","Rust"), c["slug"]
    _bin={"transmission":"transmission-daemon","frp":"frpc","shadowsocks-rust":"sslocal","smartmontools":"smartctl","wireguard-tools":"wg"}.get(c["slug"],c["slug"])
    assert c.get("name") and c["name"]!=c["slug"] and c["name"]!=_bin, c["slug"]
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
  && grep -q '只提醒不下单' "$ROOT/components/stock-watch/main.c" \
  && grep -q 'subscribe-watch' "$ROOT/README.md" \
  && grep -q 'stock-watch' "$ROOT/README.md" \
  && ok "subscribe-watch/stock-watch 自研组件登记+README 行" || bad "subscribe-watch/stock-watch 组件登记"
for s in wos-redeem mihoyo-helper subscribe-watch; do
  grep -q '"windows-arm"' "$ROOT/components.json" \
    && grep -q '"darwin-amd64"' "$ROOT/components.json" \
    && [ -f "$ROOT/components/$s/lock_windows.go" ] \
    && [ -f "$ROOT/components/$s/lock_unix.go" ] \
    && grep -q 'Windows / macOS 跑法' "$ROOT/components/$s/README.md" \
    && ok "$s Windows四架构+macOS双架构登记+锁拆分+README" || bad "$s Windows/macOS 版"
done
# stock-watch 已是 C 版（BearSSL），无 Go lock 文件，按 C 版要素查
grep -q '"windows-arm"' "$ROOT/components.json" \
  && grep -q '"darwin-amd64"' "$ROOT/components.json" \
  && [ -f "$ROOT/components/stock-watch/main.c" ] && [ ! -e "$ROOT/components/stock-watch/main.go" ] \
  && grep -q 'BearSSL' "$ROOT/components/stock-watch/build.sh" \
  && grep -q 'thumb-windows-gnu' "$ROOT/components/stock-watch/build.sh" \
  && grep -q 'Windows / macOS 跑法' "$ROOT/components/stock-watch/README.md" \
  && ok "stock-watch C版 Windows四架构+macOS双架构登记+BearSSL+README" || bad "stock-watch C版 Windows/macOS 版"
# UPX 环境变量是 upx 自己的选项变量：自研 C 组件必须用 UPX_BIN + env -u UPX
for s in udp-relay router-diag net-diag stock-watch; do
  grep -q 'UPX_BIN' "$ROOT/components/$s/build.sh" \
    && grep -q 'env -u UPX' "$ROOT/components/$s/build.sh" \
    && ! grep -q '^UPX=' "$ROOT/components/$s/build.sh" \
    && ok "$s build.sh UPX_BIN/env -u UPX" || bad "$s build.sh UPX 坑"
done
grep -q 'darwin-amd64' "$WF" && grep -q 'windows-arm' "$WF" \
  && ok "Actions release 解析 windows/darwin 资产名" || bad "Actions windows/darwin 解析"
grep -q '"slug": "smartmontools"' "$ROOT/components.json" \
  && grep -q '"slug": "hdparm"' "$ROOT/components.json" \
  && grep -q 'smartmontools' "$ROOT/README.md" && grep -q 'hdparm' "$ROOT/README.md" \
  && grep -q 'with-libcap-ng=no' "$ROOT/components/smartmontools/build.sh" \
  && grep -q 'downloads.sourceforge.net/hdparm' "$ROOT/components/hdparm/build.sh" \
  && ok "smartmontools/hdparm 组件登记+README 行" || bad "smartmontools/hdparm 组件登记"
grep -q '"slug": "net-diag"' "$ROOT/components.json" \
  && [ -f "$ROOT/components/net-diag/main.c" ] \
  && [ -f "$ROOT/components/net-diag/build.sh" ] \
  && grep -q 'XOR-MAPPED-ADDRESS' "$ROOT/components/net-diag/main.c" \
  && grep -q 'stun.l.google.com' "$ROOT/components/net-diag/main.c" \
  && grep -q '0x8863' "$ROOT/components/net-diag/main.c" \
  && grep -q 'CAP_NET_RAW' "$ROOT/components/net-diag/main.c" \
  && grep -q 'https://github.com/Yumeyo23/NetInfoCheckerX' "$ROOT/components/net-diag/README.md" \
  && grep -q 'net-diag' "$ROOT/README.md" \
  && ok "net-diag 自研组件登记+STUN/PPPoE+灵感来源+README 行" || bad "net-diag 组件登记"
python3 - "$ROOT/components.json" <<'PYEOF' && ok "udp-relay/router-diag C版 zig工具链+v0.2.0+全平台架构，net-diag只Linux五架构" || bad "udp-relay/router-diag/net-diag C版登记"
import json,sys
d={c["slug"]:c for c in json.load(open(sys.argv[1]))["components"]}
full=["arm64","armv7","amd64","i386","mips","windows-amd64","windows-arm64","windows-i386","windows-arm","darwin-amd64","darwin-arm64"]
for slug in ("udp-relay","router-diag"):
    c=d[slug]
    assert c["toolchain"]=="zig" and c["pinned_version"]=="v0.2.0", slug
    assert c["arches"]==full, slug
assert d["net-diag"]["arches"]==["arm64","armv7","amd64","i386","mips"], "net-diag"
PYEOF
for s in udp-relay router-diag; do
  [ -f "$ROOT/components/$s/main.c" ] && [ ! -e "$ROOT/components/$s/legacy-go" ] \
    && grep -q 'zig cc' "$ROOT/components/$s/build.sh" \
    && grep -q 'windows-gnu' "$ROOT/components/$s/build.sh" \
    && grep -q 'thumb-windows-gnu' "$ROOT/components/$s/build.sh" \
    && grep -q 'x86_64-macos' "$ROOT/components/$s/build.sh" \
    && grep -q 'aarch64-macos' "$ROOT/components/$s/build.sh" \
    && grep -q '旧版 Release 保留可回退，仓内只留 C 版' "$ROOT/components/$s/README.md" \
    && ! grep -q 'legacy-go' "$ROOT/components/$s/README.md" \
    && ok "$s C源码+旧Go已删+Windows/macOS构建目标+回退说法" || bad "$s C源码/legacy已删/全平台"
done
grep -q 'RELAY_TOKEN' "$ROOT/components/udp-relay/main.c" \
  && grep -q 'RELAY_TARGET' "$ROOT/components/udp-relay/main.c" \
  && grep -q 'RELAY_ALLOW' "$ROOT/components/udp-relay/main.c" \
  && grep -q 'MAX_FRAME 4096' "$ROOT/components/udp-relay/main.c" \
  && ok "udp-relay C版 token/固定目标/白名单/帧上限" || bad "udp-relay C版协议要素"
grep -q '/proc/net/dev' "$ROOT/components/router-diag/main.c" \
  && grep -q 'dns-reach' "$ROOT/components/router-diag/main.c" \
  && grep -q 'ip-conflict-suspect' "$ROOT/components/router-diag/main.c" \
  && grep -q 'router-diag-traffic.state' "$ROOT/components/router-diag/main.c" \
  && ok "router-diag C版 traffic/diagnose/state要素" || bad "router-diag C版要素"
grep -q 'components/udp-relay/README.md">udp-relay</a></td><td>v0.2.0' "$ROOT/README.md" \
  && grep -q 'components/router-diag/README.md">router-diag</a></td><td>v0.2.0' "$ROOT/README.md" \
  && ok "Extras README udp-relay/router-diag v0.2.0行" || bad "Extras README v0.2.0行"
grep -q '"slug": "router-diag"' "$ROOT/components.json" && [ -f "$ROOT/components/router-diag/main.c" ] && ok "router-diag 组件登记" || bad "router-diag"
grep -q '"slug": "udp-relay"' "$ROOT/components.json" && [ -f "$ROOT/components/udp-relay/main.c" ] && [ -f "$ROOT/components/udp-relay/build.sh" ] && ok "udp-relay 组件登记" || bad "udp-relay"
grep -q '"slug": "opkg"' "$ROOT/components.json" && [ -f "$ROOT/components/opkg/build.sh" ] && ok "opkg 组件登记" || bad "opkg"
# opkg 上游巡查自动出包：watch workflow + 版本计算用例 + commit 标记
WATCH="$ROOT/.github/workflows/watch-opkg.yml"
[ -f "$WATCH" ] && grep -q 'schedule' "$WATCH" && grep -q 'workflow_dispatch' "$WATCH" \
  && grep -q 'build-extras.yml' "$WATCH" && grep -q 'upstream-commit' "$WATCH" \
  && grep -q 'workflow_call' "$WF" && grep -q 'UPSTREAM_COMMIT' "$ROOT/components/opkg/build.sh" \
  && grep -q 'upstream-commit.txt' "$ROOT/components/opkg/build.sh" \
  && grep -q 'patch 不适配' "$ROOT/components/opkg/build.sh" \
  && ok "opkg 巡查 workflow+标记+不适配明说" || bad "opkg 巡查 workflow"
A=1111111111111111111111111111111111111111; B=2222222222222222222222222222222222222222
WV="$ROOT/components/opkg/watch-version.sh"
[ "$(sh "$WV" 2025.11.05.1 $A $A 2025.11.05 | cut -d' ' -f1)" = skip ] \
  && [ "$(sh "$WV" 2025.11.05.1 $A $B 2025.11.05)" = "build 2025.11.05.2" ] \
  && [ "$(sh "$WV" 2025.11.05.1 $A $B 2026.01.02)" = "build 2026.01.02.1" ] \
  && [ "$(sh "$WV" 2025.11.05.1 - $B 2025.11.05 | cut -d' ' -f1)" = skip ] \
  && [ "$(sh "$WV" 2025.11.05.1 - $B 2026.01.02)" = "build 2026.01.02.1" ] \
  && ok "opkg 巡查版本计算（无新跳过/同base递增/新日期重置/无标记首次）" || bad "opkg 巡查版本计算"
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
