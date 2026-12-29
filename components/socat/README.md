# socat 精简版

多功能转发：TCP/UDP/UNIX/OpenSSL/TUN/EXEC/PTY 等
地址类型互转。

## 上游与许可证

- 上游：[dest-unreach.org/socat](http://www.dest-unreach.org/socat/)，
  GPL-2.0（带 OpenSSL 链接例外）。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tarball（如 socat-1.8.1.3.tar.gz）。二进制按
  GPL-2.0 分发；本仓脚本本身是 Apache-2.0。静态链接
  OpenSSL（Apache-2.0）。

## 跟随方式

GitHub Actions 定时查上游下载目录列表（dest-unreach.org 无 GitHub release，Actions 抓目录页比对版本号），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

维护中。当前 1.8.1.3（tarball 时间 2026-06-26）。

## 精简口径

保留（地址类型全集不砍）：

- TCP/UDP/UNIX/SCTP、OPENSSL 监听与连接（证书校验）、
  EXEC/SYSTEM、PTY、TUN、IPv4/IPv6、fork、日志、
  help/stats（关掉会让上游构建失败，且体积占比小，
  索性保留）。

砍掉：

- readline（交互行编辑）、libwrap（TCP wrappers）、
  filan（附带小工具）。

够用边界：转发功能与上游一致；无 readline 的交互
体验略差，不影响脚本化使用。

## 实测体积（1.8.1.3，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 3,617,976 B | 1,148,032 B | 1,148,119 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `socat-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：TCP-LISTEN + EXEC:cat echo 回环成功；
`-V` 显示 WITH_OPENSSL 1。OPENSSL 实连、UDP 转发、
真机未验。
