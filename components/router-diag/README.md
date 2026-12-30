# router-diag（一键诊断 + 流量）

自研 Go 二进制，UPX 后约 2MB。路由器软件包页装（闪存/RAM），工具页出使用卡。
命令：version/status/diagnose/traffic/report。diagnose 脱敏（不含密码/token）。
traffic 读 /proc/net/dev 聚合，汇总存 state，重启清零。

非路由器跑法：下载对应架构资产（Linux amd64/arm64、Windows 四架构 .exe、
macOS darwin-amd64/arm64，darwin 是 macOS 不是 Windows），校验 .sha256 后直接跑；
traffic 只在 Linux 有数据，Win/macOS 明说不支持采样。
