// subscribe-watch：订阅巡检（GitHub/Gitee Release、RSS/Atom、网页变化），
// 有更新走 RuiNyanRouter 提醒通道通知（notify.sh 十一渠道优先，
// notify.conf 兜底）。默认关，首次巡查只建基线不通知，防一开就刷屏。
// 纯标准库单二进制，路由器/普通 Linux/NAS/Windows/macOS 都能跑。
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var version = "v0.1.0"
var dir, notifyConf string

const browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

type Item struct {
	Name      string `json:"name"`
	URL       string `json:"url"`
	Kind      string `json:"kind"` // github|gitee|feed|page
	Last      string `json:"last,omitempty"`
	LastTitle string `json:"last_title,omitempty"`
	LastCheck string `json:"last_check,omitempty"`
	LastError string `json:"last_error,omitempty"`
}

type Config struct {
	Enabled  bool   `json:"enabled"`
	Interval int    `json:"interval_min"`
	LastPoll int64  `json:"last_poll,omitempty"`
	Items    []Item `json:"items"`
}

func cfgPath() string { return filepath.Join(dir, "config.json") }

func load() *Config {
	c := &Config{Interval: 30}
	if b, err := os.ReadFile(cfgPath()); err == nil {
		json.Unmarshal(b, c)
	}
	if c.Interval <= 0 {
		c.Interval = 30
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

func fetch(u string) ([]byte, error) {
	req, err := http.NewRequest("GET", u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", browserUA)
	req.Header.Set("Accept", "application/json, application/rss+xml, application/atom+xml, text/html;q=0.8")
	c := &http.Client{Timeout: 25 * time.Second}
	resp, err := c.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if resp.StatusCode/100 != 2 {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return b, err
}

var repoRe = regexp.MustCompile(`^(?:https?://)?(github\.com|gitee\.com)/([^/\s]+)/([^/\s#?]+)`)

func detectKind(u string) string {
	if m := repoRe.FindStringSubmatch(strings.TrimSpace(u)); m != nil {
		if m[1] == "github.com" {
			return "github"
		}
		return "gitee"
	}
	l := strings.ToLower(u)
	if strings.Contains(l, "rss") || strings.Contains(l, "atom") ||
		strings.Contains(l, "feed") || strings.HasSuffix(l, ".xml") {
		return "feed"
	}
	return "page"
}

// checkOne 拉一次，返回 (标识, 标题, 链接, err)。标识变了就是有更新。
func checkOne(it *Item) (string, string, string, error) {
	switch it.Kind {
	case "github", "gitee":
		m := repoRe.FindStringSubmatch(strings.TrimSpace(it.URL))
		if m == nil {
			return "", "", "", fmt.Errorf("仓库地址认不出：%s", it.URL)
		}
		owner, repo := m[2], strings.TrimSuffix(m[3], ".git")
		var api string
		if it.Kind == "github" {
			api = "https://api.github.com/repos/" + owner + "/" + repo + "/releases/latest"
		} else {
			api = "https://gitee.com/api/v5/repos/" + owner + "/" + repo + "/releases/latest"
		}
		b, err := fetch(api)
		if err != nil {
			// 没 Release 的仓库退到最新 tag
			if it.Kind == "github" {
				b, err = fetch("https://api.github.com/repos/" + owner + "/" + repo + "/tags?per_page=1")
				if err == nil {
					var tags []struct {
						Name string `json:"name"`
					}
					if json.Unmarshal(b, &tags) == nil && len(tags) > 0 {
						return "tag:" + tags[0].Name, tags[0].Name,
							"https://github.com/" + owner + "/" + repo + "/releases", nil
					}
					return "", "", "", fmt.Errorf("没 Release 也没 tag")
				}
			}
			return "", "", "", err
		}
		var rel struct {
			TagName string `json:"tag_name"`
			Name    string `json:"name"`
			HTMLURL string `json:"html_url"`
		}
		if err := json.Unmarshal(b, &rel); err != nil || rel.TagName == "" {
			return "", "", "", fmt.Errorf("Release 解析不出 tag")
		}
		title := rel.Name
		if title == "" {
			title = rel.TagName
		}
		link := rel.HTMLURL
		if link == "" {
			link = "https://" + m[1] + "/" + owner + "/" + repo + "/releases"
		}
		return "rel:" + rel.TagName, title, link, nil
	case "feed":
		b, err := fetch(it.URL)
		if err != nil {
			return "", "", "", err
		}
		return parseFeed(b)
	default: // page：正文哈希变了算更新
		b, err := fetch(it.URL)
		if err != nil {
			return "", "", "", err
		}
		h := sha256.Sum256(b)
		return "sha:" + hex.EncodeToString(h[:8]), "页面有变化", it.URL, nil
	}
}

var (
	itemRe  = regexp.MustCompile(`(?s)<(?:item|entry)[\s>].*?</(?:item|entry)>`)
	titleRe = regexp.MustCompile(`(?s)<title[^>]*>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</title>`)
	linkRe  = regexp.MustCompile(`<link[^>]*href="([^"]+)"|<link>([^<]+)</link>`)
	guidRe  = regexp.MustCompile(`(?s)<(?:guid|id)[^>]*>(.*?)</(?:guid|id)>`)
)

func parseFeed(b []byte) (string, string, string, error) {
	m := itemRe.Find(b)
	if m == nil {
		// 不是 feed 就按页面哈希兜底
		h := sha256.Sum256(b)
		return "sha:" + hex.EncodeToString(h[:8]), "内容有变化", "", nil
	}
	title, link, guid := "", "", ""
	if t := titleRe.FindSubmatch(m); t != nil {
		title = strings.TrimSpace(string(t[1]))
	}
	if l := linkRe.FindSubmatch(m); l != nil {
		link = string(l[1])
		if link == "" {
			link = strings.TrimSpace(string(l[2]))
		}
	}
	if g := guidRe.FindSubmatch(m); g != nil {
		guid = strings.TrimSpace(string(g[1]))
	}
	id := guid
	if id == "" {
		id = link
	}
	if id == "" {
		id = title
	}
	if id == "" {
		return "", "", "", fmt.Errorf("feed 解析不出条目")
	}
	return "feed:" + id, title, link, nil
}

func poll(c *Config, force bool) {
	now := time.Now()
	if !force && c.LastPoll > 0 &&
		now.Unix()-c.LastPoll < int64(c.Interval)*60 {
		fmt.Printf("距上次巡查不到 %d 分钟，跳过（--force 强制）。\n", c.Interval)
		return
	}
	c.LastPoll = now.Unix()
	if len(c.Items) == 0 {
		fmt.Println("还没订阅：add --name 名字 --url 地址 先加。")
		save(c)
		return
	}
	for i := range c.Items {
		it := &c.Items[i]
		id, title, link, err := checkOne(it)
		it.LastCheck = now.Format("2006-01-02 15:04")
		if err != nil {
			it.LastError = err.Error()
			fmt.Printf("%s 巡查失败：%v\n", it.Name, err)
			continue
		}
		it.LastError = ""
		switch {
		case it.Last == "":
			it.Last, it.LastTitle = id, title
			fmt.Printf("%s 基线已记：%s（首次不通知）\n", it.Name, title)
		case id != it.Last:
			old := it.LastTitle
			it.Last, it.LastTitle = id, title
			msg := fmt.Sprintf("%s 有更新：%s（上次 %s）", it.Name, title, old)
			if link != "" {
				msg += "\n" + link
			}
			fmt.Println(msg)
			for _, n := range notify("订阅更新："+it.Name, msg) {
				fmt.Println(" ", n)
			}
			logResult(msg)
		default:
			fmt.Printf("%s 无更新（%s）\n", it.Name, title)
		}
	}
	save(c)
}

func status(c *Config) {
	fmt.Printf("subscribe-watch %s\n", version)
	fmt.Printf("enabled=%v interval=%d分钟 订阅=%d\n", c.Enabled, c.Interval, len(c.Items))
	for _, it := range c.Items {
		line := fmt.Sprintf("- %s [%s] %s 最新=%s 上次巡查=%s",
			it.Name, it.Kind, it.URL, it.LastTitle, it.LastCheck)
		if it.LastError != "" {
			line += " 错误=" + it.LastError
		}
		fmt.Println(line)
	}
	if len(c.Items) == 0 {
		fmt.Println("还没订阅。GitHub/Gitee 仓库地址、RSS/Atom、普通网页都能订。")
	}
}

func results(n int) {
	b, err := os.ReadFile(filepath.Join(dir, "results.jsonl"))
	if err != nil || len(b) == 0 {
		fmt.Println("暂无更新记录。")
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
	fmt.Println(`用法: subscribe-watch [-dir 配置目录] [-notify-conf notify.conf路径] <命令>
  status                     状态与订阅列表
  enable|disable             开关定时巡查（默认关）
  poll [--force]             巡查一次（cron tick 调，间隔内跳过）
  add --name 名 --url 地址   加订阅并试拉建基线（GitHub/Gitee仓库/RSS/网页）
  remove --name 名           删订阅
  set-interval --min 分钟    巡查间隔（默认30）
  results [-n 10]            最近更新记录
  notify-test                测通知通道
  version`)
}

func main() {
	args := os.Args[1:]
	dir = os.Getenv("SUBSCRIBE_WATCH_DIR")
	if dir == "" {
		dir = "/data/ruinyan-router/config/extras/subscribe-watch"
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
		fmt.Println("subscribe-watch", version)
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
		fmt.Println("订阅巡查已启用。")
	case "disable":
		c.Enabled = false
		save(c)
		fmt.Println("订阅巡查已关闭。")
	case "poll", "tick":
		if cmd == "tick" && !c.Enabled {
			fmt.Println("subscribe-watch 默认关/未启用，跳过 tick。")
			return
		}
		poll(c, opt["force"] == "1")
	case "add":
		name, u := opt["name"], opt["url"]
		if name == "" || u == "" {
			fmt.Fprintln(os.Stderr, "要 --name 名 --url 地址")
			os.Exit(2)
		}
		if _, err := url.Parse(u); err != nil {
			fmt.Fprintln(os.Stderr, "地址不对：", err)
			os.Exit(2)
		}
		it := Item{Name: name, URL: u, Kind: detectKind(u)}
		id, title, _, err := checkOne(&it)
		if err != nil {
			fmt.Fprintf(os.Stderr, "试拉失败没加上：%v\n", err)
			os.Exit(1)
		}
		it.Last, it.LastTitle = id, title
		it.LastCheck = time.Now().Format("2006-01-02 15:04")
		replaced := false
		for i := range c.Items {
			if c.Items[i].Name == name {
				c.Items[i] = it
				replaced = true
			}
		}
		if !replaced {
			c.Items = append(c.Items, it)
		}
		save(c)
		fmt.Printf("已订阅 %s [%s]，当前最新：%s（基线已记，有更新才通知）\n",
			name, it.Kind, title)
	case "remove":
		name := opt["name"]
		kept := c.Items[:0]
		found := false
		for _, it := range c.Items {
			if it.Name == name {
				found = true
				continue
			}
			kept = append(kept, it)
		}
		c.Items = kept
		save(c)
		if found {
			fmt.Println("已删订阅", name)
		} else {
			fmt.Println("没这个订阅：", name)
		}
	case "set-interval":
		var m int
		fmt.Sscan(opt["min"], &m)
		if m < 5 {
			fmt.Fprintln(os.Stderr, "间隔至少 5 分钟")
			os.Exit(2)
		}
		c.Interval = m
		save(c)
		fmt.Printf("巡查间隔改成 %d 分钟。\n", m)
	case "results":
		n := 10
		fmt.Sscan(opt["n"], &n)
		results(n)
	case "notify-test":
		for _, s := range notify("订阅巡查通知测试", "subscribe-watch 通知通道测试。") {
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
