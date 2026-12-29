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
grep -q 'Copyright © KudouShinnyan (RuiNyan / 锐喵)' "$ROOT/README.md" \
  && grep -q '品牌不随代码授权' "$ROOT/README.md" && ok "署名与品牌声明" || bad "署名与品牌声明"
grep -q 'GPL-3.0' "$ROOT/components/clash-mihomo/README.md" \
  && grep -q 'MetaCubeX/mihomo' "$ROOT/components/clash-mihomo/README.md" \
  && ok "mihomo 上游与许可证" || bad "mihomo 上游与许可证"
[ "$(ls "$ROOT/components" | wc -l)" -ge 27 ] \
  && grep -qi 'qbittorrent-nox' "$ROOT/README.md" \
  && ok "27 组件目录与状态表" || bad "27 组件目录与状态表"
for f in "$ROOT"/components/*/build.sh; do sh -n "$f" || bad "build.sh 语法 $f"; done
ok "全部 build.sh 语法"
sh -n "$ROOT/scripts/build-mihomo-slim.sh" \
  && grep -q 'no_tailscale' "$ROOT/scripts/build-mihomo-slim.sh" \
  && ! grep -q 'tags "with_gvisor' "$ROOT/scripts/build-mihomo-slim.sh" \
  && ok "精简构建脚本语法与标签" || bad "精简构建脚本语法与标签"
grep -q 'workflow_dispatch' "$ROOT/.github/workflows/build-extras.yml" \
  && grep -q 'extras-\*' "$ROOT/.github/workflows/build-extras.yml" \
  && grep -q 'schedule' "$ROOT/.github/workflows/build-extras.yml" \
  && ! grep -A3 '^on:' "$ROOT/.github/workflows/build-extras.yml" | grep -q 'branches' \
  && ok "Actions 手动/tag/上游检查触发，不每次 push 跑" || bad "Actions 触发口径"
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
