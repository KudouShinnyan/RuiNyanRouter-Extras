# Transmission 精简版

BitTorrent 客户端守护进程 + Web UI + RPC + 命令行遥控。

## 上游与许可证

- 上游：[transmission/transmission](https://github.com/transmission/transmission)，
  GPL-2.0/GPL-3.0/MIT 混合（带 OpenSSL 链接例外，
  以源码树内各文件声明为准）。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 4.1.5）。二进制按上游许可证分发；
  本仓脚本本身是 Apache-2.0。静态链接依赖：curl
  （MIT-like）、OpenSSL（Apache-2.0）、zlib。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

活跃。最新 4.1.5（2026-12-08 发布），仓库
2026-12-26 仍有推送。

## 精简口径

保留：

- transmission-daemon（DHT/PEX/加密/限速/队列/IPv6）、
  transmission-remote、Web UI 静态资源（删了 .map，
  181,087 B）、RPC 鉴权与白名单、HTTPS tracker
  （curl 只留 HTTP/HTTPS）。

砍掉：

- GTK/Qt 图形界面、NLS 多语言、测试。
- transmission-create/edit/show 三个小工具：实测每个
  静态二进制 UPX 后约 1.66–1.82 MB（create
  1,666,752 B、edit 1,659,372 B、show 1,821,512 B），
  三个加起来比 daemon 本体还大；做种/改种在路由器上
  是低频操作，需要的人用电脑端工具或上游完整版。
- curl 的 FTP/邮件/HTTP2/IDN/PSL 等非 tracker 协议。

够用边界：下载 + Web UI + RPC 全功能；不能在本机
制作/编辑种子。HTTPS tracker 校验用
`/etc/ssl/certs/ca-certificates.crt`，固件没 CA 包时
HTTPS tracker 可能校验失败（装 ca-bundle 解决）。

## 实测体积（4.1.5，amd64，2026-12-30 本地构建）

| 内容 | 未压缩 | UPX 后 |
|---|---|---|
| transmission-daemon | 6,183,880 B | 1,988,344 B |
| transmission-remote | 5,692,312 B | 1,832,120 B |
| Web UI 资源 | 181,087 B | — |
| gz 资产合计 | | 3,872,249 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `transmission-slim-<arch>-<版本>.tar` + `.sha256`（UPX 二进制 tar 打包、不 gzip）。amd64/mips 已实测（mips 上 zig/clang 缺 __atomic_* 运行时，脚本补全局锁 shim 并预置 CheckAtomic 检测结果）；arm64/armv7/i386 脚本支持。


## 状态

真出包。冒烟：daemon 起服务，transmission-remote
RPC session-info 正常，Web UI 首页可打开。真 BT
下载、真机未验。
