#!/bin/sh
# 接口统一：build.sh <版本> <arm64|armv7|amd64> [输出目录]
exec sh "$(dirname "$0")/../../scripts/build-mihomo-slim.sh" "$@"
