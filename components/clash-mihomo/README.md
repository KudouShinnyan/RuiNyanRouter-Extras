# Clash 精简内核（mihomo）

RuiNyanRouter Clash 卡片按需拉取的精简内核。按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)，GPL-3.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。
- 构建自未修改的上游源码，只减构建标签；对应源码就是上游
  同版本 tag（如 v1.19.36），构建脚本 [`scripts/build-mihomo-slim.sh`](../../scripts/build-mihomo-slim.sh)
  入仓可复现。
- 二进制按 GPL-3.0 分发；本仓脚本本身是 Apache-2.0。

## 精简口径

保留（够用）：

- 常用协议：ss / vmess / vless / trojan / hysteria2 / tuic 等
- 规则、策略组、external-controller API（卡片切模式/节点/测延迟靠它）
- 订阅配置、手动单节点合并（卡片侧）

砍掉（非必需、占体积）：

- `with_gvisor` 不带：gVisor TUN 栈（卡片配置里 TUN 本来就关）
- `no_tailscale,no_zerotier,no_easytier,no_naive,no_fake_tcp`：这几个出站/组网
  集成在小路由器上用不上
- `with_low_memory`：低内存模式
- `-trimpath -ldflags '-s -w'` 去符号表，有 UPX 再压一层
- geo 大数据不打包（卡片配置 geodata-mode 关，规则走域名/IP 段）

需要 TUN / Naive / Tailscale 出站的人请用上游完整版，
卡片里 `set bin <路径>` 指过去即可，不冲突。

## 成品

Releases 里 `clash-mihomo-slim-<架构>` + `.sha256`，
架构 arm64 / armv7 / amd64。拉取镜像站优先、直连兜底，
sha256 校验通过才装到 `/data/clash-bin/mihomo`。

## 实测体积（v1.19.36，2026-12-30 本地构建）

| 架构 | 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|---|
| amd64 | 40,628,384 B | 10,796,616 B | 10,798,108 B |
| arm64 | 36,765,856 B | 8,728,164 B | 8,729,109 B |
| armv7 | 37,355,680 B | 8,567,628 B | 8,568,287 B |

对比上游官方 linux-arm64 gz 约 22.9MB、amd64 约 25.1MB。
