package main

import (
	"strings"
	"testing"
	"time"
)

func TestSymbol(t *testing.T) {
	cases := map[string]string{
		"600519": "sh600519", "000001": "sz000001", "159915": "sz159915",
		"510300": "sh510300", "830799": "bj830799", "sh600519": "sh600519",
	}
	for in, want := range cases {
		if got := symbol(in); got != want {
			t.Errorf("symbol(%s)=%s want %s", in, got, want)
		}
	}
	if got := symbol("sh510300"); got != "sh510300" {
		t.Errorf("sh510300=%s", got)
	}
}

func TestParseQuote(t *testing.T) {
	f := make([]string, 40)
	f[0], f[2], f[3], f[4], f[32] = "1", "600519", "1500.50", "1490.00", "0.70"
	price, pct, err := parseQuote(`v_sh600519="` + strings.Join(f, "~") + `";`)
	if err != nil || price != 1500.50 || pct != 0.70 {
		t.Fatalf("parseQuote=%v %v %v", price, pct, err)
	}
}

func TestEvalRuleOncePerDay(t *testing.T) {
	r := &Rule{Code: "600519", Buy: 1400, Sell: 1600, NearPct: 2}
	if msg := evalRule(r, 1399, -1, "2026-12-31"); msg == "" {
		t.Fatal("到买入价应提醒")
	}
	if msg := evalRule(r, 1398, -1, "2026-12-31"); msg != "" {
		t.Fatal("同日同方向不重复")
	}
	if msg := evalRule(r, 1398, -1, "2027-01-01"); msg == "" {
		t.Fatal("次日应再提醒")
	}
	r2 := &Rule{Code: "000001", Buy: 10, NearPct: 2}
	if msg := evalRule(r2, 10.15, 0, "2026-12-31"); msg == "" {
		t.Fatal("接近买入价应提醒")
	}
}

func TestTradingNow(t *testing.T) {
	// 2026-12-31 周四 10:00 CST = 02:00 UTC
	if !tradingNow(time.Date(2026, 12, 31, 2, 0, 0, 0, time.UTC)) {
		t.Fatal("周四上午应交易")
	}
	// 周四 12:00 CST 午休
	if tradingNow(time.Date(2026, 12, 31, 4, 0, 0, 0, time.UTC)) {
		t.Fatal("午休不交易")
	}
	// 2027-01-02 周六 10:00 CST
	if tradingNow(time.Date(2027, 1, 2, 2, 0, 0, 0, time.UTC)) {
		t.Fatal("周六不交易")
	}
}

func TestParseSina(t *testing.T) {
	price, pct, err := parseSina(`var hq_str_sh510300="x,3.981,3.988,4.032,4.039";`)
	if err != nil || price != 4.032 || pct < 1.09 || pct > 1.11 {
		t.Fatalf("parseSina=%v %v %v", price, pct, err)
	}
}
