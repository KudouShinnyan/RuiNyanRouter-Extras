# hdparm 精简版

ATA/SATA 硬盘参数：`-I` 看盘信息、`-tT` 测速、APM 电源管理、
待机超时、声学管理等设置。路由器挂机械硬盘时调休眠常用。

## 上游与许可证

- 上游：[hdparm](https://sourceforge.net/projects/hdparm/)，
  BSD-style / GPL-2.0 双选（见上游 LICENSE.TXT）。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  `hdparm-9.65.tar.gz`。本仓脚本本身是 Apache-2.0。

## 跟随方式

版本锁定 9.65（上游在 SourceForge，不走 GitHub release
自动跟随；9.65 是 2022 年的最新版）；Actions 手动触发构建
发布。构建自未修改的上游源码（只改构建参数，脚本入仓可复现）。

## 精简口径

保留：hdparm 本体全功能不砍。砍掉：man 页与 contrib 小工具
（不进包）。

## 实测体积（9.65，2026-12-31 本地构建，UPX 后）

| amd64 | arm64 |
|---|---|
| 67,764 B | 70,708 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `hdparm-slim-<arch>` + `.sha256`。amd64/arm64 已实测；
armv7/i386/mips 脚本支持、未逐个实测。

## 状态

真出包。冒烟：amd64 `hdparm -V` 正常；真机 arm64 见
RuiNyanRouter 部署记录。改盘参数（APM/待机等）请先看清盘，
写错参数可能让盘频繁启停。
