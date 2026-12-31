# smartmontools 精简版

硬盘/SSD 健康：`smartctl` 查 ATA/SATA/SCSI/NVMe 的 SMART 属性、
健康状态、自检与 JSON 输出，`smartd` 常驻监测。路由器挂 USB
硬盘/NVMe 时看盘还剩多少命。

## 上游与许可证

- 上游：[smartmontools/smartmontools](https://github.com/smartmontools/smartmontools)，
  GPL-2.0-or-later。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  `RELEASE_7_5` 的官方 tarball。二进制按 GPL-2.0-or-later 分发；
  本仓脚本本身是 Apache-2.0。

## 跟随方式

版本锁定 7.5（上游 tag 是 `RELEASE_X_Y` 格式，不走 GitHub
release 自动跟随）；Actions 手动触发构建发布。构建自未修改的
上游源码（只改构建参数，脚本入仓可复现）。

## 精简口径

保留：

- smartctl + smartd + drivedb.h 全套，ATA/SATA/SCSI/NVMe、
  自检、JSON、驱动数据库不砍。drivedb.h 随包发；要更新驱动库
  把新版 drivedb.h 放到
  `/data/ruinyan-router/config/extras/smartmontools/`（编译时
  drivedbdir 指这里，smartd.conf 也读这里）。

砍掉：

- libcap-ng / SELinux / systemd 集成与 init 脚本、
  update-smart-drivedb 脚本：路由器没有这些，smartd 前台或
  脚本拉起照常。

够用边界：查盘/监测全功能；没有 systemd 通知与自动更新驱动库。

## 实测体积（7.5，2026-12-31 本地构建）

| 架构 | tar 资产（UPX 后） |
|---|---|
| amd64 | 849,920 B（smartctl 331,104 + smartd 253,320 + drivedb.h 261,051） |
| arm64 | 829,440 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `smartmontools-slim-<arch>.tar` + `.sha256`。amd64/arm64
已实测；armv7/i386/mips 脚本支持、未逐个实测。

## 状态

真出包。冒烟：amd64 `smartctl --version` / `smartd --version`
正常；真机 arm64 见 RuiNyanRouter 部署记录。真盘 SMART 读取
取决于 USB 桥芯片是否透传，未逐个验。
