/*
 * router-diag — 一键诊断 + 流量历史（本仓自研，C 实现，行为对齐
 * 旧 Go 版；旧版 Release 保留可回退，仓内只留 C 版）。
 * Linux 读 /proc；Windows 用 IP Helper API（GetAdaptersAddresses/
 * GetIfTable2/GetIpNetTable/GlobalMemoryStatusEx）；macOS 用
 * getifaddrs/sysctl，ARP 冲突检查 macOS 不支持、diagnose 明说。
 *
 * status   : 版本行 + 接口地址 + 内存（MemTotal/MemAvailable）
 * diagnose : status 的接口/内存部分 + DNS 可达（223.5.5.5:53、
 *            1.1.1.1:53 UDP connect）+ ARP 表同 IP 多 MAC 冲突
 *            线索，脱敏输出（不含密码/token/订阅）
 * traffic  : 读 /proc/net/dev 按 rx+tx 降序打印各接口累计，
 *            汇总一行/接口存 state 文件（0600）
 * report   : traffic + history 说明行
 * version  : 版本行
 * 无参默认 status；未知命令打印用法、退出码 2。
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
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600 /* GetAdaptersAddresses 前缀长度/GetIfTable2 */
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <sys/stat.h>
typedef SOCKET sock_t;
#define SOCK_INVALID INVALID_SOCKET
static int sock_close(sock_t s) { return closesocket(s); }
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <net/if_dl.h>
#include <sys/sysctl.h>
#endif
typedef int sock_t;
#define SOCK_INVALID (-1)
static int sock_close(sock_t s) { return close(s); }
#endif

#ifndef ROUTER_DIAG_VERSION
#define ROUTER_DIAG_VERSION "v0.2.0"
#endif

/* ---------- 接口地址（对齐 Go net.Interfaces + Addrs 的 CIDR 打印） ---------- */

#ifndef _WIN32
struct iface_addr {
    unsigned ifindex;
    int family; /* AF_INET 在前、AF_INET6 在后（同 Go 常见顺序） */
    int seq;    /* getifaddrs 原始顺序，稳定排序用 */
    char name[IF_NAMESIZE];
    char cidr[INET6_ADDRSTRLEN + 8];
};
#endif

#ifndef _WIN32
static int prefix_len(const struct sockaddr *mask)
{
    const unsigned char *p;
    int nbytes, bits = 0;
    if (!mask)
        return 0;
    if (mask->sa_family == AF_INET) {
        p = (const unsigned char *)&((const struct sockaddr_in *)mask)->sin_addr;
        nbytes = 4;
    } else if (mask->sa_family == AF_INET6) {
        p = (const unsigned char *)&((const struct sockaddr_in6 *)mask)->sin6_addr;
        nbytes = 16;
    } else {
        return 0;
    }
    for (int i = 0; i < nbytes; i++) {
        unsigned char b = p[i];
        while (b) {
            bits += b & 1;
            b >>= 1;
        }
    }
    return bits;
}

static int cmp_iface_addr(const void *a, const void *b)
{
    const struct iface_addr *x = a, *y = b;
    if (x->ifindex != y->ifindex)
        return x->ifindex < y->ifindex ? -1 : 1;
    if (x->family != y->family)
        return x->family < y->family ? -1 : 1;
    return x->seq - y->seq;
}
#endif

#ifdef _WIN32
static void print_ifaces(void)
{
    ULONG size = 16384;
    IP_ADAPTER_ADDRESSES *adapters = NULL;
    DWORD rc = ERROR_BUFFER_OVERFLOW;
    for (int tries = 0; tries < 4 && rc == ERROR_BUFFER_OVERFLOW; tries++) {
        free(adapters);
        adapters = malloc(size);
        if (!adapters)
            return;
        rc = GetAdaptersAddresses(AF_UNSPEC,
                                  GAA_FLAG_SKIP_ANYCAST |
                                  GAA_FLAG_SKIP_MULTICAST |
                                  GAA_FLAG_SKIP_DNS_SERVER,
                                  NULL, adapters, &size);
    }
    if (rc != ERROR_SUCCESS) {
        free(adapters);
        return;
    }
    /* 接口按 IfIndex 升序、IPv4 在 IPv6 前（同 Linux 版排序口径）；
     * GetAdaptersAddresses 本身大致按此序，这里只分两遍保证族序。 */
    for (int pass = 0; pass < 2; pass++) {
        for (IP_ADAPTER_ADDRESSES *a = adapters; a; a = a->Next) {
            char name[256];
            int nlen = WideCharToMultiByte(CP_UTF8, 0, a->FriendlyName, -1,
                                           name, sizeof name, NULL, NULL);
            if (nlen <= 0)
                snprintf(name, sizeof name, "%s", a->AdapterName);
            for (IP_ADAPTER_UNICAST_ADDRESS *u = a->FirstUnicastAddress;
                 u; u = u->Next) {
                int fam = u->Address.lpSockaddr->sa_family;
                if ((pass == 0) != (fam == AF_INET))
                    continue;
                if (fam != AF_INET && fam != AF_INET6)
                    continue;
                char ip[INET6_ADDRSTRLEN];
                const void *addrp = fam == AF_INET
                    ? (const void *)&((struct sockaddr_in *)
                        u->Address.lpSockaddr)->sin_addr
                    : (const void *)&((struct sockaddr_in6 *)
                        u->Address.lpSockaddr)->sin6_addr;
                if (!inet_ntop(fam, addrp, ip, sizeof ip))
                    continue;
                printf("iface %s %s/%u\n", name, ip,
                       (unsigned)u->OnLinkPrefixLength);
            }
        }
    }
    free(adapters);
}
#else
static void print_ifaces(void)
{
    struct ifaddrs *list = NULL, *ifa;
    if (getifaddrs(&list) != 0)
        return;
    size_t cap = 16, n = 0;
    struct iface_addr *rows = malloc(cap * sizeof *rows);
    if (!rows) {
        freeifaddrs(list);
        return;
    }
    int seq = 0;
    for (ifa = list; ifa; ifa = ifa->ifa_next, seq++) {
        if (!ifa->ifa_addr)
            continue;
        int fam = ifa->ifa_addr->sa_family;
        if (fam != AF_INET && fam != AF_INET6)
            continue;
        char ip[INET6_ADDRSTRLEN];
        const void *addrp = fam == AF_INET
            ? (const void *)&((struct sockaddr_in *)ifa->ifa_addr)->sin_addr
            : (const void *)&((struct sockaddr_in6 *)ifa->ifa_addr)->sin6_addr;
        if (!inet_ntop(fam, addrp, ip, sizeof ip))
            continue;
        if (n == cap) {
            cap *= 2;
            struct iface_addr *grown = realloc(rows, cap * sizeof *rows);
            if (!grown)
                break;
            rows = grown;
        }
        struct iface_addr *r = &rows[n++];
        r->ifindex = if_nametoindex(ifa->ifa_name);
        r->family = fam;
        r->seq = seq;
        snprintf(r->name, sizeof r->name, "%s", ifa->ifa_name);
        /* Go 的 IPNet.String()：IPv4 掩码非标准时也只打前缀位数；
         * IPv6 zone 不带（Addrs 返回的 IPNet 不含 zone）。 */
        snprintf(r->cidr, sizeof r->cidr, "%s/%d", ip,
                 prefix_len(ifa->ifa_netmask));
    }
    freeifaddrs(list);
    qsort(rows, n, sizeof *rows, cmp_iface_addr);
    for (size_t i = 0; i < n; i++)
        printf("iface %s %s\n", rows[i].name, rows[i].cidr);
    free(rows);
}
#endif

static void print_meminfo(void)
{
#ifdef _WIN32
    MEMORYSTATUSEX ms;
    ms.dwLength = sizeof ms;
    if (GlobalMemoryStatusEx(&ms)) {
        printf("MemTotal:       %llu kB\n",
               (unsigned long long)ms.ullTotalPhys / 1024);
        printf("MemAvailable:   %llu kB\n",
               (unsigned long long)ms.ullAvailPhys / 1024);
    }
#elif defined(__APPLE__)
    unsigned long long total = 0;
    size_t tlen = sizeof total;
    if (sysctlbyname("hw.memsize", &total, &tlen, NULL, 0) == 0)
        printf("MemTotal:       %llu kB\n", total / 1024);
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64,
                          (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        unsigned long long avail =
            (unsigned long long)(vm.free_count + vm.inactive_count +
                                 vm.speculative_count) *
            (unsigned long long)vm_page_size;
        printf("MemAvailable:   %llu kB\n", avail / 1024);
    }
#else
    FILE *f = fopen("/proc/meminfo", "r");
    if (!f)
        return;
    char line[512];
    while (fgets(line, sizeof line, f)) {
        if (strncmp(line, "MemTotal", 8) == 0 ||
            strncmp(line, "MemAvailable", 12) == 0)
            fputs(line, stdout);
    }
    fclose(f);
#endif
}

static void diag(int full)
{
    print_ifaces();
    print_meminfo();
    if (!full)
        return;
    static const char *hosts[] = { "223.5.5.5", "1.1.1.1" };
    for (size_t i = 0; i < sizeof hosts / sizeof *hosts; i++) {
        /* Go net.DialTimeout("udp", host:53)：解析+connect，
         * 不发包；无路由等错误才 fail。 */
        sock_t fd = socket(AF_INET, SOCK_DGRAM, 0);
        int ok = 0;
        if (fd != SOCK_INVALID) {
            struct sockaddr_in sin;
            memset(&sin, 0, sizeof sin);
            sin.sin_family = AF_INET;
            sin.sin_port = htons(53);
            inet_pton(AF_INET, hosts[i], &sin.sin_addr);
            ok = connect(fd, (struct sockaddr *)&sin, sizeof sin) == 0;
            sock_close(fd);
        }
        printf("dns-reach %s:53 %s\n", hosts[i], ok ? "ok" : "fail");
    }
    /* IP 冲突线索：ARP 表同 IP 多 MAC（同 Go 版逐行比对打印） */
#ifdef _WIN32
    {
        ULONG size = 0;
        GetIpNetTable(NULL, &size, FALSE);
        MIB_IPNETTABLE *table = size ? malloc(size) : NULL;
        if (table && GetIpNetTable(table, &size, FALSE) == NO_ERROR) {
            struct { char ip[64]; unsigned char mac[8]; DWORD maclen; }
                seen[256];
            size_t nseen = 0;
            for (DWORD i = 0; i < table->dwNumEntries; i++) {
                MIB_IPNETROW *row = &table->table[i];
                char ip[64];
                struct in_addr ia;
                ia.s_addr = row->dwAddr;
                if (!inet_ntop(AF_INET, &ia, ip, sizeof ip))
                    continue;
                size_t j;
                for (j = 0; j < nseen; j++)
                    if (strcmp(seen[j].ip, ip) == 0)
                        break;
                if (j < nseen) {
                    if (seen[j].maclen != row->dwPhysAddrLen ||
                        memcmp(seen[j].mac, row->bPhysAddr,
                               row->dwPhysAddrLen < 8
                                   ? row->dwPhysAddrLen : 8) != 0)
                        printf("ip-conflict-suspect %s\n", ip);
                    seen[j].maclen = row->dwPhysAddrLen;
                    memcpy(seen[j].mac, row->bPhysAddr,
                           row->dwPhysAddrLen < 8 ? row->dwPhysAddrLen : 8);
                } else if (nseen < sizeof seen / sizeof *seen) {
                    snprintf(seen[nseen].ip, sizeof seen[nseen].ip,
                             "%s", ip);
                    seen[nseen].maclen = row->dwPhysAddrLen;
                    memcpy(seen[nseen].mac, row->bPhysAddr,
                           row->dwPhysAddrLen < 8 ? row->dwPhysAddrLen : 8);
                    nseen++;
                }
            }
        }
        free(table);
    }
#elif defined(__APPLE__)
    printf("ip-conflict check: macOS 不支持（无 /proc/net/arp 等价接口），跳过\n");
#else
    FILE *f = fopen("/proc/net/arp", "r");
    if (f) {
        struct { char ip[64]; char mac[32]; } seen[256];
        size_t nseen = 0;
        char line[512];
        if (fgets(line, sizeof line, f)) { /* 跳表头 */
            while (fgets(line, sizeof line, f)) {
                char ip[64], mac[32], f2[64], f3[64];
                /* 字段：IP HWtype Flags MAC Mask Device，取第 1、4 个 */
                if (sscanf(line, "%63s %63s %63s %31s", ip, f2, f3, mac) < 4)
                    continue;
                size_t j;
                for (j = 0; j < nseen; j++)
                    if (strcmp(seen[j].ip, ip) == 0)
                        break;
                if (j < nseen) {
                    if (strcmp(seen[j].mac, mac) != 0)
                        printf("ip-conflict-suspect %s\n", ip);
                    snprintf(seen[j].mac, sizeof seen[j].mac, "%s", mac);
                } else if (nseen < sizeof seen / sizeof *seen) {
                    snprintf(seen[nseen].ip, sizeof seen[nseen].ip, "%s", ip);
                    snprintf(seen[nseen].mac, sizeof seen[nseen].mac, "%s", mac);
                    nseen++;
                }
            }
        }
        fclose(f);
    }
#endif
    printf("diagnose done (脱敏：不含密码/token/订阅)\n");
}

/* ---------- 流量（/proc/net/dev 聚合 + state 落盘） ---------- */

struct traffic_row {
    char name[64];
    unsigned long long rx, tx;
    int seq;
};

static int cmp_traffic(const void *a, const void *b)
{
    const struct traffic_row *x = a, *y = b;
    unsigned long long xt = x->rx + x->tx, yt = y->rx + y->tx;
    if (xt != yt)
        return xt > yt ? -1 : 1;
    return x->seq - y->seq; /* 并列保持 /proc 原序（Go 排序不稳定，此处更稳） */
}

/* mkdir -p（0755），对齐 Go os.MkdirAll；已存在不算错。
 * Windows 认 / 与 \ 两种分隔、跳过盘符段。 */
static int mkdir_one(const char *path)
{
#ifdef _WIN32
    if (mkdir(path) != 0 && errno != EEXIST)
        return -1;
#else
    if (mkdir(path, 0755) != 0 && errno != EEXIST)
        return -1;
#endif
    return 0;
}

static int mkdir_all(const char *path)
{
    char tmp[1024];
    if (strlen(path) >= sizeof tmp)
        return -1;
    strcpy(tmp, path);
    if (strcmp(tmp, ".") == 0)
        return 0;
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/' 
#ifdef _WIN32
            || *p == '\\'
#endif
        ) {
            char sep = *p;
            *p = '\0';
            if (tmp[0] && strcmp(tmp, ".") != 0 &&
                !(tmp[1] == ':' && tmp[2] == '\0') &&
                mkdir_one(tmp) != 0)
                return -1;
            *p = sep;
        }
    }
    return mkdir_one(tmp);
}

struct traffic_rows {
    struct traffic_row *rows;
    size_t n, cap;
};

static int traffic_push(struct traffic_rows *t, const char *name,
                        unsigned long long rx, unsigned long long tx)
{
    if (t->n == t->cap) {
        size_t cap = t->cap ? t->cap * 2 : 16;
        struct traffic_row *grown = realloc(t->rows, cap * sizeof *grown);
        if (!grown)
            return -1;
        t->rows = grown;
        t->cap = cap;
    }
    struct traffic_row *r = &t->rows[t->n];
    snprintf(r->name, sizeof r->name, "%s", name);
    r->rx = rx;
    r->tx = tx;
    r->seq = (int)t->n;
    t->n++;
    return 0;
}

/* 采集各接口累计 rx/tx。成功返回 0；平台无数据源返回 -1（调用方明说）。 */
static int collect_traffic(struct traffic_rows *t)
{
#ifdef _WIN32
    MIB_IF_TABLE2 *table = NULL;
    if (GetIfTable2(&table) != NO_ERROR || !table)
        return -1;
    for (ULONG i = 0; i < table->NumEntries; i++) {
        MIB_IF_ROW2 *row = &table->Table[i];
        char name[64];
        int nlen = WideCharToMultiByte(CP_UTF8, 0, row->Alias, -1,
                                       name, sizeof name, NULL, NULL);
        if (nlen <= 0)
            snprintf(name, sizeof name, "if%lu",
                     (unsigned long)row->InterfaceIndex);
        traffic_push(t, name, row->InOctets, row->OutOctets);
    }
    FreeMibTable(table);
    return 0;
#elif defined(__APPLE__)
    struct ifaddrs *list = NULL, *ifa;
    if (getifaddrs(&list) != 0)
        return -1;
    for (ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK ||
            !ifa->ifa_data)
            continue;
        struct if_data *d = ifa->ifa_data;
        traffic_push(t, ifa->ifa_name, d->ifi_ibytes, d->ifi_obytes);
    }
    freeifaddrs(list);
    return 0;
#else
    FILE *f = fopen("/proc/net/dev", "r");
    if (!f)
        return -1;
    char line[1024];
    int lineno = 0;
    while (fgets(line, sizeof line, f)) {
        lineno++;
        if (lineno <= 2)
            continue; /* 跳两行表头，同 Go 版 */
        char *colon = strchr(line, ':');
        if (!colon)
            continue;
        /* 接口名去首尾空白（Go strings.TrimSpace） */
        char *name = line;
        while (*name == ' ' || *name == '\t')
            name++;
        char *name_end = colon;
        while (name_end > name &&
               (name_end[-1] == ' ' || name_end[-1] == '\t'))
            name_end--;
        /* 字段：rx bytes 是第 1 个、tx bytes 是第 9 个 */
        unsigned long long fields[9];
        int nf = 0;
        char *p = colon + 1;
        while (nf < 9) {
            char *end;
            while (*p == ' ' || *p == '\t')
                p++;
            if (!*p || *p == '\n')
                break;
            errno = 0;
            fields[nf] = strtoull(p, &end, 10);
            if (end == p)
                break;
            nf++;
            p = end;
        }
        if (nf < 9)
            continue;
        char namebuf[64];
        size_t nlen = (size_t)(name_end - name);
        if (nlen >= sizeof namebuf)
            nlen = sizeof namebuf - 1;
        memcpy(namebuf, name, nlen);
        namebuf[nlen] = '\0';
        if (traffic_push(t, namebuf, fields[0], fields[8]) != 0)
            break;
    }
    fclose(f);
    return 0;
#endif
}

static void traffic(void)
{
    struct traffic_rows t = { NULL, 0, 0 };
    if (collect_traffic(&t) != 0) {
        printf("traffic: 本机无流量计数数据源（Linux 读 /proc/net/dev、"
               "Windows 读 GetIfTable2、macOS 读 getifaddrs），采样失败\n");
        free(t.rows);
        return;
    }
    qsort(t.rows, t.n, sizeof *t.rows, cmp_traffic);
    for (size_t i = 0; i < t.n; i++)
        printf("%s rx=%llu tx=%llu total_mb=%.1f\n", t.rows[i].name,
               t.rows[i].rx, t.rows[i].tx,
               (double)(t.rows[i].rx + t.rows[i].tx) / 1048576.0);
    /* 聚合落盘（state 目录可写才写，防闪存膨胀只存汇总一行/接口） */
    const char *dir = getenv("RUINYAN_ROUTER_STATE");
    if (!dir || !*dir) {
#if defined(_WIN32) || defined(__APPLE__)
        dir = ".";
#else
        dir = "/data/ruinyan-router/state";
#endif
    }
    if (mkdir_all(dir) == 0) {
        char path[1100];
        snprintf(path, sizeof path, "%s/router-diag-traffic.state", dir);
#ifdef _WIN32
        FILE *sf = fopen(path, "w");
        if (sf) {
            for (size_t i = 0; i < t.n; i++)
                fprintf(sf, "%s %llu %llu %lld\n", t.rows[i].name,
                        t.rows[i].rx, t.rows[i].tx, (long long)time(NULL));
            fclose(sf);
        }
#else
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd >= 0) {
            FILE *sf = fdopen(fd, "w");
            if (sf) {
                for (size_t i = 0; i < t.n; i++)
                    fprintf(sf, "%s %llu %llu %lld\n", t.rows[i].name,
                            t.rows[i].rx, t.rows[i].tx,
                            (long long)time(NULL));
                fclose(sf);
            } else {
                close(fd);
            }
        }
#endif
    }
    free(t.rows);
}

int main(int argc, char **argv)
{
    const char *cmd = argc > 1 ? argv[1] : "status";
#ifdef _WIN32
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa); /* diagnose 的 UDP connect 要用 */
#endif
    if (strcmp(cmd, "version") == 0) {
        printf("router-diag %s\n", ROUTER_DIAG_VERSION);
    } else if (strcmp(cmd, "status") == 0) {
        printf("router-diag ok %s\n", ROUTER_DIAG_VERSION);
        diag(0);
    } else if (strcmp(cmd, "diagnose") == 0) {
        diag(1);
    } else if (strcmp(cmd, "traffic") == 0) {
        traffic();
    } else if (strcmp(cmd, "report") == 0) {
        traffic();
        printf("history: 聚合计数存 state 文件，重启清零明说（见 README）\n");
    } else {
        printf("用法: router-diag version|status|diagnose|traffic|report\n");
        return 2;
    }
    return 0;
}
