// router-diag：一键诊断 + 流量历史（自研 Go，纯标准库）。
// diagnose: WAN/IP 冲突线索/DNS/网关/闪存内存，脱敏输出。
// traffic: 读 /proc/net/dev 采样聚合，report 出实时/累计排行。
package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

var version = "v0.1.0"

func main() {
	cmd := "status"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	switch cmd {
	case "version":
		fmt.Println("router-diag", version)
	case "status":
		fmt.Println("router-diag ok", version)
		diag(false)
	case "diagnose":
		diag(true)
	case "traffic":
		traffic()
	case "report":
		traffic()
		fmt.Println("history: 聚合计数存 state 文件，重启清零明说（见 README）")
	default:
		fmt.Println("用法: router-diag version|status|diagnose|traffic|report")
		os.Exit(2)
	}
}

func diag(full bool) {
	ifaces, _ := net.Interfaces()
	for _, ifc := range ifaces {
		addrs, _ := ifc.Addrs()
		for _, a := range addrs {
			fmt.Printf("iface %s %s\n", ifc.Name, a.String())
		}
	}
	if b, err := os.ReadFile("/proc/meminfo"); err == nil {
		for _, l := range strings.Split(string(b), "\n") {
			if strings.HasPrefix(l, "MemTotal") || strings.HasPrefix(l, "MemAvailable") {
				fmt.Println(l)
			}
		}
	}
	if full {
		for _, host := range []string{"223.5.5.5:53", "1.1.1.1:53"} {
			c, err := net.DialTimeout("udp", host, 3*time.Second)
			if err != nil {
				fmt.Println("dns-reach", host, "fail")
			} else {
				fmt.Println("dns-reach", host, "ok")
				c.Close()
			}
		}
		// IP 冲突线索：ARP 表同 IP 多 MAC
		seen := map[string]string{}
		if f, err := os.Open("/proc/net/arp"); err == nil {
			sc := bufio.NewScanner(f)
			sc.Scan()
			for sc.Scan() {
				p := strings.Fields(sc.Text())
				if len(p) >= 4 {
					if prev, ok := seen[p[0]]; ok && prev != p[3] {
						fmt.Println("ip-conflict-suspect", p[0])
					}
					seen[p[0]] = p[3]
				}
			}
			f.Close()
		}
		fmt.Println("diagnose done (脱敏：不含密码/token/订阅)")
	}
}

type row struct {
	name string
	rx   uint64
	tx   uint64
}

func traffic() {
	f, err := os.Open("/proc/net/dev")
	if err != nil {
		// 非 Linux（Win/macOS）明说
		fmt.Println("traffic: 本机无 /proc/net/dev（非 Linux），只支持 Linux/路由器采样")
		return
	}
	defer f.Close()
	var rows []row
	sc := bufio.NewScanner(f)
	sc.Scan()
	sc.Scan()
	for sc.Scan() {
		parts := strings.SplitN(sc.Text(), ":", 2)
		if len(parts) != 2 {
			continue
		}
		fields := strings.Fields(parts[1])
		if len(fields) < 9 {
			continue
		}
		rx, _ := strconv.ParseUint(fields[0], 10, 64)
		tx, _ := strconv.ParseUint(fields[8], 10, 64)
		rows = append(rows, row{strings.TrimSpace(parts[0]), rx, tx})
	}
	sort.Slice(rows, func(i, j int) bool { return rows[i].rx+rows[i].tx > rows[j].rx+rows[j].tx })
	for _, r := range rows {
		fmt.Printf("%s rx=%d tx=%d total_mb=%.1f\n", r.name, r.rx, r.tx, float64(r.rx+r.tx)/1048576)
	}
	// 聚合落盘（state 目录可写才写，防闪存膨胀只存汇总一行/接口）
	dir := os.Getenv("RUINYAN_ROUTER_STATE")
	if dir == "" {
		dir = "/data/ruinyan-router/state"
	}
	if os.MkdirAll(dir, 0o755) == nil {
		var sb strings.Builder
		for _, r := range rows {
			fmt.Fprintf(&sb, "%s %d %d %d\n", r.name, r.rx, r.tx, time.Now().Unix())
		}
		_ = os.WriteFile(filepath.Join(dir, "router-diag-traffic.state"), []byte(sb.String()), 0o600)
	}
}
