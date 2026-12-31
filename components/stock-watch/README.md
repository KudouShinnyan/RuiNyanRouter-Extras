# stock-watch（股票盯盘）

A股/ETF 网格价位盯盘，到买入/卖出价或接近价位时通知。只提醒、不下单、不碰交易账号。
本仓自研（不是上游精简构建，源码就在本目录 `main.go`，Apache-2.0）。
按需安装、手动/定时按卡片开关，不用可删。通知复用 RuiNyanRouter 提醒通道
（`notify.sh` 十一渠道：Telegram / QQ官方Bot / Discord / 微信ClawBot /
企业微信 / 钉钉 / 飞书 / Bark / 邮件 / Webhook / PushPlus，
已开的都发；没有 notify.sh 时读 `notify.conf` 兜底）。

## 功能

- 登记增删：代码 + 买入价/卖出价（至少一个）+ 可选接近百分比，
  添加时试查价，查不到不加。
- 交易时段（北京时间周一至周五 9:30-11:30、13:00-15:00）每分钟查价，
  非交易时段自动跳过；同一方向同一天只提醒一次，防刷屏。
- 行情走新浪/腾讯免 key 公开接口，哪家通走哪家。
- 价位只存本机配置目录（600），不入仓；默认关、登记为空，
  持仓价位自己填。提醒后网格单自己核对，本程序不下单。

## 成品与构建

Releases 里 `stock-watch-slim-<架构>` + `.sha256`，资产名无版本号。
架构 Linux arm64 / armv7 / amd64 / i386 / mips（mipsle 软浮点）、
Windows amd64 / arm64 / i386 / arm（.exe）、macOS darwin amd64 / arm64
（darwin 是 macOS，不是 Windows）。

```sh
sh build.sh v0.1.0 arm64   # 架构见上，windows-*/darwin-* 同理
```

## 非路由器跑法（普通 Linux / NAS / 小主机）

二进制不依赖 RuiNyanRouter，配置目录用 `-dir` 指定
（或环境变量 `STOCK_WATCH_DIR`），不指定默认路由器路径，普通机器记得带上：

```sh
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/stock-watch-slim-v0.1.0/stock-watch-slim-amd64
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/stock-watch-slim-v0.1.0/stock-watch-slim-amd64.sha256
sha256sum -c stock-watch-slim-amd64.sha256
chmod +x stock-watch-slim-amd64 && mv stock-watch-slim-amd64 stock-watch
./stock-watch -dir ~/.config/stock-watch add --code 510300 --name 沪深300ETF --buy 3.800 --sell 4.200 --near 1
./stock-watch -dir ~/.config/stock-watch enable
./stock-watch -dir ~/.config/stock-watch poll --force
./stock-watch -dir ~/.config/stock-watch results
```

定时靠 cron 调 `poll`（程序不常驻）：

```cron
* * * * * /path/stock-watch -dir ~/.config/stock-watch poll >/dev/null 2>&1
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
curl.exe -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/stock-watch-slim-v0.1.0/stock-watch-slim-windows-amd64.exe
Get-FileHash .\stock-watch-slim-windows-amd64.exe -Algorithm SHA256
Rename-Item stock-watch-slim-windows-amd64.exe stock-watch.exe
.\stock-watch.exe -dir $env:APPDATA\stock-watch status
```

其余命令与 Linux 版一致，定时用任务计划程序 `schtasks` 调 `poll`。
首次运行 SmartScreen 拦就点「更多信息 → 仍要运行」（没买代码签名证书）。

macOS（终端，Apple 芯片为例）：

```sh
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/stock-watch-slim-v0.1.0/stock-watch-slim-darwin-arm64
shasum -a 256 -c stock-watch-slim-darwin-arm64.sha256
chmod +x stock-watch-slim-darwin-arm64
xattr -d com.apple.quarantine stock-watch-slim-darwin-arm64
mv stock-watch-slim-darwin-arm64 stock-watch
./stock-watch -dir ~/.config/stock-watch status
```

其余命令与定时（cron / launchd）同 Linux 版。
