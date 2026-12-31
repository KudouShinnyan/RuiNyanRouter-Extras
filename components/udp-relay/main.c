/*
 * udp-relay — UDP-over-TCP 中继（本仓自研，C 实现，行为对齐旧 Go 版；
 * 旧版 Release 保留可回退，仓内只留 C 版）。
 * Linux/macOS 走 POSIX socket+fork，Windows 走 Winsock+线程，
 * 协议与语义三平台一致。
 *
 * 给 UDP 出不去的环境（只有 HTTP 代理出口）代发 UDP：客户端 TCP 连
 * 中继，发一行 "AUTH <token> <目标IP> <目标端口>\n"，之后双向长度
 * 前缀帧（uint16 BE + 载荷，单帧载荷上限 4096），中继转发为 UDP
 * 数据报并回传。token 必填（RELAY_TOKEN）；RELAY_TARGET 固定目标
 * （host:port，覆盖客户端指定）、RELAY_ALLOW 目标 IP 前缀白名单
 * （逗号分隔）可选。只绑回环/局域网/tailnet，别裸暴露公网。
 *
 * 连接语义与 Go 版一致：AUTH 行 15 秒内没发完断开；鉴权/白名单/
 * 端口/目标拨号任一失败直接断开（不回错误信息）；成功回 "OK\n"；
 * 任一方向结束或出错整条连接关闭；UDP 侧 10 分钟没收到数据断开。
 */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#endif
#ifdef __APPLE__
#define _DARWIN_C_SOURCE 1 /* AF_LINK/struct if_data/u_char 等可见性 */
#endif

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <process.h>
typedef SOCKET sock_t;
#define SOCK_INVALID INVALID_SOCKET
static int sock_close(sock_t s) { return closesocket(s); }
static int sock_poll(struct pollfd *fds, unsigned long n, int ms)
{
    return WSAPoll(fds, n, ms);
}
static int sock_interrupted(void) { return WSAGetLastError() == WSAEINTR; }
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>
typedef int sock_t;
#define SOCK_INVALID (-1)
static int sock_close(sock_t s) { return close(s); }
static int sock_poll(struct pollfd *fds, unsigned long n, int ms)
{
    return poll(fds, n, ms);
}
static int sock_interrupted(void) { return errno == EINTR; }
#endif

#ifndef UDP_RELAY_VERSION
#define UDP_RELAY_VERSION "v0.2.0"
#endif

#define MAX_FRAME 4096
#define AUTH_TIMEOUT_MS 15000
#define UDP_IDLE_MS (10 * 60 * 1000)
/* Go 版 AUTH 行无长度上限（bufio 动态增长）；C 版给足余量封顶，
 * 超长直接断开，正常 token/地址远够不到。 */
#define AUTH_LINE_MAX 8192

static const char *g_token;
static const char *g_fixed_target; /* RELAY_TARGET，空/NULL = 每连接指定 */
static const char *g_allow;        /* RELAY_ALLOW，空/NULL = 不限 */

static int write_all(sock_t fd, const void *buf, size_t n)
{
    const unsigned char *p = buf;
    while (n > 0) {
        int w = send(fd, (const char *)p, (int)n, 0);
        if (w < 0) {
            if (sock_interrupted())
                continue;
            return -1;
        }
        if (w == 0)
            return -1;
        p += (size_t)w;
        n -= (size_t)w;
    }
    return 0;
}

static long long now_ms(void)
{
#ifdef _WIN32
    return (long long)GetTickCount64();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

/* 解析 host:port（支持 [IPv6]:port）。成功把 host/port 写进缓冲
 * （port 原样字符串），返回 0。对齐 Go net.SplitHostPort 的常见形态：
 * 必须有端口、冒号分隔；不做端口数值校验（调用方再验）。 */
static int split_host_port(const char *s, char *host, size_t hostsz,
                           char *port, size_t portsz)
{
    const char *colon;
    size_t hlen;
    if (s[0] == '[') {
        const char *close = strchr(s, ']');
        if (!close || close[1] != ':')
            return -1;
        hlen = (size_t)(close - (s + 1));
        if (hlen >= hostsz)
            return -1;
        memcpy(host, s + 1, hlen);
        host[hlen] = '\0';
        colon = close + 1;
    } else {
        colon = strrchr(s, ':');
        if (!colon)
            return -1;
        /* 裸 IPv6（多个冒号）Go SplitHostPort 报错，这里同样拒绝 */
        if (strchr(s, ':') != colon)
            return -1;
        hlen = (size_t)(colon - s);
        if (hlen >= hostsz)
            return -1;
        memcpy(host, s, hlen);
        host[hlen] = '\0';
    }
    if (strlen(colon + 1) >= portsz)
        return -1;
    strcpy(port, colon + 1);
    return 0;
}

/* 端口字符串 -> 1..65535，对齐 Go strconv.Atoi + 范围检查
 * （允许前导 +，不允许空格/尾巴）。失败返回 -1。 */
static int parse_port(const char *s)
{
    char *end;
    long v;
    if (!*s)
        return -1;
    errno = 0;
    v = strtol(s, &end, 10);
    if (errno || *end != '\0' || v < 1 || v > 65535)
        return -1;
    return (int)v;
}

/* 解析并 connect UDP 目标（host 可为 IP 或域名，同 Go net.Dial）。
 * 成功返回 fd，失败 -1。 */
static sock_t dial_udp(const char *host, const char *port_str)
{
    struct addrinfo hints, *res = NULL, *ai;
    sock_t fd = SOCK_INVALID;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(host, port_str, &hints, &res) != 0)
        return SOCK_INVALID;
    for (ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd == SOCK_INVALID)
            continue;
        if (connect(fd, ai->ai_addr, (int)ai->ai_addrlen) == 0)
            break;
        sock_close(fd);
        fd = SOCK_INVALID;
    }
    freeaddrinfo(res);
    return fd;
}

/* 监听 addr（host:port，host 可空/域名/IPv6 同 Go net.Listen）。
 * 成功返回 fd 并已 listen，失败 -1。 */
static sock_t listen_tcp(const char *addr)
{
    char host[256], port[32];
    struct addrinfo hints, *res = NULL, *ai;
    sock_t fd = SOCK_INVALID;
    if (split_host_port(addr, host, sizeof host, port, sizeof port) != 0)
        return SOCK_INVALID;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_PASSIVE;
    if (getaddrinfo(host[0] ? host : NULL, port, &hints, &res) != 0)
        return SOCK_INVALID;
    for (ai = res; ai; ai = ai->ai_next) {
        int one = 1;
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd == SOCK_INVALID)
            continue;
#ifndef _WIN32
        /* Go net.Listen 默认 SO_REUSEADDR（Linux 上），对齐之，
         * 重启中继不用等 TIME_WAIT。Windows 上该选项允许抢绑，
         * Go 也不设，这里同样不设。 */
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
#endif
        if (ai->ai_family == AF_INET6) {
            /* Go 双栈监听默认 v6only=0；只绑了具体地址时无影响，
             * 绑 :: 时与 Go 一致可接 IPv4。失败不致命。 */
            int zero = 0;
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY,
                       (const char *)&zero, sizeof zero);
        }
        (void)one;
        if (bind(fd, ai->ai_addr, (int)ai->ai_addrlen) == 0 &&
            listen(fd, 128) == 0)
            break;
        sock_close(fd);
        fd = SOCK_INVALID;
    }
    freeaddrinfo(res);
    return fd;
}

/* 帧拼装状态：先凑 2 字节头，知道长度再凑载荷，整帧齐了发 UDP。 */
struct framer {
    unsigned char frame[2 + MAX_FRAME];
    size_t have;
    size_t need; /* 当前要凑满的字节数：2（帧头）或 2+载荷 */
};

/* 把一段 TCP 字节喂进拼装器，凑齐的帧逐个发 UDP。
 * 返回 0 正常，-1 该断开（帧超限/发送失败，同 Go 版）。 */
static int framer_feed(struct framer *f, sock_t udp, const unsigned char *data,
                       size_t len)
{
    while (len > 0) {
        size_t want = f->need - f->have;
        size_t take = len < want ? len : want;
        memcpy(f->frame + f->have, data, take);
        f->have += take;
        data += take;
        len -= take;
        if (f->have < f->need)
            break;
        if (f->need == 2) {
            unsigned n = ((unsigned)f->frame[0] << 8) | f->frame[1];
            if (n > MAX_FRAME)
                return -1;
            f->need = 2 + n;
            if (n > 0)
                continue;
        }
        /* 整帧齐了（含 0 载荷帧：发空数据报，同 Go 版） */
        if (send(udp, (const char *)(f->frame + 2),
                 (int)(f->need - 2), 0) < 0)
            return -1;
        f->have = 0;
        f->need = 2;
    }
    return 0;
}

/* 一条连接的转发循环。leftover 是 AUTH 行之后已读进缓冲的字节
 * （客户端可能把首帧和 AUTH 放在同一 TCP 段里，Go 版靠 bufio
 * 保留，这里同样不能丢）。 */
static void relay_loop(sock_t tcp, sock_t udp, unsigned char *leftover,
                       size_t leftover_len)
{
    struct framer f = { .have = 0, .need = 2 };
    long long udp_deadline = now_ms() + UDP_IDLE_MS;
    if (framer_feed(&f, udp, leftover, leftover_len) != 0)
        return;
    for (;;) {
        long long remain = udp_deadline - now_ms();
        if (remain <= 0)
            return; /* UDP 10 分钟无数据，同 Go 版读超时断开 */
        struct pollfd pfds[2] = {
            { .fd = tcp, .events = POLLIN },
            { .fd = udp, .events = POLLIN },
        };
        int r = sock_poll(pfds, 2, remain > 60000 ? 60000 : (int)remain);
        if (r < 0) {
            if (sock_interrupted())
                continue;
            return;
        }
        if (r == 0)
            continue; /* 到点复查 UDP 空闲截止 */
        if (pfds[1].revents & (POLLIN | POLLERR | POLLHUP)) {
            unsigned char buf[2 + MAX_FRAME];
            int n = recv(udp, (char *)(buf + 2), MAX_FRAME, 0);
            if (n < 0)
                return; /* 含 ICMP 不可达的 ECONNREFUSED，同 Go 版 */
            buf[0] = (unsigned char)((n >> 8) & 0xff);
            buf[1] = (unsigned char)(n & 0xff);
            if (write_all(tcp, buf, (size_t)n + 2) != 0)
                return;
            udp_deadline = now_ms() + UDP_IDLE_MS;
        }
        if (pfds[0].revents & (POLLIN | POLLERR | POLLHUP)) {
            unsigned char buf[8192];
            int n = recv(tcp, (char *)buf, sizeof buf, 0);
            if (n <= 0)
                return;
            if (framer_feed(&f, udp, buf, (size_t)n) != 0)
                return;
        }
    }
}

static void handle_conn(sock_t tcp)
{
    /* AUTH 行：15 秒总时限内读到 '\n' 为止，多读的字节留给帧解析。
     * buf 放栈上：Windows 一连接一线程、POSIX 一连接一进程，
     * 都不与别的连接共享。 */
    unsigned char buf[AUTH_LINE_MAX + 8192];
    size_t have = 0;
    long long deadline = now_ms() + AUTH_TIMEOUT_MS;
    char *nl = NULL;
    while (!nl) {
        long long remain = deadline - now_ms();
        if (remain <= 0)
            return;
        struct pollfd pfd = { .fd = tcp, .events = POLLIN };
        int r = sock_poll(&pfd, 1, (int)remain);
        if (r < 0 && sock_interrupted())
            continue;
        if (r <= 0)
            return;
        if (have >= sizeof buf)
            return;
        int n = recv(tcp, (char *)(buf + have),
                     (int)(sizeof buf - have), 0);
        if (n <= 0)
            return;
        have += (size_t)n;
        nl = memchr(buf, '\n', have);
        if (!nl && have > AUTH_LINE_MAX)
            return;
    }
    size_t line_len = (size_t)(nl - (char *)buf);
    unsigned char *leftover = buf + line_len + 1;
    size_t leftover_len = have - line_len - 1;
    buf[line_len] = '\0';

    /* strings.Fields 等价：按空白切分，必须恰好 4 段 */
    char *fields[5];
    int nfields = 0;
    char *p = (char *)buf;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\v' ||
               *p == '\f')
            p++;
        if (!*p)
            break;
        if (nfields < 5)
            fields[nfields] = p;
        nfields++;
        while (*p && *p != ' ' && *p != '\t' && *p != '\r' &&
               *p != '\v' && *p != '\f')
            p++;
        if (*p)
            *p++ = '\0';
    }
    if (nfields != 4 || strcmp(fields[0], "AUTH") != 0 ||
        strcmp(fields[1], g_token) != 0)
        return;
    char host[256], port_str[32];
    if (strlen(fields[2]) >= sizeof host || strlen(fields[3]) >= sizeof port_str)
        return;
    strcpy(host, fields[2]);
    strcpy(port_str, fields[3]);
    if (g_fixed_target && *g_fixed_target) {
        char fh[256], fp[32];
        if (split_host_port(g_fixed_target, fh, sizeof fh, fp, sizeof fp) == 0) {
            strcpy(host, fh);
            strcpy(port_str, fp);
        }
        /* 固定目标解析不了时 Go 版保留客户端指定，这里同样 */
    }
    if (g_allow && *g_allow) {
        int ok = 0;
        const char *s = g_allow;
        while (*s && !ok) {
            const char *comma = strchr(s, ',');
            size_t len = comma ? (size_t)(comma - s) : strlen(s);
            if (len > 0 && strncmp(host, s, len) == 0)
                ok = 1;
            if (!comma)
                break;
            s = comma + 1;
        }
        if (!ok)
            return;
    }
    if (parse_port(port_str) < 0)
        return;
    sock_t udp = dial_udp(host, port_str);
    if (udp == SOCK_INVALID)
        return;
    int one = 1;
    setsockopt(tcp, SOL_SOCKET, SO_KEEPALIVE, (const char *)&one,
               sizeof one);
    setsockopt(tcp, IPPROTO_TCP, TCP_NODELAY, (const char *)&one,
               sizeof one);
    if (write_all(tcp, "OK\n", 3) != 0) {
        sock_close(udp);
        return;
    }
    /* leftover 指向本连接栈上 buf，relay_loop 消化完之前不返回。 */
    relay_loop(tcp, udp, leftover, leftover_len);
    sock_close(udp);
}

#ifdef _WIN32
struct conn_arg { sock_t c; };
static unsigned __stdcall conn_thread(void *arg)
{
    struct conn_arg *a = arg;
    handle_conn(a->c);
    sock_close(a->c);
    free(a);
    return 0;
}
#endif

int main(int argc, char **argv)
{
    if (argc > 1 && (strcmp(argv[1], "version") == 0 ||
                     strcmp(argv[1], "--version") == 0 ||
                     strcmp(argv[1], "-version") == 0)) {
        printf("udp-relay %s\n", UDP_RELAY_VERSION);
        return 0;
    }
    const char *addr = argc > 1 ? argv[1] : "127.0.0.1:1056";
    g_token = getenv("RELAY_TOKEN");
    g_fixed_target = getenv("RELAY_TARGET");
    g_allow = getenv("RELAY_ALLOW");
    if (!g_token || !*g_token) {
        fprintf(stderr, "RELAY_TOKEN required\n");
        return 1;
    }
#ifdef _WIN32
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        fprintf(stderr, "udp-relay: WSAStartup failed\n");
        return 1;
    }
#else
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN); /* 子进程自动回收 */
#endif
    sock_t ln = listen_tcp(addr);
    if (ln == SOCK_INVALID) {
#ifdef _WIN32
        fprintf(stderr, "udp-relay: listen %s failed: WSA error %d\n",
                addr, WSAGetLastError());
#else
        fprintf(stderr, "udp-relay: listen %s failed: %s\n", addr,
                strerror(errno));
#endif
        return 1;
    }
    printf("udp relay listening on %s\n", addr);
    fflush(stdout);
    for (;;) {
        sock_t c = accept(ln, NULL, NULL);
        if (c == SOCK_INVALID) {
            if (sock_interrupted())
                continue;
            /* Go 版 Accept 出错 continue（短暂退避防忙转） */
#ifdef _WIN32
            Sleep(10);
#else
            struct timespec ts = { 0, 10 * 1000 * 1000 };
            nanosleep(&ts, NULL);
#endif
            continue;
        }
#ifdef _WIN32
        struct conn_arg *a = malloc(sizeof *a);
        uintptr_t th = 0;
        if (a) {
            a->c = c;
            th = _beginthreadex(NULL, 0, conn_thread, a, 0, NULL);
        }
        if (th) {
            CloseHandle((HANDLE)th);
        } else {
            free(a);
            handle_conn(c); /* 起线程失败就地处理，至少不丢这条连接 */
            sock_close(c);
        }
#else
        pid_t pid = fork();
        if (pid == 0) {
            close(ln);
            handle_conn(c);
            close(c);
            _exit(0);
        }
        if (pid < 0)
            handle_conn(c); /* fork 失败就地处理，至少不丢这条连接 */
        close(c);
#endif
    }
}
