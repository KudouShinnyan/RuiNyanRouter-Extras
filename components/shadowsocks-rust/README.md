# shadowsocks-rust 精简版

Shadowsocks 客户端（sslocal）+ 服务端（ssserver）。

## 上游与许可证

- 上游：[shadowsocks/shadowsocks-rust](https://github.com/shadowsocks/shadowsocks-rust)，
  MIT。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 v1.25.0）。二进制按 MIT 分发；本仓
  脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（vX.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

被动维护（上游 Cargo.toml 徽章自述）。最新 v1.25.0
（2026-08-26 发布），仓库 2026-12-29 仍有推送。

## 精简口径

保留（`basic` + 常用本地模式）：

- AEAD 与 AEAD-2022、TCP/UDP 转发、本地
  socks/http（含 rustls HTTPS 后端，`local-http` 单独开
  上游编不过）/redir/tunnel/dns 模式、日志。

砍掉：

- `local-tun`（TUN 接口模式，透明代理走 redir 即可）、
  stream cipher（旧加密不安全）、socks4、DoH/DoT DNS、
  在线配置。此前误用 `--features full` 把这些全带上了，
  与精简口径不符，已改显式 features。
- ssmanager / ssservice / ssurl 三个辅助二进制
  （多用户管理与链接生成，路由器单实例用不上）。
- 体积手段：opt-level=z、LTO、panic=abort、UPX。

够用边界：单实例客户端/服务端全功能；多用户流量
管理请用上游完整版。

## 实测体积（v1.25.0，amd64，2026-12-30 本地构建）

| 二进制 | 未压缩 | UPX 后 |
|---|---|---|
| sslocal | 8,537,464 B | 2,771,292 B |
| ssserver | 6,977,136 B | 2,259,324 B |
| gz 资产合计 | | 5,031,224 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `shadowsocks-rust-slim-<arch>.tar` + `.sha256`（UPX 二进制 tar 打包、不 gzip）。mips 不支持（Rust mipsel-unknown-linux-musl 是 tier 3、无预编译 std，脚本明说报错）；amd64 已实测，arm64/armv7/i386 脚本支持、未逐个实测。


## 状态

真出包。冒烟：ssserver + sslocal 本地回环，
socks5 经 aes-256-gcm 转发 HTTP 成功。UDP 转发、
AEAD-2022、redir 模式、真机未验。
