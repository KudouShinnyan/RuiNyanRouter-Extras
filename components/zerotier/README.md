# ZeroTier 精简版

虚拟局域网组网（zerotier-one 守护进程 + cli + idtool，
三者同一二进制按 argv0 区分）。

## 上游与许可证

- 上游：[zerotier/ZeroTierOne](https://github.com/zerotier/ZeroTierOne)。
- 许可证要分清：agent 本体代码是 MPL-2.0，`ext/` 下第三方
  保留各自许可证；`nonfree/` 里的网络控制器是
  source-available、非商业授权，**本精简版不包含控制器**
  （`ZT_EMBEDDED=1` 构建不带 nonfree 代码），所以成品按
  MPL-2.0 分发。本仓脚本本身是 Apache-2.0。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 1.16.2）。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

维护中。最新 1.16.2（2026-05-28 发布），仓库
2026-12-17 仍有推送；release 节奏偏慢。

## 精简口径

保留：

- 加入/离开网络、虚拟网卡、P2P 打洞与中继、本地 API、
  cli 管理、idtool 身份生成，IPv4/IPv6 全保留。

砍掉：

- 网络控制器（nonfree，许可证原因，见上）：自建控制器
  请用上游完整版并遵守其授权；连官方/已有控制器不受影响。
- SSO/OIDC 登录（`ZT_SSO_SUPPORTED=0`）：路由器上基本
  用不上，且能去掉 rustybits + OpenSSL 一整条依赖。

够用边界：需要 TUN 设备与 root；不能在本机开控制器。

## 实测体积（1.16.2，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 1,901,352 B | 607,616 B | 607,577 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `zerotier-slim-<arch>-<版本>` + `.sha256`（UPX 二进制直发、不打包 gz）。i386 不支持（上游 make-linux.mk 架构探测认不出 zig 的 x86 目标名，脚本明说报错）；amd64 已实测，arm64/armv7/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：`-v` 报 1.16.2，`zerotier-idtool generate`
能生成身份文件。真加入网络（需 TUN/root）、真机未验。
