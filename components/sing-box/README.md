# sing-box 精简

状态：**已实装**。构建脚本 `build.sh` 入仓可复现，amd64 已真机构建
实测（见下）；arm64/armv7 脚本支持、尚未实测。成品只进 Releases
不入仓，默认关、不用可删。

## 上游与许可证

- 上游：[SagerNet/sing-box](https://github.com/SagerNet/sing-box)，
  GPL-3.0-or-later，另有附加条款：衍生作品未经事先同意不得使用其
  名称或暗示关联。本组件是精简构建、不是官方发行版，不冒充官方，
  名称仅作出处说明。
- 构建自未修改的上游源码，只减构建标签；对应源码就是上游同版本
  tag。当前跟随版本 v1.14.12（2026-12-28 发布）。
- 二进制按 GPL-3.0-or-later 分发；本仓脚本本身是 Apache-2.0。
- 更新活跃度：很活跃，上游仓 2026-12-28 仍有推送，版本迭代快。
- 跟随方式：同 mihomo——检查上游 releases 最新 tag，有新版就用
  新版本号跑 `build.sh <版本> <架构>` 构建发 Releases，脚本不写死
  版本；上游默认标签若有增减，构建前先核对
  `release/DEFAULT_BUILD_TAGS_OTHERS` 再决定保留/砍掉。

## 精简口径

上游默认标签只保留够用的三个功能标签，外加技术性标签
`http2legacy,badlinkname,tfogo_checklinkname0`（上游默认就带）：

保留（够用）：

- `with_quic`：Hysteria2 / TUIC / HTTP3 DNS
- `with_utls`：uTLS 指纹 + REALITY 客户端
- `with_clash_api`：Clash 兼容控制器 API（卡片切节点/测延迟靠它）
- 核心协议与传输不靠标签，照常全在：ss / vmess / vless / trojan /
  hysteria2 / tuic / anytls / shadowtls / snell 等，
  ws / grpc（lite 实现）/ httpupgrade / xhttp 等 v2ray 传输，
  TUN 入站（走系统栈）、DNS、路由规则、rule-set

砍掉（非必需、占体积）：

- `with_gvisor`：gVisor TUN 栈（路由器上 TUN 走系统栈即可）
- `with_wireguard`：WireGuard endpoint
- `with_tailscale`、`with_cloudflared`、`with_naive_outbound`、
  `with_openvpn`、`with_openconnect`、`with_usbip`：各类组网/隧道集成
- `with_dhcp`：DHCP DNS 服务器发现
- `with_acme`：ACME 自动证书（服务端要自动证书请用完整版）

够用边界：当客户端内核用（订阅节点、规则分流、TUN/透明代理、
Clash API 控制）没问题；要用 WireGuard/Tailscale/OpenVPN endpoint、
Naive 出站、gVisor 栈或 ACME 自动证书的配置会直接报错，
请用上游完整版。版本号注入带 `-slim` 后缀，一眼能分清。

`-trimpath -ldflags '-s -w'` 去符号表，有 UPX 再压一层
（UPX 运行时在内存里解压，小内存机留意）。

## 实测体积（amd64，v1.14.12，2026-12-30 本机构建）

| | 字节 |
|---|---|
| raw（strip 后、UPX 前） | 41,234,592 |
| UPX 后二进制 | 10,729,060 |
| `.gz` 成品 | 11,169,789（拿回 WireGuard endpoint+ACME 后；拿回前 10,730,519，只增约 0.44MB） |

对比：上游官方 `sing-box-1.14.12-linux-amd64.tar.gz` 是
30,321,950 字节。精简版成品约官方包的三分之一。
构建后 `sing-box version` 实测输出 `v1.14.12-slim` 及上述标签。

## 构建与成品

```sh
sh components/sing-box/build.sh v1.14.12 arm64   # 架构 arm64/armv7/amd64
```

产出 `sing-box-slim-<架构>-<版本>.gz` + 同名 `.sha256` 到输出目录
（默认 `dist/`），并打印 raw/upx/gz 字节数。需要本机有 Go；
有 UPX 就自动压，没有就保留未压缩版（体积大得多）。
