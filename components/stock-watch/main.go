// stock-watch：股票盯盘提醒（A股/ETF 网格价位），到价走
// RuiNyanRouter 提醒通道通知（notify.sh 十一渠道优先，notify.conf 兜底）。
// 只提醒、不下单、不碰交易账号。默认关、登记为空，持仓价位自己填
// 只存本机 600。纯标准库单二进制，路由器/普通 Linux/NAS/Windows/macOS 都能跑。
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

var version = "v0.1.0"
var dir, notifyConf string

const browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

type Rule struct {
	Code     string  `json:"code"` // 6位代码
	Name     string  `json:"name,omitempty"`
	Buy      float64 `json:"buy,omitempty"`  // 跌到/跌破提醒
	Sell     float64 `json:"sell,omitempty"` // 涨到/涨破提醒
	NearPct  float64 `json:"near_pct,omitempty"`
	Last     float64 `json:"last,omitempty"`
	LastTime string  `json:"last_time,omitempty"`
	BuyDay   string  `json:"buy_day,omitempty"`
	SellDay  string  `json:"sell_day,omitempty"`
	NearDay  string  `json:"near_day,omitempty"`
}

type Config struct {
	Enabled  bool   `json:"enabled"`
	LastPoll int64  `json:"last_poll,omitempty"`
	Rules    []Rule `json:"rules"`
}

func cfgPath() string { return filepath.Join(dir, "config.json") }

func load() *Config {
	c := &Config{}
	if b, err := os.ReadFile(cfgPath()); err == nil {
		json.Unmarshal(b, c)
	}
	return c
}

func save(c *Config) error {
	os.MkdirAll(dir, 0o700)
	b, _ := json.MarshalIndent(c, "", " ")
	tmp := cfgPath() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	os.Remove(cfgPath()) // Windows Rename 不覆盖
	if err := os.Rename(tmp, cfgPath()); err != nil {
		return err
	}
	os.Chmod(cfgPath(), 0o600)
	return nil
}

func logResult(line string) {
	os.MkdirAll(dir, 0o700)
	f, err := os.OpenFile(filepath.Join(dir, "results.jsonl"),
		os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	b, _ := json.Marshal(map[string]string{
		"time": time.Now().Format("2006-01-02 15:04:05"), "text": line})
	f.Write(append(b, '\n'))
}

// symbol 代码加市场前缀：5/6/9 沪（含沪市ETF），0/1/2/3 深，4/8 北；已带前缀原样。
func symbol(code string) string {
	code = strings.ToLower(strings.TrimSpace(code))
	if strings.HasPrefix(code, "sh") || strings.HasPrefix(code, "sz") ||
		strings.HasPrefix(code, "bj") {
		return code
	}
	switch code[0] {
	case '5', '6', '9':
		return "sh" + code
	case '4', '8':
		return "bj" + code
	default:
		return "sz" + code
	}
}

func bareCode(code string) string {
	s := symbol(code)
	return s[2:]
}

// parseQuote 解析腾讯行情 v_sh600519="1~名称~代码~现价~昨收~...~涨跌幅~..."，
// 名称是 GBK 不解码（用登记名/代码），只取 ASCII 数字字段。
func parseQuote(body string) (price, pct float64, err error) {
	i := strings.Index(body, "\"")
	j := strings.LastIndex(body, "\"")
	if i < 0 || j <= i {
		return 0, 0, fmt.Errorf("行情解析不出")
	}
	f := strings.Split(body[i+1:j], "~")
	if len(f) < 5 {
		return 0, 0, fmt.Errorf("行情字段不够")
	}
	price, err = strconv.ParseFloat(f[3], 64)
	if err != nil || price <= 0 {
		return 0, 0, fmt.Errorf("现价解析不出（停牌？）")
	}
	if len(f) > 32 {
		pct, _ = strconv.ParseFloat(f[32], 64)
	}
	return price, pct, nil
}

// parseSina 解析新浪行情 var hq_str_sh510300="名称,今开,昨收,现价,..."。
func parseSina(body string) (price, pct float64, err error) {
	i := strings.Index(body, "\"")
	j := strings.LastIndex(body, "\"")
	if i < 0 || j <= i {
		return 0, 0, fmt.Errorf("行情解析不出")
	}
	f := strings.Split(body[i+1:j], ",")
	if len(f) < 4 {
		return 0, 0, fmt.Errorf("行情字段不够")
	}
	price, err = strconv.ParseFloat(f[3], 64)
	if err != nil || price <= 0 {
		return 0, 0, fmt.Errorf("现价解析不出（停牌？）")
	}
	if prev, e := strconv.ParseFloat(f[2], 64); e == nil && prev > 0 {
		pct = (price - prev) / prev * 100
	}
	return price, pct, nil
}

func fetchURL(u, referer string) (string, error) {
	req, _ := http.NewRequest("GET", u, nil)
	req.Header.Set("User-Agent", browserUA)
	req.Header.Set("Referer", referer)
	c := &http.Client{Timeout: 15 * time.Second}
	resp, err := c.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return string(b), nil
}

// fetchQuote 新浪为主、腾讯兜底（两家免 key 公开行情，哪家通走哪家）。
func fetchQuote(code string) (float64, float64, error) {
	sym := symbol(code)
	body, err := fetchURL("https://hq.sinajs.cn/list="+sym,
		"https://finance.sina.com.cn/")
	if err == nil {
		if price, pct, e := parseSina(body); e == nil {
			return price, pct, nil
		} else {
			err = e
		}
	}
	body2, err2 := fetchURL("https://qt.gtimg.cn/q="+sym, "https://gu.qq.com/")
	if err2 != nil {
		return 0, 0, err
	}
	return parseQuote(body2)
}

// tradingNow A股交易时段（北京时间固定 UTC+8，不依赖路由器时区）。
func tradingNow(t time.Time) bool {
	cst := t.UTC().Add(8 * time.Hour)
	wd := cst.Weekday()
	if wd == time.Saturday || wd == time.Sunday {
		return false
	}
	m := cst.Hour()*60 + cst.Minute()
	return (m >= 9*60+30 && m <= 11*60+30) || (m >= 13*60 && m <= 15*60)
}

func cstDay(t time.Time) string {
	return t.UTC().Add(8 * time.Hour).Format("2006-01-02")
}

func displayName(r *Rule) string {
	if r.Name != "" {
		return r.Name + "(" + r.Code + ")"
	}
	return r.Code
}

// evalRule 判断一条规则该不该提醒，返回提醒文案（空=不提醒）。
// 同一方向同一天只提醒一次，防每分钟刷屏。
func evalRule(r *Rule, price, pct float64, day string) string {
	name := displayName(r)
	if r.Buy > 0 && price <= r.Buy && r.BuyDay != day {
		r.BuyDay = day
		return fmt.Sprintf("%s 现价 %.3f（%+.2f%%），到买入价 %.3f。只提醒不下单，网格单自己核对。",
			name, price, pct, r.Buy)
	}
	if r.Sell > 0 && price >= r.Sell && r.SellDay != day {
		r.SellDay = day
		return fmt.Sprintf("%s 现价 %.3f（%+.2f%%），到卖出价 %.3f。只提醒不下单，网格单自己核对。",
			name, price, pct, r.Sell)
	}
	if r.NearPct > 0 && r.NearDay != day {
		if r.Buy > 0 && price > r.Buy && price <= r.Buy*(1+r.NearPct/100) {
			r.NearDay = day
			return fmt.Sprintf("%s 现价 %.3f（%+.2f%%），接近买入价 %.3f（%.1f%%内）。",
				name, price, pct, r.Buy, r.NearPct)
		}
		if r.Sell > 0 && price < r.Sell && price >= r.Sell*(1-r.NearPct/100) {
			r.NearDay = day
			return fmt.Sprintf("%s 现价 %.3f（%+.2f%%），接近卖出价 %.3f（%.1f%%内）。",
				name, price, pct, r.Sell, r.NearPct)
		}
	}
	return ""
}

func poll(c *Config, force bool) {
	now := time.Now()
	if !force && !tradingNow(now) {
		fmt.Println("非交易时段，跳过盯盘（--force 强制查一次）。")
		return
	}
	if !force && c.LastPoll > 0 && now.Unix()-c.LastPoll < 50 {
		fmt.Println("距上次查价不到 1 分钟，跳过。")
		return
	}
	c.LastPoll = now.Unix()
	if len(c.Rules) == 0 {
		fmt.Println("还没登记：add --code 代码 --buy 买入价 --sell 卖出价 先加。")
		save(c)
		return
	}
	day := cstDay(now)
	for i := range c.Rules {
		r := &c.Rules[i]
		price, pct, err := fetchQuote(r.Code)
		if err != nil {
			fmt.Printf("%s 查价失败：%v\n", displayName(r), err)
			continue
		}
		r.Last = price
		r.LastTime = now.Format("15:04")
		fmt.Printf("%s 现价 %.3f（%+.2f%%）买=%.3f 卖=%.3f\n",
			displayName(r), price, pct, r.Buy, r.Sell)
		if msg := evalRule(r, price, pct, day); msg != "" {
			for _, n := range notify("股票盯盘："+displayName(r), msg) {
				fmt.Println(" ", n)
			}
			logResult(msg)
		}
	}
	save(c)
}

func status(c *Config) {
	fmt.Printf("stock-watch %s（只提醒不下单）\n", version)
	fmt.Printf("enabled=%v 登记=%d 交易时段=%v\n", c.Enabled, len(c.Rules), tradingNow(time.Now()))
	for _, r := range c.Rules {
		fmt.Printf("- %s 买=%.3f 卖=%.3f 接近=%.1f%% 现价=%.3f %s\n",
			displayName(&r), r.Buy, r.Sell, r.NearPct, r.Last, r.LastTime)
	}
	if len(c.Rules) == 0 {
		fmt.Println("还没登记。价位自己填，只存本机。")
	}
}

func results(n int) {
	b, err := os.ReadFile(filepath.Join(dir, "results.jsonl"))
	if err != nil || len(b) == 0 {
		fmt.Println("暂无提醒记录。")
		return
	}
	lines := strings.Split(strings.TrimSpace(string(b)), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	for _, l := range lines {
		var r map[string]string
		if json.Unmarshal([]byte(l), &r) == nil {
			fmt.Println(r["time"], r["text"])
		}
	}
}

func usage() {
	fmt.Println(`用法: stock-watch [-dir 配置目录] [-notify-conf notify.conf路径] <命令>
  status                     状态与登记列表
  enable|disable             开关盯盘（默认关，交易时段每分钟查）
  poll [--force]             查价一次（cron tick 调，非交易时段跳过）
  add --code 代码 [--name 名] [--buy 买入价] [--sell 卖出价] [--near 接近百分比]
  remove --code 代码         删登记
  results [-n 10]            最近提醒记录
  notify-test                测通知通道
  version
只提醒不下单，价位只存本机 600。`)
}

func main() {
	args := os.Args[1:]
	dir = os.Getenv("STOCK_WATCH_DIR")
	if dir == "" {
		dir = "/data/ruinyan-router/config/extras/stock-watch"
	}
	notifyConf = os.Getenv("NOTIFY_CONF")
	if notifyConf == "" {
		notifyConf = "/data/ruinyan-router/config/notify.conf"
	}
	for len(args) >= 2 && (args[0] == "-dir" || args[0] == "-notify-conf") {
		if args[0] == "-dir" {
			dir = args[1]
		} else {
			notifyConf = args[1]
		}
		args = args[2:]
	}
	if len(args) == 0 {
		usage()
		os.Exit(2)
	}
	cmd, rest := args[0], args[1:]
	opt := map[string]string{}
	for i := 0; i < len(rest); i++ {
		if strings.HasPrefix(rest[i], "--") && i+1 < len(rest) &&
			!strings.HasPrefix(rest[i+1], "--") {
			opt[strings.TrimPrefix(rest[i], "--")] = rest[i+1]
			i++
		} else if strings.HasPrefix(rest[i], "--") {
			opt[strings.TrimPrefix(rest[i], "--")] = "1"
		}
	}
	if cmd == "version" {
		fmt.Println("stock-watch", version)
		return
	}
	if cmd == "help" || cmd == "-h" || cmd == "--help" {
		usage()
		return
	}
	unlock := lock()
	defer unlock()
	c := load()
	switch cmd {
	case "status", "list":
		status(c)
	case "enable":
		c.Enabled = true
		save(c)
		fmt.Println("股票盯盘已启用（交易时段每分钟查，只提醒不下单）。")
	case "disable":
		c.Enabled = false
		save(c)
		fmt.Println("股票盯盘已关闭。")
	case "poll", "tick":
		if cmd == "tick" && !c.Enabled {
			fmt.Println("stock-watch 默认关/未启用，跳过 tick。")
			return
		}
		poll(c, opt["force"] == "1")
	case "add":
		code := bareCode(opt["code"])
		if len(code) != 6 {
			fmt.Fprintln(os.Stderr, "要 --code 6位股票/ETF代码")
			os.Exit(2)
		}
		r := Rule{Code: code, Name: opt["name"]}
		r.Buy, _ = strconv.ParseFloat(opt["buy"], 64)
		r.Sell, _ = strconv.ParseFloat(opt["sell"], 64)
		r.NearPct, _ = strconv.ParseFloat(opt["near"], 64)
		if r.Buy <= 0 && r.Sell <= 0 {
			fmt.Fprintln(os.Stderr, "买入价/卖出价至少填一个")
			os.Exit(2)
		}
		price, pct, err := fetchQuote(code)
		if err != nil {
			fmt.Fprintf(os.Stderr, "试查价失败没加上：%v\n", err)
			os.Exit(1)
		}
		r.Last = price
		r.LastTime = time.Now().Format("15:04")
		replaced := false
		for i := range c.Rules {
			if c.Rules[i].Code == code {
				// 同代码更新价位，保留当天已提醒标记防重复刷
				r.BuyDay, r.SellDay, r.NearDay =
					c.Rules[i].BuyDay, c.Rules[i].SellDay, c.Rules[i].NearDay
				c.Rules[i] = r
				replaced = true
			}
		}
		if !replaced {
			c.Rules = append(c.Rules, r)
		}
		save(c)
		fmt.Printf("已登记 %s 现价 %.3f（%+.2f%%）买=%.3f 卖=%.3f（只提醒不下单）\n",
			displayName(&r), price, pct, r.Buy, r.Sell)
	case "remove":
		code := bareCode(opt["code"])
		kept := c.Rules[:0]
		found := false
		for _, r := range c.Rules {
			if r.Code == code {
				found = true
				continue
			}
			kept = append(kept, r)
		}
		c.Rules = kept
		save(c)
		if found {
			fmt.Println("已删登记", code)
		} else {
			fmt.Println("没这个登记：", code)
		}
	case "results":
		n := 10
		fmt.Sscan(opt["n"], &n)
		results(n)
	case "notify-test":
		for _, s := range notify("股票盯盘通知测试", "stock-watch 通知通道测试。") {
			fmt.Println(s)
		}
	default:
		fmt.Fprintln(os.Stderr, "未知命令：", cmd)
		usage()
		os.Exit(2)
	}
}

// ---------- 通知（notify.sh 优先，notify.conf 兜底） ----------

func readKV(path string) map[string]string {
	kv := map[string]string{}
	b, err := os.ReadFile(path)
	if err != nil {
		return kv
	}
	for _, line := range strings.Split(string(b), "\n") {
		if i := strings.Index(line, "="); i > 0 {
			kv[strings.TrimSpace(line[:i])] = strings.TrimSpace(line[i+1:])
		}
	}
	return kv
}

func notify(title, content string) []string {
	for _, cand := range []string{
		os.Getenv("NOTIFY_SH"),
		"/data/ruinyan-router/web-ui/notify.sh",
		"/data/ruinyan-router/tools/web-ui/notify.sh",
	} {
		if cand == "" {
			continue
		}
		if _, err := os.Stat(cand); err == nil {
			out, err := exec.Command("sh", cand, title, content).CombinedOutput()
			note := strings.TrimSpace(string(out))
			if err != nil {
				return []string{"notify.sh 通知失败：" + note}
			}
			if note == "" {
				note = "已走提醒通道通知"
			}
			return []string{note}
		}
	}
	kv := readKV(notifyConf)
	var notes []string
	post := func(u, ctype string, body []byte) error {
		req, err := http.NewRequest("POST", u, strings.NewReader(string(body)))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", ctype)
		req.Header.Set("User-Agent", browserUA)
		c := &http.Client{Timeout: 15 * time.Second}
		resp, err := c.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		io.Copy(io.Discard, io.LimitReader(resp.Body, 1<<20))
		if resp.StatusCode/100 != 2 {
			return fmt.Errorf("HTTP %d", resp.StatusCode)
		}
		return nil
	}
	if kv["webhook_enabled"] == "1" && kv["webhook_url"] != "" {
		b, _ := json.Marshal(map[string]string{"title": title, "content": content, "source": "RuiNyanRouter"})
		if err := post(kv["webhook_url"], "application/json", b); err != nil {
			notes = append(notes, "webhook 通知失败："+err.Error())
		} else {
			notes = append(notes, "webhook 已通知")
		}
	}
	if kv["telegram_enabled"] == "1" && kv["telegram_bot_token"] != "" && kv["telegram_chat_id"] != "" {
		form := url.Values{"chat_id": {kv["telegram_chat_id"]}, "text": {title + "\n" + content}}
		u := "https://api.telegram.org/bot" + kv["telegram_bot_token"] + "/sendMessage"
		if err := post(u, "application/x-www-form-urlencoded", []byte(form.Encode())); err != nil {
			notes = append(notes, "telegram 通知失败："+err.Error())
		} else {
			notes = append(notes, "telegram 已通知")
		}
	}
	if kv["pushplus_enabled"] == "1" && kv["pushplus_token"] != "" {
		b, _ := json.Marshal(map[string]string{"token": kv["pushplus_token"], "title": title, "content": content})
		if err := post("https://www.pushplus.plus/send", "application/json", b); err != nil {
			notes = append(notes, "pushplus 通知失败："+err.Error())
		} else {
			notes = append(notes, "pushplus 已通知")
		}
	}
	if len(notes) == 0 {
		notes = append(notes, "通知通道没开/没配（配置页提醒通道里配），结果只记本地")
	}
	return notes
}
