# Syncthing 精简

P2P 文件同步。按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[syncthing/syncthing](https://github.com/syncthing/syncthing)，
  MPL-2.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码，只用上游 `build.go` 的正式开关，对应源码就是上游
  同版本 tag，构建脚本 `build.sh` 入仓可复现。二进制按
  MPL-2.0 分发；本仓脚本本身是 Apache-2.0。

## 跟随方式与更新活跃度

- 跟随上游正式 release tag：构建时传版本号（如 `v2.2.0`），
  脚本拉该 tag 源码构建，不跟 rc 版。
- 活跃度高：v2.2.0 是 2026-12-08 发的，之后 rc 版一直在出。

## 精简口径

砍掉：

- 自升级（`-no-upgrade`）：路由器上版本由卡片/Releases 管，
  自升级会自己下载替换二进制，不适合只读闪存布局。
- QUIC 传输保留（常用传输，拿回只增约 0.49MB gz）；
  TCP 直连、全局/本地发现、中继（relay）全保留，局域网和
  一般公网同步不受影响，只是少一条 UDP 传输路径，对端
  只开 QUIC 的极端情况连不上。
- `EXTRA_LDFLAGS=-s` 补上 build.go 默认只有 `-w` 缺的那半，
  再 UPX 压缩。

保留（够用）：

- Web GUI 前端：它是 Syncthing 的核心管理界面，砍了
  （上游 `noassets` 标签）就只剩 API 没法正常用，所以保留，
  并明说 GUI 资源是体积大头之一。
- 同步协议、版本控制、忽略规则、REST API、设备/文件夹
  管理等全部核心功能。

够用边界：不能自升级（靠 Releases 更新）；QUIC/GUI/TCP/发现/中继全保留；
其余与上游同版本等价。

## 实测体积（amd64，2026-12-30 本机串行构建）

| 项 | 字节 |
|---|---|
| 原始二进制（已 `-s -w`，含 GUI） | 35,635,324 |
| UPX 后二进制 | 11,432,376 |
| 二进制成品 | 11,434,011（约 10.9 MiB） |

已实测成品解压后 `syncthing --version` 正常输出
`v2.2.0 … [modernc-sqlite, noupgrade]`，
标签与精简口径一致。

## 成品与构建

Releases 里 `syncthing-slim-<架构>` + `.sha256`，
架构 arm64 / armv7 / amd64 / i386 / mipsle（mips 入参归一为
mipsle 软浮点；上游官方也发 linux-386/mipsle 包）。mips 本机
实测过：纯 Go 的 modernc.org/sqlite 没有 mipsle 实现，mips
改走 CGO+mattn/go-sqlite3（同上游官方包），用 zig cc 静态
链接（构建机需 zig，Actions toolchain=zig）；其余架构仍
CGO_ENABLED=0。amd64/mips 本机实测，其余脚本支持。

```sh
sh build.sh v2.2.0 arm64   # 架构 arm64/armv7/amd64/i386/mipsle
```
