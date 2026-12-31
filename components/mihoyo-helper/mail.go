package main

// 邮件登记：群友发邮件到收信邮箱，主题「自动兑换登记」，正文贴
// 米游社 cookie（可写游戏名只登一款，不写四款都查有角色的登记）；
// 定时短连 IMAP 只扫未读新邮件自动登记，
// 结果回邮件给发件人，之后兑换结果也邮件回。占用小：不常驻、
// 间隔内不连、只抓未读（上限20封）、BODY.PEEK 不乱标已读
// （只给处理过的登记邮件标 \Seen）。账号优先单独收信配置，
// 没填则复用 notify.conf 邮件通道的 SMTP 账号推导 IMAP。
// 凭证只存本机 config.json（600），不入仓、不回显。

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"encoding/base64"
	"fmt"
	"io"
	"mime"
	"mime/quotedprintable"
	"net"
	"net/mail"
	"net/smtp"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

type MailCfg struct {
	Enabled     bool   `json:"enabled"`
	IntervalMin int    `json:"interval_min,omitempty"`
	ImapHost    string `json:"imap_host,omitempty"`
	ImapPort    int    `json:"imap_port,omitempty"`
	User        string `json:"user,omitempty"`
	Pass        string `json:"pass,omitempty"`
	SmtpHost    string `json:"smtp_host,omitempty"`
	SmtpPort    int    `json:"smtp_port,omitempty"`
	From        string `json:"from,omitempty"`
	LastUID     int    `json:"last_uid,omitempty"`
	LastScan    string `json:"last_scan,omitempty"`
	LastScanAt  int64  `json:"last_scan_at,omitempty"`
	LastResult  string `json:"last_result,omitempty"`
}

type mailAccount struct {
	imapHost string
	imapPort int
	smtpHost string
	smtpPort int
	user     string
	pass     string
	from     string
}

func resolveMailAccount(mc *MailCfg) mailAccount {
	kv := readKV(notifyConf)
	a := mailAccount{
		imapHost: mc.ImapHost, imapPort: mc.ImapPort,
		smtpHost: mc.SmtpHost, smtpPort: mc.SmtpPort,
		user: mc.User, pass: mc.Pass, from: mc.From,
	}
	if a.smtpHost == "" {
		a.smtpHost = kv["email_smtp_host"]
	}
	if a.smtpPort == 0 {
		a.smtpPort, _ = strconv.Atoi(kv["email_smtp_port"])
	}
	if a.user == "" {
		a.user = kv["email_smtp_user"]
	}
	if a.user == "" {
		a.user = kv["email_from"]
	}
	if a.pass == "" {
		a.pass = kv["email_smtp_pass"]
	}
	if a.from == "" {
		a.from = kv["email_from"]
	}
	if a.from == "" {
		a.from = a.user
	}
	if a.imapHost == "" && a.smtpHost != "" {
		if strings.HasPrefix(a.smtpHost, "smtp.") {
			a.imapHost = "imap." + strings.TrimPrefix(a.smtpHost, "smtp.")
		} else if i := strings.LastIndex(a.user, "@"); i >= 0 {
			a.imapHost = "imap." + a.user[i+1:]
		}
	}
	if a.imapPort == 0 {
		a.imapPort = 993
	}
	if a.smtpPort == 0 {
		a.smtpPort = 465
	}
	return a
}

// ---------- SMTP 发信 ----------

func sendMail(a mailAccount, to, subject, body string) error {
	if a.smtpHost == "" || a.from == "" || to == "" {
		return fmt.Errorf("邮件发送没配好（SMTP 服务器/发件人）")
	}
	msg := "From: " + a.from + "\r\nTo: " + to + "\r\nSubject: " +
		mime.BEncoding.Encode("UTF-8", subject) +
		"\r\nAuto-Submitted: auto-replied\r\nX-RuiNyan-Auto-Reply: 1" +
		"\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\n" +
		strings.ReplaceAll(body, "\n", "\r\n") + "\r\n"
	addr := net.JoinHostPort(a.smtpHost, strconv.Itoa(a.smtpPort))
	var c *smtp.Client
	var err error
	if a.smtpPort == 465 {
		conn, e := tls.DialWithDialer(&net.Dialer{Timeout: 15 * time.Second},
			"tcp", addr, &tls.Config{ServerName: a.smtpHost})
		if e != nil {
			return e
		}
		c, err = smtp.NewClient(conn, a.smtpHost)
	} else {
		c, err = smtp.Dial(addr)
		if err == nil && a.smtpPort == 587 {
			err = c.StartTLS(&tls.Config{ServerName: a.smtpHost})
		}
	}
	if err != nil {
		return err
	}
	defer c.Close()
	if a.user != "" && a.pass != "" {
		if err := c.Auth(smtp.PlainAuth("", a.user, a.pass, a.smtpHost)); err != nil {
			return err
		}
	}
	if err := c.Mail(a.from); err != nil {
		return err
	}
	if err := c.Rcpt(to); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if _, err := io.WriteString(w, msg); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	return c.Quit()
}

// ---------- IMAP 最小客户端（短连） ----------

type imapClient struct {
	conn net.Conn
	r    *bufio.Reader
	tag  int
}

func imapDial(a mailAccount) (*imapClient, error) {
	addr := net.JoinHostPort(a.imapHost, strconv.Itoa(a.imapPort))
	var conn net.Conn
	var err error
	d := &net.Dialer{Timeout: 15 * time.Second}
	if a.imapPort == 993 {
		conn, err = tls.DialWithDialer(d, "tcp", addr,
			&tls.Config{ServerName: a.imapHost})
	} else {
		conn, err = d.Dial("tcp", addr)
	}
	if err != nil {
		return nil, err
	}
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	c := &imapClient{conn: conn, r: bufio.NewReader(conn)}
	if _, err := c.readLine(); err != nil { // greeting
		conn.Close()
		return nil, err
	}
	if a.imapPort != 993 {
		if _, err := c.cmd("STARTTLS"); err != nil {
			conn.Close()
			return nil, err
		}
		tc := tls.Client(conn, &tls.Config{ServerName: a.imapHost})
		if err := tc.Handshake(); err != nil {
			conn.Close()
			return nil, err
		}
		c.conn = tc
		c.r = bufio.NewReader(tc)
	}
	// LOGIN：引号转义
	q := func(s string) string {
		return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s) + `"`
	}
	if _, err := c.cmd("LOGIN " + q(a.user) + " " + q(a.pass)); err != nil {
		conn.Close()
		return nil, fmt.Errorf("IMAP 登录失败（账号/授权码不对？）")
	}
	return c, nil
}

func (c *imapClient) readLine() (string, error) {
	return c.r.ReadString('\n')
}

// cmd 发命令读到 tagged 回复，返回 untagged 行；FETCH literal 单独处理
func (c *imapClient) cmd(s string) ([]string, error) {
	c.tag++
	tag := fmt.Sprintf("A%03d", c.tag)
	if _, err := io.WriteString(c.conn, tag+" "+s+"\r\n"); err != nil {
		return nil, err
	}
	var lines []string
	for {
		line, err := c.readLine()
		if err != nil {
			return lines, err
		}
		if strings.HasPrefix(line, tag+" ") {
			if strings.HasPrefix(line, tag+" OK") {
				return lines, nil
			}
			return lines, fmt.Errorf("IMAP %s 失败", strings.SplitN(s, " ", 2)[0])
		}
		lines = append(lines, line)
	}
}

var reLiteral = regexp.MustCompile(`\{(\d+)\}\r?\n$`)

// fetchBody UID FETCH BODY.PEEK[]，返回原文
func (c *imapClient) fetchBody(uid int) (string, error) {
	c.tag++
	tag := fmt.Sprintf("A%03d", c.tag)
	fmt.Fprintf(c.conn, "%s UID FETCH %d (BODY.PEEK[])\r\n", tag, uid)
	var body []byte
	for {
		line, err := c.readLine()
		if err != nil {
			return "", err
		}
		if strings.HasPrefix(line, tag+" ") {
			if strings.HasPrefix(line, tag+" OK") {
				return string(body), nil
			}
			return "", fmt.Errorf("IMAP FETCH 失败")
		}
		if m := reLiteral.FindStringSubmatch(line); m != nil {
			n, _ := strconv.Atoi(m[1])
			buf := make([]byte, n)
			if _, err := io.ReadFull(c.r, buf); err != nil {
				return "", err
			}
			body = append(body, buf...)
		}
	}
}

// ---------- 登记邮件解析 ----------

// explicitGames 正文/主题点名的游戏（没点名返回空=四款都查）
func explicitGames(text string) []string {
	var out []string
	seen := map[string]bool{}
	for alias, g := range gameAliases {
		if strings.Contains(text, alias) && !seen[g] {
			seen[g] = true
			out = append(out, g)
		}
	}
	// 按固定顺序排，免得 map 顺序乱
	var ordered []string
	for _, g := range gameOrder {
		if seen[g] {
			ordered = append(ordered, g)
		}
	}
	return ordered
}

func decodeBody(raw string) (subject, fromName, fromAddr, body string) {
	msg, err := mail.ReadMessage(strings.NewReader(raw))
	if err != nil {
		return "", "", "", raw
	}
	dec := &mime.WordDecoder{}
	subject, _ = dec.DecodeHeader(msg.Header.Get("Subject"))
	if addr, err := mail.ParseAddress(msg.Header.Get("From")); err == nil {
		fromName, fromAddr = addr.Name, addr.Address
		if dn, e := dec.DecodeHeader(fromName); e == nil {
			fromName = dn
		}
	}
	b, _ := io.ReadAll(io.LimitReader(msg.Body, 1<<20))
	body = extractText(string(b), msg.Header.Get("Content-Type"),
		msg.Header.Get("Content-Transfer-Encoding"))
	return
}

// extractText 粗提纯文本：multipart 拆段解 base64/qp，非 multipart 按编码解
func extractText(s, ctype, enc string) string {
	if strings.Contains(ctype, "multipart/") {
		var parts []string
		for _, seg := range strings.Split(s, "\n--") {
			head, rest, ok := strings.Cut(seg, "\n\n")
			if !ok {
				head, rest, ok = strings.Cut(seg, "\r\n\r\n")
			}
			if !ok {
				continue
			}
			hl := strings.ToLower(head)
			if strings.Contains(hl, "text/html") && !strings.Contains(hl, "text/plain") {
				continue
			}
			parts = append(parts, decodePart(rest, hl))
		}
		if len(parts) > 0 {
			return strings.Join(parts, "\n")
		}
	}
	return decodePart(s, strings.ToLower(enc))
}

func decodePart(s, hint string) string {
	s = strings.TrimSpace(s)
	if strings.Contains(hint, "base64") {
		clean := strings.Map(func(r rune) rune {
			if strings.ContainsRune("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=", r) {
				return r
			}
			return -1
		}, s)
		if b, err := base64.StdEncoding.DecodeString(clean); err == nil {
			return string(b)
		}
	}
	if strings.Contains(hint, "quoted-printable") {
		if b, err := io.ReadAll(quotedprintable.NewReader(
			bytes.NewReader([]byte(s)))); err == nil {
			return string(b)
		}
	}
	return s
}

// ---------- 扫信主流程 ----------

// isOwnReplyMail 防套娃：Re: 回复主题、自己发的回信（标记头/
// Auto-Submitted/回信主题/回信正文）不处理、不再回。自己发给自己
// 的原始登记信（主题「自动兑换登记」、无回信标记）不跳过。
func isOwnReplyMail(subject, fromAddr, raw string, a mailAccount) bool {
	head := raw
	if i := strings.Index(head, "\r\n\r\n"); i >= 0 {
		head = head[:i]
	} else if i := strings.Index(head, "\n\n"); i >= 0 {
		head = head[:i]
	}
	hl := strings.ToLower(head)
	if strings.Contains(hl, "x-ruinyan-auto-reply:") {
		return true
	}
	if i := strings.Index(hl, "auto-submitted:"); i >= 0 {
		v := strings.TrimSpace(hl[i+len("auto-submitted:"):])
		if v != "" && !strings.HasPrefix(v, "no") {
			return true
		}
	}
	subj := strings.TrimSpace(subject)
	low := strings.ToLower(subj)
	for _, p := range []string{"re:", "re：", "fw:", "fwd:", "回复:", "回复：", "答复:", "答复：", "转发:", "转发："} {
		if strings.HasPrefix(low, p) {
			return true
		}
	}
	own := fromAddr != "" && (strings.EqualFold(fromAddr, a.from) ||
		strings.EqualFold(fromAddr, a.user))
	if own && (subj == "自动兑换登记成功" || subj == "自动兑换登记失败" ||
		strings.Contains(raw, "登记成功：") ||
		strings.Contains(raw, "登记失败：")) {
		return true
	}
	return false
}

func mailScan(cfg *Config, force bool) (string, error) {
	mc := &cfg.Mail
	interval := mc.IntervalMin
	if interval <= 0 {
		interval = 10
	}
	if !mc.Enabled && !force {
		return "扫信未启用，跳过", nil
	}
	if !force && mc.LastScanAt > 0 &&
		time.Now().Unix()-mc.LastScanAt < int64(interval*60) {
		return fmt.Sprintf("距上次扫信不到 %d 分钟，跳过", interval), nil
	}
	a := resolveMailAccount(mc)
	if a.imapHost == "" || a.user == "" || a.pass == "" {
		return "", fmt.Errorf("收信账号没配好（单独填或先配通知邮件通道账号）")
	}
	c, err := imapDial(a)
	if err != nil {
		return "", err
	}
	defer func() { c.cmd("LOGOUT"); c.conn.Close() }()
	if _, err := c.cmd("SELECT INBOX"); err != nil {
		return "", err
	}
	lines, err := c.cmd("UID SEARCH UNSEEN")
	if err != nil {
		return "", err
	}
	var uids []int
	for _, l := range lines {
		if strings.HasPrefix(l, "* SEARCH") {
			for _, f := range strings.Fields(l)[2:] {
				if n, e := strconv.Atoi(f); e == nil && n > mc.LastUID {
					uids = append(uids, n)
				}
			}
		}
	}
	sort.Ints(uids)
	if len(uids) > 20 {
		uids = uids[len(uids)-20:]
	}
	done, failed := 0, 0
	maxUID := mc.LastUID
	for _, uid := range uids {
		if uid > maxUID {
			maxUID = uid
		}
		raw, err := c.fetchBody(uid)
		if err != nil {
			continue
		}
		subject, fromName, fromAddr, body := decodeBody(raw)
		if !strings.Contains(subject, "自动兑换登记") {
			continue // 不是登记邮件：不标已读、不打扰
		}
		if isOwnReplyMail(subject, fromAddr, raw, a) {
			// 回信/自己发的回信：标已读跳过，不再回一封套娃
			c.cmd(fmt.Sprintf("UID STORE %d +FLAGS (\\Seen)", uid))
			continue
		}
		cred := parseCookie(body)
		var replyLines []string
		entries := 0
		if len(cred) == 0 {
			replyLines = append(replyLines, "登记失败：正文没解析出 cookie。"+
				"主题写「自动兑换登记」，正文贴米游社 cookie（cookie_token/ltoken 等键值），"+
				"可写游戏名只登一款，不写四款都查、有角色的登记。")
			failed++
		} else {
			lines := registerCookie(cfg, cred, explicitGames(subject+"\n"+body), fromName, fromAddr)
			replyLines = append(replyLines, lines...)
			for _, l := range lines {
				if strings.Contains(l, "登记成功") {
					entries++
				}
			}
			if entries > 0 {
				done++
			} else {
				failed++
			}
		}
		if fromAddr != "" && len(replyLines) > 0 {
			subj := "自动兑换登记成功"
			if entries == 0 {
				subj = "自动兑换登记失败"
			}
			if err := sendMail(a, fromAddr, subj,
				strings.Join(replyLines, "\n")); err != nil {
				replyLines = append(replyLines, "（回信发送失败："+err.Error()+"）")
			}
		}
		c.cmd(fmt.Sprintf("UID STORE %d +FLAGS (\\Seen)", uid))
		saveCfg(cfg)
	}
	mc.LastUID = maxUID
	mc.LastScanAt = time.Now().Unix()
	mc.LastScan = time.Now().Format("2006-01-02 15:04:05")
	mc.LastResult = fmt.Sprintf("未读新邮件 %d 封，登记成功 %d，失败 %d",
		len(uids), done, failed)
	saveCfg(cfg)
	return "扫信完成：" + mc.LastResult, nil
}

// mailRedeemResults 兑换后按登记邮箱回结果（没邮箱的跳过）
func mailRedeemResults(cfg *Config, g, code string, perPlayer []playerLine) {
	byEmail := map[string][]string{}
	for _, pl := range perPlayer {
		if pl.email != "" {
			byEmail[pl.email] = append(byEmail[pl.email], pl.line)
		}
	}
	if len(byEmail) == 0 {
		return
	}
	a := resolveMailAccount(&cfg.Mail)
	for email, lines := range byEmail {
		sendMail(a, email, gameName(g)+"自动兑换结果 "+code,
			strings.Join(lines, "\n"))
	}
}
