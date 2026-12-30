# RuiNyanRouter-Extras

[RuiNyanRouter](https://github.com/KudouShinnyan/RuiNyanRouter) 的可选附加组件仓。

Extras = 可选附加：这里的东西都不是 RuiNyanRouter 本体必需的，
按需拉取、不用可删。本仓只放精简组件的构建脚本和说明，
成品直发 UPX 二进制（多文件组件为 .tar，不打包 gz，路由器上不用先解压、闪存峰值不翻倍）只进 [Releases](https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases)，
不直接入仓——这样 RuiNyanRouter 本体拉下来就能直接用，
不会被大体积内核污染，Releases 里也不会混进本体源码包。

## 组件列表

| 组件 | 状态 | 说明（amd64 实测二进制；砍/留细节见各组件 README） |
|---|---|---|
| 代理内核 mihomo | 已实装 | v1.19.36 五架构实测（arm64 8.7MB）；保留常用协议/规则/策略组/控制器，砍 gVisor TUN 与内嵌组网 |
| sing-box | 已实装 | v1.14.12，11.2MB；保留 QUIC/uTLS/REALITY/控制器/WireGuard/ACME，砍 gVisor/内嵌组网 |
| AdGuard Home | 已实装 | v1.0.3，8.3MB；砍网页前端（首次向导预置 yaml/API），DNS 过滤/DHCP/DoH/DoT 全留 |
| Xray | 已实装 | v26.12.22，10.4MB；无功能标签不砍功能，strip+UPX，geo 数据不打包 |
| Hysteria | 已实装 | v2.14.1，7.1MB；不砍功能，strip+UPX |
| mosdns | 已实装 | v5.3.4，5.7MB；插件全留 |
| SmartDNS | 已实装 | Release48.5，1.2MB |
| frp | 已实装 | v0.73.0，11.3MB（frpc+frps）；砍 Web 面板（需前端构建、非核心），协议全留 |
| cloudflared | 已实装 | 2026.12.2，7.6MB；隧道/QUIC/Access 全留 |
| EasyTier | 已实装 | v2.7.2，6.6MB |
| ZeroTier | 已实装 | 1.16.2，0.6MB；需 TUN/内核支持，固件没 TUN 用不了 |
| aria2 | 已实装 | 1.37.0，2.2MB |
| qBittorrent-nox | 部分 | Qt 依赖重、体积不适合小闪存，只评估未出包，下载用 aria2/Transmission |
| Transmission | 已实装 | 4.1.5，3.9MB |
| OpenList | 已实装 | v4.2.10，29.6MB 全仓最大，小闪存慎装（RAM 模式/外存）；驱动全留 |
| FileBrowser | 已实装 | v2.63.23，12.5MB；上游已归档、无安全更新，不建议暴露公网 |
| Syncthing | 已实装 | v2.2.0，11.9MB；GUI/QUIC/TCP/发现/中继全留，砍自升级 |
| WebDAV | 已实装 | v0.49.0，1.7MB；极小实现，Samba 大包不硬塞（优先固件已装服务） |
| shadowsocks-rust | 已实装 | v1.25.0，5.0MB |
| iperf3 | 已实装 | 3.22.2，0.1MB |
| tcpdump | 已实装 | 4.99.7，0.4MB；砍 ESP 解密（要 OpenSSL） |
| ttyd | 已实装 | 1.7.7，0.6MB |
| socat | 已实装 | 1.8.1.3，1.1MB |
| gost | 已实装 | v3.3.3，12.5MB；协议全留 |
| udpxy | 已实装 | 1.0-25.2，0.06MB |
| miniDLNA | 部分 | 依赖链与收益不匹配，只评估未出包 |
| WireGuard 工具 | 已实装 | v1.0.20260223，1.2MB；内核模块依赖固件，只精简 wg 工具部分 |

跟随上游：Actions 每周查上游 release/tag，有新版才构建发布、没新版不跑空包，版本锁定可复现，构建失败保留旧版。架构矩阵 arm64/armv7/amd64/i386/mips，能编才编、编不出明说（各组件 README 写清未验架构）。极限精简不砍常用功能：协议/传输/规则/控制器/日志/证书/IPv6/UDP 逐项核过，拿回只增一点体积的已拿回（如 sing-box WireGuard+ACME +0.44MB、Syncthing QUIC +0.49MB）。

## 怎么拉取

不用手动下：RuiNyanRouter 网页工具页的「代理」卡片里点
「安装精简内核」即可（默认关，装之前会确认；闪存不够会明说，
不会硬塞）。命令行等价：

```sh
sh tools/clash-card/clash-card.sh install-core --confirm
sh tools/clash-card/clash-card.sh uninstall-core --confirm        # 删内核，保留配置
sh tools/clash-card/clash-card.sh uninstall-core --confirm --purge-config  # 连配置一起删
```

手动拉也可以：到 Releases 下对应架构的
`clash-mihomo-slim-<架构>-<版本>` 和同名 `.sha256`，
校验通过后 chmod +x 放到路由器 `/data/clash-bin/mihomo`。

拉取走镜像站优先、直连兜底（跟 RuiNyanRouter 其他脚本一样，
镜像列表可用 `MIRRORS` 环境变量覆盖）。Gitee 同名仓只同步
源码和说明，成品拉取走 GitHub Releases / 镜像站。

## 自己构建

构建脚本入仓可复现，本地和 GitHub Actions 用同一份：

```sh
sh scripts/build-mihomo-slim.sh v1.19.36 arm64   # 架构 arm64/armv7/amd64/i386/mips（能编才编）
```

Actions 不在每次 push 时跑：手动触发、打 `extras-*` tag，
或每周检查各组件上游有新版才构建并自动发 Releases。拉取分闪存/RAM 两种模式：闪存装 /data 重启还在，RAM 装 /tmp 每次开机重新下载校验（配置仍存闪存），闪存不够用 RAM；删除时统一确认对话框带「保留配置」勾选（默认勾上）。

## 许可证与出处

本仓脚本与文档：Apache-2.0，署名 Copyright © KudouShinnyan (RuiNyan / 锐喵)，品牌不随代码授权
（见 NOTICE）。

各组件二进制是上游项目的精简构建，不是官方发行版，
不冒充官方；上游出处与许可证见各组件 README
（如 mihomo 是 MetaCubeX/mihomo，GPL-3.0，构建自未修改的
上游源码、只减构建标签，对应源码即上游同版本 tag）。
