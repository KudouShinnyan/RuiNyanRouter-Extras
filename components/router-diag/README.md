# router-diag（一键诊断 + 流量）

自研 C 二进制（v0.2.0 起，zig cc musl 静态，arm64 约 0.07MB，
UPX 后更小；旧 Go 版约 2.1MB）。路由器软件包页装（闪存/RAM），
工具页出使用卡。命令：version/status/diagnose/traffic/report，
输出与旧 Go 版对齐。diagnose 脱敏（不含密码/token）。
traffic 聚合各接口累计流量，汇总存 state，重启清零。

非路由器跑法：下载对应架构资产，校验 .sha256 后直接跑。Linux
五架构（arm64/armv7/amd64/i386/mips）、Windows 四架构
（windows-amd64/windows-arm64/windows-i386/windows-arm，.exe）、
macOS 双架构（darwin-amd64/darwin-arm64）都有 C 版。

各平台数据源：Linux 读 /proc（meminfo/net/dev/arp）；Windows 用
IP Helper API（接口地址 GetAdaptersAddresses、流量 GetIfTable2、
ARP 冲突 GetIpNetTable、内存 GlobalMemoryStatusEx），子命令全支持；
macOS 接口/流量走 getifaddrs、内存走 sysctl，唯 ARP 冲突检查
不支持（diagnose 里明说跳过）。traffic 的 state 文件 Linux 默认
存 /data/ruinyan-router/state，Windows/macOS 默认存当前目录，
都可用 RUINYAN_ROUTER_STATE 改。

旧 Go 版源码已删、不保留双份；旧版 Release 保留可回退，仓内只留 C 版。
