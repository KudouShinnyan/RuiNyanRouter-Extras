# iperf3 精简版

网络带宽测速（TCP/UDP、IPv4/IPv6）。

## 上游与许可证

- 上游：[esnet/iperf](https://github.com/esnet/iperf)，
  BSD-3-Clause。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 3.22.2）。二进制按 BSD-3-Clause 分发；
  本仓脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

活跃。最新 3.22.2（2026-12-18 发布），仓库
2026-12-23 仍有推送。

## 精简口径

保留：

- TCP/UDP 测速、IPv6、JSON 输出、CPU 亲和、TCP
  拥塞控制选择、sendfile、pacing、bind-device、DF、
  多线程、GSO/GRO（`--version` 实测均在）。

砍掉：

- OpenSSL 认证（`--username`/RSA 公钥鉴权）：带上
  OpenSSL 会让这个 98 KB 的小工具涨一个数量级；
  路由器上测速一般在内网/临时开，鉴权是低频需求。
  需要鉴权的人请用上游完整版。

够用边界：无鉴权测速全功能。

## 实测体积（3.22.2，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 218,296 B | 98,160 B | 98,074 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `iperf3-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：本地 server + client TCP 测速，
JSON 输出含 bits_per_second。UDP 测速、真机未验。
