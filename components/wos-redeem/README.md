# wos-redeem（寒霜/无尽自动兑换）

寒霜启示录 + 无尽冬日自动兑换，一个 Go 二进制两款，本仓自研
（不是上游精简构建，源码就在本目录 `main.go`/`mail.go`，Apache-2.0）。
按需安装、手动/定时按卡片开关，不用可删。

## 功能

- 渠道（兑换码来源）配置列表可增减：寒霜默认五家
  WoSTools / buffbuff / GamesRadar / WhiteoutRedeem / WosTime，
  无尽默认 TapTap 官方帖。自定义源 URL 添加时试拉，解析得出码
  标「支持」、解析不出标「不支持」（保存但巡查跳过，可重测）。
  共识口径：实测源单源即认，buffbuff/GamesRadar 双源一致才认。
- 登记列表（游戏/玩家ID/区号或王国）增删；手动兑一次；
  最近结果记录；定时巡查新码自动兑换（同码 14 天内不重复兑，
  失败 1 小时后重试）。
- 邮件登记：群友发邮件到收信邮箱，主题「自动兑换登记」，正文写
  游戏/玩家ID/区号王国（两款可一封写完）；定时短连 IMAP 只扫
  未读新邮件（不常驻、间隔内不连、一次最多 20 封、只给处理过的
  登记邮件标已读），自动登记并回邮件给发件人（成功/失败原因），
  之后兑换结果也邮件回登记邮箱。收信账号可单独配，没填则复用
  RuiNyanRouter 通知邮件通道的账号推导 IMAP。路由器卡里有
  「邮件登记模板」一键 mailto（主题/正文预填）与「复制登记模板」，
  群友填昵称/玩家ID/区号王国发送即可。
- 通知复用 RuiNyanRouter 的 `notify.conf` 通道
  （webhook / telegram / pushplus 已开的都发）。

## 凭证与边界

- 玩家ID、签名密钥、收信密码只存本机配置目录
  （默认 `/data/ruinyan-router/config/extras/wos-redeem/config.json`，600），
  不入仓、不回显。寒霜签名密钥是接口固定密钥，二进制会自动从公开仓库
  justncodes/wos-giftcode 的源码解析存本机（镜像优先、直连兜底，
  `MIRRORS` 环境变量可覆盖；解析不到不覆盖已有密钥），一般不用填；
  无尽没有公开来源，密钥直接放本目录 `wjdr-sign-key.txt` 内嵌进二进制
  （无尽官方兑换接口的固定签名盐，非个人凭证），开箱能兑；
  卡片高级设置手动填可覆盖内嵌值。
- 服务端真要验证码时路由器上没 OCR，兑不了会明说并通知，
  手动去官方兑换中心兑。
- 兑换接口：寒霜 `wos-giftcode-api.centurygame.com`、
  无尽 `wjdr-giftcode-api.campfiregames.cn` 官方兑换中心接口。

## 成品与构建

Releases 里 `wos-redeem-slim-<架构>` + `.sha256`，资产名无版本号。
架构 Linux arm64 / armv7 / amd64 / i386 / mips（mipsle 软浮点）、
Windows amd64 / arm64 / i386 / arm（.exe）、macOS darwin amd64 / arm64。
本地已试编 arm64 + i386 + amd64（UPX 后约 2.0-2.3MB），
amd64 成品实测 `version`/`status`/`poll` 正常；其余架构脚本支持，
真机装包待 Release 发布后验证。

```sh
sh build.sh v0.1.0 arm64   # 架构见上，windows-*/darwin-* 同理
```

## 非路由器跑法（普通 Linux / NAS / 小主机）

二进制不依赖 RuiNyanRouter，任何能跑对应架构 Linux 的机器都能用，
配置、登记、结果都存自己指定的目录。

下载对应架构成品（Releases 里资产名无版本号，Tag 带版本）：

```sh
# 架构：amd64（x86_64 电脑/NAS）/ arm64 / armv7 / i386 / mips
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-amd64
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-amd64.sha256
sha256sum -c wos-redeem-slim-amd64.sha256
chmod +x wos-redeem-slim-amd64
mv wos-redeem-slim-amd64 wos-redeem
```

配置目录用 `-dir` 指定（或环境变量 `WOS_REDEEM_DIR`），
不指定默认是路由器路径 `/data/ruinyan-router/config/extras/wos-redeem`，
普通机器上记得带上：

```sh
./wos-redeem -dir ~/.config/wos-redeem status
./wos-redeem -dir ~/.config/wos-redeem enable --game wos
./wos-redeem -dir ~/.config/wos-redeem enable --game wjdr
./wos-redeem -dir ~/.config/wos-redeem fetch-sign-key --game wos   # 寒霜自动获取签名密钥
printf %s '签名密钥' | ./wos-redeem -dir ~/.config/wos-redeem set-sign-key --game wjdr
./wos-redeem -dir ~/.config/wos-redeem player-add --game wos --name 昵称 --id 玩家ID --kid 区号
./wos-redeem -dir ~/.config/wos-redeem player-add --game wjdr --name 昵称 --id 玩家ID --kid 王国
./wos-redeem -dir ~/.config/wos-redeem poll --game wos        # 手动巡查+兑换一次
./wos-redeem -dir ~/.config/wos-redeem redeem --game wos --code 兑换码
./wos-redeem -dir ~/.config/wos-redeem results --game wos
```

邮件登记（可选）：`mail-set` 填收信账号、`mail-set-pass` 从 stdin
读授权码、`mail-enable` 开扫信，之后定时跑 `mail-scan`。

定时：程序本身不常驻，靠 cron 每 5 分钟调一次 `poll`
（前瞻期可加密到 1 分钟），扫信同理：

```cron
*/5 * * * * /path/wos-redeem -dir ~/.config/wos-redeem poll --game wos >/dev/null 2>&1
*/5 * * * * /path/wos-redeem -dir ~/.config/wos-redeem poll --game wjdr >/dev/null 2>&1
*/5 * * * * /path/wos-redeem -dir ~/.config/wos-redeem mail-scan >/dev/null 2>&1
```

通知：非路由器没有 RuiNyanRouter 的提醒通道时结果只记本地
（`results` 可查、邮件登记的回信照常）。想要 webhook / Telegram /
PushPlus 通知，自己写一份 `notify.conf` 用 `-notify-conf` 指过去，
格式与 RuiNyanRouter 配置页生成的一致（`webhook_enabled=1`、
`webhook_url=...`、`telegram_enabled=1`、`telegram_token=...`、
`telegram_chat_id=...`、`pushplus_enabled=1`、`pushplus_token=...`），
文件权限 600。

## Windows / macOS 跑法

Windows 版四架构：`wos-redeem-slim-windows-amd64.exe`（普通电脑）、
`windows-arm64`（ARM 版 Windows）、`windows-i386`（32 位）、
`windows-arm`（32 位 ARM 老设备）。macOS 版两架构：
`wos-redeem-slim-darwin-arm64`（Apple 芯片）、`darwin-amd64`（Intel）。
都在 Releases 里，资产名无版本号、Tag 带版本，`.sha256` 同名附带。

Windows（PowerShell，amd64 为例，其余架构换文件名）：

```powershell
curl.exe -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-windows-amd64.exe
curl.exe -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-windows-amd64.exe.sha256
Get-FileHash .\wos-redeem-slim-windows-amd64.exe -Algorithm SHA256   # 与 .sha256 里对一下
Rename-Item wos-redeem-slim-windows-amd64.exe wos-redeem.exe
.\wos-redeem.exe -dir $env:APPDATA\wos-redeem status
.\wos-redeem.exe -dir $env:APPDATA\wos-redeem enable --game wos
.\wos-redeem.exe -dir $env:APPDATA\wos-redeem poll --game wos
```

登记、手动兑、邮件登记命令与上面 Linux 版一致，把 `./wos-redeem` 换成
`.\wos-redeem.exe`、`~/.config/wos-redeem` 换成 `$env:APPDATA\wos-redeem` 即可
（或设环境变量 `WOS_REDEEM_DIR` 指到配置目录，之后可省 `-dir`）。
定时用任务计划程序：`schtasks /Create /SC MINUTE /MO 5 /TN wos-redeem-poll /TR "\"%CD%\wos-redeem.exe\" -dir \"%APPDATA%\wos-redeem\" poll --game wos"`，
扫信同理再建一条 `mail-scan`。首次运行 SmartScreen 拦就点
「更多信息 → 仍要运行」（没买代码签名证书）。

macOS（终端，Apple 芯片为例，Intel 换 darwin-amd64）：

```sh
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-darwin-arm64
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/wos-redeem-slim-v0.1.0/wos-redeem-slim-darwin-arm64.sha256
shasum -a 256 -c wos-redeem-slim-darwin-arm64.sha256
chmod +x wos-redeem-slim-darwin-arm64
xattr -d com.apple.quarantine wos-redeem-slim-darwin-arm64   # 去下载隔离标记，不然 Gatekeeper 拦
mv wos-redeem-slim-darwin-arm64 wos-redeem
./wos-redeem -dir ~/.config/wos-redeem status
./wos-redeem -dir ~/.config/wos-redeem poll --game wos
```

其余命令与定时（cron / launchd）同 Linux 版。
