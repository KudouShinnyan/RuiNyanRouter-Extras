# udp-relay（UDP-over-TCP 中继）

自研 Go 二进制，纯标准库、静态、UPX 精简。给 UDP 出不去的环境代发 UDP：
客户端 TCP 连中继，发一行 `AUTH <token> <目标IP> <目标端口>`，之后双向
长度前缀帧（uint16 BE + 载荷），中继转发为 UDP 数据报并回传。

场景：Discord/游戏语音（UDP 被禁时）、WireGuard UDP 受限（需客户端侧
配合本协议封装，不是透明代理）、DNS（固定目标如 8.8.8.8:53）。

路由器：软件包页装 `udp-relay`（闪存/RAM），网络页「UDP 中继」卡管
监听/固定目标/白名单/token/启停/自启。已有语音部署
`/data/voice-udp-relay/` 自动认领不打断；装好本包后卡里
`migrate --confirm` 才切换（失败自动回退旧二进制）。

非路由器跑法：下载对应架构资产（Linux 五架构、Windows 四架构 .exe、
macOS darwin-amd64/arm64），校验 .sha256 后：

```sh
RELAY_TOKEN=<你的token> ./udp-relay-slim-amd64 127.0.0.1:1056
# 可选固定目标/白名单：
RELAY_TARGET=8.8.8.8:53 RELAY_ALLOW=8.8.8. RELAY_TOKEN=... ./udp-relay-slim-amd64
```

只绑回环/局域网/tailnet，token 必填，别裸暴露公网。
