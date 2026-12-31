// voice UDP-over-TCP relay: for environments where UDP egress is
// blocked (only HTTP proxy out). Client opens TCP, sends one line
// "AUTH <token> <ip> <port>\n", then length-prefixed frames
// (uint16 BE + payload) both ways; relay forwards as UDP datagrams
// to the target and back. Token required; bind only where trusted
// (e.g. tailnet/LAN), never expose unauthenticated to the internet.
package main

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"strconv"
	"strings"
	"time"
)

var version = "dev"

func main() {
	if len(os.Args) > 1 && (os.Args[1] == "version" || os.Args[1] == "--version" || os.Args[1] == "-version") {
		fmt.Println("udp-relay", version)
		return
	}
	addr := "127.0.0.1:1056"
	if len(os.Args) > 1 {
		addr = os.Args[1]
	}
	token := os.Getenv("RELAY_TOKEN")
	fixedTarget := os.Getenv("RELAY_TARGET") // host:port; empty = per-connection target
	allow := os.Getenv("RELAY_ALLOW")        // comma IP prefixes; empty = any
	if token == "" {
		fmt.Fprintln(os.Stderr, "RELAY_TOKEN required")
		os.Exit(1)
	}
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		panic(err)
	}
	fmt.Println("udp relay listening on", addr)
	for {
		c, err := ln.Accept()
		if err != nil {
			continue
		}
		go handle(c, token, fixedTarget, allow)
	}
}

func handle(c net.Conn, token, fixedTarget, allow string) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(15 * time.Second))
	r := bufio.NewReader(c)
	line, err := r.ReadString('\n')
	if err != nil {
		return
	}
	parts := strings.Fields(strings.TrimSpace(line))
	if len(parts) != 4 || parts[0] != "AUTH" || parts[1] != token {
		return
	}
	host, portStr := parts[2], parts[3]
	if fixedTarget != "" {
		if h, p, err := net.SplitHostPort(fixedTarget); err == nil {
			host, portStr = h, p
		}
	}
	if allow != "" {
		ok := false
		for _, pre := range strings.Split(allow, ",") {
			if pre != "" && strings.HasPrefix(host, pre) {
				ok = true
			}
		}
		if !ok {
			return
		}
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return
	}
	udp, err := net.Dial("udp", net.JoinHostPort(host, portStr))
	if err != nil {
		return
	}
	defer udp.Close()
	c.SetDeadline(time.Time{})
	if tc, ok := c.(*net.TCPConn); ok {
		tc.SetKeepAlive(true)
		tc.SetNoDelay(true)
	}
	if _, err := c.Write([]byte("OK\n")); err != nil {
		return
	}
	done := make(chan struct{}, 2)
	// TCP frames -> UDP
	go func() {
		defer func() { done <- struct{}{} }()
		hdr := make([]byte, 2)
		for {
			if _, err := io.ReadFull(r, hdr); err != nil {
				return
			}
			n := int(binary.BigEndian.Uint16(hdr))
			if n > 4096 {
				return
			}
			buf := make([]byte, n)
			if _, err := io.ReadFull(r, buf); err != nil {
				return
			}
			if _, err := udp.Write(buf); err != nil {
				return
			}
		}
	}()
	// UDP -> TCP frames
	go func() {
		defer func() { done <- struct{}{} }()
		buf := make([]byte, 4096)
		for {
			udp.SetReadDeadline(time.Now().Add(10 * time.Minute))
			n, err := udp.Read(buf)
			if err != nil {
				return
			}
			frame := make([]byte, 2+n)
			binary.BigEndian.PutUint16(frame, uint16(n))
			copy(frame[2:], buf[:n])
			if _, err := c.Write(frame); err != nil {
				return
			}
		}
	}()
	<-done
}
