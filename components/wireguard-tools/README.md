# WireGuard 工具精简版（wg + wireguard-go）

WireGuard 配置工具 `wg`、用户态实现 `wireguard-go`、
`wg-quick` 脚本。

## 上游与许可证

- 上游：[wireguard-tools](https://git.zx2c4.com/wireguard-tools)
  （GitHub 镜像 WireGuard/wireguard-tools），GPL-2.0；
  [wireguard-go](https://git.zx2c4.com/wireguard-go)，MIT。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 v1.0.20260223 / 0.0.20250522）。
  wg 按 GPL-2.0 分发，wireguard-go 按 MIT 分发；
  本仓脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 git tag（wireguard-tools 与 wireguard-go 分别查），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

维护中。wireguard-tools 最新 v1.0.20260223，
仓库 2026-11-10 有推送；wireguard-go 最新
0.0.20250522。

## 精简口径与够用边界

先说清：**WireGuard 内核模块依赖固件**，本组件不含、
也造不出内核模块。两种够用路径：

- 固件带 WireGuard 内核模块：只用 `wg` 配置接口，
  性能最好，wireguard-go 可以不用。
- 固件没有模块：用 `wireguard-go` 用户态实现，
  需要 `/dev/net/tun` 与 root，性能低于内核版。

保留：

- wg 全子命令（genkey/pubkey/genpsk/set/show 等）、
  wireguard-go 全协议、wg-quick 脚本（原样打包，
  不 UPX）。

砍掉：无功能裁剪，纯静态 + UPX 体积手段。

注意：`wg-quick` 需要 bash + ip（iproute2）+
resolvconf，小固件可能缺件跑不起来；缺件时用
`wg setconf` 手工配，或卡片侧生成配置命令。

## 实测体积（v1.0.20260223 + wireguard-go 0.0.20250522，amd64，2026-12-30 本地构建）

| 内容 | 未压缩 | UPX 后 |
|---|---|---|
| wg | 137,152 B | 65,640 B |
| wireguard-go | 3,317,920 B | 1,134,700 B |
| wg-quick 脚本 | 13,784 B | — |
| gz 资产合计 | | 1,205,869 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `wireguard-tools-slim-<arch>-<版本>` + `.sha256`（UPX 二进制直发、不打包 gz）。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：`wg genkey | wg pubkey` 正常生成
密钥对。wireguard-go 真建隧道、wg-quick 实跑、
真机未验。
