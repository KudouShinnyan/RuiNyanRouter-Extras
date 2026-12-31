// wos-redeem：寒霜启示录 / 无尽冬日自动兑换（一个二进制两款）。
// 巡查兑换码来源 -> 新码自动给登记的玩家兑换 -> 结果记录 + 通知
// （复用 RuiNyanRouter 的 notify.conf 通道：webhook/telegram/pushplus）。
// 玩家ID、签名密钥只存本机配置目录（600），不入仓、不回显。
package main

import (
	"crypto/md5"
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

type Source struct {
	Name      string `json:"name"`
	URL       string `json:"url"`
	Kind      string `json:"kind"` // wostools/buffbuff/gamesradar/whiteoutredeem/wostime/taptap/custom
	Supported bool   `json:"supported"`
	CheckedAt string `json:"checked_at,omitempty"`
	Note      string `json:"note,omitempty"`
}

type Player struct {
	Name  string `json:"name"`
	ID    string `json:"id"`
	Kid   string `json:"kid"`             // 寒霜=区号，无尽=王国
	Email string `json:"email,omitempty"` // 邮件登记的回信地址，兑换结果回这里
}

type GameCfg struct {
	Enabled bool     `json:"enabled"`
	SignKey string   `json:"sign_key,omitempty"`
	Sources []Source `json:"sources"`
	Players []Player `json:"players"`
}

type Seen struct {
	At   int64 `json:"at"`
	Done bool  `json:"done"`
}

type Config struct {
	Wos  GameCfg                    `json:"wos"`
	Wjdr GameCfg                    `json:"wjdr"`
	Seen map[string]map[string]Seen `json:"seen"`
	Mail MailCfg                    `json:"mail"`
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

func gameName(g string) string {
	if g == "wjdr" {
		return "无尽冬日"
	}
	return "寒霜启示录"
}
func kidName(g string) string {
	if g == "wjdr" {
		return "王国"
	}
	return "区号"
}

func defaults() *Config {
	return &Config{
		Wos: GameCfg{Sources: []Source{
			{Name: "WoSTools", URL: "https://wostools.net/gift-codes", Kind: "wostools", Supported: true},
			{Name: "buffbuff", URL: "https://buffbuff.com/blog/whiteout-survival-gift-codes", Kind: "buffbuff", Supported: true},
			{Name: "GamesRadar", URL: "https://www.gamesradar.com/games/survival/whiteout-survival-codes-gift/", Kind: "gamesradar", Supported: true},
			{Name: "WhiteoutRedeem", URL: "https://whiteoutredeem.com/whiteout-survival-codes", Kind: "whiteoutredeem", Supported: true},
			{Name: "WosTime", URL: "https://wostime.com/gift-codes/", Kind: "wostime", Supported: true},
		}},
		Wjdr: GameCfg{Sources: []Source{
			{Name: "TapTap官方帖", URL: "https://www.taptap.cn/app/521534/topic", Kind: "taptap", Supported: true},
		}},
		Seen: map[string]map[string]Seen{},
	}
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

func (c *Config) game(g string) *GameCfg {
	if g == "wjdr" {
		return &c.Wjdr
	}
	return &c.Wos
}

// ---------- 抓取与解析 ----------

const browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

func fetch(u string) (string, error) {
	req, err := http.NewRequest("GET", u, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", browserUA)
	req.Header.Set("Accept", "text/html,application/xhtml+xml,*/*")
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
	resp, err := client.Do(req)
	if err == nil && resp.StatusCode/100 == 2 {
		defer resp.Body.Close()
		b, err := io.ReadAll(io.LimitReader(resp.Body, 6<<20))
		if err == nil && len(b) > 0 {
			return string(b), nil
		}
	}
	if resp != nil {
		resp.Body.Close()
	}
	// 部分站点（WoSTools 等）掐非浏览器 TLS 指纹，curl 能正常抓，作兜底
	if curl, e := exec.LookPath("curl"); e == nil {
		out, e := exec.Command(curl, "-fsL", "--max-time", "25",
			"-A", browserUA, u).Output()
		if e == nil && len(out) > 0 {
			if len(out) > 6<<20 {
				out = out[:6<<20]
			}
			return string(out), nil
		}
	}
	if err != nil {
		return "", err
	}
	return "", fmt.Errorf("HTTP %d", resp.StatusCode)
}

var (
	reScript = regexp.MustCompile(`(?is)<(script|style)[^>]*>.*?</(script|style)>`)
	reTag    = regexp.MustCompile(`(?s)<[^>]+>`)
	reSpaces = regexp.MustCompile(`[ \t]+`)
)

func stripTags(page string) string {
	t := reScript.ReplaceAllString(page, " ")
	t = reTag.ReplaceAllString(t, "\n")
	t = html.UnescapeString(t)
	return reSpaces.ReplaceAllString(t, " ")
}

var stopWords = map[string]bool{
	"Whiteout": true, "Survival": true, "Active": true, "Expired": true,
	"Working": true, "Gift": true, "Codes": true, "Code": true,
	"Redeem": true, "Rewards": true, "Reward": true, "December": true,
	"November": true, "January": true, "February": true, "October": true,
	"September": true, "August": true, "Century": true, "Games": true,
	"Player": true, "Android": true, "Settings": true, "GamesRadar": true,
	"BuffBuff": true, "WoSTools": true, "WhiteoutRedeem": true,
	"WosTime": true, "Copy": true, "Status": true,
}

func hasAlpha(s string) bool {
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') {
			return true
		}
	}
	return false
}

// 码 token：可数字开头，纯数字不算，停用词不算
func codeOK(c string) bool {
	c = strings.TrimSpace(c)
	if len(c) < 4 || len(c) > 20 || stopWords[c] || !hasAlpha(c) {
		return false
	}
	rest := c[1:]
	for _, r := range rest {
		if (r >= '0' && r <= '9') || (r >= 'A' && r <= 'Z') {
			return true
		}
	}
	return false
}

func setOf(list []string, filter bool) map[string]bool {
	s := map[string]bool{}
	for _, c := range list {
		c = strings.TrimSpace(c)
		if c == "" || stopWords[c] {
			continue
		}
		if filter && !codeOK(c) {
			continue
		}
		s[c] = true
	}
	return s
}

func findAll(re *regexp.Regexp, s string, group int) []string {
	var out []string
	for _, m := range re.FindAllStringSubmatch(s, -1) {
		out = append(out, m[group])
	}
	return out
}

var (
	reActiveLine  = regexp.MustCompile(`(?m)(?:^|[^A-Za-z0-9])([A-Za-z0-9]{4,20})\s*\n\s*Active`)
	reExpiredLine = regexp.MustCompile(`(?m)(?:^|[^A-Za-z0-9])([A-Za-z0-9]{4,20})\s*\n\s*Expired`)
	reCopyLine    = regexp.MustCompile(`(?m)(?:^|[^A-Za-z0-9])([A-Za-z0-9]{4,20})\s*\n\s*Copy`)
	reToken       = regexp.MustCompile(`(?:^|[^A-Za-z0-9])([A-Za-z0-9]{4,20})(?:[^A-Za-z0-9]|$)`)
	reBuff        = regexp.MustCompile(`data-code="([^"]+)"`)
	reWorCode     = regexp.MustCompile(`<code[^>]*data-code-value[^>]*>([^<]+)</code>`)
	reWorStatus   = regexp.MustCompile(`>\s*(active|expired|restricted|exhausted|unverified)\s*<`)
	reGiftCard    = regexp.MustCompile(`data-gift-card="([^"]+)"`)
	reDataCode    = regexp.MustCompile(`data-code(?:-value)?="([^"]+)"`)
	reCnCode      = regexp.MustCompile(`兑换码[:：]\s*([^\s，。；、]{2,20})`)
	reTaptap      = regexp.MustCompile(`兑换码[:：]\s*([^\s，。；、]{2,20})\s*(?:结束时间|有效期至)[:：]\s*(\d{4}-\d{2}-\d{2})`)
)

func activeSegment(text string, starts, ends []string) string {
	low := strings.ToLower(text)
	start := 0
	for _, m := range starts {
		if i := strings.LastIndex(low, strings.ToLower(m)); i >= 0 && i > start {
			start = i
		}
	}
	end := len(text)
	for _, m := range ends {
		if i := strings.Index(low[start+10:], strings.ToLower(m)); i >= 0 {
			if start+10+i < end {
				end = start + 10 + i
			}
		}
	}
	if start > end {
		return ""
	}
	return text[start:end]
}

// parseSource 返回 active / expired 两集
func parseSource(kind, raw string) (map[string]bool, map[string]bool) {
	text := stripTags(raw)
	switch kind {
	case "wostools":
		return setOf(findAll(reActiveLine, text, 1), true),
			setOf(findAll(reExpiredLine, text, 1), true)
	case "buffbuff":
		// 表格 data-code 属性后（同行 </tr> 前 1500 字内）标 Working 才算 active
		act := map[string]bool{}
		for _, loc := range reBuff.FindAllStringSubmatchIndex(raw, -1) {
			end := loc[1] + 1500
			if end > len(raw) {
				end = len(raw)
			}
			seg := raw[loc[1]:end]
			if i := strings.Index(seg, "</tr>"); i >= 0 {
				seg = seg[:i]
			}
			if strings.Contains(seg, "game-code-status Working") {
				code := strings.TrimSpace(raw[loc[2]:loc[3]])
				if code != "" && !stopWords[code] {
					act[code] = true
				}
			}
		}
		return act, map[string]bool{}
	case "gamesradar":
		seg := activeSegment(text,
			[]string{"currently be redeemed", "All Whiteout Survival codes"},
			[]string{"Expired Whiteout Survival codes"})
		act := setOf(findAll(reToken, seg, 1), true)
		exp := map[string]bool{}
		if i := strings.Index(strings.ToLower(text), "expired whiteout survival codes"); i >= 0 {
			tail := text[i:]
			if len(tail) > 4000 {
				tail = tail[:4000]
			}
			exp = setOf(findAll(reToken, tail, 1), true)
		}
		return act, exp
	case "whiteoutredeem":
		act, exp := map[string]bool{}, map[string]bool{}
		for _, loc := range reWorCode.FindAllStringSubmatchIndex(raw, -1) {
			code := strings.TrimSpace(raw[loc[2]:loc[3]])
			if code == "" || stopWords[code] {
				continue
			}
			end := loc[1] + 1500
			if end > len(raw) {
				end = len(raw)
			}
			st := reWorStatus.FindStringSubmatch(raw[loc[1]:end])
			if st == nil {
				continue
			}
			if st[1] == "active" {
				act[code] = true
			} else if st[1] == "expired" {
				exp[code] = true
			}
		}
		return act, exp
	case "wostime":
		act := setOf(findAll(reGiftCard, raw, 1), true)
		if len(act) == 0 {
			seg := activeSegment(text, []string{"Active Gift Codes"},
				[]string{"Recently Expired Codes"})
			act = setOf(findAll(reCopyLine, seg, 1), true)
		}
		exp := setOf(findAll(reExpiredLine, text, 1), true)
		for c := range exp {
			delete(act, c)
		}
		return act, exp
	case "taptap":
		act := map[string]bool{}
		for _, m := range reTaptap.FindAllStringSubmatch(text, -1) {
			if !strings.Contains(m[1], "邀请") {
				act[m[1]] = true
			}
		}
		return act, map[string]bool{}
	default: // custom 通用解析
		return parseGeneric(raw, text)
	}
}

func parseGeneric(raw, text string) (map[string]bool, map[string]bool) {
	// 页面带状态徽标结构时按结构解析，别把过期码也算 active
	if reWorCode.MatchString(raw) {
		return parseSource("whiteoutredeem", raw)
	}
	act := map[string]bool{}
	for _, c := range findAll(reCnCode, text, 1) {
		if !strings.Contains(c, "邀请") {
			act[c] = true
		}
	}
	for _, c := range findAll(reDataCode, raw, 1) {
		if codeOK(c) {
			act[c] = true
		}
	}
	for _, c := range findAll(reGiftCard, raw, 1) {
		if codeOK(c) {
			act[c] = true
		}
	}
	for _, c := range findAll(reActiveLine, text, 1) {
		if codeOK(c) {
			act[c] = true
		}
	}
	for _, c := range findAll(reCopyLine, text, 1) {
		if codeOK(c) {
			act[c] = true
		}
	}
	exp := setOf(findAll(reExpiredLine, text, 1), true)
	for c := range exp {
		delete(act, c)
	}
	return act, exp
}

// pollSources 抓全部启用源，共识：实测源（WoSTools/WhiteoutRedeem/
// WosTime/TapTap/自定义已验证）单源即认；buffbuff/GamesRadar 要双源
// 一致且没被标过期。返回候选码 + 每源一行说明。
func pollSources(g string, gc *GameCfg) ([]string, []string) {
	perSource := map[string]map[string]bool{}
	expired := map[string]bool{}
	var notes []string
	trusted := map[string]bool{}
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
		act, exp := parseSource(s.Kind, raw)
		// TapTap 列表页正文截断，跟进帖子页
		if s.Kind == "taptap" {
			act = taptapFollow(raw, act)
		}
		perSource[s.Name] = act
		for c := range exp {
			expired[c] = true
		}
		if s.Kind != "buffbuff" && s.Kind != "gamesradar" {
			trusted[s.Name] = true
		}
		notes = append(notes, fmt.Sprintf("%s：active %d 个", s.Name, len(act)))
	}
	votes := map[string]int{}
	isTrusted := map[string]bool{}
	for name, codes := range perSource {
		for c := range codes {
			votes[c]++
			if trusted[name] {
				isTrusted[c] = true
			}
		}
	}
	var out []string
	for c, n := range votes {
		if isTrusted[c] || (n >= 2 && !expired[c]) {
			out = append(out, c)
		}
	}
	sort.Strings(out)
	return out, notes
}

var reMoment = regexp.MustCompile(`href="/moment/(\d+)[^"]*"[^>]*>(.*?)</a>`)

func taptapFollow(listRaw string, act map[string]bool) map[string]bool {
	var prio, rest []string
	for _, m := range reMoment.FindAllStringSubmatch(listRaw, -1) {
		if strings.Contains(m[2], "兑换码") || strings.Contains(m[2], "活动预告") ||
			strings.Contains(m[2], "公告") {
			prio = append(prio, m[1])
		} else {
			rest = append(rest, m[1])
		}
	}
	ids := append(prio, rest...)
	seen := map[string]bool{}
	n := 0
	for _, id := range ids {
		if seen[id] || n >= 8 {
			continue
		}
		seen[id] = true
		n++
		raw, err := fetch("https://www.taptap.cn/moment/" + id)
		if err != nil {
			continue
		}
		a, _ := parseSource("taptap", raw)
		for c := range a {
			act[c] = true
		}
	}
	return act
}

// ---------- 兑换接口 ----------

func quote(s string) string { // python urllib.parse.quote(s, safe='')
	var b strings.Builder
	for _, c := range []byte(s) {
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-' || c == '~' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}

func sign(data map[string]string, key string, quoteVals bool) string {
	keys := make([]string, 0, len(data))
	for k := range data {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		v := data[k]
		if quoteVals {
			v = quote(v)
		}
		parts = append(parts, k+"="+v)
	}
	sum := md5.Sum([]byte(strings.Join(parts, "&") + key))
	return hex.EncodeToString(sum[:])
}

type apiResp struct {
	ErrCode int             `json:"err_code"`
	Code    int             `json:"code"`
	Msg     string          `json:"msg"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data"`
}

func postRedeem(g string, data map[string]string, key string) (*apiResp, error) {
	var req *http.Request
	var err error
	if g == "wjdr" {
		data["sign"] = sign(data, key, true)
		form := url.Values{}
		for k, v := range data {
			form.Set(k, v)
		}
		req, err = http.NewRequest("POST",
			"https://wjdr-giftcode-api.campfiregames.cn/api/gift_code",
			strings.NewReader(form.Encode()))
		if err != nil {
			return nil, err
		}
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		req.Header.Set("Origin", "https://wjdr-giftcode.wjdr.cn")
		req.Header.Set("Referer", "https://wjdr-giftcode.wjdr.cn/")
		req.Header.Set("Accept", "application/json, text/plain, */*")
		req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	} else {
		payload := map[string]interface{}{}
		for k, v := range data {
			if k == "time" {
				n, _ := strconv.ParseInt(v, 10, 64)
				payload[k] = n
			} else {
				payload[k] = v
			}
		}
		payload["sign"] = sign(data, key, false)
		b, _ := json.Marshal(payload)
		req, err = http.NewRequest("POST",
			"https://wos-giftcode-api.centurygame.com/api/gift_code",
			strings.NewReader(string(b)))
		if err != nil {
			return nil, err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Origin", "https://wos-giftcode.centurygame.com")
		req.Header.Set("Referer", "https://wos-giftcode.centurygame.com/")
	}
	req.Header.Set("User-Agent", browserUA)
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	var r apiResp
	if err := json.Unmarshal(b, &r); err != nil {
		return nil, fmt.Errorf("HTTP %d 响应看不懂", resp.StatusCode)
	}
	return &r, nil
}

var wjdrErr = map[int][2]string{
	20000: {"success", "兑换成功，奖励发到游戏邮箱"},
	40001: {"wrong_state", "未找到该角色ID，ID或王国对不上"},
	40020: {"wrong_state", "角色信息不正确，ID或王国对不上"},
	40009: {"wrong_state", "请先登录对应的角色再兑换（角色信息对不上）"},
	40008: {"already", "已领取过这个礼包"},
	40011: {"already", "同类型兑换码只能兑换一次"},
	40007: {"expired", "超出兑换时间，码已过期"},
	40005: {"used_up", "超出领取次数"},
	40014: {"bad_code", "兑换码不存在，检查大小写"},
	40006: {"not_eligible", "大熔炉等级不够"},
	40017: {"not_eligible", "账号暂不符合兑换要求"},
	40012: {"not_eligible", "账号注册时长不满足要求"},
	40018: {"not_eligible", "这个码仅限已开通管家服务的账号（氪佬专属），兑不了"},
	40002: {"rate_limited", "请求过于频繁"},
	40019: {"rate_limited", "操作过于频繁"},
	40004: {"transient", "服务器繁忙"},
	40101: {"transient", "服务器繁忙"},
	40016: {"success", "服务器繁忙，奖励将稍后发送"},
	40102: {"captcha", "需要验证码"},
	40103: {"captcha", "验证码错误"},
	40100: {"captcha", "验证码刷新过于频繁"},
	40015: {"failed", "兑换码未知错误"},
	40003: {"bad_code", "兑换码为空"},
}

func classify(g string, r *apiResp) (string, string) {
	if g == "wjdr" {
		if e, ok := wjdrErr[r.ErrCode]; ok {
			detail := e[1]
			if r.ErrCode == 40006 && len(r.Data) > 0 {
				var d struct {
					Tips interface{} `json:"tips"`
				}
				if json.Unmarshal(r.Data, &d) == nil && d.Tips != nil {
					detail = fmt.Sprintf("大熔炉到达%v级才可使用", d.Tips)
				}
			}
			return e[0], detail
		}
	}
	msg := strings.ToUpper(r.Msg + " " + r.Message)
	code := r.ErrCode
	if code == 0 {
		code = r.Code
	}
	switch {
	case strings.Contains(msg, "SUCCESS") || strings.Contains(msg, "SAME TYPE"):
		return "success", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "RECEIVED") || strings.Contains(msg, "ALREADY"):
		return "already", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "TIME ERROR") || strings.Contains(msg, "EXPIRED"):
		return "expired", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "TOO FREQUENT") || code == 40019:
		return "rate_limited", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "RECHARGE_MONEY"):
		return "recharge_error", "这个码可能是氪佬专属，你的账号兑不了"
	case strings.Contains(msg, "TIMEOUT"):
		return "transient", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "SIGN"):
		return "sign_error", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "CAPTCHA"):
		return "captcha", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "USER INFO") || code == 40020:
		return "wrong_state", "玩家ID与区号对不上"
	case strings.Contains(msg, "NOT FOUND"):
		return "bad_code", strings.TrimSpace(r.Msg + " " + r.Message)
	case strings.Contains(msg, "USED"):
		return "used_up", strings.TrimSpace(r.Msg + " " + r.Message)
	}
	detail := strings.TrimSpace(r.Msg + " " + r.Message)
	if detail == "" {
		detail = fmt.Sprintf("err_code=%d", code)
	}
	return "failed", detail
}

// redeemOne 给一个人兑一个码；临时失败/限频/氪佬误判有限重试。
// 路由器上没有 OCR，服务端真要验证码时只能报 captcha 明说。
func redeemOne(g string, gc *GameCfg, p Player, code string) (string, string) {
	if gc.SignKey == "" {
		return "failed", "还没签名密钥（自动获取没成功，卡片高级设置里手动填，存本机600）"
	}
	if p.Kid == "" {
		return "failed", "缺" + kidName(g) + "，登记不完整"
	}
	transient, recharge := 0, 0
	signRefreshed := false
	for attempt := 0; attempt < 8; attempt++ {
		data := map[string]string{
			"fid": p.ID, "kid": p.Kid, "cdk": code,
			"time": strconv.FormatInt(time.Now().Unix(), 10),
		}
		resp, err := postRedeem(g, data, gc.SignKey)
		if err != nil {
			if transient < 2 {
				transient++
				time.Sleep(time.Duration(10*transient) * time.Second)
				continue
			}
			return "failed", "网络错误：" + err.Error()
		}
		status, detail := classify(g, resp)
		switch status {
		case "recharge_error":
			if recharge < 2 {
				recharge++
				time.Sleep(time.Duration(10*recharge) * time.Second)
				continue
			}
			return "not_eligible", detail
		case "transient":
			if transient < 2 {
				transient++
				time.Sleep(time.Duration(10*transient) * time.Second)
				continue
			}
			return "failed", detail
		case "rate_limited":
			if attempt < 2 {
				time.Sleep(30 * time.Second)
				continue
			}
			return status, detail
		case "sign_error":
			// 签名对不上可能是接口换了密钥：重抓一次公开仓，换到新密钥再试；
			// 抓不到/没变化保留旧密钥直接报失败，不覆盖。
			if !signRefreshed && refreshSignKey(g, gc) {
				signRefreshed = true
				continue
			}
			return "failed", "签名校验失败，自动重抓密钥也没换到新的，手动填高级设置"
		case "captcha":
			if attempt < 2 {
				time.Sleep(5 * time.Second)
				continue
			}
			return "failed", "服务端要求验证码，路由器上没 OCR 兑不了，手动去兑换中心兑"
		default:
			return status, detail
		}
	}
	return "failed", "重试超限"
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

// redeemCode 给全部登记玩家兑一个码，记结果，返回汇总行/逐人行/是否处理完
func redeemCode(g string, gc *GameCfg, code string) ([]string, []playerLine, bool) {
	var lines []string
	var perPlayer []playerLine
	done := true
	for i, p := range gc.Players {
		if i > 0 {
			time.Sleep(3 * time.Second)
		}
		status, detail := redeemOne(g, gc, p, code)
		tail := p.ID
		if len(tail) > 4 {
			tail = tail[len(tail)-4:]
		}
		recordResult(Result{
			At: time.Now().Format("2006-01-02 15:04:05"), Game: g, Code: code,
			Name: p.Name, IDTail: tail, Status: status, Detail: detail,
		})
		line := fmt.Sprintf("%s ...%s：%s %s", p.Name, tail, status, detail)
		lines = append(lines, line)
		perPlayer = append(perPlayer, playerLine{p.Name, p.Email, line})
		if status == "failed" || status == "rate_limited" {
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

// ---------- 通知（notify.conf） ----------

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
		b, _ := json.Marshal(map[string]string{
			"title": title, "content": content, "source": "RuiNyanRouter"})
		if err := post(kv["webhook_url"], "application/json", b); err != nil {
			notes = append(notes, "webhook 通知失败："+err.Error())
		} else {
			notes = append(notes, "webhook 已通知")
		}
	}
	if kv["telegram_enabled"] == "1" && kv["telegram_bot_token"] != "" &&
		kv["telegram_chat_id"] != "" {
		form := url.Values{"chat_id": {kv["telegram_chat_id"]},
			"text": {title + "\n" + content}}
		u := "https://api.telegram.org/bot" + kv["telegram_bot_token"] + "/sendMessage"
		if err := post(u, "application/x-www-form-urlencoded",
			[]byte(form.Encode())); err != nil {
			notes = append(notes, "telegram 通知失败："+err.Error())
		} else {
			notes = append(notes, "telegram 已通知")
		}
	}
	if kv["pushplus_enabled"] == "1" && kv["pushplus_token"] != "" {
		b, _ := json.Marshal(map[string]string{
			"token": kv["pushplus_token"], "title": title, "content": content})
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
	fmt.Println(`用法: wos-redeem [-dir 配置目录] [-notify-conf notify.conf路径] <命令>
  status [--game wos|wjdr]          状态/来源/登记/最近结果
  enable|disable --game wos|wjdr    开关定时巡查
  poll --game wos|wjdr              巡查新码并自动兑换（cron tick 调）
  redeem --game wos|wjdr --code 码  手动兑一次（全部登记玩家）
  player-add --game g --name 名 --id 玩家ID --kid 区号/王国
  player-remove --game g --id 玩家ID
  source-add --game g --name 名 --url 地址   加自定义源（加时试拉判支持/不支持）
  source-remove --game g --name 名
  source-check --game g --name 名    重测某源能否解析出码
  set-sign-key --game g             从 stdin 读签名密钥存本机（600，不回显）
  fetch-sign-key --game g [--force] 自动获取签名密钥（寒霜从公开仓解析存本机；
                                    已有不抓，--force 强制重抓；无尽用内嵌密钥）
  results --game g [-n 10]          最近结果
  mail-enable|mail-disable          扫信登记开关（主题「自动兑换登记」）
  mail-scan [--force]               扫一次新邮件登记（间隔内自动跳过）
  mail-set [--interval 分钟] [--imap-host h] [--imap-port 993]
           [--user 账号] [--smtp-host h] [--smtp-port 465] [--from 发件人]
                                    单独收信配置（不填复用通知邮件账号）
  mail-set-pass                     从 stdin 读收信密码/授权码（600）
  notify-test                       测通知通道
  version`)
}

func main() {
	args := os.Args[1:]
	dir = os.Getenv("WOS_REDEEM_DIR")
	if dir == "" {
		dir = "/data/ruinyan-router/config/extras/wos-redeem"
	}
	notifyConf = os.Getenv("NOTIFY_CONF")
	if notifyConf == "" {
		notifyConf = "/data/ruinyan-router/config/notify.conf"
	}
	// 全局参数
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
		} else {
			opt["_"] = rest[i]
		}
	}
	g := opt["game"]
	if g == "hanshuang" {
		g = "wos"
	}
	if g == "wujin" {
		g = "wjdr"
	}
	needGame := map[string]bool{
		"enable": true, "disable": true, "poll": true, "redeem": true,
		"player-add": true, "player-remove": true, "source-add": true,
		"source-remove": true, "source-check": true, "set-sign-key": true,
		"fetch-sign-key": true,
	}
	if needGame[cmd] && g != "wos" && g != "wjdr" {
		fmt.Fprintln(os.Stderr, "要 --game wos（寒霜）或 wjdr（无尽）")
		os.Exit(2)
	}

	switch cmd {
	case "version":
		fmt.Println("wos-redeem", version)
		return
	case "notify-test":
		for _, n := range notify("wos-redeem 通知测试", "寒霜/无尽自动兑换通知通道测试") {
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

	switch cmd {
	case "status":
		games := []string{"wos", "wjdr"}
		if g != "" {
			games = []string{g}
		}
		fmt.Printf("tool=wos-redeem\nversion=%s\n", version)
		mc := cfg.Mail
		iv := mc.IntervalMin
		if iv <= 0 {
			iv = 10
		}
		fmt.Printf("mail_enabled=%v mail_interval_min=%d mail_last_scan=%s mail_last_result=%s\n",
			mc.Enabled, iv, mc.LastScan, mc.LastResult)
		for _, gg := range games {
			gc := cfg.game(gg)
			fmt.Printf("game=%s %s enabled=%v sign_key=%s players=%d sources=%d\n",
				gg, gameName(gg), gc.Enabled,
				map[bool]string{true: "已填", false: "未填"}[gc.SignKey != ""],
				len(gc.Players), len(gc.Sources))
			for _, s := range gc.Sources {
				sup := "支持"
				if !s.Supported {
					sup = "不支持"
				}
				fmt.Printf("  源 %s [%s] %s %s\n", s.Name, sup, s.Kind, s.URL)
			}
			for _, p := range gc.Players {
				tail := p.ID
				if len(tail) > 4 {
					tail = tail[len(tail)-4:]
				}
				fmt.Printf("  登记 %s ...%s %s%s\n", p.Name, tail, kidName(gg), p.Kid)
			}
			for _, r := range recentResults(gg, 5) {
				fmt.Printf("  结果 %s %s %s ...%s %s %s\n",
					r.At, r.Code, r.Name, r.IDTail, r.Status, r.Detail)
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
	case "set-sign-key":
		b, _ := io.ReadAll(os.Stdin)
		key := strings.TrimSpace(string(b))
		if key == "" {
			fmt.Fprintln(os.Stderr, "签名密钥为空，没存")
			os.Exit(1)
		}
		cfg.game(g).SignKey = key
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Printf("%s签名密钥已存本机（600，不回显）\n", gameName(g))
	case "fetch-sign-key":
		gc := cfg.game(g)
		if gc.SignKey != "" && opt["force"] == "" {
			fmt.Printf("%s签名密钥已填，不重复抓（--force 强制重抓）\n", gameName(g))
			return
		}
		key, err := fetchSignKey(g)
		if err != nil {
			fmt.Fprintln(os.Stderr, err.Error()+"；已有密钥保留不动")
			os.Exit(1)
		}
		gc.SignKey = key
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Printf("%s签名密钥已自动获取存本机（600，不回显）\n", gameName(g))
	case "player-add":
		id, kid, name := opt["id"], opt["kid"], opt["name"]
		if !regexp.MustCompile(`^\d{5,12}$`).MatchString(id) {
			fmt.Fprintln(os.Stderr, "玩家ID格式不对（应为纯数字）")
			os.Exit(1)
		}
		if !regexp.MustCompile(`^\d{1,6}$`).MatchString(kid) {
			fmt.Fprintln(os.Stderr, kidName(g)+"格式不对（应为纯数字）")
			os.Exit(1)
		}
		if name == "" {
			name = "玩家"
		}
		gc := cfg.game(g)
		found := false
		for i := range gc.Players {
			if gc.Players[i].ID == id {
				gc.Players[i] = Player{Name: name, ID: id, Kid: kid}
				found = true
			}
		}
		if !found {
			gc.Players = append(gc.Players, Player{Name: name, ID: id, Kid: kid})
		}
		if err := saveCfg(cfg); err != nil {
			fatal(err)
		}
		fmt.Printf("已登记%s：%s（%s%s）\n", gameName(g), name, kidName(g), kid)
	case "player-remove":
		gc := cfg.game(g)
		var keep []Player
		for _, p := range gc.Players {
			if p.ID != opt["id"] && p.Name != opt["name"] {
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
			act, _ := parseGeneric(raw, stripTags(raw))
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
			act, _ := parseSource(s.Kind, raw)
			if s.Kind == "taptap" {
				act = taptapFollow(raw, act)
			}
			s.Supported = len(act) > 0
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
		if note := ensureSignKey(cfg, g); note != "" {
			fmt.Println(note)
		}
		if len(gc.Players) == 0 {
			fmt.Fprintln(os.Stderr, gameName(g)+"还没登记玩家，先登记再兑")
			os.Exit(1)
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
		for _, n := range notify(gameName(g)+"手动兑换 "+code,
			strings.Join(lines, "\n")) {
			fmt.Println(n)
		}
	case "poll":
		gc := cfg.game(g)
		if !gc.Enabled && opt["force"] == "" {
			fmt.Println(gameName(g) + "自动兑换未启用，跳过巡查")
			return
		}
		if note := ensureSignKey(cfg, g); note != "" {
			fmt.Println(note)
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
				continue // 刚失败过，1 小时后再试，防刷接口
			}
			first := !ok
			if len(gc.Players) == 0 || gc.SignKey == "" {
				cfg.Seen[g][code] = Seen{At: now, Done: false}
				saveCfg(cfg)
				if first {
					hint := "还没登记玩家"
					if gc.SignKey == "" {
						hint = "还没填签名密钥"
					}
					msg := fmt.Sprintf("发现新码 %s，但%s，没自动兑。补好后下一轮巡查会自动兑，也可以手动兑。", code, hint)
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
			for _, n := range notify(gameName(g)+"自动兑换 "+code,
				strings.Join(lines, "\n")) {
				fmt.Println(n)
			}
		}
		fmt.Printf("%s巡查完成：候选码 %d 个\n", gameName(g), len(codes))
	case "results":
		n := 10
		if v, err := strconv.Atoi(opt["n"]); err == nil && v > 0 {
			n = v
		}
		rs := recentResults(g, n)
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
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(1)
}
