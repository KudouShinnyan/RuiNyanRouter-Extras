# EasyTier 精简版

P2P 组网：打洞直连、共享节点中继、子网代理、Magic DNS。

## 上游与许可证

- 上游：[EasyTier/EasyTier](https://github.com/EasyTier/EasyTier)，
  LGPL-3.0。
- 本组件是精简构建，不是官方发行版。对应源码就是上游同版本
  tag（如 v2.7.2）。二进制按 LGPL-3.0 分发；本仓脚本
  本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（vX.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

非常活跃。最新 v2.7.2（2026-12-23 发布），仓库
2026-12-29 仍有推送。

## 精简口径

保留（上游默认 feature 全集，不砍常用功能）：

- TUN、smoltcp 用户态栈、socks5、WireGuard 协议、
  websocket/kcp/quic/faketcp 传输、打洞、Magic DNS、
  zstd/lzo 压缩、UPnP、ICMP 代理、管理 RPC、DHCP、
  VPN portal 等扩展服务、linux-netlink。

砍掉：

- `easytier-web` / web-embed / GUI 二进制：路由器上用
  core + cli 管理，Web 控制台另有部署方式。只打
  `easytier-core` + `easytier-cli` 两个二进制。
- 体积手段：上游 mini profile（opt-level=z、LTO、
  panic=abort）+ UPX。

够用边界：需要 TUN 设备与 root；Magic DNS 依赖
dbus/systemd-resolved 的环境在小固件上可能用不了，
其余组网功能不受影响。

## 实测体积（v2.7.2，amd64，2026-12-30 本地构建）

| 二进制 | 未压缩 | UPX 后 |
|---|---|---|
| easytier-core | 15,225,600 B | 4,917,604 B |
| easytier-cli | 5,198,048 B | 1,713,300 B |
| gz 资产合计 | | 6,631,732 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `easytier-slim-<arch>-<版本>.tar` + `.sha256`（UPX 二进制 tar 打包、不 gzip）。mips 不支持（Rust mipsel-unknown-linux-musl 是 tier 3、无预编译 std，脚本明说报错）；amd64/i386 已实测（i386 链接 `-Wl,-melf_i386` 过滤同 webdav，bindgen target 需写 i686-linux-musl，libclang 不认 x86），arm64/armv7 脚本支持。构建机需要 protoc（protobuf-compiler）。


## 状态

真出包。冒烟：`easytier-core --no-tun` 起服务，
`easytier-cli peer` 能查到节点信息。真 TUN 组网、
跨网打洞、真机未验。
