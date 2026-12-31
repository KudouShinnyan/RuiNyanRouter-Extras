# subscribe-watch（订阅巡检）

GitHub / Gitee 仓库 Release、RSS/Atom、普通网页变化巡检，有更新通知。
本仓自研（不是上游精简构建，源码就在本目录 `main.go`，Apache-2.0）。
按需安装、手动/定时按卡片开关，不用可删。通知复用 RuiNyanRouter 提醒通道
（`notify.sh` 十一渠道：Telegram / QQ官方Bot / Discord / 微信ClawBot /
企业微信 / 钉钉 / 飞书 / Bark / 邮件 / Webhook / PushPlus，
已开的都发；没有 notify.sh 时读 `notify.conf` 兜底）。

## 功能

- 订阅增删：仓库地址自动认 GitHub/Gitee（查最新 Release，没 Release
  退最新 tag），RSS/Atom 认最新条目，普通网页认正文变化。
- 添加时试拉建基线，首次不通知；之后标识变了才通知，防刷屏。
- 巡查间隔默认 30 分钟（至少 5 分钟），最近更新记录可查。
- 订阅列表只存本机配置目录（600），不入仓。

## 成品与构建

Releases 里 `subscribe-watch-slim-<架构>` + `.sha256`，资产名无版本号。
架构 Linux arm64 / armv7 / amd64 / i386 / mips（mipsle 软浮点）、
Windows amd64 / arm64 / i386 / arm（.exe）、macOS darwin amd64 / arm64
（darwin 是 macOS，不是 Windows）。

```sh
sh build.sh v0.1.0 arm64   # 架构见上，windows-*/darwin-* 同理
```

## 非路由器跑法（普通 Linux / NAS / 小主机）

二进制不依赖 RuiNyanRouter，配置目录用 `-dir` 指定
（或环境变量 `SUBSCRIBE_WATCH_DIR`），不指定默认路由器路径，普通机器记得带上：

```sh
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/subscribe-watch-slim-v0.1.0/subscribe-watch-slim-amd64
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/subscribe-watch-slim-v0.1.0/subscribe-watch-slim-amd64.sha256
sha256sum -c subscribe-watch-slim-amd64.sha256
chmod +x subscribe-watch-slim-amd64 && mv subscribe-watch-slim-amd64 subscribe-watch
./subscribe-watch -dir ~/.config/subscribe-watch add --name 示例 --url https://github.com/owner/repo
./subscribe-watch -dir ~/.config/subscribe-watch enable
./subscribe-watch -dir ~/.config/subscribe-watch poll --force
./subscribe-watch -dir ~/.config/subscribe-watch results
```

定时靠 cron 调 `poll`（程序不常驻）：

```cron
*/10 * * * * /path/subscribe-watch -dir ~/.config/subscribe-watch poll >/dev/null 2>&1
```

通知：非路由器没有提醒通道时结果只记本地（`results` 可查）。
想要通知自己写一份 `notify.conf` 用 `-notify-conf` 指过去，
格式与 RuiNyanRouter 配置页生成的一致，文件权限 600。

## Windows / macOS 跑法

Windows 四架构 `.exe`（amd64 普通电脑 / arm64 / i386 32位 / arm 老设备），
macOS 两架构（darwin-arm64 Apple 芯片 / darwin-amd64 Intel），
都在 Releases 里，资产名无版本号、Tag 带版本，`.sha256` 同名附带。

Windows（PowerShell，amd64 为例）：

```powershell
curl.exe -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/subscribe-watch-slim-v0.1.0/subscribe-watch-slim-windows-amd64.exe
Get-FileHash .\subscribe-watch-slim-windows-amd64.exe -Algorithm SHA256
Rename-Item subscribe-watch-slim-windows-amd64.exe subscribe-watch.exe
.\subscribe-watch.exe -dir $env:APPDATA\subscribe-watch status
```

其余命令与 Linux 版一致，定时用任务计划程序 `schtasks` 调 `poll`。
首次运行 SmartScreen 拦就点「更多信息 → 仍要运行」（没买代码签名证书）。

macOS（终端，Apple 芯片为例）：

```sh
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/subscribe-watch-slim-v0.1.0/subscribe-watch-slim-darwin-arm64
shasum -a 256 -c subscribe-watch-slim-darwin-arm64.sha256
chmod +x subscribe-watch-slim-darwin-arm64
xattr -d com.apple.quarantine subscribe-watch-slim-darwin-arm64
mv subscribe-watch-slim-darwin-arm64 subscribe-watch
./subscribe-watch -dir ~/.config/subscribe-watch status
```

其余命令与定时（cron / launchd）同 Linux 版。
