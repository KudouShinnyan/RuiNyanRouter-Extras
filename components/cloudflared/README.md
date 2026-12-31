# cloudflared 精简

Cloudflare Tunnel 客户端（把内网服务经 Cloudflare 暴露出去，
也含 Access / WARP 路由相关子命令）。按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[cloudflare/cloudflared](https://github.com/cloudflare/cloudflared)，
  Apache-2.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码，对应源码就是上游同版本 tag，构建脚本 `build.sh`
  入仓可复现。本仓脚本本身也是 Apache-2.0。

## 跟随方式与更新活跃度

- 跟随上游 release tag：构建时传版本号（如 `2026.12.2`，
  注意上游版本号不带 `v` 前缀），脚本拉该 tag 源码构建。
- 活跃度高：2026.12.2 是 2026-12-17 发的，上游基本每月
  发 2–4 版，跟随要勤一点，旧版隧道协议可能被边缘侧淘汰。

## 精简口径

砍掉：

- 上游没有可砍功能的构建标签，功能一样没砍。精简只靠
  `CGO_ENABLED=0` 静态构建、`GOFIPS140=off`（不带 FIPS
  模块，与上游 Makefile 的非 FIPS 构建一致）、
  `-trimpath -ldflags '-s -w'` 去符号表、UPX 压缩。

保留（够用）：

- Tunnel 全部能力：QUIC / HTTP2 两条边缘连接协议、ingress
  规则、Access 鉴权回源、WARP 私网路由、quick tunnel 等。

够用边界：与上游同版本功能等价（非 FIPS 构建）；需要
FIPS 合规构建或官方 deb/rpm 包的人请用上游发行版。
另外上游官方只发到 linux-386、没有 mipsle 包，本仓脚本
虽然给了 mipsle 入口，但能不能编过未验证（quic-go 对
mipsle 支持存疑），编不出就明说、不冒充。

## 实测体积（amd64，2026-12-30 本机串行构建）

| 项 | 字节 |
|---|---|
| 原始二进制（已 `-s -w`） | 27,922,592 |
| UPX 后二进制 | 7,584,476 |
| 二进制成品 | 7,585,478（约 7.2 MiB） |

已实测成品解压后 `cloudflared --version` 正常输出
`2026.12.2-slim`。

## 成品与构建

Releases 里 `cloudflared-slim-<架构>` + `.sha256`，
架构 arm64 / armv7 / amd64 / i386 / mipsle（mips 入参归一为
mipsle 软浮点）。其中只有 amd64 在本机实测过，其余架构
脚本支持但未逐一真机构建验证，mipsle 尤其存疑（见上）。

```sh
sh build.sh 2026.12.2 arm64   # 架构 arm64/armv7/amd64/i386/mipsle
```
