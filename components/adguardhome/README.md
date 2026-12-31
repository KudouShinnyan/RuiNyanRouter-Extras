# AdGuard Home 精简

状态：**已实装**。构建脚本 `build.sh` 入仓可复现，amd64 已真机构建
实测（见下）；arm64/armv7 脚本支持、尚未实测。成品只进 Releases
不入仓，按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[AdguardTeam/AdGuardHome](https://github.com/AdguardTeam/AdGuardHome)，
  GPL-3.0。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自上游源码，
  唯一改动是把内嵌网页前端换成一页占位说明（见下）；对应源码就是
  上游同版本 tag 加构建脚本里的占位页。当前跟随版本 v1.0.3
  （2026-12-21 发布）。
- 二进制按 GPL-3.0 分发；本仓脚本本身是 Apache-2.0。
- 更新活跃度：活跃，上游仓 2026-12-29 仍有推送。
- 跟随方式：同 mihomo——检查上游 releases 最新 tag，有新版就用
  新版本号跑 `build.sh <版本> <架构>` 构建发 Releases，
  脚本不写死版本。

## 精简口径

砍网页管理界面，保留 DNS 本体：

砍掉：

- 官方网页前端（构建时不跑 npm，`build/static` 只放一页占位说明
  再 go:embed；打开网页只会看到「精简版没有网页管理界面」提示）
- 连带边界：**首次安装向导走不了网页**，必须预置好
  `AdGuardHome.yaml` 配置文件再启动（或用 `/control/install/*`
  API 完成配置）；日常改设置靠改配置文件或 `/control/*` HTTP API，
  没有图形界面点选。需要网页界面请用官方完整版。
- 自更新：channel 注入 `candidate`，上游逻辑里 candidate 构建
  默认关自更新，不会把精简版自更新成官方完整版；更新靠重新拉
  Releases 成品。版本号带 `-slim` 后缀。

保留（够用）：

- DNS 过滤全套：过滤规则订阅、自定义规则、安全搜索、家长控制、
  拦截服务、DNS 重写、查询日志、统计
- 上游协议：普通 DNS / DoH / DoT / DoQ / DNSCrypt，上游负载均衡、
  缓存、EDNS 客户端子网
- DHCP 服务端、客户端识别、访问控制、TLS 加密 DNS 服务端
- `/control/*` HTTP API（与官方同一套，卡片/脚本可直接调）

`-trimpath -ldflags '-s -w'` 去符号表，有 UPX 再压一层
（UPX 运行时在内存里解压，小内存机留意）。内嵌 tzdata 保留
（小路由器常没有系统时区数据，统计/定时规则靠它）。

## 实测体积（amd64，v1.0.3，2026-12-30 本机构建）

| | 字节 |
|---|---|
| raw（strip 后、UPX 前） | 29,941,920 |
| UPX 后二进制 | 8,308,024 |
| 二进制成品 | 8,309,142 |

对比：上游官方 `AdGuardHome_linux_amd64.tar.gz` 是 12,940,616 字节
（含完整网页前端）。精简版成品约官方包的 64%。
实测冒烟：预置最小配置后 `--check-config` 通过，启动后网页根路径
返回占位说明页，`/control/status` 返回
`{"version":"v1.0.3-slim",...,"running":true}`，DNS 监听正常建立。

## 构建与成品

```sh
sh components/adguardhome/build.sh v1.0.3 arm64   # 架构 arm64/armv7/amd64
```

产出 `adguardhome-slim-<架构>` + 同名 `.sha256` 到输出目录
（默认 `dist/`），并打印 raw/upx/gz 字节数。需要本机有 Go
（不需要 Node/npm，前端不构建）；有 UPX 就自动压，
没有就保留未压缩版（体积大得多）。
