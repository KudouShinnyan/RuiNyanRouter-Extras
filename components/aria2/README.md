# aria2 精简版

下载工具：HTTP/HTTPS/FTP/SFTP、BitTorrent、Metalink、
JSON-RPC/XML-RPC 远程控制（AriaNg 等面板靠它）。

## 上游与许可证

- 上游：[aria2/aria2](https://github.com/aria2/aria2)，
  GPL-2.0-or-later。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 release-1.37.0）。二进制按 GPL-2.0+
  分发；本仓脚本本身是 Apache-2.0。静态链接依赖：
  OpenSSL（Apache-2.0）、zlib、expat（MIT）、
  sqlite3（public domain）、libssh2（BSD）。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（release-X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

低。最新 release-1.37.0 是 2023-11-15 发布的，仓库
2026-06-25 有推送但长期没新 release；跟随查 release，
有新版才编。

## 精简口径

保留（常用功能全拿回）：

- HTTP/HTTPS（OpenSSL，含 legacy provider + RC4，
  BitTorrent 加密要用）、FTP、SFTP（libssh2）、
  BitTorrent/磁力、Metalink（expat 解析）、
  XML-RPC/JSON-RPC + WebSocket、sqlite3 cookie
  持久化、gzip、IPv6、断点续传、限速、日志。

砍掉：

- c-ares 异步 DNS（走系统解析够用）、libxml2（与
  expat 重复）、GnuTLS/Nettle/GMP/GCrypt 等重复加密
  库、NLS 多语言。

拿回体积差（实测）：砍掉 Metalink/SFTP/sqlite 的版本
gz 1,653,984 B；拿回三项后 gz 2,150,043 B，
多 496,059 B（约 +30%）。这三项都是真会用到的功能，
按「常用功能不砍」拿回。

够用边界：除异步 DNS 外与上游功能一致。

## 实测体积（1.37.0，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 6,782,968 B | 2,149,848 B | 2,150,043 B |

`--version` 显示 Enabled Features: BitTorrent,
Firefox3 Cookie, GZip, HTTPS, Message Digest,
Metalink, XML-RPC, SFTP。

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `aria2-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：本地 HTTP 下载文件成功；开启 RPC 后
JSON-RPC `aria2.getVersion` 正常应答。BT 真下载、
SFTP/Metalink 实下载、真机未验。
