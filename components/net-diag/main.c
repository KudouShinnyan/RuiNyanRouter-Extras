/*
 * net-diag — NAT 类型测试 + PPPoE 服务器扫描（本仓自研，C 实现）
 *
 * 灵感来源：Yumeyo23/NetInfoCheckerX（作者已允许复刻）
 *   https://github.com/Yumeyo23/NetInfoCheckerX
 * 本文件是独立实现的精简版，只做两件事，不带 GUI/测速等其余功能。
 *
 * nat   : STUN Binding Request（RFC 5389），解析 XOR-MAPPED-ADDRESS，
 *         对比本地地址，并用第二个服务器判对称型、用 CHANGE-REQUEST
 *         （RFC 3489 经典做法）初步区分全锥/受限锥/端口受限锥。
 *         注意：不少现代 STUN 服务器已不支持 CHANGE-REQUEST，
 *         那时锥型的细分只能给初步结论，输出里会明说。
 * pppoe : 发 PPPoE PADI 广播帧（EtherType 0x8863）听 PADO，
 *         列 AC-Name / MAC。需要 raw socket（root 或 CAP_NET_RAW），
 *         且要在能直达光猫/运营商接入网的接口上跑。
 */
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <net/if.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifdef __linux__
#include <linux/if_packet.h>
#endif

#ifndef NET_DIAG_VERSION
#define NET_DIAG_VERSION "v0.1.0"
#endif

static void usage(FILE *out)
{
    fprintf(out,
        "net-diag %s — NAT 类型测试 + PPPoE 服务器扫描\n"
        "\n"
        "用法:\n"
        "  net-diag nat [服务器[:端口]] [第二服务器[:端口]] [--timeout 秒]\n"
        "      STUN 测 NAT 类型。不给服务器时轮换默认服务器\n"
        "      (stun.l.google.com:19302、stun1.l.google.com:19302、\n"
        "       stun.cloudflare.com:3478、stun2.l.google.com:19302)。\n"
        "      给一个服务器时，第二个（判对称型用）从默认列表里挑不同的。\n"
        "      --timeout 是单次等待秒数（默认 1.5），失败自动重试。\n"
        "  net-diag pppoe [接口] [--timeout 秒]\n"
        "      发 PPPoE PADI 广播听 PADO，列 AC-Name/MAC。\n"
        "      不给接口时用默认路由接口。需要 root 或 CAP_NET_RAW\n"
        "      （raw socket），且接口要直达光猫/运营商接入网，\n"
        "      在路由器 LAN 口或 NAT 后面扫不到是正常的。\n"
        "      --timeout 是总监听秒数（默认 5）。\n"
        "  net-diag version\n"
        "  net-diag help\n"
        "\n"
        "退出码: nat 拿到映射=0、没响应=1；pppoe 发现=0、未发现=1、\n"
        "        没权限=3；用法错误=2。\n",
        NET_DIAG_VERSION);
}

/* ---------- 小工具 ---------- */

static void rand_bytes(unsigned char *buf, size_t n)
{
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        ssize_t got = read(fd, buf, n);
        close(fd);
        if (got == (ssize_t)n)
            return;
    }
    srand((unsigned)(time(NULL) ^ (getpid() << 16)));
    for (size_t i = 0; i < n; i++)
        buf[i] = (unsigned char)(rand() & 0xff);
}

static const char *ip_str(uint32_t ip_be, char *buf, size_t len)
{
    struct in_addr a;
    a.s_addr = ip_be;
    if (!inet_ntop(AF_INET, &a, buf, (socklen_t)len))
        snprintf(buf, len, "?");
    return buf;
}

/* ================= NAT / STUN ================= */

#define STUN_MAGIC 0x2112A442u
#define STUN_BINDING_REQUEST 0x0001
#define STUN_BINDING_SUCCESS 0x0101
#define ATTR_MAPPED_ADDRESS 0x0001
#define ATTR_CHANGE_REQUEST 0x0003
#define ATTR_XOR_MAPPED_ADDRESS 0x0020
#define ATTR_OTHER_ADDRESS 0x802C

struct stun_server {
    char host[256];
    int port;
    struct sockaddr_in addr; /* 解析后 */
};

struct stun_result {
    int ok;
    uint32_t mapped_ip;   /* 网络序 */
    uint16_t mapped_port; /* 主机序 */
    struct sockaddr_in from;
};

static const char *const DEFAULT_SERVERS[] = {
    "stun.l.google.com:19302",
    "stun1.l.google.com:19302",
    "stun.cloudflare.com:3478",
    "stun2.l.google.com:19302",
    NULL,
};

/* 解析 "host" / "host:port"（IPv4 字面量或域名），不带端口用 3478 */
static int parse_server(const char *spec, struct stun_server *srv)
{
    const char *colon = strrchr(spec, ':');
    size_t hlen = colon ? (size_t)(colon - spec) : strlen(spec);
    if (hlen == 0 || hlen >= sizeof(srv->host))
        return -1;
    memcpy(srv->host, spec, hlen);
    srv->host[hlen] = '\0';
    srv->port = colon ? atoi(colon + 1) : 3478;
    if (srv->port <= 0 || srv->port > 65535)
        return -1;
    return 0;
}

static int resolve_server(struct stun_server *srv)
{
    char port_str[8];
    snprintf(port_str, sizeof(port_str), "%d", srv->port);
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET; /* NAT 分类按 IPv4 做 */
    hints.ai_socktype = SOCK_DGRAM;
    int rc = getaddrinfo(srv->host, port_str, &hints, &res);
    if (rc != 0 || !res) {
        fprintf(stderr, "解析 %s 失败: %s\n", srv->host,
                rc ? gai_strerror(rc) : "无 IPv4 地址");
        if (res)
            freeaddrinfo(res);
        return -1;
    }
    memcpy(&srv->addr, res->ai_addr, sizeof(srv->addr));
    freeaddrinfo(res);
    return 0;
}

/*
 * 发一次 Binding Request 并等匹配 transaction ID 的成功响应。
 * change_flags: 0=不带 CHANGE-REQUEST；0x06=换 IP+端口回；0x02=只换端口回。
 * attempts 次重试，每次等 timeout_ms。
 */
static int stun_query(int fd, const struct stun_server *srv,
                      unsigned change_flags, int attempts, int timeout_ms,
                      struct stun_result *out)
{
    unsigned char tid[12];
    rand_bytes(tid, sizeof(tid));

    unsigned char req[64];
    size_t rlen = 20;
    uint16_t type = htons(STUN_BINDING_REQUEST);
    memcpy(req, &type, 2);
    uint32_t magic = htonl(STUN_MAGIC);
    memcpy(req + 4, &magic, 4);
    memcpy(req + 8, tid, 12);
    if (change_flags) {
        uint16_t at = htons(ATTR_CHANGE_REQUEST);
        uint16_t al = htons(4);
        uint32_t av = htonl(change_flags);
        memcpy(req + rlen, &at, 2);
        memcpy(req + rlen + 2, &al, 2);
        memcpy(req + rlen + 4, &av, 4);
        rlen += 8;
    }
    uint16_t mlen = htons((uint16_t)(rlen - 20));
    memcpy(req + 2, &mlen, 2);

    for (int attempt = 0; attempt < attempts; attempt++) {
        if (sendto(fd, req, rlen, 0, (struct sockaddr *)&srv->addr,
                   sizeof(srv->addr)) < 0) {
            fprintf(stderr, "发送到 %s:%d 失败: %s\n", srv->host, srv->port,
                    strerror(errno));
            return -1;
        }
        long waited = 0;
        while (waited < timeout_ms) {
            struct pollfd pfd = { .fd = fd, .events = POLLIN };
            int slice = timeout_ms - (int)waited;
            int pr = poll(&pfd, 1, slice);
            if (pr < 0) {
                if (errno == EINTR)
                    continue;
                return -1;
            }
            if (pr == 0)
                break;
            waited += slice; /* 简化计时：一轮 poll 按整段算 */
            unsigned char buf[2048];
            struct sockaddr_in from;
            socklen_t flen = sizeof(from);
            ssize_t n = recvfrom(fd, buf, sizeof(buf), 0,
                                 (struct sockaddr *)&from, &flen);
            if (n < 20)
                continue;
            uint16_t rtype, rmlen;
            memcpy(&rtype, buf, 2);
            memcpy(&rmlen, buf + 2, 2);
            rtype = ntohs(rtype);
            rmlen = ntohs(rmlen);
            uint32_t rmagic;
            memcpy(&rmagic, buf + 4, 4);
            if (ntohl(rmagic) != STUN_MAGIC)
                continue;
            if (memcmp(buf + 8, tid, 12) != 0)
                continue; /* 不是这次请求的响应 */
            if (rtype != STUN_BINDING_SUCCESS)
                continue;
            size_t end = 20 + (size_t)rmlen;
            if (end > (size_t)n)
                end = (size_t)n;
            int found = 0;
            uint32_t mip = 0;
            uint16_t mport = 0;
            for (size_t off = 20; off + 4 <= end;) {
                uint16_t at, al;
                memcpy(&at, buf + off, 2);
                memcpy(&al, buf + off + 2, 2);
                at = ntohs(at);
                al = ntohs(al);
                if (off + 4 + al > end)
                    break;
                const unsigned char *v = buf + off + 4;
                if ((at == ATTR_XOR_MAPPED_ADDRESS ||
                     at == ATTR_MAPPED_ADDRESS) &&
                    al >= 8 && v[1] == 0x01) { /* IPv4 */
                    uint16_t p;
                    uint32_t ip;
                    memcpy(&p, v + 2, 2);
                    memcpy(&ip, v + 4, 4);
                    if (at == ATTR_XOR_MAPPED_ADDRESS) {
                        p ^= htons((uint16_t)(STUN_MAGIC >> 16));
                        ip ^= htonl(STUN_MAGIC);
                    }
                    /* XOR-MAPPED 优先，普通 MAPPED 只在没拿到时用 */
                    if (!found || at == ATTR_XOR_MAPPED_ADDRESS) {
                        mip = ip;
                        mport = ntohs(p);
                        found = 1;
                    }
                }
                off += 4 + ((al + 3) & ~3u);
            }
            if (!found)
                continue;
            out->ok = 1;
            out->mapped_ip = mip;
            out->mapped_port = mport;
            out->from = from;
            return 0;
        }
    }
    return -1;
}

static int cmd_nat(int argc, char **argv)
{
    const char *spec1 = NULL, *spec2 = NULL;
    double timeout_s = 1.5;
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            timeout_s = atof(argv[++i]);
        } else if (strncmp(argv[i], "--timeout=", 10) == 0) {
            timeout_s = atof(argv[i] + 10);
        } else if (!spec1) {
            spec1 = argv[i];
        } else if (!spec2) {
            spec2 = argv[i];
        } else {
            fprintf(stderr, "多余参数: %s\n", argv[i]);
            return 2;
        }
    }
    if (timeout_s <= 0.1)
        timeout_s = 0.1;
    int timeout_ms = (int)(timeout_s * 1000);

    /* 候选服务器：用户给了就只用它做第一台；没给就轮换默认列表 */
    struct stun_server first;
    int have_first = 0;
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        fprintf(stderr, "建 UDP socket 失败: %s\n", strerror(errno));
        return 1;
    }

    struct stun_result r1;
    memset(&r1, 0, sizeof(r1));
    uint32_t local_ip = 0;
    uint16_t local_port = 0;

    const char *candidates[8];
    int ncand = 0;
    if (spec1) {
        candidates[ncand++] = spec1;
    } else {
        for (int i = 0; DEFAULT_SERVERS[i] && ncand < 8; i++)
            candidates[ncand++] = DEFAULT_SERVERS[i];
    }

    for (int c = 0; c < ncand && !r1.ok; c++) {
        if (parse_server(candidates[c], &first) != 0) {
            fprintf(stderr, "服务器写法不对: %s（应为 host[:port]）\n",
                    candidates[c]);
            close(fd);
            return 2;
        }
        if (resolve_server(&first) != 0)
            continue;
        char sip[64];
        printf("STUN 服务器: %s:%d (%s)\n", first.host, first.port,
               ip_str(first.addr.sin_addr.s_addr, sip, sizeof(sip)));

        /* 先用临时连接 socket 探到去往该服务器的本地源地址，
         * 再把正式 socket 绑到这个本地 IP 上（端口随机），
         * 这样本地地址和映射地址可直接对比，且不 connect
         * （connect 后收不到换源地址回来的 CHANGE-REQUEST 响应）。 */
        int probe = socket(AF_INET, SOCK_DGRAM, 0);
        struct sockaddr_in local;
        memset(&local, 0, sizeof(local));
        local.sin_family = AF_INET;
        if (probe >= 0 &&
            connect(probe, (struct sockaddr *)&first.addr,
                    sizeof(first.addr)) == 0) {
            socklen_t llen = sizeof(local);
            getsockname(probe, (struct sockaddr *)&local, &llen);
        }
        if (probe >= 0)
            close(probe);
        local.sin_port = 0;
        if (bind(fd, (struct sockaddr *)&local, sizeof(local)) != 0) {
            /* 绑不上就退回任意地址，本地 IP 仍用探到的 */
            struct sockaddr_in any;
            memset(&any, 0, sizeof(any));
            any.sin_family = AF_INET;
            bind(fd, (struct sockaddr *)&any, sizeof(any));
        }
        struct sockaddr_in bound;
        socklen_t blen = sizeof(bound);
        getsockname(fd, (struct sockaddr *)&bound, &blen);
        local_ip = local.sin_addr.s_addr ? local.sin_addr.s_addr
                                         : bound.sin_addr.s_addr;
        local_port = ntohs(bound.sin_port);
        char lip[64];
        printf("本地地址: %s:%u\n", ip_str(local_ip, lip, sizeof(lip)),
               local_port);

        if (stun_query(fd, &first, 0, 3, timeout_ms, &r1) == 0) {
            have_first = 1;
            break;
        }
        printf("  无响应%s\n",
               (!spec1 && c + 1 < ncand) ? "，换下一台…" : "");
        /* 换服务器要换本地绑定：关掉重开，避免旧绑定影响源地址 */
        close(fd);
        fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) {
            fprintf(stderr, "建 UDP socket 失败: %s\n", strerror(errno));
            return 1;
        }
    }

    if (!r1.ok) {
        printf("结论: 没拿到 STUN 响应，判不了 NAT 类型。\n"
               "可能原因: UDP 出站被拦/网络受限、服务器不可达、"
               "或本地没有可用外网。换台服务器或换个网络再试"
               "（net-diag nat <服务器:端口>）。\n");
        close(fd);
        return 1;
    }
    (void)have_first;

    char mip[64], lip[64];
    printf("映射地址 (XOR-MAPPED-ADDRESS): %s:%u\n",
           ip_str(r1.mapped_ip, mip, sizeof(mip)), r1.mapped_port);

    if (r1.mapped_ip == local_ip && r1.mapped_port == local_port) {
        printf("NAT 类型: 无 NAT（公网地址直达，本地即映射）\n");
        printf("说明: 入站是否被防火墙拦是另一回事，本测试只看映射。\n");
        close(fd);
        return 0;
    }
    printf("本地 %s:%u 与映射不一致，存在 NAT，继续分类…\n",
           ip_str(local_ip, lip, sizeof(lip)), local_port);

    /* 第二台服务器：同一 socket 换目的地，映射变了就是对称型 */
    struct stun_server second;
    const char *spec_second = spec2;
    if (!spec_second) {
        for (int i = 0; DEFAULT_SERVERS[i]; i++) {
            struct stun_server tmp;
            if (parse_server(DEFAULT_SERVERS[i], &tmp) == 0 &&
                strcmp(tmp.host, first.host) != 0) {
                spec_second = DEFAULT_SERVERS[i];
                break;
            }
        }
    }
    struct stun_result r2;
    memset(&r2, 0, sizeof(r2));
    int second_ok = 0;
    if (spec_second && parse_server(spec_second, &second) == 0 &&
        resolve_server(&second) == 0) {
        char sip[64];
        printf("第二服务器: %s:%d (%s)\n", second.host, second.port,
               ip_str(second.addr.sin_addr.s_addr, sip, sizeof(sip)));
        if (second.addr.sin_addr.s_addr == first.addr.sin_addr.s_addr &&
            second.port == first.port) {
            printf("  与第一台是同一地址，判不了对称型。\n");
        } else if (stun_query(fd, &second, 0, 3, timeout_ms, &r2) == 0) {
            second_ok = 1;
            char m2[64];
            printf("第二映射地址: %s:%u\n",
                   ip_str(r2.mapped_ip, m2, sizeof(m2)), r2.mapped_port);
        } else {
            printf("  第二服务器无响应，判不了对称型。\n");
        }
    }

    if (second_ok &&
        (r2.mapped_ip != r1.mapped_ip || r2.mapped_port != r1.mapped_port)) {
        printf("NAT 类型: 对称型 NAT（Symmetric，映射随目的地变化）\n");
        close(fd);
        return 0;
    }
    if (!second_ok) {
        printf("NAT 类型: 有 NAT（映射 %s:%u），细分未定——"
               "第二服务器没响应，无法区分对称型与锥型。\n",
               mip, r1.mapped_port);
        close(fd);
        return 0;
    }

    /* 映射稳定 = 锥型家族。再用 CHANGE-REQUEST 细分过滤规则：
     * 换 IP+端口回能收到 -> 全锥；只换端口回能收到 -> 受限锥；
     * 都收不到 -> 端口受限锥（或服务器不支持 CHANGE-REQUEST）。 */
    struct stun_result rc;
    memset(&rc, 0, sizeof(rc));
    printf("映射稳定，是锥型家族，试 CHANGE-REQUEST 细分…\n");
    if (stun_query(fd, &first, 0x06, 2, timeout_ms, &rc) == 0 &&
        (rc.from.sin_addr.s_addr != first.addr.sin_addr.s_addr ||
         rc.from.sin_port != first.addr.sin_port)) {
        char fip[64];
        printf("换 IP+端口的响应收到（来自 %s:%u）\n",
               ip_str(rc.from.sin_addr.s_addr, fip, sizeof(fip)),
               ntohs(rc.from.sin_port));
        printf("NAT 类型: 全锥型 NAT（Full Cone）\n");
        close(fd);
        return 0;
    }
    memset(&rc, 0, sizeof(rc));
    if (stun_query(fd, &first, 0x02, 2, timeout_ms, &rc) == 0 &&
        rc.from.sin_port != first.addr.sin_port) {
        char fip[64];
        printf("只换端口的响应收到（来自 %s:%u）\n",
               ip_str(rc.from.sin_addr.s_addr, fip, sizeof(fip)),
               ntohs(rc.from.sin_port));
        printf("NAT 类型: 受限锥型 NAT（Restricted Cone）\n");
        close(fd);
        return 0;
    }
    printf("NAT 类型: 端口受限锥型 NAT（Port-Restricted Cone，初步）\n");
    printf("说明: 这一步靠服务器支持 CHANGE-REQUEST 换源地址回复；"
           "不少现代 STUN 服务器不支持，那时全锥/受限锥也会落到"
           "这个结果。所以确定的是「锥型（非对称）」，"
           "细分是初步结论，换一台支持 RFC 3489 的服务器可复核。\n");
    close(fd);
    return 0;
}

/* ================= PPPoE 扫描 ================= */

#ifdef __linux__

#define ETH_P_PPPOE_DISCOVERY 0x8863
#define PPPOE_CODE_PADI 0x09
#define PPPOE_CODE_PADO 0x07
#define TAG_SERVICE_NAME 0x0101
#define TAG_AC_NAME 0x0102
#define TAG_HOST_UNIQ 0x0103
#define TAG_AC_COOKIE 0x0104

/* 默认路由接口：读 /proc/net/route 里 Destination=00000000 的一行 */
static int default_iface(char *buf, size_t len)
{
    FILE *f = fopen("/proc/net/route", "r");
    if (!f)
        return -1;
    char line[512];
    int found = -1;
    if (!fgets(line, sizeof(line), f)) { /* 表头 */
        fclose(f);
        return -1;
    }
    while (fgets(line, sizeof(line), f)) {
        char iface[IFNAMSIZ], dest[64];
        if (sscanf(line, "%15s %63s", iface, dest) == 2 &&
            strcmp(dest, "00000000") == 0) {
            snprintf(buf, len, "%s", iface);
            found = 0;
            break;
        }
    }
    fclose(f);
    return found;
}

struct pado_hit {
    unsigned char mac[6];
    char ac_name[128];
    char service[128];
    int has_cookie;
};

static void mac_str(const unsigned char mac[6], char *buf, size_t len)
{
    snprintf(buf, len, "%02x:%02x:%02x:%02x:%02x:%02x", mac[0], mac[1],
             mac[2], mac[3], mac[4], mac[5]);
}

static int cmd_pppoe(int argc, char **argv)
{
    const char *iface_arg = NULL;
    double timeout_s = 5;
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            timeout_s = atof(argv[++i]);
        } else if (strncmp(argv[i], "--timeout=", 10) == 0) {
            timeout_s = atof(argv[i] + 10);
        } else if (!iface_arg) {
            iface_arg = argv[i];
        } else {
            fprintf(stderr, "多余参数: %s\n", argv[i]);
            return 2;
        }
    }
    if (timeout_s < 1)
        timeout_s = 1;

    char iface[IFNAMSIZ];
    if (iface_arg) {
        if (strlen(iface_arg) >= sizeof(iface)) {
            fprintf(stderr, "接口名太长: %s\n", iface_arg);
            return 2;
        }
        snprintf(iface, sizeof(iface), "%s", iface_arg);
    } else if (default_iface(iface, sizeof(iface)) != 0) {
        fprintf(stderr,
                "找不到默认路由接口，请手动指定: net-diag pppoe <接口>"
                "（ip link 看接口名，选直达光猫/运营商的那块）\n");
        return 2;
    }

    int fd = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_PPPOE_DISCOVERY));
    if (fd < 0) {
        if (errno == EPERM || errno == EACCES) {
            fprintf(stderr,
                    "开不了 raw socket（%s）：PPPoE 扫描需要 root 或 "
                    "CAP_NET_RAW 权限，普通用户跑不了。\n"
                    "在路由器上以 root 跑，或 sudo net-diag pppoe %s。\n",
                    strerror(errno), iface);
            return 3;
        }
        fprintf(stderr, "开 raw socket 失败: %s\n", strerror(errno));
        return 1;
    }

    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    snprintf(ifr.ifr_name, sizeof(ifr.ifr_name), "%s", iface);
    if (ioctl(fd, SIOCGIFINDEX, &ifr) != 0) {
        fprintf(stderr, "接口 %s 不存在或取不到序号: %s\n", iface,
                strerror(errno));
        close(fd);
        return 2;
    }
    int ifindex = ifr.ifr_ifindex;
    if (ioctl(fd, SIOCGIFHWADDR, &ifr) != 0) {
        fprintf(stderr, "取接口 %s 的 MAC 失败: %s\n", iface,
                strerror(errno));
        close(fd);
        return 1;
    }
    unsigned char my_mac[6];
    memcpy(my_mac, ifr.ifr_hwaddr.sa_data, 6);

    struct sockaddr_ll bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sll_family = AF_PACKET;
    bind_addr.sll_protocol = htons(ETH_P_PPPOE_DISCOVERY);
    bind_addr.sll_ifindex = ifindex;
    if (bind(fd, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) != 0) {
        fprintf(stderr, "绑定接口 %s 失败: %s\n", iface, strerror(errno));
        close(fd);
        return 1;
    }

    /* 组 PADI：广播 MAC + 0x8863 + PPPoE 头 + Service-Name(空) + Host-Uniq */
    unsigned char host_uniq[4];
    rand_bytes(host_uniq, sizeof(host_uniq));
    unsigned char frame[128];
    memset(frame, 0xff, 6);            /* 目的：广播 */
    memcpy(frame + 6, my_mac, 6);      /* 源：本机 */
    frame[12] = 0x88;
    frame[13] = 0x63;                  /* EtherType 0x8863 */
    frame[14] = 0x11;                  /* VER=1 TYPE=1 */
    frame[15] = PPPOE_CODE_PADI;
    frame[16] = 0;
    frame[17] = 0;                     /* Session ID = 0 */
    size_t payload = 0;
    unsigned char *tags = frame + 20;
    /* Service-Name 空标签 = 不限服务名 */
    tags[payload++] = 0x01;
    tags[payload++] = 0x01;
    tags[payload++] = 0;
    tags[payload++] = 0;
    /* Host-Uniq 让我们能认出回给自己的 PADO */
    tags[payload++] = 0x01;
    tags[payload++] = 0x03;
    tags[payload++] = 0;
    tags[payload++] = 4;
    memcpy(tags + payload, host_uniq, 4);
    payload += 4;
    frame[18] = (unsigned char)(payload >> 8);
    frame[19] = (unsigned char)(payload & 0xff);
    size_t frame_len = 20 + payload;

    struct sockaddr_ll dst;
    memset(&dst, 0, sizeof(dst));
    dst.sll_family = AF_PACKET;
    dst.sll_protocol = htons(ETH_P_PPPOE_DISCOVERY);
    dst.sll_ifindex = ifindex;
    dst.sll_halen = 6;
    memset(dst.sll_addr, 0xff, 6);

    char mm[32];
    mac_str(my_mac, mm, sizeof(mm));
    printf("接口 %s（%s）发 PPPoE PADI 广播，监听 %.0f 秒…\n", iface, mm,
           timeout_s);

    struct pado_hit hits[32];
    int nhits = 0;
    long total_ms = (long)(timeout_s * 1000);
    long elapsed = 0;
    int sent = 0;
    while (elapsed < total_ms) {
        /* 0 / 约 1/3 / 约 2/3 处各发一遍 PADI，防丢包 */
        if (sent < 3 && elapsed >= total_ms * sent / 3) {
            if (sendto(fd, frame, frame_len, 0,
                       (struct sockaddr *)&dst, sizeof(dst)) < 0) {
                fprintf(stderr, "发 PADI 失败: %s\n", strerror(errno));
                close(fd);
                return 1;
            }
            sent++;
        }
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int slice = 200;
        if (elapsed + slice > total_ms)
            slice = (int)(total_ms - elapsed);
        int pr = poll(&pfd, 1, slice);
        elapsed += slice;
        if (pr <= 0)
            continue;
        unsigned char buf[2048];
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n < 20)
            continue;
        if (buf[12] != 0x88 || buf[13] != 0x63)
            continue;
        if ((buf[14] & 0xf0) != 0x10) /* VER=1 */
            continue;
        if (buf[15] != PPPOE_CODE_PADO)
            continue;
        size_t plen = ((size_t)buf[18] << 8) | buf[19];
        size_t end = 20 + plen;
        if (end > (size_t)n)
            end = (size_t)n;
        struct pado_hit hit;
        memset(&hit, 0, sizeof(hit));
        memcpy(hit.mac, buf + 6, 6);
        if (memcmp(hit.mac, my_mac, 6) == 0)
            continue; /* 自己发的别算 */
        int uniq_match = 0, uniq_seen = 0;
        for (size_t off = 20; off + 4 <= end;) {
            uint16_t tag = (uint16_t)((buf[off] << 8) | buf[off + 1]);
            uint16_t tlen = (uint16_t)((buf[off + 2] << 8) | buf[off + 3]);
            if (off + 4 + tlen > end)
                break;
            const unsigned char *v = buf + off + 4;
            if (tag == TAG_AC_NAME) {
                size_t c = tlen < sizeof(hit.ac_name) - 1
                               ? tlen
                               : sizeof(hit.ac_name) - 1;
                memcpy(hit.ac_name, v, c);
                hit.ac_name[c] = '\0';
            } else if (tag == TAG_SERVICE_NAME) {
                size_t c = tlen < sizeof(hit.service) - 1
                               ? tlen
                               : sizeof(hit.service) - 1;
                memcpy(hit.service, v, c);
                hit.service[c] = '\0';
            } else if (tag == TAG_AC_COOKIE) {
                hit.has_cookie = 1;
            } else if (tag == TAG_HOST_UNIQ) {
                uniq_seen = 1;
                if (tlen == 4 && memcmp(v, host_uniq, 4) == 0)
                    uniq_match = 1;
            }
            off += 4 + tlen;
        }
        if (uniq_seen && !uniq_match)
            continue; /* 回给别人的 PADO */
        int dup = 0;
        for (int i = 0; i < nhits; i++) {
            if (memcmp(hits[i].mac, hit.mac, 6) == 0 &&
                strcmp(hits[i].ac_name, hit.ac_name) == 0) {
                dup = 1;
                break;
            }
        }
        if (!dup && nhits < 32)
            hits[nhits++] = hit;
    }
    close(fd);

    if (nhits == 0) {
        printf("未发现 PPPoE 服务器（没收到 PADO）。\n"
               "可能原因: 这个接口不在 PPPoE 广播域（在路由器 LAN 口/"
               "NAT 后面）、光猫是路由模式没透传、需要 VLAN 标签、"
               "或接口选错了。换直达光猫的 WAN 口再试。\n");
        return 1;
    }
    printf("发现 %d 台 PPPoE 服务器（AC）:\n", nhits);
    for (int i = 0; i < nhits; i++) {
        char mac[32];
        mac_str(hits[i].mac, mac, sizeof(mac));
        printf("  %d. AC-Name: %s  MAC: %s", i + 1,
               hits[i].ac_name[0] ? hits[i].ac_name : "(未提供)", mac);
        if (hits[i].service[0])
            printf("  Service-Name: %s", hits[i].service);
        if (hits[i].has_cookie)
            printf("  (带 AC-Cookie)");
        printf("\n");
    }
    return 0;
}

#else /* !__linux__ */

static int cmd_pppoe(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    fprintf(stderr,
            "pppoe 扫描靠 Linux AF_PACKET raw socket，这个平台不支持。\n");
    return 1;
}

#endif /* __linux__ */

int main(int argc, char **argv)
{
    if (argc < 2) {
        usage(stdout);
        return 2;
    }
    if (strcmp(argv[1], "nat") == 0)
        return cmd_nat(argc - 2, argv + 2);
    if (strcmp(argv[1], "pppoe") == 0)
        return cmd_pppoe(argc - 2, argv + 2);
    if (strcmp(argv[1], "version") == 0 ||
        strcmp(argv[1], "--version") == 0 || strcmp(argv[1], "-v") == 0) {
        printf("net-diag %s\n", NET_DIAG_VERSION);
        return 0;
    }
    if (strcmp(argv[1], "help") == 0 || strcmp(argv[1], "--help") == 0 ||
        strcmp(argv[1], "-h") == 0) {
        usage(stdout);
        return 0;
    }
    fprintf(stderr, "不认识的子命令: %s\n\n", argv[1]);
    usage(stderr);
    return 2;
}
