# WebDAV 精简版（dufs）

单二进制文件服务：WebDAV + Web 文件浏览/上传/搜索/
打包下载，带 TLS 与账号权限。

## 上游与许可证

- 上游：[sigoden/dufs](https://github.com/sigoden/dufs)，
  MIT OR Apache-2.0。
- 选型：对比过 hacdias/webdav（MIT，v6.0.2，
  纯 WebDAV 无浏览界面，本地实测 amd64 未压缩
  12,615,840 B、UPX 后 3,864,380 B），dufs 更小
  且带 Web 界面，选 dufs。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 v0.49.0）。二进制按 MIT/Apache-2.0
  分发；本仓脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（vX.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

活跃。最新 v0.49.0（2026-12-25 发布），仓库
2026-12-29 仍有推送。

## 精简口径

保留（上游默认 feature，不砍常用功能）：

- WebDAV 全方法（PROPFIND/PUT/DELETE/MOVE 等）、
  Web 浏览/上传/搜索/打包下载、TLS（rustls）、
  账号与路径权限、只读模式、IPv4/IPv6。

砍掉：无功能裁剪，纯体积手段（opt-level=z、LTO、
panic=abort、UPX）。

## 为什么不做 Samba / Docker

- Samba：整套 SMB 协议栈 + 依赖，静态体积几十 MB
  量级，且要常驻多进程；小闪存塞不下也不划算。
  局域网文件共享用 WebDAV/Web 界面替代；非要 SMB
  的请用固件自带 Samba。
- Docker：需要内核 cgroup/overlay 等固件支持与
  守护进程 + 镜像存储，小闪存路由器从根上不适合，
  不硬塞。

够用边界：HTTP/WebDAV 文件共享全功能；不是 SMB，
不支持 Windows 网络邻居式挂载（可映射 WebDAV
网络驱动器）。

## 实测体积（v0.49.0，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 4,566,232 B | 1,720,272 B | 1,720,414 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `webdav-slim-<arch>-<版本>` + `.sha256`（UPX 二进制直发、不打包 gz）。mips 不支持（Rust mipsel-unknown-linux-musl 是 tier 3、无预编译 std，脚本明说报错）；amd64/i386 已实测（i386 链接时 rustc 传 `-Wl,-melf_i386` 给 zig 不认，脚本 wrap 已过滤），arm64/armv7 脚本支持。


## 状态

真出包。冒烟：本地起服务，WebDAV PUT 上传后 GET
内容一致，PROPFIND 能列出文件。TLS 实连、账号
权限、真机未验。
