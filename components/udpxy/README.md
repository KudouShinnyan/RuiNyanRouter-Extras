# udpxy 精简版

UDP 组播转 HTTP 单播（IPTV 组播源转给播放器），
含 udpxrec 录制（同一二进制的符号链接）。

## 上游与许可证

- 上游：[pcherenkov/udpxy](https://github.com/pcherenkov/udpxy)，
  GPL-3.0-or-later。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 1.0-25.2）。二进制按 GPL-3.0 分发；
  本仓脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub tag（无 release，查 tag），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

维护中。最新 tag 1.0-25.2，仓库 2026-12-27 仍有推送。

## 精简口径

保留：

- 组播转单播、RTP/UDP、status 状态页、udpxrec
  录制（符号链接，零体积成本，拿回）、IPv4/IPv6。

砍掉：无功能裁剪，纯静态 + UPX 体积手段。

够用边界：与上游一致；组播源与网口配置靠固件网络。

## 实测体积（1.0-25.2，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 114,608 B | 57,836 B | 57,894 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `udpxy-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：起服务后 /status/ 页可打开，
usage 显示 udpxy 1.0-25.2 (prod) lean。真组播源
转发、真机未验。
