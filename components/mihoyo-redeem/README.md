# mihoyo-redeem

米哈游四款（原神 / 星铁 / 绝区零 / 崩坏三）自动兑换，一个二进制四款，
RuiNyanRouter 软件包按需拉取，网页四张卡分开管。

- 巡查：内置官方源（米游社官方帖 + 游戏公告 + 米游社搜索），
  自定义渠道可增减，添加时试拉判断支不支持解析。
- 登记：网页填 cookie，或发邮件登记——主题「自动兑换登记」，
  正文贴米游社 cookie，可写游戏名只登一款，不写四款都查、
  有角色的登记没角色跳过；登记结果回邮件，之后兑换结果也回登记邮箱。
- 新码自动兑换，结果记录本地，通知复用 RuiNyanRouter 提醒通道。
- cookie 只存路由器本机配置（600），不入仓、不回显。
- 智能体那边的巡查/自动兑换照常留着，两边按需求选用。

构建：`build.sh <版本> <arm64|armv7|amd64|i386|mips> [输出目录]`，
纯标准库 Go，成品直发二进制 + .sha256，资产名无版本号。

## 非路由器跑法（普通 Linux / NAS / 小主机）

二进制不依赖 RuiNyanRouter，任何能跑对应架构 Linux 的机器都能用，
配置、登记、结果都存自己指定的目录。

下载对应架构成品（Releases 里资产名无版本号，Tag 带版本）：

```sh
# 架构：amd64（x86_64 电脑/NAS）/ arm64 / armv7 / i386 / mips
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/mihoyo-redeem-slim-v0.1.0/mihoyo-redeem-slim-amd64
curl -LO https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/mihoyo-redeem-slim-v0.1.0/mihoyo-redeem-slim-amd64.sha256
sha256sum -c mihoyo-redeem-slim-amd64.sha256
chmod +x mihoyo-redeem-slim-amd64
mv mihoyo-redeem-slim-amd64 mihoyo-redeem
```

配置目录用 `-dir` 指定（或环境变量 `MIHOYO_REDEEM_DIR`），
不指定默认是路由器路径 `/data/ruinyan-router/config/extras/mihoyo-redeem`，
普通机器上记得带上：

```sh
./mihoyo-redeem -dir ~/.config/mihoyo-redeem status
./mihoyo-redeem -dir ~/.config/mihoyo-redeem enable --game genshin
printf %s '米游社cookie' | ./mihoyo-redeem -dir ~/.config/mihoyo-redeem cookie-add --name 昵称
./mihoyo-redeem -dir ~/.config/mihoyo-redeem poll --game genshin   # 手动巡查+兑换一次
./mihoyo-redeem -dir ~/.config/mihoyo-redeem redeem --game genshin --code 兑换码
./mihoyo-redeem -dir ~/.config/mihoyo-redeem results
```

`--game` 取值 genshin（原神）/ starrail（星铁）/ zzz（绝区零）/
bh3（崩坏三）；`cookie-add` 不带 `--game` 四款都查、有角色的登记。
邮件登记（可选）：`mail-set` 填收信账号、`mail-set-pass` 从 stdin
读授权码、`mail-enable` 开扫信，之后定时跑 `mail-scan`。

定时：程序本身不常驻，靠 cron 每 5 分钟调一次 `poll`
（前瞻期可加密到 1 分钟），扫信同理：

```cron
*/5 * * * * /path/mihoyo-redeem -dir ~/.config/mihoyo-redeem poll --game genshin >/dev/null 2>&1
*/5 * * * * /path/mihoyo-redeem -dir ~/.config/mihoyo-redeem mail-scan >/dev/null 2>&1
```

通知：非路由器没有 RuiNyanRouter 的提醒通道时结果只记本地
（`results` 可查、邮件登记的回信照常）。想要 webhook / Telegram /
PushPlus 通知，自己写一份 `notify.conf` 用 `-notify-conf` 指过去，
格式与 RuiNyanRouter 配置页生成的一致（`webhook_enabled=1`、
`webhook_url=...`、`telegram_enabled=1`、`telegram_token=...`、
`telegram_chat_id=...`、`pushplus_enabled=1`、`pushplus_token=...`），
文件权限 600。
