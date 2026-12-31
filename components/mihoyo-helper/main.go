// mihoyo-helper：米哈游四款（原神/星铁/绝区零/崩坏三）自动兑换+
// 米游社每日签到，一个二进制四款。巡查内置官方源（米游社官方帖+
// 游戏公告+米游社搜索）与自定义渠道 -> 新码自动给登记账号兑换；
// 签到与兑换共用登记 cookie。结果记录+通知
// （复用 RuiNyanRouter notify.sh / notify.conf 提醒通道）。
// cookie 只存本机配置目录（600），不入仓、不回显、不进日志。
package main

import (
	"crypto/md5"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var version = "dev"

type gameInfo struct {
	Name, Biz, API, Ann string
	Gids                int
	MysUID              int64
	ActID, SignGame     string // 米游社签到活动 id 与 x-rpc-signgame
	SignBase            string
}

var gameInfos = map[string]gameInfo{
	"genshin":  {"原神", "hk4e_cn", "https://hk4e-api.mihoyo.com/common/apicdkey/api/webExchangeCdkey", "https://hk4e-api.mihoyo.com/common/hk4e_cn/announcement/api/getAnnContent?game=hk4e&game_biz=hk4e_cn&lang=zh-cn&bundle_id=hk4e_cn&platform=pc&region=cn_gf01&level=60&uid=100000001", 2, 75276539, "e202311201442471", "hk4e", "https://api-takumi.mihoyo.com/event/luna"},
	"starrail": {"星铁", "hkrpg_cn", "https://api-takumi.mihoyo.com/common/apicdkey/api/webExchangeCdkey", "https://hkrpg-api.mihoyo.com/common/hkrpg_cn/announcement/api/getAnnContent?game=hkrpg&game_biz=hkrpg_cn&lang=zh-cn&bundle_id=hkrpg_cn&platform=pc&region=prod_gf_cn&level=70&uid=100000001", 6, 288909600, "e202304121516551", "hkrpg", "https://api-takumi.mihoyo.com/event/luna"},
	"zzz":      {"绝区零", "nap_cn", "https://api-takumi.mihoyo.com/common/apicdkey/api/webExchangeCdkey", "https://announcement-api.mihoyo.com/common/nap_cn/announcement/api/getAnnContent?game=nap&game_biz=nap_cn&lang=zh-cn&bundle_id=nap_cn&platform=pc&region=prod_gf_cn&level=60&uid=100000001", 8, 152039148, "e202406242138391", "zzz", "https://act-nap-api.mihoyo.com/event/luna/zzz"},
	"bh3":      {"崩坏三", "bh3_cn", "https://api-takumi.mihoyo.com/common/apicdkey/api/webExchangeCdkey", "https://announcement-api.mihoyo.com/common/bh3_cn/announcement/api/getAnnContent?game=bh3&game_biz=bh3_cn&lang=zh-cn&bundle_id=bh3_cn&platform=pc&region=ios01&level=80&uid=100000001", 1, 73565430, "e202306201626331", "bh3", "https://api-takumi.mihoyo.com/event/luna"},
}

var gameOrder = []string{"genshin", "starrail", "zzz", "bh3"}

var gameAliases = map[string]string{
	"原神": "genshin", "genshin": "genshin", "hk4e": "genshin",
	"星铁": "starrail", "崩坏星穹铁道": "starrail", "崩坏：星穹铁道": "starrail",
	"starrail": "starrail", "hkrpg": "starrail",
	"绝区零": "zzz", "zzz": "zzz", "nap": "zzz",
	"崩坏三": "bh3", "崩坏3": "bh3", "崩三": "bh3", "bh3": "bh3",
}

func gameName(g string) string {
	if gi, ok := gameInfos[g]; ok {
		return gi.Name
	}
	return g
}

type Source struct {
	Name      string `json:"name"`
	URL       string `json:"url"`
	Kind      string `json:"kind"` // mys-official/ann/mys-search/custom
	Supported bool   `json:"supported"`
	CheckedAt string `json:"checked_at,omitempty"`
	Note      string `json:"note,omitempty"`
}

type Player struct {
	Name     string            `json:"name"` // 游戏昵称（查角色带回）或登记名
	UID      string            `json:"uid"`
	Region   string            `json:"region"`
	Email    string            `json:"email,omitempty"`
	Cookie   map[string]string `json:"cookie,omitempty"`
	Nickname string            `json:"nickname,omitempty"`
}

type GameCfg struct {
	Enabled    bool     `json:"enabled"`
	Signin     bool     `json:"signin,omitempty"`      // 每日签到开关（默认关）
	LastSignin string   `json:"last_signin,omitempty"` // 上次签到日期，tick 防同日重复
	Sources    []Source `json:"sources"`
	Players    []Player `json:"players"`
}

type Seen struct {
	At   int64 `json:"at"`
	Done bool  `json:"done"`
}

type Config struct {
	Games map[string]*GameCfg        `json:"games"`
	Seen  map[string]map[string]Seen `json:"seen"`
	Mail  MailCfg                    `json:"mail"`
}

type Result struct {
	At     string `json:"at"`
	Game   string `json:"game"`
	Code   string `json:"code"`
	Name   string `json:"name"`
	IDTail string `json:"id_tail"`
	Status string `json:"status"`
	Detail string `json:"detail"`
}

var (
	dir        string
	notifyConf string
	client     = &http.Client{Timeout: 30 * time.Second}
)

func defaultSources(g string) []Source {
	gi := gameInfos[g]
	return []Source{
		{Name: "米游社官方帖", Kind: "mys-official", Supported: true,
			URL: fmt.Sprintf("https://bbs-api.miyoushe.com/post/wapi/userPost?uid=%d&size=10", gi.MysUID)},
		{Name: "游戏公告", Kind: "ann", Supported: true, URL: gi.Ann},
		{Name: "米游社搜索", Kind: "mys-search", Supported: true,
			URL: fmt.Sprintf("https://bbs-api.miyoushe.com/post/wapi/searchPosts?keyword=%%E5%%85%%91%%E6%%8D%%A2%%E7%%A0%%81&gids=%d&size=10", gi.Gids)},
	}
}

func defaults() *Config {
	c := &Config{Games: map[string]*GameCfg{}, Seen: map[string]map[string]Seen{}}
	for _, g := range gameOrder {
		c.Games[g] = &GameCfg{Sources: defaultSources(g)}
	}
	return c
}

func cfgPath() string { return filepath.Join(dir, "config.json") }

func loadCfg() (*Config, error) {
	b, err := os.ReadFile(cfgPath())
	if os.IsNotExist(err) {
		return defaults(), nil
	}
	if err != nil {
		return nil, err
	}
	c := defaults()
	if err := json.Unmarshal(b, c); err != nil {
		return nil, fmt.Errorf("配置文件损坏，已停下没敢覆盖：%v", err)
	}
	if c.Seen == nil {
		c.Seen = map[string]map[string]Seen{}
	}
	for _, g := range gameOrder {
		if c.Games[g] == nil {
			c.Games[g] = &GameCfg{Sources: defaultSources(g)}
		}
		if len(c.Games[g].Sources) == 0 {
			c.Games[g].Sources = defaultSources(g)
		}
	}
	return c, nil
}

func saveCfg(c *Config) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	b, _ := json.MarshalIndent(c, "", " ")
	tmp := cfgPath() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, cfgPath()); err != nil {
		// Windows 上 Rename 不覆盖已存在文件，先删旧再换
		os.Remove(cfgPath())
		return os.Rename(tmp, cfgPath())
	}
	return nil
}

func (c *Config) game(g string) *GameCfg { return c.Games[g] }

// ---------- 抓取与解析 ----------

const browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

func fetch(u string) (string, error) { return fetchH(u, nil) }

func fetchH(u string, headers map[string]string) (string, error) {
	req, err := http.NewRequest("GET", u, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", browserUA)
	req.Header.Set("Accept", "*/*")
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err == nil && resp.StatusCode/100 == 2 {
		defer resp.Body.Close()
		b, e := io.ReadAll(io.LimitReader(resp.Body, 6<<20))
		if e == nil && len(b) > 0 {
			return string(b), nil
		}
	}
	if resp != nil {
		resp.Body.Close()
	}
	if headers == nil { // 无凭证时 curl 兜底（带 cookie 不走 argv）
		if curl, e := exec.LookPath("curl"); e == nil {
			out, e := exec.Command(curl, "-fsL", "--max-time", "25", "-A", browserUA, u).Output()
			if e == nil && len(out) > 0 {
				if len(out) > 6<<20 {
					out = out[:6<<20]
				}
				return string(out), nil
			}
		}
	}
	if err != nil {
		return "", err
	}
	return "", fmt.Errorf("HTTP %d", resp.StatusCode)
}

var (
	reScript  = regexp.MustCompile(`(?is)<(script|style)[^>]*>.*?</(script|style)>`)
	reTag     = regexp.MustCompile(`(?s)<[^>]+>`)
	reCode    = regexp.MustCompile(`(?:^|[^A-Za-z0-9])([A-Z0-9]{8,16})(?:[^A-Za-z0-9]|$)`)
	reCnCode1 = regexp.MustCompile(`(?:国服|兑换码)[:：]\s*([\x{4e00}-\x{9fff}]{4,12})`)
	reCnCode2 = regexp.MustCompile(`「([\x{4e00}-\x{9fff}]{4,12})」`)
	reCnLabel = regexp.MustCompile(`兑换码[:：]\s*([^\s，。；、]{2,20})`)
)

var stopWords = map[string]bool{"兑换码": true, "有效期": true, "前瞻特别节目": true, "版本更新": true, "维护补偿": true}

func stripTags(page string) string {
	t := reScript.ReplaceAllString(page, " ")
	t = reTag.ReplaceAllString(t, " ")
	return html.UnescapeString(t)
}

// extractNearKeyword 只在「兑换码」上下文 300 字内提取，防公告误报
func extractNearKeyword(text string) map[string]bool {
	text = stripTags(text)
	out := map[string]bool{}
	for _, loc := range regexp.MustCompile(`兑换码`).FindAllStringIndex(text, -1) {
		end := loc[0] + 300
		if end > len(text) {
			end = len(text)
		}
		seg := text[loc[0]:end]
		for _, m := range reCode.FindAllStringSubmatch(seg, -1) {
			out[m[1]] = true
		}
		for _, re := range []*regexp.Regexp{reCnCode1, reCnCode2} {
			for _, m := range re.FindAllStringSubmatch(seg, -1) {
				if !stopWords[m[1]] && !strings.Contains(m[1], "兑换") {
					out[m[1]] = true
				}
			}
		}
	}
	return out
}

func parseGeneric(raw string) map[string]bool {
	out := extractNearKeyword(raw)
	for _, m := range reCnLabel.FindAllStringSubmatch(stripTags(raw), -1) {
		if !strings.Contains(m[1], "邀请") {
			out[m[1]] = true
		}
	}
	return out
}

type mysPost struct {
	Post struct {
		Subject           string `json:"subject"`
		Content           string `json:"content"`
		StructuredContent string `json:"structured_content"`
		CreatedAt         int64  `json:"created_at"`
		PostStatus        struct {
			IsOfficial bool `json:"is_official"`
		} `json:"post_status"`
	} `json:"post"`
}

func structuredText(p mysPost) string {
	if p.Post.StructuredContent == "" {
		return p.Post.Content
	}
	var ops []struct {
		Insert json.RawMessage `json:"insert"`
	}
	if json.Unmarshal([]byte(p.Post.StructuredContent), &ops) != nil {
		return p.Post.Content
	}
	var b strings.Builder
	for _, op := range ops {
		var s string
		if json.Unmarshal(op.Insert, &s) == nil {
			b.WriteString(s)
		}
	}
	if b.Len() == 0 {
		return p.Post.Content
	}
	return b.String()
}

// parseSource 按源类型解析 active 码集
func parseSource(kind, raw string) map[string]bool {
	switch kind {
	case "mys-official":
		var d struct {
			Data struct {
				List []mysPost `json:"list"`
			} `json:"data"`
		}
		out := map[string]bool{}
		if json.Unmarshal([]byte(raw), &d) != nil {
			return out
		}
		now := time.Now().Unix()
		for _, it := range d.Data.List {
			if it.Post.CreatedAt > 0 && now-it.Post.CreatedAt > 3*86400 {
				continue // 只认 3 天内帖，防旧帖过期码当新码
			}
			for c := range extractNearKeyword(it.Post.Subject + "\n" + structuredText(it)) {
				out[c] = true
			}
		}
		return out
	case "mys-search":
		var d struct {
			Data struct {
				Posts []mysPost `json:"posts"`
			} `json:"data"`
		}
		out := map[string]bool{}
		if json.Unmarshal([]byte(raw), &d) != nil {
			return out
		}
		for _, it := range d.Data.Posts {
			if !strings.Contains(it.Post.Subject, "兑换码") {
				continue
			}
			if !it.Post.PostStatus.IsOfficial {
				continue // 搜索只作发现信号，非官方帖不认
			}
			for c := range extractNearKeyword(it.Post.Subject + "\n" + structuredText(it)) {
				out[c] = true
			}
		}
		return out
	case "ann":
		var d struct {
			Data struct {
				List []struct {
					Title   string `json:"title"`
					Content string `json:"content"`
				} `json:"list"`
			} `json:"data"`
		}
		out := map[string]bool{}
		if json.Unmarshal([]byte(raw), &d) != nil {
			return out
		}
		for _, it := range d.Data.List {
			if strings.Contains(it.Title, "兑换码") || strings.Contains(it.Content, "兑换码") {
				for c := range extractNearKeyword(it.Title + "\n" + it.Content) {
					out[c] = true
				}
			}
		}
		return out
	default:
		return parseGeneric(raw)
	}
}

func pollSources(g string, gc *GameCfg) ([]string, []string) {
	votes := map[string]bool{}
	var notes []string
	for _, s := range gc.Sources {
		if !s.Supported {
			notes = append(notes, fmt.Sprintf("%s：不支持解析（跳过，source-check 可重测）", s.Name))
			continue
		}
		raw, err := fetch(s.URL)
		if err != nil {
			notes = append(notes, fmt.Sprintf("%s：抓取失败 %v", s.Name, err))
			continue
		}
		act := parseSource(s.Kind, raw)
		for c := range act {
			votes[c] = true
		}
		notes = append(notes, fmt.Sprintf("%s：active %d 个", s.Name, len(act)))
	}
	var out []string
	for c := range votes {
		out = append(out, c)
	}
	sort.Strings(out)
	return out, notes
}

// ---------- cookie / 角色 / 兑换 ----------

var cookieKeys = []string{"cookie_token", "cookie_token_v2", "ltoken", "ltoken_v2",
	"ltuid", "ltuid_v2", "stoken", "stuid", "mid", "account_id", "account_mid_v2"}

func parseCookie(text string) map[string]string {
	out := map[string]string{}
	for _, k := range cookieKeys {
		re := regexp.MustCompile(`(?:^|[;\s])` + k + `=([^;\s]+)`)
		if m := re.FindStringSubmatch(text); m != nil {
			out[k] = strings.Trim(m[1], ",")
		}
	}
	return out
}

func cookieHeader(cred map[string]string) string {
	var parts []string
	for _, k := range []string{"account_id", "ltuid", "ltuid_v2", "ltoken", "ltoken_v2",
		"cookie_token", "cookie_token_v2", "stoken", "stuid", "mid", "account_mid_v2"} {
		if cred[k] != "" {
			parts = append(parts, k+"="+cred[k])
		}
	}
	return strings.Join(parts, "; ")
}

type role struct{ UID, Region, Nickname string }

func fetchRoles(cred map[string]string, g string) (int, []role) {
	u := "https://api-takumi.mihoyo.com/binding/api/getUserGameRolesByCookie?game_biz=" + gameInfos[g].Biz
	raw, err := fetchH(u, map[string]string{
		"Cookie":     cookieHeader(cred),
		"User-Agent": "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/99.0 Mobile Safari/537.36",
		"Referer":    "https://webstatic.mihoyo.com/",
	})
	if err != nil {
		return -998, nil
	}
	var d struct {
		Retcode int `json:"retcode"`
		Data    struct {
			List []struct {
				GameUID  string `json:"game_uid"`
				Nickname string `json:"nickname"`
				Region   string `json:"region"`
			} `json:"list"`
		} `json:"data"`
	}
	if json.Unmarshal([]byte(raw), &d) != nil {
		return -998, nil
	}
	var roles []role
	for _, r := range d.Data.List {
		roles = append(roles, role{r.GameUID, r.Region, r.Nickname})
	}
	return d.Retcode, roles
}

func classify(retcode int, message string) (string, string) {
	msg := message
	switch {
	case retcode == 0:
		return "success", ""
	case retcode == -100 || (strings.Contains(msg, "登录") && (strings.Contains(msg, "失效") || strings.Contains(msg, "重新"))):
		return "login_expired", "cookie 已失效，需重新登记"
	case retcode == -2017 || retcode == -2018 || strings.Contains(msg, "已兑换") ||
		strings.Contains(msg, "已经兑换") || strings.Contains(msg, "使用过"):
		return "already", ""
	case strings.Contains(msg, "过期") || (strings.Contains(msg, "失效") && strings.Contains(msg, "兑换码")):
		return "expired", msg
	case strings.Contains(msg, "不存在") || strings.Contains(msg, "无效") ||
		(strings.Contains(msg, "错误") && strings.Contains(msg, "兑换码")):
		return "bad_code", msg
	case strings.Contains(msg, "上限") || strings.Contains(msg, "次数"):
		return "used_up", msg
	case retcode == -1071 || retcode == -1034 || strings.Contains(msg, "验证码") ||
		strings.Contains(msg, "频繁") || strings.Contains(msg, "风控"):
		return "risk", "触发验证码/风控，已停下，请手动兑换"
	case retcode == -998:
		return "failed", "网络错误"
	default:
		if msg == "" {
			msg = fmt.Sprintf("retcode=%d", retcode)
		}
		return "failed", msg
	}
}

func redeemOne(g string, p Player, code string) (string, string) {
	if len(p.Cookie) == 0 {
		return "login_expired", "登记里没有 cookie，重新登记"
	}
	uid, region := p.UID, p.Region
	if uid == "" || region == "" {
		rc, roles := fetchRoles(p.Cookie, g)
		if rc != 0 || len(roles) == 0 {
			return classify(rc, "查不到角色")
		}
		uid, region = roles[0].UID, roles[0].Region
	}
	q := url.Values{
		"uid": {uid}, "region": {region}, "lang": {"zh-cn"}, "cdkey": {code},
		"game_biz": {gameInfos[g].Biz}, "t": {strconv.FormatInt(time.Now().UnixMilli(), 10)},
	}
	raw, err := fetchH(gameInfos[g].API+"?"+q.Encode(), map[string]string{
		"Cookie":     cookieHeader(p.Cookie),
		"User-Agent": "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/99.0 Mobile Safari/537.36",
		"Referer":    "https://webstatic.mihoyo.com/",
	})
	if err != nil {
		return "failed", "网络错误"
	}
	var d struct {
		Retcode int    `json:"retcode"`
		Message string `json:"message"`
	}
	if json.Unmarshal([]byte(raw), &d) != nil {
		return "failed", "接口返回解析不了"
	}
	return classify(d.Retcode, d.Message)
}

func recordResult(r Result) {
	os.MkdirAll(dir, 0o700)
	f, err := os.OpenFile(filepath.Join(dir, "results.jsonl"),
		os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	b, _ := json.Marshal(r)
	f.Write(append(b, '\n'))
	f.Close()
}

func recentResults(g string, n int) []Result {
	b, err := os.ReadFile(filepath.Join(dir, "results.jsonl"))
	if err != nil {
		return nil
	}
	var out []Result
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		var r Result
		if json.Unmarshal([]byte(line), &r) == nil && (g == "" || r.Game == g) {
			out = append(out, r)
		}
	}
	if len(out) > n {
		out = out[len(out)-n:]
	}
	return out
}

type playerLine struct{ name, email, line string }

func redeemCode(g string, gc *GameCfg, code string) ([]string, []playerLine, bool) {
	var lines []string
	var perPlayer []playerLine
	done := true
	for i, p := range gc.Players {
		if i > 0 {
			time.Sleep(3 * time.Second)
		}
		status, detail := redeemOne(g, p, code)
		tail := p.UID
		if len(tail) > 4 {
			tail = tail[len(tail)-4:]
		}
		name := p.Nickname
		if name == "" {
			name = p.Name
		}
		recordResult(Result{
			At: time.Now().Format("2006-01-02 15:04:05"), Game: g, Code: code,
			Name: name, IDTail: tail, Status: status, Detail: detail,
		})
		line := fmt.Sprintf("%s ...%s：%s %s", name, tail, status, detail)
		lines = append(lines, line)
		perPlayer = append(perPlayer, playerLine{name, p.Email, line})
		if status == "failed" || status == "risk" {
			done = false
		}
		if status == "expired" || status == "bad_code" || status == "used_up" {
			lines = append(lines, "码本身不可用，停止给其他人兑")
			done = true
			break
		}
	}
	return lines, perPlayer, done
}

// ---------- 米游社每日签到（与兑换共用登记 cookie） ----------

const lunaSalt = "DlOUwIupfU6YespEUWDJmXtutuXV6owG"

func lunaDS() string {
	t := time.Now().Unix()
	b := make([]byte, 3)
	rand.Read(b)
	r := hex.EncodeToString(b)
	sum := md5.Sum([]byte(fmt.Sprintf("salt=%s&t=%d&r=%s", lunaSalt, t, r)))
	return fmt.Sprintf("%d,%s,%s", t, r, hex.EncodeToString(sum[:]))
}

func lunaHeaders(cred map[string]string, g string) map[string]string {
	dev := md5.Sum([]byte(cred["ltuid"] + cred["stuid"] + "x"))
	return map[string]string{
		"Cookie":            cookieHeader(cred),
		"DS":                lunaDS(),
		"x-rpc-device_id":   hex.EncodeToString(dev[:]),
		"x-rpc-app_version": "2.70.1",
		"x-rpc-client_type": "5",
		"x-rpc-signgame":    gameInfos[g].SignGame,
		"User-Agent":        "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/99.0 Mobile Safari/537.36 miHoYoBBS/2.70.1",
		"Referer":           "https://act.mihoyo.com/",
		"Origin":            "https://act.mihoyo.com",
		"Content-Type":      "application/json;charset=UTF-8",
	}
}

func postJSON(u string, headers map[string]string, body string) (string, error) {
	req, err := http.NewRequest("POST", u, strings.NewReader(body))
	if err != nil {
		return "", err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	b, e := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if e != nil || resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return string(b), nil
}

// signinOne 给一个登记账号签到。验证码不硬闯：明说停下请手动签。
func signinOne(g string, p Player) (string, string) {
	if len(p.Cookie) == 0 {
		return "login_expired", "登记里没有 cookie，重新登记"
	}
	uid, region := p.UID, p.Region
	if uid == "" || region == "" {
		rc, roles := fetchRoles(p.Cookie, g)
		if rc != 0 || len(roles) == 0 {
			return classify(rc, "查不到角色")
		}
		uid, region = roles[0].UID, roles[0].Region
	}
	gi := gameInfos[g]
	infoURL := gi.SignBase + "/info?" + url.Values{
		"lang": {"zh-cn"}, "act_id": {gi.ActID}, "region": {region}, "uid": {uid},
	}.Encode()
	raw, err := fetchH(infoURL, lunaHeaders(p.Cookie, g))
	if err == nil {
		var d struct {
			Retcode int `json:"retcode"`
			Data    struct {
				FirstBind    bool `json:"first_bind"`
				IsSign       bool `json:"is_sign"`
				TotalSignDay int  `json:"total_sign_day"`
			} `json:"data"`
		}
		if json.Unmarshal([]byte(raw), &d) == nil && d.Retcode == 0 {
			if d.Data.FirstBind {
				return "failed", "首次绑定米游社签到，请先去米游社手动签到一次"
			}
			if d.Data.IsSign {
				return "already", fmt.Sprintf("本月已签%d天", d.Data.TotalSignDay)
			}
		}
	}
	body, _ := json.Marshal(map[string]string{
		"act_id": gi.ActID, "region": region, "uid": uid, "lang": "zh-cn",
	})
	raw, err = postJSON(gi.SignBase+"/sign?lang=zh-cn", lunaHeaders(p.Cookie, g), string(body))
	if err != nil {
		return "failed", "网络错误"
	}
	var d struct {
		Retcode int    `json:"retcode"`
		Message string `json:"message"`
		Data    struct {
			Success int `json:"success"`
		} `json:"data"`
	}
	if json.Unmarshal([]byte(raw), &d) != nil {
		return "failed", "接口返回解析不了"
	}
	if d.Retcode == -5003 {
		return "already", ""
	}
	if d.Data.Success == 1 || d.Retcode == 1034 || d.Retcode == -1071 {
		return "captcha", "签到遇到验证码，已停下，请去米游社手动签一次"
	}
	if d.Retcode == 0 {
		return "success", ""
	}
	return classify(d.Retcode, d.Message)
}

func signinGame(cfg *Config, g string) ([]string, []playerLine) {
	gc := cfg.game(g)
	var lines []string
	var perPlayer []playerLine
	for i, p := range gc.Players {
		if i > 0 {
			time.Sleep(3 * time.Second)
		}
		status, detail := signinOne(g, p)
		tail := p.UID
		if len(tail) > 4 {
			tail = tail[len(tail)-4:]
		}
		name := p.Nickname
		if name == "" {
			name = p.Name
		}
		recordResult(Result{
			At: time.Now().Format("2006-01-02 15:04:05"), Game: g, Code: "签到",
			Name: name, IDTail: tail, Status: status, Detail: detail,
		})
		line := fmt.Sprintf("%s ...%s：%s %s", name, tail, status, detail)
		lines = append(lines, line)
		perPlayer = append(perPlayer, playerLine{name, p.Email, line})
	}
	gc.LastSignin = time.Now().Format("2006-01-02")
	return lines, perPlayer
}

// registerCookie 用 cookie 查角色登记到指定游戏（空=四款都查，
// 有角色的登记、没角色跳过）。返回逐款说明行。
func registerCookie(cfg *Config, cred map[string]string, games []string, name, email string) []string {
	if len(games) == 0 {
		games = gameOrder
	}
	var lines []string
	for _, g := range games {
		rc, roles := fetchRoles(cred, g)
		if rc != 0 {
			lines = append(lines, fmt.Sprintf("%s：查角色失败（cookie 失效？retcode=%d）", gameName(g), rc))
			continue
		}
		if len(roles) == 0 {
			lines = append(lines, gameName(g)+"：没查到角色，跳过")
			continue
		}
		gc := cfg.game(g)
		for _, r := range roles {
			p := Player{Name: name, UID: r.UID, Region: r.Region,
				Email: email, Cookie: cred, Nickname: r.Nickname}
			if p.Name == "" {
				p.Name = r.Nickname
			}
			found := false
			for i := range gc.Players {
				if gc.Players[i].UID == r.UID {
					gc.Players[i] = p
					found = true
				}
			}
			if !found {
				gc.Players = append(gc.Players, p)
			}
			tail := r.UID
			if len(tail) > 4 {
				tail = tail[len(tail)-4:]
			}
			lines = append(lines, fmt.Sprintf("%s登记成功：%s ...%s，新码出来自动帮你兑。",
				gameName(g), r.Nickname, tail))
		}
	}
	return lines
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

// ---------- 命令 ----------

func usage() {
	fmt.Println(`用法: mihoyo-helper [-dir 配置目录] [-notify-conf notify.conf路径] <命令>
  status [--game genshin|starrail|zzz|bh3|all]
  enable|disable --game g           开关定时巡查
  poll --game g|all [--force]           巡查新码并自动兑换（cron tick 调）
  redeem --game g|all --code 码         手动兑一次（全部登记账号）
  signin --game g|all                   米游社每日签到（全部登记账号）
  signin-enable|signin-disable --game g  每日签到开关（默认关，tick 时同日只签一次）
  cookie-add [--game g] --name 名   从 stdin 读 cookie 登记（不带 game 四款都查）
  player-remove --game g --id UID   删除登记（也可 --name 昵称）
  source-add --game g --name 名 --url 地址  加自定义渠道（试拉判支持/不支持）
  source-remove --game g --name 名
  source-check --game g [--name 名] 重测渠道能否解析出码
  results [--game g] [-n 10]
  mail-enable|mail-disable          扫信登记开关（主题「自动兑换登记」）
  mail-scan [--force]               扫一次新邮件登记
  mail-set [--interval 分钟] [--imap-host h] [--imap-port 993]
           [--user 账号] [--smtp-host h] [--smtp-port 465] [--from 发件人]
  mail-set-pass                     从 stdin 读收信密码/授权码（600）
  notify-test
  version`)
}

func main() {
	args := os.Args[1:]
	dir = os.Getenv("MIHOYO_HELPER_DIR")
	if dir == "" {
		dir = "/data/ruinyan-router/config/extras/mihoyo-helper"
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
		if strings.HasPrefix(rest[i], "--") && i+1 < len(rest) && !strings.HasPrefix(rest[i+1], "--") {
			opt[strings.TrimPrefix(rest[i], "--")] = rest[i+1]
			i++
		} else if strings.HasPrefix(rest[i], "--") {
			opt[strings.TrimPrefix(rest[i], "--")] = "1"
		} else {
			opt["_"] = rest[i]
		}
	}
	g := gameAliases[opt["game"]]
	if g == "" {
		g = opt["game"]
	}
	needGame := map[string]bool{
		"enable": true, "disable": true, "poll": true, "redeem": true,
		"signin": true, "signin-enable": true, "signin-disable": true,
		"player-remove": true, "source-add": true, "source-remove": true,
		"source-check": true,
	}
	allOK := map[string]bool{"enable": true, "disable": true, "poll": true, "redeem": true,
		"signin": true, "signin-enable": true, "signin-disable": true, "source-check": true}
	if needGame[cmd] && gameInfos[g].Name == "" && !(g == "all" && allOK[cmd]) {
		fmt.Fprintln(os.Stderr, "要 --game genshin（原神）/starrail（星铁）/zzz（绝区零）/bh3（崩坏三）/all（四款）")
		os.Exit(2)
	}

	switch cmd {
	case "version":
		fmt.Println("mihoyo-helper", version)
		return
	case "notify-test":
		for _, n := range notify("mihoyo-helper 通知测试", "米哈游自动兑换通知通道测试") {
			fmt.Println(n)
		}
		return
	}

	unlock := lock()
	defer unlock()
	cfg, err := loadCfg()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}

	// --game all：一次进程遍历四款，有登记的跑、没号跳过明说（见 runOneGame 返回 1）
	allCmds := map[string]bool{"enable": true, "disable": true, "poll": true,
		"redeem": true, "signin": true, "signin-enable": true, "signin-disable": true,
		"results": true, "status": true, "source-check": true}
	if g == "all" && allCmds[cmd] {
		if cmd == "status" || cmd == "results" {
			os.Exit(runOneGame(cfg, cmd, g, opt))
		}
		failed := 0
		for _, gg := range gameOrder {
			if runOneGame(cfg, cmd, gg, opt) != 0 {
				failed++
			}
		}
		if failed == len(gameOrder) {
			os.Exit(1)
		}
		return
	}
	os.Exit(runOneGame(cfg, cmd, g, opt))
}

// runOneGame 执行一条命令（g 为单款或 status/results 的 all）；返回退出码。
func runOneGame(cfg *Config, cmd, g string, opt map[string]string) int {

	switch cmd {
	case "status":
		games := gameOrder
		if g != "" && g != "all" {
			games = []string{g}
		}
		fmt.Printf("tool=mihoyo-helper\nversion=%s\n", version)
		mc := cfg.Mail
		iv := mc.IntervalMin
		if iv <= 0 {
			iv = 10
		}
		fmt.Printf("mail_enabled=%v mail_interval_min=%d mail_last_scan=%s mail_last_result=%s\n",
			mc.Enabled, iv, mc.LastScan, mc.LastResult)
		for _, gg := range games {
			gc := cfg.game(gg)
			fmt.Printf("game=%s %s enabled=%v signin=%v last_signin=%s players=%d sources=%d\n",
				gg, gameName(gg), gc.Enabled, gc.Signin, gc.LastSignin, len(gc.Players), len(gc.Sources))
			for _, s := range gc.Sources {
				sup := "支持"
				if !s.Supported {
					sup = "不支持"
				}
				fmt.Printf("  源 %s [%s] %s %s\n", s.Name, sup, s.Kind, s.URL)
			}
			for _, p := range gc.Players {
				tail := p.UID
				if len(tail) > 4 {
					tail = tail[len(tail)-4:]
				}
				name := p.Nickname
				if name == "" {
					name = p.Name
				}
				fmt.Printf("  登记 %s ...%s %s cookie=%s\n", name, tail, p.Region,
					map[bool]string{true: "已存", false: "缺"}[len(p.Cookie) > 0])
			}
			for _, r := range recentResults(gg, 5) {
				fmt.Printf("  结果 %s %s %s ...%s %s %s\n", r.At, r.Code, r.Name, r.IDTail, r.Status, r.Detail)
			}
		}
	case "enable", "disable":
		cfg.game(g).Enabled = cmd == "enable"
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Printf("%s自动兑换已%s（定时巡查%s）\n", gameName(g),
			map[string]string{"enable": "启用", "disable": "关闭"}[cmd],
			map[string]string{"enable": "开", "disable": "关"}[cmd])
	case "cookie-add":
		b, _ := io.ReadAll(os.Stdin)
		cred := parseCookie(string(b))
		if len(cred) == 0 {
			fmt.Fprintln(os.Stderr, "没解析出 cookie（要 cookie_token/ltoken 等键值），没存")
			os.Exit(1)
		}
		var games []string
		if g != "" {
			games = []string{g}
		}
		for _, l := range registerCookie(cfg, cred, games, opt["name"], opt["email"]) {
			fmt.Println(l)
		}
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
	case "player-remove":
		gc := cfg.game(g)
		var keep []Player
		for _, p := range gc.Players {
			if p.UID != opt["id"] && p.Nickname != opt["name"] && p.Name != opt["name"] {
				keep = append(keep, p)
			}
		}
		gc.Players = keep
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Println("已删除登记")
	case "source-add":
		name, u := opt["name"], opt["url"]
		if name == "" || !(strings.HasPrefix(u, "http://") || strings.HasPrefix(u, "https://")) {
			fmt.Fprintln(os.Stderr, "要 --name 和 http(s) --url")
			os.Exit(1)
		}
		s := Source{Name: name, URL: u, Kind: "custom",
			CheckedAt: time.Now().Format("2006-01-02 15:04:05")}
		raw, err := fetch(u)
		if err != nil {
			s.Supported = false
			s.Note = "试拉失败：" + err.Error()
		} else {
			act := parseGeneric(raw)
			s.Supported = len(act) > 0
			if s.Supported {
				s.Note = fmt.Sprintf("试拉解析出 %d 个码", len(act))
			} else {
				s.Note = "试拉没解析出码（页面结构不支持通用解析）"
			}
		}
		gc := cfg.game(g)
		replaced := false
		for i := range gc.Sources {
			if gc.Sources[i].Name == name {
				gc.Sources[i] = s
				replaced = true
			}
		}
		if !replaced {
			gc.Sources = append(gc.Sources, s)
		}
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		sup := "不支持"
		if s.Supported {
			sup = "支持"
		}
		fmt.Printf("源 %s 已保存：%s（%s）\n", name, sup, s.Note)
	case "source-remove":
		gc := cfg.game(g)
		var keep []Source
		for _, s := range gc.Sources {
			if s.Name != opt["name"] {
				keep = append(keep, s)
			}
		}
		gc.Sources = keep
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Println("已删除源", opt["name"])
	case "source-check":
		gc := cfg.game(g)
		for i := range gc.Sources {
			s := &gc.Sources[i]
			if opt["name"] != "" && s.Name != opt["name"] {
				continue
			}
			raw, err := fetch(s.URL)
			if err != nil {
				fmt.Printf("%s：试拉失败 %v（支持标记不变）\n", s.Name, err)
				continue
			}
			act := parseSource(s.Kind, raw)
			// 官方源没码是常态（公告长期无码），不因一次没码标不支持
			if s.Kind == "custom" {
				s.Supported = len(act) > 0
			} else {
				s.Supported = true
			}
			s.CheckedAt = time.Now().Format("2006-01-02 15:04:05")
			sup := "不支持"
			if s.Supported {
				sup = "支持"
			}
			fmt.Printf("%s：%s，解析出 %d 个码\n", s.Name, sup, len(act))
		}
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
	case "redeem":
		code := strings.TrimSpace(opt["code"])
		if code == "" {
			fmt.Fprintln(os.Stderr, "要 --code 兑换码")
			os.Exit(1)
		}
		gc := cfg.game(g)
		if len(gc.Players) == 0 {
			fmt.Println(gameName(g) + "还没登记账号，跳过")
			return 1
		}
		lines, perPlayer, done := redeemCode(g, gc, code)
		for _, l := range lines {
			fmt.Println(l)
		}
		if cfg.Seen[g] == nil {
			cfg.Seen[g] = map[string]Seen{}
		}
		cfg.Seen[g][code] = Seen{At: time.Now().Unix(), Done: done}
		saveCfg(cfg)
		mailRedeemResults(cfg, g, code, perPlayer)
		for _, n := range notify(gameName(g)+"手动兑换 "+code, strings.Join(lines, "\n")) {
			fmt.Println(n)
		}
	case "poll":
		gc := cfg.game(g)
		if !gc.Enabled && opt["force"] == "" {
			fmt.Println(gameName(g) + "自动兑换未启用，跳过巡查")
			return 0
		}
		codes, notes := pollSources(g, gc)
		for _, n := range notes {
			fmt.Println(n)
		}
		if cfg.Seen[g] == nil {
			cfg.Seen[g] = map[string]Seen{}
		}
		now := time.Now().Unix()
		for _, code := range codes {
			seen, ok := cfg.Seen[g][code]
			if ok && seen.Done && now-seen.At < 14*86400 {
				continue
			}
			if ok && !seen.Done && now-seen.At < 3600 {
				continue
			}
			first := !ok
			if len(gc.Players) == 0 {
				cfg.Seen[g][code] = Seen{At: now, Done: false}
				saveCfg(cfg)
				if first {
					msg := fmt.Sprintf("发现新码 %s，但还没登记账号，没自动兑。登记后下一轮巡查会自动兑，也可以手动兑。", code)
					fmt.Println(msg)
					for _, n := range notify(gameName(g)+"新兑换码 "+code, msg) {
						fmt.Println(n)
					}
				}
				continue
			}
			lines, perPlayer, done := redeemCode(g, gc, code)
			cfg.Seen[g][code] = Seen{At: now, Done: done}
			saveCfg(cfg)
			for _, l := range lines {
				fmt.Println(code, l)
			}
			mailRedeemResults(cfg, g, code, perPlayer)
			for _, n := range notify(gameName(g)+"自动兑换 "+code, strings.Join(lines, "\n")) {
				fmt.Println(n)
			}
		}
		fmt.Printf("%s巡查完成：候选码 %d 个\n", gameName(g), len(codes))
	case "signin-enable", "signin-disable":
		cfg.game(g).Signin = cmd == "signin-enable"
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Printf("%s每日签到已%s\n", gameName(g),
			map[string]string{"signin-enable": "启用", "signin-disable": "关闭"}[cmd])
	case "signin":
		gc := cfg.game(g)
		if len(gc.Players) == 0 {
			fmt.Println(gameName(g) + "还没登记账号，跳过")
			return 1
		}
		lines, perPlayer := signinGame(cfg, g)
		saveCfg(cfg)
		for _, l := range lines {
			fmt.Println(l)
		}
		mailRedeemResults(cfg, g, "签到", perPlayer)
		for _, n := range notify(gameName(g)+"每日签到", strings.Join(lines, "\n")) {
			fmt.Println(n)
		}
	case "results":
		n := 10
		if v, err := strconv.Atoi(opt["n"]); err == nil && v > 0 {
			n = v
		}
		rg := g
		if rg == "all" {
			rg = ""
		}
		rs := recentResults(rg, n)
		if len(rs) == 0 {
			fmt.Println("还没有兑换记录")
		}
		for _, r := range rs {
			fmt.Printf("%s %s %s %s ...%s %s %s\n", r.At, gameName(r.Game),
				r.Code, r.Name, r.IDTail, r.Status, r.Detail)
		}
	case "mail-enable", "mail-disable":
		cfg.Mail.Enabled = cmd == "mail-enable"
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		if cfg.Mail.Enabled {
			fmt.Println("扫信登记已启用：主题「自动兑换登记」的邮件自动登记，结果回发件人")
		} else {
			fmt.Println("扫信登记已关闭")
		}
	case "mail-set":
		mc := &cfg.Mail
		if v := opt["interval"]; v != "" {
			n, err := strconv.Atoi(v)
			if err != nil || n < 1 || n > 1440 {
				fmt.Fprintln(os.Stderr, "间隔要是 1-1440 分钟")
				os.Exit(1)
			}
			mc.IntervalMin = n
		}
		if v := opt["imap-host"]; v != "" {
			mc.ImapHost = v
		}
		if v := opt["imap-port"]; v != "" {
			mc.ImapPort, _ = strconv.Atoi(v)
		}
		if v := opt["user"]; v != "" {
			mc.User = v
		}
		if v := opt["smtp-host"]; v != "" {
			mc.SmtpHost = v
		}
		if v := opt["smtp-port"]; v != "" {
			mc.SmtpPort, _ = strconv.Atoi(v)
		}
		if v := opt["from"]; v != "" {
			mc.From = v
		}
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Println("收信配置已保存（密码用 mail-set-pass 单独填，不回显）")
	case "mail-set-pass":
		b, _ := io.ReadAll(os.Stdin)
		if strings.TrimSpace(string(b)) == "" {
			fmt.Fprintln(os.Stderr, "密码为空，没存")
			os.Exit(1)
		}
		cfg.Mail.Pass = strings.TrimSpace(string(b))
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Println("收信密码已存本机（600，不回显）")
	case "mail-scan":
		msg, err := mailScan(cfg, opt["force"] != "")
		if err != nil {
			fmt.Fprintln(os.Stderr, "扫信失败：", err)
			os.Exit(1)
		}
		fmt.Println(msg)
	default:
		usage()
		os.Exit(2)
	}
	return 0
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(1)
}
