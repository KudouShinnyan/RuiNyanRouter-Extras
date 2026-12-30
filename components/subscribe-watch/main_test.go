package main

import "testing"

func TestDetectKind(t *testing.T) {
	cases := map[string]string{
		"https://github.com/KudouShinnyan/RuiNyanBot": "github",
		"github.com/a/b": "github",
		"https://gitee.com/KudouShinnyan/RuiNyanBot": "gitee",
		"https://example.com/feed.xml":               "feed",
		"https://example.com/rss":                    "feed",
		"https://example.com/page":                   "page",
	}
	for u, want := range cases {
		if got := detectKind(u); got != want {
			t.Errorf("detectKind(%s)=%s want %s", u, got, want)
		}
	}
}

func TestParseFeed(t *testing.T) {
	b := []byte(`<rss><channel><item><title>v1.2 发布</title>` +
		`<link>https://example.com/v12</link><guid>id-12</guid></item>` +
		`<item><title>旧</title></item></channel></rss>`)
	id, title, link, err := parseFeed(b)
	if err != nil || id != "feed:id-12" || title != "v1.2 发布" ||
		link != "https://example.com/v12" {
		t.Fatalf("parseFeed=%q %q %q %v", id, title, link, err)
	}
}
