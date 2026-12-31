# net-diag（NAT 类型测试 + PPPoE 服务器扫描）

本仓自研 C 二进制（源码 `main.c`，musl 静态、strip+UPX，
amd64 实测约 0.05MB），两个网络诊断子命令：

```sh
net-diag nat [服务器[:端口]] [第二服务器[:端口]] [--timeout 秒]
net-diag pppoe [接口] [--timeout 秒]
net-diag version
net-diag help
```

## nat：NAT 类型测试

向 STUN 服务器发 Binding Request（RFC 5389），解析
XOR-MAPPED-ADDRESS 得到映射地址，与本地地址对比分类：

- 映射 = 本地 → 无 NAT（公网直达）
- 同一 socket 换第二台服务器，映射变了 → 对称型 NAT
- 映射稳定 → 锥型家族，再用 CHANGE-REQUEST（RFC 3489 经典
  做法，请服务器换 IP/端口回复）细分全锥 / 受限锥 / 端口受限锥

不给服务器时轮换默认列表（`stun.l.google.com:19302`、
`stun1.l.google.com:19302`、`stun.cloudflare.com:3478`、
`stun2.l.google.com:19302`），一台无响应自动换下一台；
给了服务器就用给的（不带端口默认 3478），第二台不给时
从默认列表里挑一台不同的判对称型。

如实说明：不少现代 STUN 服务器已不支持 CHANGE-REQUEST，
那时锥型的细分会落到「端口受限锥（初步）」——确定的是
锥型（非对称），细分是初步结论，输出里会明说，换一台
支持 RFC 3489 的服务器可复核。UDP 出站被拦时拿不到响应，
会明说判不了，不会瞎猜类型。

## pppoe：PPPoE 服务器扫描

在指定接口发 PPPoE PADI 广播帧（EtherType 0x8863，带空
Service-Name 与 Host-Uniq），监听 PADO，列出发现的
AC-Name、MAC、Service-Name（带 AC-Cookie 会标注），
同 MAC+AC-Name 去重。不给接口时用默认路由接口。

需要 raw socket 权限：root 或 CAP_NET_RAW，普通用户跑
会明说没权限（退出码 3）。接口要直达光猫/运营商接入网
（路由器 WAN 口、光猫桥接的网口）；在 LAN 口或 NAT 后面
扫不到是正常的，未发现时输出会列可能原因（广播域、光猫
路由模式、VLAN、接口选错）。

## 出处

灵感来源：[Yumeyo23/NetInfoCheckerX](https://github.com/Yumeyo23/NetInfoCheckerX)
（作者已允许复刻）。本组件是独立实现的精简版，只保留
NAT 类型测试与 PPPoE 服务器扫描两项，不带原项目的
GUI/测速等其余功能。许可证 Apache-2.0（随本仓）。

## 自己构建

```sh
sh components/net-diag/build.sh v0.1.0 arm64   # arm64/armv7/amd64/i386/mips
```

zig cc musl 静态（参考 opkg 的 zig 构建方式）；没 zig 时
仅本机 amd64 可退 musl-gcc / gcc -static 并明说。Linux
专用（pppoe 靠 AF_PACKET），不出 Windows/macOS 版。
