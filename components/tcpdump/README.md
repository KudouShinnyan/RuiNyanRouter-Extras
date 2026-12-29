# tcpdump 精简版

抓包与 pcap 解析（libpcap 静态链接）。

## 上游与许可证

- 上游：[the-tcpdump-group/tcpdump](https://github.com/the-tcpdump-group/tcpdump)
  + [the-tcpdump-group/libpcap](https://github.com/the-tcpdump-group/libpcap)，
  均 BSD-3-Clause。
- 本组件是精简构建，不是官方发行版。对应源码就是上游
  同版本 tag（如 tcpdump-4.99.7 / libpcap-1.11.1）。
  二进制按 BSD-3-Clause 分发；本仓脚本本身是 Apache-2.0。

## 跟随方式

GitHub Actions 定时查上游 GitHub tag（tcpdump-X.Y.Z，libpcap 同步查 libpcap-X.Y.Z），有新版才跑 `build.sh`
构建并发布；没新版不重编、不发空包。构建自未修改的上游
源码（只改构建参数/依赖裁剪，脚本入仓可复现）。


## 更新活跃度

维护中。最新 tcpdump-4.99.7 / libpcap-1.11.1，
两仓 2026-12-24 / 12-28 仍有推送。

## 精简口径

保留：

- 全协议解析、过滤表达式、pcap 读写、TPACKET_V3、
  64 位 time_t、IPv4/IPv6。

砍掉：

- ESP 解密（`--without-crypto`，要 OpenSSL，体积
  涨幅相对主体过大，路由器上抓包解密 IPsec 是低频）、
  libsmi（SNMP MIB 名解析）、libpcap 的
  libnl/RDMA/USB/Bluetooth/D-Bus 捕获后端（路由器
  抓网口用不上）。

够用边界：网口抓包与离线解析全功能；不能解密 ESP，
不能抓 USB/蓝牙。

## 实测体积（4.99.7 + libpcap 1.11.1，amd64，2026-12-30 本地构建）

| 未压缩 | UPX 后（装机体积） | gz 资产 |
|---|---|---|
| 1,277,136 B | 433,976 B | 433,900 B |

架构：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
产出 `tcpdump-slim-<arch>-<版本>.gz` + `.sha256`。amd64 已实测；arm64/armv7/i386/mips 脚本支持、未逐个实测。构建机需要 flex + bison + m4。


## 状态

真出包。冒烟：解析自造 pcap，UDP 包正确显示
127.0.0.1.1234。真网口抓包（需 root/权限）、真机未验。
