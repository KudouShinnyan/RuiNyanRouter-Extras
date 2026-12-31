# udp-relay（UDP-over-TCP 中继）

自研 C 二进制（v0.2.0 起，zig cc musl 静态，arm64 约 0.07MB，
UPX 后更小；旧 Go 版约 2.1MB）。给 UDP 出不去的环境代发 UDP：
客户端 TCP 连中继，发一行 `AUTH <token> <目标IP> <目标端口>`，之后双向
长度前缀帧（uint16 BE + 载荷，单帧上限 4096），中继转发为 UDP
数据报并回传。协议与旧 Go 版完全一致，客户端不用改。

场景：Discord/游戏语音（UDP 被禁时）、WireGuard UDP 受限（需客户端侧
配合本协议封装，不是透明代理）、DNS（固定目标如 8.8.8.8:53）。

多条中继规则（名称/监听/目标/协议，逐条启用/停用/编辑/删除，
预置 Discord 语音一条）在 RuiNyanRouter 网络页「UDP 中继」卡的
规则列表里管：一条规则一个本二进制实例（多实例互不干扰，
单实例约 0.07MB 常驻很轻）。软件包页装 `udp-relay`（闪存/RAM）。
已有语音部署 `/data/voice-udp-relay/` 自动认领不打断、现有配置
迁移成列表第一条；装好本包后卡里 `migrate --confirm` 才切换
二进制（失败自动回退旧二进制）。

非路由器跑法：下载对应架构资产，校验 .sha256 后跑。Linux 五架构
（arm64/armv7/amd64/i386/mips）、Windows 四架构
（windows-amd64/windows-arm64/windows-i386/windows-arm，.exe，
Winsock+线程，协议语义同 Linux）、macOS 双架构
（darwin-amd64/darwin-arm64）都有 C 版：

```sh
RELAY_TOKEN=换成你的token ./udp-relay-slim-amd64            # 默认监听 127.0.0.1:1056
# 可选固定目标/白名单：
RELAY_TARGET=8.8.8.8:53 RELAY_ALLOW=8.8. RELAY_TOKEN=换成你的token ./udp-relay-slim-amd64
# 多条规则就多开几个实例（不同监听端口，token 可同可不同）：
RELAY_TOKEN=换成你的token ./udp-relay-slim-amd64 127.0.0.1:1057
```

Windows 上把资产名换成 `udp-relay-slim-windows-amd64.exe` 等、
环境变量在 PowerShell 里 `$env:RELAY_TOKEN="..."` 先设好再跑；
macOS 换 `udp-relay-slim-darwin-arm64` 等（首次跑可能被
Gatekeeper 拦，右键打开或 xattr 去隔离属性）。

只绑回环/局域网/tailnet，token 必填，别裸暴露公网。
旧 Go 版源码已删、不保留双份；旧版 Release 保留可回退，仓内只留 C 版。
