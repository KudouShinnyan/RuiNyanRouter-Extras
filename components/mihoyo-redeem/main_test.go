package main

import "testing"

func TestExtractNearKeyword(t *testing.T) {
	out := extractNearKeyword("前瞻兑换码：ABCD1234EFGH 有效期至明天，别的 LONGTOKEN12345 不在附近")
	if !out["ABCD1234EFGH"] {
		t.Fatalf("没提取到码: %v", out)
	}
}

func TestParseCookie(t *testing.T) {
	cred := parseCookie("cookie_token=abc; ltuid=123; junk=1 ltoken_v2=xyz")
	if cred["cookie_token"] != "abc" || cred["ltoken_v2"] != "xyz" || cred["junk"] != "" {
		t.Fatalf("cookie 解析不对: %v", cred)
	}
}

func TestExplicitGames(t *testing.T) {
	g := explicitGames("只登原神和崩三")
	if len(g) != 2 || g[0] != "genshin" || g[1] != "bh3" {
		t.Fatalf("点名游戏不对: %v", g)
	}
	if len(explicitGames("自动兑换登记")) != 0 {
		t.Fatal("没点名应为空")
	}
}

func TestClassify(t *testing.T) {
	if s, _ := classify(0, ""); s != "success" {
		t.Fatal(s)
	}
	if s, _ := classify(-2017, ""); s != "already" {
		t.Fatal(s)
	}
	if s, _ := classify(-100, ""); s != "login_expired" {
		t.Fatal(s)
	}
}

func TestDefaultsOfficialSources(t *testing.T) {
	c := defaults()
	for _, g := range gameOrder {
		if len(c.Games[g].Sources) != 3 {
			t.Fatalf("%s 官方源应为3个", g)
		}
	}
}
