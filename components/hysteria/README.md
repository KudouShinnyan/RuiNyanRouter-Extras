# Hysteria 精简

状态：**已实装**。构建脚本 `build.sh` 入仓可复现，amd64 已真机构建
实测（见下）；arm64/armv7 脚本支持、尚未实测。成品只进 Releases
不入仓，按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[HyNetworks/hysteria](https://github.com/HyNetworks/hysteria)
  （原 apernet/hysteria，已迁移，旧地址自动跳转），MIT。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码；对应源码就是上游同版本 tag。当前跟随版本 v2.14.1
  （上游 tag 为 `app/v2.14.1`，2026-12-16 发布）。
- 二进制按 MIT 分发（保留上游版权声明）；本仓脚本本身是 Apache-2.0。
- 更新活跃度：活跃，上游仓 2026-12-29 仍有推送。
- 跟随方式：同 mihomo——检查上游 releases 最新 tag，有新版就用
  新版本号跑 `build.sh <版本> <架构>` 构建发 Releases，
  脚本不写死版本；版本参数写 `v2.14.1` 或 `app/v2.14.1` 都认。

## 精简口径

先说清：**Hysteria 上游没有功能构建标签**（只有 pprof 调试标签，
默认就不带），客户端/服务端全在一个二进制里，硬砍功能要改上游
代码、跟随新版必碎，所以本组件不砍功能，精简只靠构建参数 + UPX：

- 保留全部：客户端（socks5/http/tproxy/redirect/tun 转发模式）、
  服务端、salamander 混淆、端口跳跃、masquerade、ACL、
  流量统计 API、ACME 证书等
- 砍掉的只有体积：`-trimpath -ldflags '-s -w'` 去符号表，
  再 UPX 压一层（UPX 运行时在内存里解压，小内存机留意）
- `appVersion` 注入带 `-slim` 后缀、`appType=slim`：自更新检查
  认不出官方版本号，不会把精简版自更新成官方完整版；
  想彻底关检查可设环境变量 `HYSTERIA_DISABLE_UPDATE_CHECK=1`

够用边界：功能与官方完整版一致，差别只有体积。
`hysteria version` 输出 `v2.14.1-slim`，一眼能分清。

## 实测体积（amd64，v2.14.1，2026-12-30 本机构建）

| | 字节 |
|---|---|
| raw（strip 后、UPX 前） | 25,333,920 |
| UPX 后二进制 | 7,077,596 |
| 二进制成品 | 7,078,520 |

对比：上游官方 `hysteria-linux-amd64` 二进制就是 25,333,920 字节，
与本构建 raw 完全一致（同源码同 strip 口径）；UPX 后约官方的 28%。
构建后 `hysteria version` 实测输出 `Version: v2.14.1-slim`。

## 构建与成品

```sh
sh components/hysteria/build.sh v2.14.1 arm64   # 架构 arm64/armv7/amd64
```

产出 `hysteria-slim-<架构>` + 同名 `.sha256` 到输出目录
（默认 `dist/`），并打印 raw/upx/gz 字节数。需要本机有 Go；
有 UPX 就自动压，没有就保留未压缩版（体积大得多）。

TUN 审计：上游无功能标签，tun 转发模式与其它客户端模式同在一个二进制，硬砍要改上游代码，保留；不用 tun 模式不会建 TUN 设备。
