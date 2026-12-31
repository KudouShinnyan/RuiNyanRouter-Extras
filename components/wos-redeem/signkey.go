package main

// 签名密钥自动获取：寒霜密钥是兑换接口的固定密钥，公开仓库
// justncodes/wos-giftcode 的 redeem_codes.py 里有公开常量
// WOS_ENCRYPT_KEY。二进制从 raw 文本解析存本机配置（600），
// 密钥值不入仓、不回显、不进日志。拉取复用 extras.sh
// fetch_mirrored 口径：镜像优先、直连兜底，MIRRORS 环境变量可覆盖
// （空格分隔前缀，DIRECT 表示直连）。解析不到不覆盖已有密钥。
// 无尽没有对应公开来源，只能手动填高级设置。

import (
	_ "embed"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"
)

//go:embed wjdr-sign-key.txt
var wjdrSignKeyEmbedded string

const wosSignKeyRawURL = "https://raw.githubusercontent.com/justncodes/wos-giftcode/main/redeem_codes.py"

var wosSignKeyRe = regexp.MustCompile(`WOS_ENCRYPT_KEY\s*=\s*["']([^"']+)["']`)

// parseSignKey 从公开仓源码文本里解析密钥常量；解析不到返回空。
func parseSignKey(text string) string {
	m := wosSignKeyRe.FindStringSubmatch(text)
	if m == nil {
		return ""
	}
	key := strings.TrimSpace(m[1])
	if len(key) < 8 || len(key) > 64 {
		return ""
	}
	for _, r := range key {
		if r <= ' ' || r == '"' || r == '\'' {
			return ""
		}
	}
	return key
}

// mirrorPrefixes 与 extras.sh fetch_mirrored 一致的镜像顺序。
func mirrorPrefixes() []string {
	if v := strings.TrimSpace(os.Getenv("MIRRORS")); v != "" {
		return strings.Fields(v)
	}
	return []string{
		"https://gh-proxy.com/",
		"https://ghproxy.net/",
		"https://mirror.ghproxy.com/",
		"DIRECT",
	}
}

// fetchSignKeyText 按镜像顺序拉 raw 文本，单个超时短、失败换下一个。
func fetchSignKeyText(rawURL string) (string, error) {
	c := &http.Client{Timeout: 8 * time.Second}
	var lastErr error
	for _, prefix := range mirrorPrefixes() {
		u := rawURL
		if prefix != "DIRECT" {
			u = prefix + rawURL
		}
		req, err := http.NewRequest("GET", u, nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("User-Agent", browserUA)
		resp, err := c.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		b, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		resp.Body.Close()
		if err != nil || resp.StatusCode != 200 || len(b) == 0 {
			lastErr = fmt.Errorf("HTTP %d", resp.StatusCode)
			continue
		}
		return string(b), nil
	}
	return "", fmt.Errorf("镜像与直连都拉不到公开仓源码：%v", lastErr)
}

// fetchSignKey 自动获取某款的签名密钥：寒霜从上游公开仓解析，
// 无尽用内嵌的 wjdr-sign-key.txt。手动填的密钥在配置里优先，
// ensureSignKey 只在为空时调用本函数，不覆盖手动值。
func fetchSignKey(g string) (string, error) {
	if g == "wjdr" {
		key := strings.TrimSpace(wjdrSignKeyEmbedded)
		if key == "" {
			return "", fmt.Errorf("%s内嵌签名密钥为空，只能在高级设置里手动填", gameName(g))
		}
		return key, nil
	}
	if g != "wos" {
		return "", fmt.Errorf("不认识的游戏 %s", g)
	}
	text, err := fetchSignKeyText(wosSignKeyRawURL)
	if err != nil {
		return "", err
	}
	key := parseSignKey(text)
	if key == "" {
		return "", fmt.Errorf("公开仓源码里没解析到签名密钥常量（上游可能改了写法），手动填高级设置")
	}
	return key, nil
}

// ensureSignKey 密钥为空时自动获取一次并存本机；已有不抓（低频）。
// 抓不到不覆盖、不报错打断，返回说明给调用方提示手动填。
func ensureSignKey(cfg *Config, g string) string {
	gc := cfg.game(g)
	if gc.SignKey != "" {
		return ""
	}
	key, err := fetchSignKey(g)
	if err != nil {
		return err.Error()
	}
	gc.SignKey = key
	if err := saveCfg(cfg); err != nil {
		return "签名密钥已获取但存配置失败：" + err.Error()
	}
	return ""
}

// refreshSignKey 签名失败时重新抓一次；抓到且与旧的不同才换，
// 解析不到保留旧密钥。返回是否换了新密钥。
func refreshSignKey(g string, gc *GameCfg) bool {
	key, err := fetchSignKey(g)
	if err != nil || key == "" || key == gc.SignKey {
		return false
	}
	gc.SignKey = key
	return true
}
