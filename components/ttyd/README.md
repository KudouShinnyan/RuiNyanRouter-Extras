# ttyd 精简版

Web 终端：浏览器里开 shell，支持 https/wss、鉴权、
只读模式。

## 上游与许可证

- 上游：[tsl0922/ttyd](https://github.com/tsl0922/ttyd)，
  MIT。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 1.7.7）。二进制按 MIT 分发；本仓脚本
  本身是 Apache-2.0。静态链接依赖：libwebsockets
  （LGPL-2.1 带静态链接例外）、libuv（MIT）、
  json-c（MIT）、mbedTLS（Apache-2.0 或 GPL-2.0+）。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

release 偏旧：最新 1.7.7（2024-03-30 发布），仓库
2026-11-24 仍有推送。跟随查 release，有新版才编。

## 精简口径

保留（常用功能不砍）：

- Web 终端、https/wss（TLS）、基本鉴权、只读模式、
  IPv4/IPv6、文件传输（trzsz/zmodem 走终端通道）。

砍掉/替换：

- TLS 实现用 mbedTLS 换掉 OpenSSL：功能同为
  https/wss，实测 OpenSSL 版 gz 1,392,402 B，
  mbedTLS 版 gz 612,954 B，省约 780 KB。
- libwebsockets 只留服务端 + TLS 相关，其余协议
  插件不带。

够用边界：与上游功能一致；证书需自备（自签或正式）。

## 实测体积（1.7.7，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 1,185,800 B | 614,400 B | 612,954 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `ttyd-slim-<arch>-<版本>` + `.sha256`（UPX 二进制直发、不打包 gz）。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：本地起服务，Web 终端首页可打开。
wss/鉴权实连、真机未验。
