package main

// 邮件登记：群友发邮件到收信邮箱，主题「自动兑换登记」，正文写
// 游戏/玩家ID/区号王国；定时短连 IMAP 只扫未读新邮件自动登记，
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

type regEntry struct {
	game, name, id, kid string
}

var (
	reID  = regexp.MustCompile(`(?:玩家ID|角色ID|玩家id|角色id|ID|id)[:：\s]*(\d{5,12})`)
	reKid = regexp.MustCompile(`(?:区号|王国|州号|kid|KID)[:：\s]*(\d{1,6})`)
	reNm  = regexp.MustCompile(`(?:昵称|名字|名称)[:：\s]*([^\s，。；、]{1,30})`)
)

func gameOfText(s string) string {
	if strings.Contains(s, "无尽") || strings.Contains(strings.ToLower(s), "wjdr") {
		return "wjdr"
	}
	if strings.Contains(s, "寒霜") || strings.Contains(strings.ToLower(s), "wos") ||
		strings.Contains(s, "Whiteout") {
		return "wos"
	}
	return ""
}

// parseRegistration 正文可写一款或两款：按游戏关键词切段逐段找 ID/区号；
// 只写一款时整篇找。返回条目与失败原因。
func parseRegistration(subject, body, senderName string) ([]regEntry, string) {
	text := subject + "\n" + body
	// 按行聚合：出现游戏名的行开启新段
	type seg struct{ game, text string }
	var segs []seg
	cur := seg{game: gameOfText(subject)}
	for _, line := range strings.Split(body, "\n") {
		if g := gameOfText(line); g != "" && (cur.text != "" || cur.game != g) {
			if strings.TrimSpace(cur.text) != "" {
				segs = append(segs, cur)
			}
			cur = seg{game: g}
		}
		cur.text += line + "\n"
	}
	if strings.TrimSpace(cur.text) != "" {
		segs = append(segs, cur)
	}
	if len(segs) == 0 {
		segs = []seg{{game: gameOfText(text), text: body}}
	}
	var out []regEntry
	var fails []string
	for _, s := range segs {
		idm := reID.FindStringSubmatch(s.text)
		kidm := reKid.FindStringSubmatch(s.text)
		if idm == nil && kidm == nil && s.game == "" {
			continue
		}
		if s.game == "" {
			fails = append(fails, "没写游戏（寒霜还是无尽）")
			continue
		}
		if idm == nil {
			fails = append(fails, gameName(s.game)+"没找到玩家ID")
			continue
		}
		if kidm == nil {
			fails = append(fails, gameName(s.game)+"没找到"+kidName(s.game))
			continue
		}
		name := senderName
		if nm := reNm.FindStringSubmatch(s.text); nm != nil {
			name = nm[1]
		}
		if name == "" {
			name = "邮件登记"
		}
		out = append(out, regEntry{game: s.game, name: name, id: idm[1], kid: kidm[1]})
	}
	if len(out) == 0 && len(fails) == 0 {
		fails = append(fails, "没解析出游戏/玩家ID/区号王国")
	}
	return out, strings.Join(fails, "；")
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
		entries, failReason := parseRegistration(subject, body, fromName)
		var replyLines []string
		for _, e := range entries {
			gc := cfg.game(e.game)
			found := false
			for i := range gc.Players {
				if gc.Players[i].ID == e.id {
					gc.Players[i] = Player{Name: e.name, ID: e.id, Kid: e.kid, Email: fromAddr}
					found = true
				}
			}
			if !found {
				gc.Players = append(gc.Players,
					Player{Name: e.name, ID: e.id, Kid: e.kid, Email: fromAddr})
			}
			replyLines = append(replyLines, fmt.Sprintf(
				"%s登记成功：%s（%s%s），新码出来自动帮你兑，结果邮件回你。",
				gameName(e.game), e.name, kidName(e.game), e.kid))
			done++
		}
		if failReason != "" {
			replyLines = append(replyLines, "登记失败："+failReason+
				"。正文这样写就行：\n游戏：寒霜\n玩家ID：12345678\n区号：340\n（无尽写 游戏：无尽 / 玩家ID / 王国）")
			failed++
		}
		if fromAddr != "" && len(replyLines) > 0 {
			subj := "自动兑换登记成功"
			if len(entries) == 0 {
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
