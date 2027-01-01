#!/bin/sh
# opkg 上游巡查版本计算（watch-opkg workflow 与本地自测共用）
# 用法: watch-version.sh <现行版本> <已构建上游commit|-> <上游HEAD commit> <上游HEAD日期 YYYY.MM.DD>
# 输出: "skip <原因>" 或 "build <新版本号>"
# 规则:
#   有标记且 commit 相同          -> skip（无新提交）
#   有标记且 commit 不同、日期更新 -> 新日期.1
#   有标记且 commit 不同、日期不新 -> 同 base 修订号+1（日期倒退也保版本递增）
#   无标记（旧 Release 没写标记）  -> 日期新于 base 才 build 新日期.1 并建立标记；
#                                    日期不新于 base 视为现行版已覆盖，skip，
#                                    不无故递增修订号，也不冒充已构建 commit。
#                                    局限: 无标记期间同 base 日期内的新提交要等
#                                    日期推进后才会被发现。
set -eu
CUR="${1:?用法: watch-version.sh <现行版本> <标记commit|-> <上游commit> <上游日期>}"
MARKED="${2:?用法: watch-version.sh <现行版本> <标记commit|-> <上游commit> <上游日期>}"
UPSTREAM="${3:?用法: watch-version.sh <现行版本> <标记commit|-> <上游commit> <上游日期>}"
UP_DATE="${4:?用法: watch-version.sh <现行版本> <标记commit|-> <上游commit> <上游日期>}"

case "$CUR" in
  [0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]) BASE="$CUR"; REV=0 ;;
  [0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9].[0-9]*)
    BASE="$(printf '%s' "$CUR" | cut -d. -f1-3)"
    REV="$(printf '%s' "$CUR" | cut -d. -f4)"
    case "$REV" in *[!0-9]*|'') echo "现行版本修订号不认: $CUR" >&2; exit 2 ;; esac
    ;;
  *) echo "现行版本不认: $CUR" >&2; exit 2 ;;
esac
case "$UP_DATE" in
  [0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9]) ;;
  *) echo "上游日期不认: $UP_DATE" >&2; exit 2 ;;
esac
case "$UPSTREAM" in
  *[!0-9a-f]*|'') echo "上游 commit 不认" >&2; exit 2 ;;
esac
[ "${#UPSTREAM}" = 40 ] || { echo "上游 commit 长度不认" >&2; exit 2; }
if [ "$MARKED" != "-" ]; then
  case "$MARKED" in
    *[!0-9a-f]*|'') echo "标记 commit 不认" >&2; exit 2 ;;
  esac
  [ "${#MARKED}" = 40 ] || { echo "标记 commit 长度不认" >&2; exit 2; }
fi

if [ "$MARKED" != "-" ] && [ "$MARKED" = "$UPSTREAM" ]; then
  echo "skip 上游无新提交（$UPSTREAM）"
  exit 0
fi
if [ "$MARKED" = "-" ] && [ ! "$UP_DATE" \> "$BASE" ]; then
  echo "skip 无标记首次巡查：上游日期 $UP_DATE 不新于现行 base $BASE，视为现行版已覆盖"
  exit 0
fi
if [ "$UP_DATE" \> "$BASE" ]; then
  echo "build $UP_DATE.1"
else
  echo "build $BASE.$((REV + 1))"
fi
