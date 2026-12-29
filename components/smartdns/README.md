# SmartDNS 精简版

本地 DNS 服务器：多上游测速选优、域名分流、广告拦截规则、
DoH/DoT/DoQ 上游与服务端。

## 上游与许可证

- 上游：[pymumu/smartdns](https://github.com/pymumu/smartdns)，
  GPL-3.0-or-later。
- 本组件是精简构建，不是官方发行版。对应源码就是上游同版本
  tag（如 Release48.5）。二进制按 GPL-3.0 分发；本仓脚本
  本身是 Apache-2.0。静态链接的 OpenSSL 为 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub release（ReleaseXX.Y），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

活跃。最新 Release48.5（2026-11-20 发布），仓库
2026-12-28 仍有推送。

## 精简口径

保留（常用功能不砍）：

- UDP/TCP/DoT/DoH/DoQ 监听与上游、IPv4/IPv6、EDNS、
  测速选优、域名集/规则分流、缓存、日志、证书校验
  （OpenSSL 静态链接，含 legacy provider 与 RC4 兼容）。

砍掉：

- `smartdns-ui` Web 管理插件（`WITH_UI=0`）：它是 Rust
  cdylib 插件（tokio/hyper/rusqlite 一整套），靠 dlopen
  加载，与全静态 musl 二进制不兼容；小路由器上管理走
  LuCI/配置文件，插件体积未实测（定性：整套 Rust Web
  栈，远大于主体）。需要 Web UI 的人请用上游完整版。
- `-rdynamic`（插件符号导出，静态链接不需要）。

够用边界：纯 DNS 服务全功能；没有自带 Web 管理页。

## 实测体积（Release48.5，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 3,764,768 B | 1,237,940 B | 1,238,011 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `smartdns-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。


## 状态

真出包。冒烟：本地配置起服务，`address /test.local/1.2.3.4`
规则 TCP 查询正确应答 1.2.3.4（测试沙箱禁 UDP send，
UDP 路径未验；DoH/DoT 上游、真机未验）。
