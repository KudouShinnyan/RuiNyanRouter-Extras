package main

import "testing"

func TestParseRegistration(t *testing.T) {
	entries, fail := parseRegistration("自动兑换登记",
		"游戏：寒霜\n玩家ID：12345678\n区号：340\n昵称：小明", "发件人")
	if fail != "" || len(entries) != 1 || entries[0].game != "wos" ||
		entries[0].id != "12345678" || entries[0].kid != "340" ||
		entries[0].name != "小明" {
		t.Fatalf("寒霜单款: %+v fail=%q", entries, fail)
	}
	entries, fail = parseRegistration("自动兑换登记",
		"游戏：寒霜 玩家ID：11111111 区号：100\n游戏：无尽冬日 玩家ID：22222222 王国：200", "")
	if len(entries) != 2 || entries[1].game != "wjdr" || entries[1].kid != "200" {
		t.Fatalf("两款: %+v fail=%q", entries, fail)
	}
	entries, fail = parseRegistration("自动兑换登记 无尽",
		"玩家ID：33333333\n王国：55", "")
	if len(entries) != 1 || entries[0].game != "wjdr" {
		t.Fatalf("主题带游戏: %+v fail=%q", entries, fail)
	}
	entries, fail = parseRegistration("自动兑换登记", "随便写写", "")
	if len(entries) != 0 || fail == "" {
		t.Fatalf("坏格式应失败: %+v fail=%q", entries, fail)
	}
}

func TestParseSources(t *testing.T) {
	act, _ := parseSource("wostools", "<p>ABC12345\nActive</p><p>OLD12345\nExpired</p>")
	if !act["ABC12345"] || act["OLD12345"] {
		t.Fatalf("wostools: %v", act)
	}
	act, _ = parseSource("whiteoutredeem",
		`<code data-code-value>XYZ98765</code><span>active</span>`+
			`<code data-code-value>OLD98765</code><span>expired</span>`)
	if !act["XYZ98765"] || act["OLD98765"] {
		t.Fatalf("whiteoutredeem: %v", act)
	}
	act, _ = parseSource("taptap", "兑换码：丰收与欢宴 结束时间：2027-01-10")
	if !act["丰收与欢宴"] {
		t.Fatalf("taptap: %v", act)
	}
}

func TestIsOwnReplyMail(t *testing.T) {
	a := mailAccount{user: "me@qq.com", from: "me@qq.com"}
	cases := []struct {
		subject, from, raw string
		want               bool
	}{
		{"Re: 自动兑换登记", "me@qq.com", "Subject: x\r\n\r\n没解析出登记内容", true},
		{"Re: Re: 自动兑换登记", "other@qq.com", "Subject: x\r\n\r\n", true},
		{"回复：自动兑换登记", "other@qq.com", "Subject: x\r\n\r\n", true},
		{"自动兑换登记", "me@qq.com", "Subject: x\r\n\r\n无尽冬日 12345678 393", false},
		{"自动兑换登记", "other@qq.com", "Subject: x\r\n\r\n无尽冬日 12345678 393", false},
		{"自动兑换登记成功", "me@qq.com", "Subject: x\r\n\r\n登记成功：", true},
		{"自动兑换登记失败", "me@qq.com", "Subject: x\r\n\r\n登记失败：", true},
		{"自动兑换登记", "me@qq.com", "X-RuiNyan-Auto-Reply: 1\r\nSubject: x\r\n\r\n", true},
		{"自动兑换登记", "other@qq.com", "Auto-Submitted: auto-replied\r\nSubject: x\r\n\r\n", true},
	}
	for _, c := range cases {
		if got := isOwnReplyMail(c.subject, c.from, c.raw, a); got != c.want {
			t.Errorf("isOwnReplyMail(%q,%q)=%v want %v", c.subject, c.from, got, c.want)
		}
	}
}

func TestParseSignKey(t *testing.T) {
	if k := parseSignKey("WOS_ENCRYPT_KEY = \"abcd1234efgh\"\n"); k != "abcd1234efgh" {
		t.Fatalf("解析: %q", k)
	}
	if k := parseSignKey("WOS_ENCRYPT_KEY='abcd1234efgh'"); k != "abcd1234efgh" {
		t.Fatalf("单引号: %q", k)
	}
	if k := parseSignKey("没有常量"); k != "" {
		t.Fatalf("无常量应空: %q", k)
	}
	if k := parseSignKey("WOS_ENCRYPT_KEY = \"short\""); k != "" {
		t.Fatalf("太短应空: %q", k)
	}
}

func TestMirrorPrefixes(t *testing.T) {
	t.Setenv("MIRRORS", "")
	got := mirrorPrefixes()
	want := []string{"https://gh-proxy.com/", "https://ghproxy.net/", "https://mirror.ghproxy.com/", "DIRECT"}
	if len(got) != len(want) {
		t.Fatalf("镜像顺序: %v", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("镜像顺序: %v", got)
		}
	}
	t.Setenv("MIRRORS", "https://example.com/ DIRECT")
	if got := mirrorPrefixes(); len(got) != 2 || got[0] != "https://example.com/" {
		t.Fatalf("MIRRORS 覆盖: %v", got)
	}
}

func TestFetchSignKeyWjdrEmbedded(t *testing.T) {
	k, err := fetchSignKey("wjdr")
	if err != nil || len(k) < 8 {
		t.Fatalf("无尽内嵌密钥应可取: err=%v len=%d", err, len(k))
	}
}
