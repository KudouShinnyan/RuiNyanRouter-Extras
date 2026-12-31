# gost 精简

多协议代理/转发工具（SOCKS5、HTTP、SS、转发链等一堆协议
一个二进制）。按需安装、手动/定时按卡片开关，不用可删。

## 上游与许可证

- 上游：[go-gost/gost](https://github.com/go-gost/gost)，MIT。
- 本组件是精简构建，不是官方发行版，不冒充官方。构建自未修改的
  上游源码，对应源码就是上游同版本 tag，构建脚本 `build.sh`
  入仓可复现。本仓脚本本身是 Apache-2.0。

## 跟随方式与更新活跃度

- 跟随上游正式 release tag：构建时传版本号（如 `v3.3.3`），
  脚本拉该 tag 源码构建，不跟 nightly 版。
- 活跃度中高：v3.3.3 是 2026-11-02 发的，nightly 版
  持续在出（最近 2026-12-19）。

## 精简口径

砍掉：

- 上游没有可砍协议的构建标签，协议一样没砍。砍协议要改
  `cmd/gost/register.go` 的导入清单，配置里用到被砍协议
  会直接启动失败，所以不改源码。精简只靠
  `CGO_ENABLED=0` 静态构建、`-trimpath -ldflags '-s -w'`
  去符号表、UPX 压缩。原始二进制近 50 MB 就是协议全的代价，
  UPX 后约 12 MB，明说这是本仓里偏大的一个。

保留（够用）：

- register.go 注册的全部 connector / dialer / handler /
  listener（socks4/5、http(s)、ss、relay、tunnel、kcp、
  quic、http3、masque、ssh/sshd、dns、api 等），
  上游配置怎么写这里就能怎么跑。

够用边界：与上游同版本功能等价；只要单一协议、嫌体积大
的人更适合用对应专用工具（如 frp/mihomo）。

## 实测体积（amd64，2026-12-30 本机串行构建）

| 项 | 字节 |
|---|---|
| 原始二进制（已 `-s -w`） | 49,799,328 |
| UPX 后二进制 | 12,520,448 |
| 二进制成品 | 12,522,191（约 11.9 MiB） |

已实测成品解压后 `gost -V` 正常输出 `gost 3.3.3-slim`。

## 成品与构建

Releases 里 `gost-slim-<架构>` + `.sha256`，
架构 arm64 / armv7 / amd64 / i386 / mipsle（mips 入参归一为
mipsle 软浮点；上游官方也发 linux-386/mipsle 包）。其中
只有 amd64 在本机实测过，其余架构脚本支持但未逐一
真机构建验证。

```sh
sh build.sh v3.3.3 arm64   # 架构 arm64/armv7/amd64/i386/mipsle
```

TUN 审计：gost 的 tunnel 是隧道协议 listener，不是 TUN 设备；上游无可砍协议的标签，保留。
