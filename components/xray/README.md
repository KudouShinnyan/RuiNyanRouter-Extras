# Xray 精简

状态：**已实装**。构建脚本 `build.sh` 入仓可复现，amd64/mips 已本地构建
实测（mips 需去掉 `-gcflags all=-l=4`，激进内联在 mipsle 触发 Go
编译器 write barrier 错误，脚本已按架构处理）；arm64/armv7 脚本支持。成品只进 Releases
不入仓，按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[XTLS/Xray-core](https://github.com/XTLS/Xray-core)，MPL-2.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码；对应源码就是上游同版本 tag。当前跟随版本 v26.12.22
  （2026-12-22 发布）。
- 二进制按 MPL-2.0 分发；本仓脚本本身是 Apache-2.0。
- 更新活跃度：很活跃，上游仓 2026-12-29 仍有推送，
  版本号按日期走（v26.12.22 即 2026 年 12 月版）。
- 跟随方式：同 mihomo——检查上游 releases 最新 tag，有新版就用
  新版本号跑 `build.sh <版本> <架构>` 构建发 Releases，
  脚本不写死版本。

## 精简口径

先说清：**Xray 上游没有功能构建标签**，协议/传输全由 `infra/conf`
配置层直接 import，硬砍某个协议要改上游配置层代码、跟随新版必碎，
所以本组件不砍功能，精简只靠构建参数 + UPX：

- 保留全部：vless / vmess / trojan / ss（含 2022）/ socks / http /
  dokodemo / freedom / blackhole / dns / loopback / wireguard /
  tun / hysteria / masque 等协议，REALITY、XTLS Vision、
  ws / grpc / xhttp / httpupgrade / kcp / hysteria 等传输，
  路由、DNS、统计、API、observatory 等 app 层功能
- 砍掉的只有体积：`-trimpath -gcflags all=-l=4
  -ldflags '-s -w -buildid='`（与上游 release 构建同口径）去符号表，
  再 UPX 压一层（UPX 运行时在内存里解压，小内存机留意）
- `geoip.dat` / `geosite.dat` 本来就不打包（官方 zip 里带）；
  配置里用 `geoip:` / `geosite:` 规则的，自己另放 dat 文件
  或改用域名/IP 段规则

够用边界：功能与官方完整版一致，差别只有体积和不带 geo 数据文件。
`xray version` 输出带 `slim-<版本>` 构建标记，一眼能分清。

## 实测体积（amd64，v26.12.22，2026-12-30 本机构建）

| | 字节 |
|---|---|
| raw（strip 后、UPX 前） | 36,720,764 |
| UPX 后二进制 | 10,380,604 |
| 二进制成品 | 10,382,057 |

对比：上游官方 `Xray-linux-64.zip` 是 17,103,934 字节
（含 geoip/geosite 数据文件）。精简版成品约官方包的六成，
且解压即单文件二进制。构建后 `xray version` 实测输出
`Xray 26.12.22 ... slim-v26.12.22`。

## 构建与成品

```sh
sh components/xray/build.sh v26.12.22 arm64   # 架构 arm64/armv7/amd64
```

产出 `xray-slim-<架构>` + 同名 `.sha256` 到输出目录
（默认 `dist/`），并打印 raw/upx/gz 字节数。需要本机有 Go；
有 UPX 就自动压，没有就保留未压缩版（体积大得多）。

TUN 审计：上游无功能标签，tun 入站与其它协议同在配置层，硬砍要改上游代码、跟随新版必碎，保留；不用 tun 的配置不会建 TUN 设备。
