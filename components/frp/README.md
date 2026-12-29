# frp 精简（frpc + frps）

内网穿透，客户端 frpc + 服务端 frps 打一个包。默认关、不用可删。

## 上游与许可证

- 上游：[fatedier/frp](https://github.com/fatedier/frp)，Apache-2.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码，只加构建标签，对应源码就是上游同版本 tag，
  构建脚本 `build.sh` 入仓可复现。本仓脚本本身也是 Apache-2.0。

## 跟随方式与更新活跃度

- 跟随上游 release tag：构建时传版本号（如 `v0.73.0`），
  脚本拉该 tag 源码构建，不跟 dev 分支。
- 活跃度高：v0.73.0 是 2026-12-29 发的，近几个月基本每月一版。

## 精简口径

砍掉：

- Web 管理面板前端：带上游的 `noweb` 标签构建，frpc/frps
  内嵌的 dashboard 页面不打包（上游 Makefile 在
  `web/*/dist` 不存在时也是自动加 `noweb`，这是上游支持的
  构建方式）。配置全走 toml 文件，面板不是必需。
- `-trimpath -ldflags '-s -w'` 去符号表，UPX 压缩。

保留（够用）：

- 全部代理类型（tcp/udp/http/https/tcpmux/stcp/xtcp/sudp）、
  visitor、加密与压缩、TLS、带宽限制、健康检查、插件等核心功能。
- frpc 与 frps 两个二进制都给，路由器上按角色取用。

够用边界：没有 Web 面板，`webServer` 配了也打不开页面；
需要面板看连接状态的人请用上游完整版。其余与上游同版本等价。

## 实测体积（amd64，2026-12-30 本机串行构建）

| 项 | 字节 |
|---|---|
| frpc 原始（已 `-s -w`） | 17,834,144 |
| frpc UPX 后 | 5,168,608 |
| frps 原始（已 `-s -w`） | 21,700,768 |
| frps UPX 后 | 6,135,296 |
| 成品 `.gz`（tar 打 frpc+frps） | 11,305,435（约 10.8 MiB） |

已实测成品解开后 `frpc --version`、`frps --version` 均正常
输出 `0.73.0`。只用一端时闪存占用按单个二进制算。

## 成品与构建

Releases 里 `frp-slim-<架构>-<版本>.gz` + `.sha256`，
架构 arm64 / armv7 / amd64 / i386 / mipsle（mips 入参归一为
mipsle 软浮点）。其中只有 amd64 在本机实测过，其余架构
脚本支持但未逐一真机构建验证。`.gz` 里是 tar 包，
`gzip -dc frp-slim-*.gz | tar -xf -` 解出 frpc、frps。

```sh
sh build.sh v0.73.0 arm64   # 架构 arm64/armv7/amd64/i386/mipsle
```
