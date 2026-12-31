# RuiNyanRouter-Extras

[RuiNyanRouter](https://github.com/KudouShinnyan/RuiNyanRouter) 的可选附加组件仓。

Extras = 可选附加：这里的东西都不是 RuiNyanRouter 本体必需的，
按需拉取、不用可删。本仓只放精简组件的构建脚本和说明，
成品为 UPX 二进制（多文件组件为 .tar），只进 [Releases](https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases)。

## 组件列表

<table>
<tr><th width="170">组件</th><th width="90">状态</th><th>说明（amd64 实测二进制；砍/留细节见各组件 README）</th></tr>
<tr><td><a href="components/clash-mihomo/README.md">代理内核 mihomo</a></td><td>已实装</td><td>v1.19.36 五架构实测（arm64 8.7MB）；保留常用协议/规则/策略组/控制器，砍 gVisor TUN 与内嵌组网</td></tr>
<tr><td><a href="components/sing-box/README.md">sing-box</a></td><td>已实装</td><td>v1.14.12，11.2MB；保留 QUIC/uTLS/REALITY/控制器/WireGuard/ACME，砍 gVisor/内嵌组网</td></tr>
<tr><td><a href="components/adguardhome/README.md">AdGuard Home</a></td><td>已实装</td><td>v1.0.3，8.3MB；砍网页前端（首次向导预置 yaml/API），DNS 过滤/DHCP/DoH/DoT 全留</td></tr>
<tr><td><a href="components/xray/README.md">Xray</a></td><td>已实装</td><td>v26.12.22，10.4MB；无功能标签不砍功能，strip+UPX，geo 数据不打包</td></tr>
<tr><td><a href="components/hysteria/README.md">Hysteria</a></td><td>已实装</td><td>v2.14.1，7.1MB；不砍功能，strip+UPX</td></tr>
<tr><td><a href="components/mosdns/README.md">mosdns</a></td><td>已实装</td><td>v5.3.4，5.7MB；插件全留</td></tr>
<tr><td><a href="components/smartdns/README.md">SmartDNS</a></td><td>已实装</td><td>Release48.5，1.2MB</td></tr>
<tr><td><a href="components/frp/README.md">frp</a></td><td>已实装</td><td>v0.73.0，11.3MB（frpc+frps）；砍 Web 面板（需前端构建、非核心），协议全留</td></tr>
<tr><td><a href="components/cloudflared/README.md">cloudflared</a></td><td>已实装</td><td>2026.12.2，7.6MB；隧道/QUIC/Access 全留</td></tr>
<tr><td><a href="components/easytier/README.md">EasyTier</a></td><td>已实装</td><td>v2.7.2，6.6MB</td></tr>
<tr><td><a href="components/zerotier/README.md">ZeroTier</a></td><td>已实装</td><td>1.16.2，0.6MB；需 TUN/内核支持，固件没 TUN 用不了</td></tr>
<tr><td><a href="components/aria2/README.md">aria2</a></td><td>已实装</td><td>1.37.0，2.2MB</td></tr>
<tr><td><a href="components/qbittorrent-nox/README.md">qBittorrent-nox</a></td><td>部分</td><td>Qt 依赖重、体积不适合小闪存，只评估未出包，下载用 aria2/Transmission</td></tr>
<tr><td><a href="components/transmission/README.md">Transmission</a></td><td>已实装</td><td>4.1.5，3.9MB</td></tr>
<tr><td><a href="components/openlist/README.md">OpenList</a></td><td>已实装</td><td>v4.2.10，29.6MB 全仓最大，小闪存慎装（RAM 模式/外存）；驱动全留</td></tr>
<tr><td><a href="components/filebrowser/README.md">FileBrowser</a></td><td>已实装</td><td>v2.63.23，12.5MB；上游已归档、无安全更新，不建议暴露公网</td></tr>
<tr><td><a href="components/syncthing/README.md">Syncthing</a></td><td>已实装</td><td>v2.2.0，11.9MB；GUI/QUIC/TCP/发现/中继全留，砍自升级</td></tr>
<tr><td><a href="components/webdav/README.md">WebDAV</a></td><td>已实装</td><td>v0.49.0，1.7MB；极小实现，Samba 大包不硬塞（优先固件已装服务）</td></tr>
<tr><td><a href="components/shadowsocks-rust/README.md">shadowsocks-rust</a></td><td>已实装</td><td>v1.25.0，5.0MB</td></tr>
<tr><td><a href="components/iperf3/README.md">iperf3</a></td><td>已实装</td><td>3.22.2，0.1MB</td></tr>
<tr><td><a href="components/tcpdump/README.md">tcpdump</a></td><td>已实装</td><td>4.99.7，0.4MB；砍 ESP 解密（要 OpenSSL）</td></tr>
<tr><td><a href="components/ttyd/README.md">ttyd</a></td><td>已实装</td><td>1.7.7，0.6MB</td></tr>
<tr><td><a href="components/socat/README.md">socat</a></td><td>已实装</td><td>1.8.1.3，1.1MB</td></tr>
<tr><td><a href="components/gost/README.md">gost</a></td><td>已实装</td><td>v3.3.3，12.5MB；协议全留</td></tr>
<tr><td><a href="components/udpxy/README.md">udpxy</a></td><td>已实装</td><td>1.0-25.2，0.06MB</td></tr>
<tr><td><a href="components/minidlna/README.md">miniDLNA</a></td><td>部分</td><td>依赖链与收益不匹配，只评估未出包</td></tr>
<tr><td><a href="components/wireguard-tools/README.md">WireGuard 工具</a></td><td>已实装</td><td>v1.0.20260223，1.2MB；内核模块依赖固件，只精简 wg 工具部分</td></tr>
<tr><td><a href="components/mihoyo-helper/README.md">mihoyo-helper</a></td><td>已实装</td><td>v0.1.0，约2.0MB（arm64 UPX）；本仓自研：米哈游四款自动兑换+每日签到一个二进制四款，巡查官方源、新码自动兑、cookie 邮件登记、通知走路由器提醒通道；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/subscribe-watch/README.md">subscribe-watch</a></td><td>已实装</td><td>v0.1.0；本仓自研：订阅巡检（GitHub/Gitee Release、RSS/Atom、网页变化），有更新走路由器提醒通道；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/stock-watch/README.md">stock-watch</a></td><td>已实装</td><td>v0.1.0；本仓自研：股票盯盘（A股/ETF 网格价位到价提醒，只提醒不下单），通知走路由器提醒通道；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/wos-redeem/README.md">wos-redeem</a></td><td>已实装</td><td>v0.1.0，约2.0MB（arm64 UPX）；本仓自研：寒霜启示录+无尽冬日自动兑换一个二进制两款，巡查兑换码源、新码自动兑、通知走路由器提醒通道；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/router-diag/README.md">router-diag</a></td><td>已实装</td><td>v0.1.0；本仓自研：一键诊断+流量聚合，脱敏输出；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/udp-relay/README.md">udp-relay</a></td><td>已实装</td><td>v0.1.0；本仓自研：UDP-over-TCP 中继（Discord/游戏语音、WireGuard 受限、DNS），token 鉴权；另有 Windows 四架构 .exe 与 macOS darwin amd64/arm64 版</td></tr>
<tr><td><a href="components/smartmontools/README.md">smartmontools</a></td><td>已实装</td><td>7.5，0.83MB tar（smartctl+smartd+drivedb.h）；ATA/SATA/SCSI/NVMe 健康与自检全留，砍 libcap-ng/SELinux/systemd 集成</td></tr>
<tr><td><a href="components/hdparm/README.md">hdparm</a></td><td>已实装</td><td>9.65，0.07MB；硬盘参数/测速/APM 待机全留，不带 man 与 contrib</td></tr>
<tr><td><a href="components/opkg/README.md">opkg</a></td><td>已实装</td><td>2025.11.05；OpenWrt 官方包管理器极限精简静态版，独立目录装 OpenWrt 生态包，兼容性自动判</td></tr>
</table>

跟随上游：Actions 每周查上游 release/tag，有新版才构建发布、没新版不跑空包，版本锁定可复现，构建失败保留旧版。架构矩阵 arm64/armv7/amd64/i386/mips，能编才编、编不出明说（各组件 README 写清未验架构）。极限精简不砍常用功能：协议/传输/规则/控制器/日志/证书/IPv6/UDP 逐项核过，拿回只增一点体积的已拿回（如 sing-box WireGuard+ACME +0.44MB、Syncthing QUIC +0.49MB）。

## 怎么拉取

不用手动下：RuiNyanRouter 网页「软件包」页里选组件点安装即可
（按需安装，装之前会确认；闪存不够会明说，不会硬塞，
可选 RAM 模式）。装好后到对应分类页使用
（代理内核在代理页、下载工具在下载文件页，以此类推）。
命令行等价（在 RuiNyanRouter 安装目录里跑，`<组件>` 换成
组件名，如 `sing-box`、`aria2`）：

```sh
sh tools/extras/extras.sh list                     # 组件清单：已装/未装/最新版
sh tools/extras/extras.sh check-updates            # 查 Releases 最新版
sh tools/extras/extras.sh install <组件> --confirm           # 装到闪存
sh tools/extras/extras.sh install <组件> --confirm --mode ram  # 装到内存，开机重拉
sh tools/extras/extras.sh uninstall <组件> --confirm         # 删组件，保留配置
```

手动拉也可以：到 Releases 下对应组件、对应架构的
`<组件>-slim-<架构>`（多文件组件为 `.tar`）和同名 `.sha256`，
校验通过后放到路由器上用（单文件 `chmod +x` 直接跑，
`.tar` 先解包；各组件的用法与配置见各自 README）。

拉取走镜像站优先、直连兜底（跟 RuiNyanRouter 其他脚本一样，
镜像列表可用 `MIRRORS` 环境变量覆盖）。Gitee 同名仓只同步
源码和说明，成品拉取走 GitHub Releases / 镜像站。

## 自己构建

构建脚本入仓可复现，本地和 GitHub Actions 用同一份：

```sh
sh components/<组件>/build.sh <版本> arm64   # 架构 arm64/armv7/amd64/i386/mips（能编才编，版本见组件表）
```

Actions 不在每次 push 时跑：手动触发、打 `extras-*` tag，
或每周检查各组件上游有新版才构建并自动发 Releases。拉取分闪存/RAM 两种模式：闪存装 /data 重启还在，RAM 装 /tmp 每次开机重新下载校验（配置仍存闪存），闪存不够用 RAM；删除时统一确认对话框带「保留配置」勾选（默认勾上）。

## 出处

各组件二进制是上游项目的精简构建，不是官方发行版，
不冒充官方；上游出处见各组件 README
（如 mihomo 是 [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)，构建自未修改的
上游源码、只减构建标签，对应源码即上游同版本 tag）。
