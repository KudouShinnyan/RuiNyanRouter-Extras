/*
 * stock-watch — 股票盯盘提醒（本仓自研，C 实现，行为对齐旧 Go 版；
 * 旧版 Release 保留可回退，仓内只留 C 版）。
 *
 * A股/ETF 网格价位到价提醒，只提醒、不下单、不碰交易账号。
 * 默认关、登记为空，持仓价位自己填只存本机 600。通知走
 * RuiNyanRouter 提醒通道（notify.sh 十一渠道优先，notify.conf 兜底）。
 *
 * HTTPS 用 BearSSL（build 时拉源码静态编入，TLS 1.2，
 * ECDHE+AESGCM/ChaCha/CBC，SNI+证书校验+SAN），trust anchors
 * build 时从 Mozilla CA bundle 生成内置。BearSSL 不支持 TLS 1.3，
 * 只开 TLS 1.3 的 webhook 会连不上（见 README 边界说明）。
 * Linux/macOS 走 POSIX socket，Windows 走 Winsock，命令与配置格式
 * 与旧 Go 版一致（config.json / results.jsonl 可直接沿用）。
 */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#endif
#ifdef __APPLE__
#define _DARWIN_C_SOURCE 1
#endif

#include <ctype.h>
#include <stdarg.h>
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
#include <direct.h>
#include <io.h>
#include <process.h>
typedef SOCKET sock_t;
#define SOCK_INVALID INVALID_SOCKET
static int sock_close(sock_t s) { return closesocket(s); }
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
typedef int sock_t;
#define SOCK_INVALID (-1)
static int sock_close(sock_t s) { return close(s); }
#endif

#include "bearssl.h"
#include "anchors.h" /* build 时由 gen_anchors.py 从 Mozilla bundle 生成 */

#ifdef _WIN32
#define strtok_r strtok_s
static int setenv(const char *k, const char *v, int ow)
{ (void)ow; return _putenv_s(k, v); }
static int unsetenv(const char *k) { return _putenv_s(k, ""); }
#endif

#ifndef STOCK_WATCH_VERSION
#define STOCK_WATCH_VERSION "v0.2.0"
#endif

static const char *VERSION = STOCK_WATCH_VERSION;
static const char *BROWSER_UA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

static char g_dir[1024];
static char g_notify_conf[1024];

/* ---------- 小工具 ---------- */

static void *xmalloc(size_t n)
{
    void *p = malloc(n ? n : 1);
    if (!p) { fprintf(stderr, "内存不够\n"); exit(1); }
    return p;
}
static void *xrealloc(void *p, size_t n)
{
    p = realloc(p, n ? n : 1);
    if (!p) { fprintf(stderr, "内存不够\n"); exit(1); }
    return p;
}
static char *xstrdup(const char *s)
{
    size_t n = strlen(s) + 1;
    char *p = xmalloc(n);
    memcpy(p, s, n);
    return p;
}
static char *xstrndup(const char *s, size_t n)
{
    char *p = xmalloc(n + 1);
    memcpy(p, s, n);
    p[n] = 0;
    return p;
}

typedef struct { char *buf; size_t len, cap; } sbuf;
static void sb_putn(sbuf *b, const void *data, size_t n)
{
    if (b->len + n + 1 > b->cap) {
        b->cap = (b->len + n + 1) * 2 + 64;
        b->buf = xrealloc(b->buf, b->cap);
    }
    memcpy(b->buf + b->len, data, n);
    b->len += n;
    b->buf[b->len] = 0;
}
static void sb_puts(sbuf *b, const char *s) { sb_putn(b, s, strlen(s)); }
static void sb_printf(sbuf *b, const char *fmt, ...)
{
    char tmp[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    sb_puts(b, tmp);
}
static void sb_free(sbuf *b) { free(b->buf); b->buf = NULL; b->len = b->cap = 0; }

static int starts_with(const char *s, const char *pre)
{
    return strncmp(s, pre, strlen(pre)) == 0;
}
static int eq_ci(const char *a, const char *b) /* ASCII 大小写不敏感 */
{
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) return 0;
        a++; b++;
    }
    return *a == *b;
}
static void trim_inplace(char *s)
{
    size_t n = strlen(s), i = 0;
    while (i < n && isspace((unsigned char)s[i])) i++;
    if (i) memmove(s, s + i, n - i + 1), n -= i;
    while (n && isspace((unsigned char)s[n - 1])) s[--n] = 0;
}

/* Go encoding/json 的字符串转义（含 <>& 的 HTML 转义，与旧版落盘一致） */
static void json_escape(sbuf *b, const char *s)
{
    sb_puts(b, "\"");
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        unsigned char c = *p;
        switch (c) {
        case '"': sb_puts(b, "\\\""); break;
        case '\\': sb_puts(b, "\\\\"); break;
        case '\n': sb_puts(b, "\\n"); break;
        case '\r': sb_puts(b, "\\r"); break;
        case '\t': sb_puts(b, "\\t"); break;
        case '<': sb_puts(b, "\\u003c"); break;
        case '>': sb_puts(b, "\\u003e"); break;
        case '&': sb_puts(b, "\\u0026"); break;
        default:
            if (c < 0x20) sb_printf(b, "\\u%04x", c);
            else sb_putn(b, p, 1);
        }
    }
    sb_puts(b, "\"");
}

/* Go json 浮点格式：最短往返表示（1400 而不是 1400.000000） */
static void fmt_num(char *out, size_t cap, double v)
{
    double av = v < 0 ? -v : v;
    if (v == 0) { snprintf(out, cap, "0"); return; }
    if (av >= 1e-6 && av < 1e21) {
        /* Go json 在此区间用定点格式，找最短往返精度 */
        for (int prec = 0; prec <= 15; prec++) {
            snprintf(out, cap, "%.*f", prec, v);
            if (strtod(out, NULL) == v) return;
        }
    }
    for (int prec = 1; prec <= 17; prec++) {
        snprintf(out, cap, "%.*g", prec, v);
        if (strtod(out, NULL) == v) return;
    }
    snprintf(out, cap, "%.17g", v);
}

/* ---------- 文件与目录 ---------- */

static void path_join(char *out, size_t cap, const char *dir, const char *name)
{
    size_t n = strlen(dir);
    if (n && (dir[n - 1] == '/' || dir[n - 1] == '\\'))
        snprintf(out, cap, "%s%s", dir, name);
    else
        snprintf(out, cap, "%s/%s", dir, name);
}

static void mkdir_p(const char *path)
{
    char tmp[1024];
    snprintf(tmp, sizeof tmp, "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/' || *p == '\\') {
            *p = 0;
#ifdef _WIN32
            _mkdir(tmp);
#else
            mkdir(tmp, 0700);
#endif
            *p = '/';
        }
    }
#ifdef _WIN32
    _mkdir(tmp);
#else
    mkdir(tmp, 0700);
#endif
}

static char *read_file(const char *path, size_t *len_out)
{
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    sbuf b = {0};
    char chunk[8192];
    size_t r;
    while ((r = fread(chunk, 1, sizeof chunk, f)) > 0)
        sb_putn(&b, chunk, r);
    fclose(f);
    if (!b.buf) { b.buf = xstrdup(""); b.len = 0; }
    if (len_out) *len_out = b.len;
    return b.buf;
}

static int file_exists(const char *path)
{
#ifdef _WIN32
    return _access(path, 0) == 0;
#else
    return access(path, F_OK) == 0;
#endif
}

/* 进程间互斥锁（.lock 文件），语义与旧版一致：阻塞等、进程退出释放 */
#ifdef _WIN32
static HANDLE g_lock_handle = INVALID_HANDLE_VALUE;
#else
static sock_t g_lock_fd = SOCK_INVALID;
#endif
static void acquire_lock(void)
{
    char path[1200];
    mkdir_p(g_dir);
    path_join(path, sizeof path, g_dir, ".lock");
#ifdef _WIN32
    g_lock_handle = CreateFileA(path, GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL, NULL);
    if (g_lock_handle != INVALID_HANDLE_VALUE) {
        OVERLAPPED ov = {0};
        LockFileEx(g_lock_handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &ov);
    }
#else
    int fd = open(path, O_CREAT | O_RDWR, 0600);
    if (fd >= 0) {
        flock(fd, LOCK_EX);
        g_lock_fd = fd;
    }
#endif
}

/* ---------- 配置（config.json，与旧 Go 版同格式） ---------- */

typedef struct {
    char code[32];
    char name[512];
    double buy, sell, near_pct, last;
    char last_time[32];
    char buy_day[16], sell_day[16], near_day[16];
} Rule;

typedef struct {
    int enabled;
    int64_t last_poll;
    Rule *rules;
    int nrules, cap;
    int rules_null; /* 旧版 rules 为 nil 时落盘 null，沿用 */
} Config;

static void cfg_path(char *out, size_t cap) { path_join(out, cap, g_dir, "config.json"); }

static Rule *cfg_add_rule(Config *c)
{
    if (c->nrules == c->cap) {
        c->cap = c->cap ? c->cap * 2 : 8;
        c->rules = xrealloc(c->rules, (size_t)c->cap * sizeof(Rule));
    }
    Rule *r = &c->rules[c->nrules++];
    memset(r, 0, sizeof *r);
    c->rules_null = 0;
    return r;
}

/* --- 极简 JSON 读取（只认配置需要的形状，未知字段跳过） --- */
typedef struct { const char *p; } jparse;
static void j_ws(jparse *j) { while (*j->p == ' ' || *j->p == '\t' ||
    *j->p == '\n' || *j->p == '\r') j->p++; }

static int j_string(jparse *j, char *out, size_t cap)
{
    j_ws(j);
    if (*j->p != '"') return 0;
    j->p++;
    size_t n = 0;
    while (*j->p && *j->p != '"') {
        unsigned char c = (unsigned char)*j->p++;
        if (c == '\\') {
            char e = *j->p++;
            switch (e) {
            case 'n': c = '\n'; break;
            case 't': c = '\t'; break;
            case 'r': c = '\r'; break;
            case 'b': c = '\b'; break;
            case 'f': c = '\f'; break;
            case 'u': {
                unsigned cp = 0;
                for (int i = 0; i < 4 && isxdigit((unsigned char)j->p[i]); i++) {
                    cp = cp * 16 + (isdigit((unsigned char)j->p[i])
                        ? j->p[i] - '0'
                        : (tolower((unsigned char)j->p[i]) - 'a' + 10));
                }
                j->p += 4;
                if (cp >= 0xD800 && cp <= 0xDBFF && j->p[0] == '\\' && j->p[1] == 'u') {
                    unsigned lo = 0;
                    for (int i = 0; i < 4 && isxdigit((unsigned char)j->p[2 + i]); i++)
                        lo = lo * 16 + (isdigit((unsigned char)j->p[2 + i])
                            ? j->p[2 + i] - '0'
                            : (tolower((unsigned char)j->p[2 + i]) - 'a' + 10));
                    if (lo >= 0xDC00 && lo <= 0xDFFF) {
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        j->p += 6;
                    }
                }
                char utf8[4];
                int un;
                if (cp < 0x80) { utf8[0] = (char)cp; un = 1; }
                else if (cp < 0x800) {
                    utf8[0] = (char)(0xC0 | (cp >> 6));
                    utf8[1] = (char)(0x80 | (cp & 0x3F)); un = 2;
                } else if (cp < 0x10000) {
                    utf8[0] = (char)(0xE0 | (cp >> 12));
                    utf8[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    utf8[2] = (char)(0x80 | (cp & 0x3F)); un = 3;
                } else {
                    utf8[0] = (char)(0xF0 | (cp >> 18));
                    utf8[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
                    utf8[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    utf8[3] = (char)(0x80 | (cp & 0x3F)); un = 4;
                }
                for (int i = 0; i < un; i++)
                    if (n + 1 < cap) out[n++] = utf8[i];
                continue;
            }
            default: c = (unsigned char)e; break;
            }
        }
        if (n + 1 < cap) out[n++] = (char)c;
    }
    if (*j->p == '"') j->p++;
    if (cap) out[n < cap ? n : cap - 1] = 0;
    return 1;
}

static void j_skip(jparse *j)
{
    j_ws(j);
    char c = *j->p;
    if (c == '"') { char tmp[64]; j_string(j, tmp, sizeof tmp); return; }
    if (c == '{' || c == '[') {
        char close_c = (c == '{') ? '}' : ']';
        j->p++;
        j_ws(j);
        if (*j->p == close_c) { j->p++; return; }
        for (;;) {
            if (c == '{') {
                char tmp[64];
                j_string(j, tmp, sizeof tmp);
                j_ws(j);
                if (*j->p == ':') j->p++;
            }
            j_skip(j);
            j_ws(j);
            if (*j->p == ',') { j->p++; continue; }
            if (*j->p == close_c) j->p++;
            return;
        }
    }
    while (*j->p && !strchr(",}] \t\n\r", *j->p)) j->p++;
}

static double j_number(jparse *j)
{
    j_ws(j);
    char *end;
    double v = strtod(j->p, &end);
    if (end != j->p) j->p = end;
    return v;
}

/* 对象逐键回调：返回 0 停。回调负责消费值或 j_skip */
typedef int (*j_obj_cb)(jparse *j, const char *key, void *ctx);
static void j_object(jparse *j, j_obj_cb cb, void *ctx)
{
    j_ws(j);
    if (*j->p != '{') { j_skip(j); return; }
    j->p++;
    j_ws(j);
    if (*j->p == '}') { j->p++; return; }
    for (;;) {
        char key[128];
        if (!j_string(j, key, sizeof key)) return;
        j_ws(j);
        if (*j->p == ':') j->p++;
        if (!cb(j, key, ctx)) return;
        j_ws(j);
        if (*j->p == ',') { j->p++; continue; }
        if (*j->p == '}') j->p++;
        return;
    }
}

static int rule_field_cb(jparse *j, const char *key, void *ctx)
{
    Rule *r = ctx;
    if (!strcmp(key, "code")) j_string(j, r->code, sizeof r->code);
    else if (!strcmp(key, "name")) j_string(j, r->name, sizeof r->name);
    else if (!strcmp(key, "buy")) r->buy = j_number(j);
    else if (!strcmp(key, "sell")) r->sell = j_number(j);
    else if (!strcmp(key, "near_pct")) r->near_pct = j_number(j);
    else if (!strcmp(key, "last")) r->last = j_number(j);
    else if (!strcmp(key, "last_time")) j_string(j, r->last_time, sizeof r->last_time);
    else if (!strcmp(key, "buy_day")) j_string(j, r->buy_day, sizeof r->buy_day);
    else if (!strcmp(key, "sell_day")) j_string(j, r->sell_day, sizeof r->sell_day);
    else if (!strcmp(key, "near_day")) j_string(j, r->near_day, sizeof r->near_day);
    else j_skip(j);
    return 1;
}

static int cfg_field_cb(jparse *j, const char *key, void *ctx)
{
    Config *c = ctx;
    if (!strcmp(key, "enabled")) {
        j_ws(j);
        if (starts_with(j->p, "true")) { c->enabled = 1; j->p += 4; }
        else j_skip(j);
    } else if (!strcmp(key, "last_poll")) {
        c->last_poll = (int64_t)j_number(j);
    } else if (!strcmp(key, "rules")) {
        j_ws(j);
        if (*j->p == '[') {
            c->rules_null = 0;
            j->p++;
            j_ws(j);
            if (*j->p == ']') { j->p++; return 1; }
            for (;;) {
                Rule *r = cfg_add_rule(c);
                j_object(j, rule_field_cb, r);
                j_ws(j);
                if (*j->p == ',') { j->p++; continue; }
                if (*j->p == ']') j->p++;
                break;
            }
        } else {
            j_skip(j); /* null 等 */
        }
    } else {
        j_skip(j);
    }
    return 1;
}

static Config *load_config(void)
{
    Config *c = xmalloc(sizeof *c);
    memset(c, 0, sizeof *c);
    c->rules_null = 1;
    char path[1200];
    cfg_path(path, sizeof path);
    char *b = read_file(path, NULL);
    if (b) {
        jparse j = { b };
        j_object(&j, cfg_field_cb, c);
        free(b);
    }
    return c;
}

static int save_config(Config *c)
{
    mkdir_p(g_dir);
    sbuf b = {0};
    char num[64];
    sb_puts(&b, "{\n \"enabled\": ");
    sb_puts(&b, c->enabled ? "true" : "false");
    if (c->last_poll) sb_printf(&b, ",\n \"last_poll\": %lld", (long long)c->last_poll);
    sb_puts(&b, ",\n \"rules\": ");
    if (c->rules_null && c->nrules == 0) {
        sb_puts(&b, "null");
    } else if (c->nrules == 0) {
        sb_puts(&b, "[]");
    } else {
        sb_puts(&b, "[\n");
        for (int i = 0; i < c->nrules; i++) {
            Rule *r = &c->rules[i];
            int first = 1;
            sb_puts(&b, "  {");
#define FIELD_STR(k, v) do { if ((v)[0]) { \
            sb_printf(&b, "%s\n   \"%s\": ", first ? "" : ",", k); \
            json_escape(&b, v); first = 0; } } while (0)
#define FIELD_NUM(k, v) do { if ((v) != 0) { \
            fmt_num(num, sizeof num, v); \
            sb_printf(&b, "%s\n   \"%s\": %s", first ? "" : ",", k, num); \
            first = 0; } } while (0)
            /* code 无 omitempty，恒写 */
            sb_puts(&b, "\n   \"code\": ");
            json_escape(&b, r->code);
            first = 0;
            FIELD_STR("name", r->name);
            FIELD_NUM("buy", r->buy);
            FIELD_NUM("sell", r->sell);
            FIELD_NUM("near_pct", r->near_pct);
            FIELD_NUM("last", r->last);
            FIELD_STR("last_time", r->last_time);
            FIELD_STR("buy_day", r->buy_day);
            FIELD_STR("sell_day", r->sell_day);
            FIELD_STR("near_day", r->near_day);
#undef FIELD_STR
#undef FIELD_NUM
            sb_printf(&b, "\n  }%s\n", i + 1 < c->nrules ? "," : "");
        }
        sb_puts(&b, " ]");
    }
    sb_puts(&b, "\n}");
    char path[1200], tmp[1300];
    cfg_path(path, sizeof path);
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "wb");
    if (!f) { sb_free(&b); return -1; }
    fwrite(b.buf, 1, b.len, f);
    fclose(f);
    sb_free(&b);
#ifndef _WIN32
    chmod(tmp, 0600);
    if (rename(tmp, path) != 0) return -1;
    chmod(path, 0600);
#else
    remove(path); /* Windows Rename 不覆盖，与旧版一致 */
    if (rename(tmp, path) != 0) return -1;
#endif
    return 0;
}

static void log_result(const char *line)
{
    mkdir_p(g_dir);
    char path[1200];
    path_join(path, sizeof path, g_dir, "results.jsonl");
    FILE *f = fopen(path, "ab");
    if (!f) return;
    time_t now = time(NULL);
    struct tm tmv;
#ifdef _WIN32
    localtime_s(&tmv, &now);
#else
    localtime_r(&now, &tmv);
#endif
    char ts[32];
    strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", &tmv);
    sbuf b = {0};
    /* 旧版 Go map 落盘键序 text 在 time 前，沿用 */
    sb_puts(&b, "{\"text\":");
    json_escape(&b, line);
    sb_printf(&b, ",\"time\":\"%s\"}\n", ts);
    fwrite(b.buf, 1, b.len, f);
    sb_free(&b);
    fclose(f);
#ifndef _WIN32
    chmod(path, 0600);
#endif
}

/* ---------- 行情逻辑（与旧版一致） ---------- */

/* symbol 代码加市场前缀：5/6/9 沪（含沪市ETF），0/1/2/3 深，4/8 北；已带前缀原样 */
static void symbol_of(const char *code, char *out, size_t cap)
{
    char tmp[64];
    snprintf(tmp, sizeof tmp, "%s", code);
    trim_inplace(tmp);
    for (char *p = tmp; *p; p++) *p = (char)tolower((unsigned char)*p);
    if (starts_with(tmp, "sh") || starts_with(tmp, "sz") || starts_with(tmp, "bj")) {
        snprintf(out, cap, "%s", tmp);
        return;
    }
    const char *pre = "sz";
    if (tmp[0] == '5' || tmp[0] == '6' || tmp[0] == '9') pre = "sh";
    else if (tmp[0] == '4' || tmp[0] == '8') pre = "bj";
    snprintf(out, cap, "%s%s", pre, tmp);
}
static void bare_code(const char *code, char *out, size_t cap)
{
    char sym[80];
    symbol_of(code, sym, sizeof sym);
    snprintf(out, cap, "%s", strlen(sym) > 2 ? sym + 2 : sym);
}

/* 取引号内字段串（行情原文可能是 GBK，只按字节切 ASCII 数字字段） */
static int quoted_fields(const char *body, char sep, char fields[][64], int maxf)
{
    const char *i = strchr(body, '"');
    const char *j = strrchr(body, '"');
    if (!i || !j || j <= i) return -1;
    int n = 0;
    const char *p = i + 1;
    while (p <= j && n < maxf) {
        const char *e = p;
        while (e < j && *e != sep) e++;
        size_t len = (size_t)(e - p);
        if (len > 63) len = 63;
        memcpy(fields[n], p, len);
        fields[n][len] = 0;
        n++;
        p = e + 1;
        if (e == j) break;
    }
    return n;
}

/* parseQuote 腾讯行情 v_sh600519="1~名称~代码~现价~昨收~...~涨跌幅~..." */
static int parse_quote(const char *body, double *price, double *pct, char *err, size_t ecap)
{
    static char f[48][64];
    int n = quoted_fields(body, '~', f, 48);
    if (n < 0) { snprintf(err, ecap, "行情解析不出"); return -1; }
    if (n < 5) { snprintf(err, ecap, "行情字段不够"); return -1; }
    char *end;
    *price = strtod(f[3], &end);
    if (end == f[3] || *price <= 0) {
        snprintf(err, ecap, "现价解析不出（停牌？）");
        return -1;
    }
    *pct = (n > 32) ? strtod(f[32], NULL) : 0;
    return 0;
}

/* parseSina 新浪行情 var hq_str_sh510300="名称,今开,昨收,现价,..." */
static int parse_sina(const char *body, double *price, double *pct, char *err, size_t ecap)
{
    static char f[48][64];
    int n = quoted_fields(body, ',', f, 48);
    if (n < 0) { snprintf(err, ecap, "行情解析不出"); return -1; }
    if (n < 4) { snprintf(err, ecap, "行情字段不够"); return -1; }
    char *end;
    *price = strtod(f[3], &end);
    if (end == f[3] || *price <= 0) {
        snprintf(err, ecap, "现价解析不出（停牌？）");
        return -1;
    }
    double prev = strtod(f[2], &end);
    *pct = (end != f[2] && prev > 0) ? (*price - prev) / prev * 100 : 0;
    return 0;
}

/* tradingNow A股交易时段（北京时间固定 UTC+8，不依赖路由器时区） */
static void cst_parts(time_t t, int *wday, int *mins, char *day, size_t dcap)
{
    time_t cst = t + 8 * 3600;
    struct tm tmv;
#ifdef _WIN32
    gmtime_s(&tmv, &cst);
#else
    gmtime_r(&cst, &tmv);
#endif
    if (wday) *wday = tmv.tm_wday;
    if (mins) *mins = tmv.tm_hour * 60 + tmv.tm_min;
    if (day) strftime(day, dcap, "%Y-%m-%d", &tmv);
}
static int trading_now(time_t t)
{
    int wd, m;
    cst_parts(t, &wd, &m, NULL, 0);
    if (wd == 0 || wd == 6) return 0;
    return (m >= 9 * 60 + 30 && m <= 11 * 60 + 30) || (m >= 13 * 60 && m <= 15 * 60);
}

static void display_name(const Rule *r, char *out, size_t cap)
{
    if (r->name[0]) snprintf(out, cap, "%s(%s)", r->name, r->code);
    else snprintf(out, cap, "%s", r->code);
}

/* evalRule 判断一条规则该不该提醒，返回 1 并填文案；同方向同日只提醒一次 */
static int eval_rule(Rule *r, double price, double pct, const char *day,
                     char *msg, size_t cap)
{
    char name[600];
    display_name(r, name, sizeof name);
    if (r->buy > 0 && price <= r->buy && strcmp(r->buy_day, day)) {
        snprintf(r->buy_day, sizeof r->buy_day, "%s", day);
        snprintf(msg, cap, "%s 现价 %.3f（%+.2f%%），到买入价 %.3f。只提醒不下单，网格单自己核对。",
                 name, price, pct, r->buy);
        return 1;
    }
    if (r->sell > 0 && price >= r->sell && strcmp(r->sell_day, day)) {
        snprintf(r->sell_day, sizeof r->sell_day, "%s", day);
        snprintf(msg, cap, "%s 现价 %.3f（%+.2f%%），到卖出价 %.3f。只提醒不下单，网格单自己核对。",
                 name, price, pct, r->sell);
        return 1;
    }
    if (r->near_pct > 0 && strcmp(r->near_day, day)) {
        if (r->buy > 0 && price > r->buy && price <= r->buy * (1 + r->near_pct / 100)) {
            snprintf(r->near_day, sizeof r->near_day, "%s", day);
            snprintf(msg, cap, "%s 现价 %.3f（%+.2f%%），接近买入价 %.3f（%.1f%%内）。",
                     name, price, pct, r->buy, r->near_pct);
            return 1;
        }
        if (r->sell > 0 && price < r->sell && price >= r->sell * (1 - r->near_pct / 100)) {
            snprintf(r->near_day, sizeof r->near_day, "%s", day);
            snprintf(msg, cap, "%s 现价 %.3f（%+.2f%%），接近卖出价 %.3f（%.1f%%内）。",
                     name, price, pct, r->sell, r->near_pct);
            return 1;
        }
    }
    return 0;
}

/* ---------- 额外 CA（STOCK_WATCH_EXTRA_CA，PEM 文件） ----------
 * 内置 anchors 是 Mozilla bundle；自建 webhook 用私有 CA 时指到
 * 自己的 CA PEM 追加信任（旧 Go 版走系统根证书池的对应补法）。 */

typedef struct {
    br_x509_trust_anchor *anchors;
    int n, cap;
    unsigned char **blobs;
    int nblobs, capblobs;
} extra_ca;
static extra_ca g_extra_ca;
static int g_extra_ca_loaded;

static unsigned char *ca_blob(extra_ca *ca, const unsigned char *data, size_t len)
{
    unsigned char *p = xmalloc(len);
    memcpy(p, data, len);
    if (ca->nblobs == ca->capblobs) {
        ca->capblobs = ca->capblobs ? ca->capblobs * 2 : 16;
        ca->blobs = xrealloc(ca->blobs, (size_t)ca->capblobs * sizeof(char *));
    }
    ca->blobs[ca->nblobs++] = p;
    return p;
}

/* DER TLV：返回 tag，cs/ce 为内容区间，next 为下一个；失败 -1 */
static int der_tlv(const unsigned char *buf, size_t len, size_t pos,
                   size_t *cs, size_t *ce, size_t *next)
{
    if (pos + 2 > len) return -1;
    int tag = buf[pos++];
    if ((tag & 0x1F) == 0x1F) return -1;
    unsigned first = buf[pos++];
    size_t length;
    if (first & 0x80) {
        int n = first & 0x7F;
        if (n == 0 || n > 4 || pos + (size_t)n > len) return -1;
        length = 0;
        for (int i = 0; i < n; i++) length = (length << 8) | buf[pos++];
    } else {
        length = first;
    }
    if (pos + length > len) return -1;
    *cs = pos;
    *ce = pos + length;
    *next = pos + length;
    return tag;
}

static int oid_eq(const unsigned char *buf, size_t cs, size_t ce,
                  const unsigned char *oid, size_t olen)
{
    return ce - cs == olen && memcmp(buf + cs, oid, olen) == 0;
}

/* 从一张证书 DER 提取 anchor（subject DN + RSA/EC 公钥），成功返回 1 */
static int anchor_from_der(extra_ca *ca, const unsigned char *der, size_t len)
{
    static const unsigned char OID_RSA[] =
        {0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x01};
    static const unsigned char OID_EC[] =
        {0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01};
    static const struct { unsigned char oid[10]; size_t olen; int curve; } CURVES[] = {
        {{0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07}, 8, BR_EC_secp256r1},
        {{0x2B,0x81,0x04,0x00,0x22}, 5, BR_EC_secp384r1},
        {{0x2B,0x81,0x04,0x00,0x23}, 5, BR_EC_secp521r1},
    };
    size_t cs, ce, next;
    if (der_tlv(der, len, 0, &cs, &ce, &next) != 0x30) return 0;
    size_t tcs, tce, tnext;
    if (der_tlv(der, len, cs, &tcs, &tce, &tnext) != 0x30) return 0;
    /* tbs 字段：[version] serial signature issuer validity subject spki */
    size_t pos = tcs;
    size_t fcs[8], fce[8], fstart[8];
    int nf = 0, tag, base = 0;
    while (pos < tce && nf < 8) {
        fstart[nf] = pos;
        tag = der_tlv(der, len, pos, &fcs[nf], &fce[nf], &next);
        if (tag < 0) return 0;
        if (nf == 0 && tag == 0xA0) base = 1; /* [0] version 占一位 */
        pos = next;
        nf++;
    }
    if (nf < base + 6) return 0;
    size_t subj = base + 4, spki = base + 5;
    /* spki: SEQ { alg SEQ { OID, params }, BITSTRING } */
    size_t p = fcs[spki], acs, ace, anext;
    if (der_tlv(der, len, p, &acs, &ace, &anext) != 0x30) return 0;
    size_t ocs, oce, onext;
    if (der_tlv(der, len, acs, &ocs, &oce, &onext) != 0x06) return 0;
    size_t bcs, bce, bnext;
    if (der_tlv(der, len, anext, &bcs, &bce, &bnext) != 0x03) return 0;
    if (bce <= bcs || der[bcs] != 0) return 0;
    const unsigned char *key = der + bcs + 1;
    size_t keylen = bce - bcs - 1;

    br_x509_trust_anchor a;
    memset(&a, 0, sizeof a);
    a.dn.data = ca_blob(ca, der + fstart[subj], fce[subj] - fstart[subj]);
    a.dn.len = fce[subj] - fstart[subj];
    a.flags = BR_X509_TA_CA;
    if (oid_eq(der, ocs, oce, OID_RSA, sizeof OID_RSA)) {
        size_t kcs, kce, knext, ncs, nce, nnext, ecs, ece, enext;
        if (der_tlv(key, keylen, 0, &kcs, &kce, &knext) != 0x30) return 0;
        if (der_tlv(key, keylen, kcs, &ncs, &nce, &nnext) != 0x02) return 0;
        if (der_tlv(key, keylen, nnext, &ecs, &ece, &enext) != 0x02) return 0;
        while (nce - ncs > 1 && key[ncs] == 0) ncs++;
        while (ece - ecs > 1 && key[ecs] == 0) ecs++;
        a.pkey.key_type = BR_KEYTYPE_RSA;
        a.pkey.key.rsa.n = ca_blob(ca, key + ncs, nce - ncs);
        a.pkey.key.rsa.nlen = nce - ncs;
        a.pkey.key.rsa.e = ca_blob(ca, key + ecs, ece - ecs);
        a.pkey.key.rsa.elen = ece - ecs;
    } else if (oid_eq(der, ocs, oce, OID_EC, sizeof OID_EC)) {
        size_t pcs, pce, pnext;
        if (onext >= ace || der_tlv(der, len, onext, &pcs, &pce, &pnext) != 0x06)
            return 0;
        int curve = -1;
        for (size_t i = 0; i < sizeof CURVES / sizeof CURVES[0]; i++)
            if (oid_eq(der, pcs, pce, CURVES[i].oid, CURVES[i].olen))
                curve = CURVES[i].curve;
        if (curve < 0) return 0;
        a.pkey.key_type = BR_KEYTYPE_EC;
        a.pkey.key.ec.curve = curve;
        a.pkey.key.ec.q = ca_blob(ca, key, keylen);
        a.pkey.key.ec.qlen = keylen;
    } else {
        return 0;
    }
    if (ca->n == ca->cap) {
        ca->cap = ca->cap ? ca->cap * 2 : 8;
        ca->anchors = xrealloc(ca->anchors,
                               (size_t)ca->cap * sizeof(br_x509_trust_anchor));
    }
    ca->anchors[ca->n++] = a;
    return 1;
}

static int b64_val(int c)
{
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}
static size_t b64_decode(const char *in, size_t len, unsigned char *out)
{
    size_t n = 0;
    int acc = 0, nbits = 0;
    for (size_t i = 0; i < len; i++) {
        if (in[i] == '=') break;
        int v = b64_val((unsigned char)in[i]);
        if (v < 0) continue;
        acc = (acc << 6) | v;
        nbits += 6;
        if (nbits >= 8) {
            nbits -= 8;
            out[n++] = (unsigned char)(acc >> nbits);
        }
    }
    return n;
}

/* 解析 PEM 文本里的全部证书追加为 anchors，返回成功个数 */
static int anchors_from_pem(extra_ca *ca, const char *pem)
{
    int added = 0;
    const char *p = pem;
    while ((p = strstr(p, "-----BEGIN CERTIFICATE-----")) != NULL) {
        p += strlen("-----BEGIN CERTIFICATE-----");
        const char *e = strstr(p, "-----END CERTIFICATE-----");
        if (!e) break;
        size_t cap = (size_t)(e - p) * 3 / 4 + 16;
        unsigned char *der = xmalloc(cap);
        size_t dlen = b64_decode(p, (size_t)(e - p), der);
        if (anchor_from_der(ca, der, dlen)) added++;
        free(der);
        p = e + strlen("-----END CERTIFICATE-----");
    }
    return added;
}

static void load_extra_ca(void)
{
    if (g_extra_ca_loaded) return;
    g_extra_ca_loaded = 1;
    const char *path = getenv("STOCK_WATCH_EXTRA_CA");
    if (!path || !path[0]) return;
    char *pem = read_file(path, NULL);
    if (pem) {
        anchors_from_pem(&g_extra_ca, pem);
        free(pem);
    }
}

/* ---------- HTTP/HTTPS 客户端（BearSSL TLS 1.2） ---------- */

typedef struct {
    int https;
    char host[256];       /* DNS/SNI 用，无括号 */
    char host_header[320];/* Host 头（含显式端口/IPv6 括号） */
    int port;
    char path[2048];      /* path?query，源样（发送时编码） */
    char auth[512];       /* Basic base64，可空 */
} url_t;

static void pct_decode(const char *in, size_t len, char *out, size_t cap)
{
    size_t n = 0;
    for (size_t i = 0; i < len && n + 1 < cap; i++) {
        if (in[i] == '%' && i + 2 < len &&
            isxdigit((unsigned char)in[i + 1]) && isxdigit((unsigned char)in[i + 2])) {
            char h[3] = {in[i + 1], in[i + 2], 0};
            out[n++] = (char)strtol(h, NULL, 16);
            i += 2;
        } else {
            out[n++] = in[i];
        }
    }
    out[n] = 0;
}

static void b64_encode(const unsigned char *in, size_t len, char *out, size_t cap)
{
    static const char *T =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t n = 0;
    for (size_t i = 0; i < len; i += 3) {
        unsigned v = (unsigned)in[i] << 16;
        int rem = (int)(len - i);
        if (rem > 1) v |= (unsigned)in[i + 1] << 8;
        if (rem > 2) v |= in[i + 2];
        char quad[5] = {T[(v >> 18) & 63], T[(v >> 12) & 63],
                        rem > 1 ? T[(v >> 6) & 63] : '=',
                        rem > 2 ? T[v & 63] : '=', 0};
        for (int k = 0; k < 4 && n + 1 < cap; k++) out[n++] = quad[k];
    }
    out[n] = 0;
}

static int parse_url(const char *u, url_t *out, char *err, size_t ecap)
{
    memset(out, 0, sizeof *out);
    const char *p;
    if (starts_with(u, "https://")) { out->https = 1; out->port = 443; p = u + 8; }
    else if (starts_with(u, "http://")) { out->https = 0; out->port = 80; p = u + 7; }
    else {
        snprintf(err, ecap, "只支持 http/https 地址：%s", u);
        return -1;
    }
    const char *slash = strchr(p, '/');
    const char *qmark = strchr(p, '?');
    const char *auth_end = slash ? slash : (qmark ? qmark : p + strlen(p));
    const char *at = NULL;
    for (const char *s = p; s < auth_end; s++)
        if (*s == '@') at = s;
    const char *hostport = p;
    if (at) {
        char userinfo[384];
        pct_decode(p, (size_t)(at - p), userinfo, sizeof userinfo);
        b64_encode((unsigned char *)userinfo, strlen(userinfo),
                   out->auth, sizeof out->auth);
        hostport = at + 1;
    }
    int explicit_port = 0;
    if (hostport < auth_end && *hostport == '[') {
        const char *close_b = strchr(hostport, ']');
        if (!close_b || close_b > auth_end) {
            snprintf(err, ecap, "地址解析不出：%s", u);
            return -1;
        }
        size_t hl = (size_t)(close_b - hostport - 1);
        if (hl >= sizeof out->host) hl = sizeof out->host - 1;
        memcpy(out->host, hostport + 1, hl);
        out->host[hl] = 0;
        if (close_b + 1 < auth_end && close_b[1] == ':') {
            out->port = atoi(close_b + 2);
            explicit_port = 1;
        }
        if (explicit_port)
            snprintf(out->host_header, sizeof out->host_header, "[%s]:%d",
                     out->host, out->port);
        else
            snprintf(out->host_header, sizeof out->host_header, "[%s]", out->host);
    } else {
        const char *colon = NULL;
        for (const char *s = hostport; s < auth_end; s++)
            if (*s == ':') colon = s;
        const char *hend = colon ? colon : auth_end;
        size_t hl = (size_t)(hend - hostport);
        if (hl == 0 || hl >= sizeof out->host) {
            snprintf(err, ecap, "地址解析不出：%s", u);
            return -1;
        }
        memcpy(out->host, hostport, hl);
        out->host[hl] = 0;
        if (colon) { out->port = atoi(colon + 1); explicit_port = 1; }
        if (explicit_port)
            snprintf(out->host_header, sizeof out->host_header, "%s:%d",
                     out->host, out->port);
        else
            snprintf(out->host_header, sizeof out->host_header, "%s", out->host);
    }
    if (out->port <= 0 || out->port > 65535) {
        snprintf(err, ecap, "端口不对：%s", u);
        return -1;
    }
    const char *path = slash ? slash : (qmark ? qmark : "/");
    /* 去掉 fragment */
    const char *frag = strchr(path, '#');
    size_t plen = frag ? (size_t)(frag - path) : strlen(path);
    if (plen >= sizeof out->path) plen = sizeof out->path - 1;
    memcpy(out->path, path, plen);
    out->path[plen] = 0;
    if (out->path[0] == '?') { /* 只有 query：补 / */
        memmove(out->path + 1, out->path, strlen(out->path) + 1);
        out->path[0] = '/';
    }
    return 0;
}

/* 发送用 path 编码：空格/非 ASCII/控制符百分号编码，已有 %XX 保留 */
static void encode_path(const char *in, char *out, size_t cap)
{
    size_t n = 0;
    for (const unsigned char *p = (const unsigned char *)in; *p && n + 4 < cap; p++) {
        unsigned char c = *p;
        if (c <= 0x20 || c >= 0x7F || strchr("\"<>\\^`{|}", c)) {
            n += (size_t)snprintf(out + n, cap - n, "%%%02X", c);
        } else {
            out[n++] = (char)c;
            out[n] = 0;
        }
    }
    out[n] = 0;
}

/* 重定向 Location 解析成绝对 URL */
static void resolve_location(const url_t *base, const char *loc,
                             char *out, size_t cap)
{
    if (starts_with(loc, "http://") || starts_with(loc, "https://")) {
        snprintf(out, cap, "%s", loc);
        return;
    }
    const char *scheme = base->https ? "https" : "http";
    if (starts_with(loc, "//")) {
        snprintf(out, cap, "%s:%s", scheme, loc);
        return;
    }
    if (loc[0] == '/') {
        snprintf(out, cap, "%s://%s%s", scheme, base->host_header, loc);
        return;
    }
    if (loc[0] == '?') {
        char p[2048];
        snprintf(p, sizeof p, "%s", base->path);
        char *q = strchr(p, '?');
        if (q) *q = 0;
        snprintf(out, cap, "%s://%s%s%s", scheme, base->host_header, p, loc);
        return;
    }
    /* 相对路径：拼到当前目录 */
    char p[2048];
    snprintf(p, sizeof p, "%s", base->path);
    char *q = strchr(p, '?');
    if (q) *q = 0;
    char *slash = strrchr(p, '/');
    if (slash) slash[1] = 0;
    else snprintf(p, sizeof p, "/");
    snprintf(out, cap, "%s://%s%s%s", scheme, base->host_header, p, loc);
}

typedef struct {
    sock_t fd;
    int tls;
    br_sslio_context io;
    time_t deadline;
} conn_t;

static int conn_read(void *ctx, unsigned char *buf, size_t len)
{
    sock_t fd = *(sock_t *)ctx;
#ifdef _WIN32
    int r = recv(fd, (char *)buf, (int)len, 0);
    return r <= 0 ? -1 : r;
#else
    ssize_t r = read(fd, buf, len);
    if (r < 0 && errno == EINTR) return conn_read(ctx, buf, len);
    return r <= 0 ? -1 : (int)r;
#endif
}
static int conn_write(void *ctx, const unsigned char *buf, size_t len)
{
    sock_t fd = *(sock_t *)ctx;
#ifdef _WIN32
    int r = send(fd, (const char *)buf, (int)len, 0);
    return r <= 0 ? -1 : r;
#else
    ssize_t r = write(fd, buf, len);
    if (r < 0 && errno == EINTR) return conn_write(ctx, buf, len);
    return r <= 0 ? -1 : (int)r;
#endif
}

static void set_sock_timeout(sock_t fd, int seconds)
{
    if (seconds < 1) seconds = 1;
#ifdef _WIN32
    DWORD ms = (DWORD)seconds * 1000;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&ms, sizeof ms);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, (const char *)&ms, sizeof ms);
#else
    struct timeval tv = {seconds, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#endif
}

static sock_t tcp_connect(const char *host, int port, time_t deadline,
                          char *err, size_t ecap)
{
    char portstr[16];
    snprintf(portstr, sizeof portstr, "%d", port);
    struct addrinfo hints, *res = NULL, *ai;
    memset(&hints, 0, sizeof hints);
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_family = AF_UNSPEC;
    int gai = getaddrinfo(host, portstr, &hints, &res);
    if (gai != 0) {
        snprintf(err, ecap, "域名解析失败 %s", host);
        return SOCK_INVALID;
    }
    sock_t fd = SOCK_INVALID;
    for (ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd == SOCK_INVALID) continue;
        int remain = (int)(deadline - time(NULL));
        if (remain < 1) remain = 1;
        /* 非阻塞 connect + select 限时 */
#ifdef _WIN32
        u_long nb = 1;
        ioctlsocket(fd, FIONBIO, &nb);
#else
        int flags = fcntl(fd, F_GETFL, 0);
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
#endif
        int rc = connect(fd, ai->ai_addr, (socklen_t)ai->ai_addrlen);
        if (rc != 0) {
#ifdef _WIN32
            if (WSAGetLastError() == WSAEWOULDBLOCK) {
#else
            if (errno == EINPROGRESS) {
#endif
                fd_set wf;
                FD_ZERO(&wf);
                FD_SET(fd, &wf);
                struct timeval tv = {remain, 0};
                rc = select((int)fd + 1, NULL, &wf, NULL, &tv);
                if (rc > 0) {
                    int soerr = 0;
                    socklen_t sl = sizeof soerr;
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&soerr, &sl);
                    rc = soerr ? -1 : 0;
                } else {
                    rc = -1;
                }
            }
        }
#ifdef _WIN32
        nb = 0;
        ioctlsocket(fd, FIONBIO, &nb);
#else
        fcntl(fd, F_SETFL, flags);
#endif
        if (rc == 0) break;
        sock_close(fd);
        fd = SOCK_INVALID;
    }
    freeaddrinfo(res);
    if (fd == SOCK_INVALID)
        snprintf(err, ecap, "连接 %s:%d 失败（网络不通或超时）", host, port);
    else
        set_sock_timeout(fd, (int)(deadline - time(NULL)));
    return fd;
}

/* BearSSL 上下文静态分配（单线程程序，一次一条连接） */
static br_ssl_client_context g_sc;
static br_x509_minimal_context g_xc;
static unsigned char g_iobuf[BR_SSL_BUFSIZE_BIDI];
static br_x509_trust_anchor *g_all_anchors;

static const char *tls_err_text(int e)
{
    /* fatal alert 错误码是基数+告警码（256/512 起） */
    if (e >= BR_ERR_RECV_FATAL_ALERT && e < BR_ERR_SEND_FATAL_ALERT)
        return "对方发来致命告警（可能只支持 TLS 1.3、要求客户端证书，或拒绝本端套件）";
    if (e >= BR_ERR_SEND_FATAL_ALERT)
        return "本端发致命告警（对方握手不合规）";
    switch (e) {
    case BR_ERR_OK: return "正常";
    case BR_ERR_BAD_PARAM: return "参数错误";
    case BR_ERR_BAD_STATE: return "状态错误";
    case BR_ERR_UNSUPPORTED_VERSION:
        return "对方 TLS 版本不支持（本程序只支持 TLS 1.2，对方若只开 TLS 1.3 会连不上）";
    case BR_ERR_BAD_VERSION: return "TLS 版本协商失败";
    case BR_ERR_BAD_LENGTH: return "TLS 记录长度错误";
    case BR_ERR_TOO_LARGE: return "TLS 记录过大";
    case BR_ERR_BAD_MAC: return "TLS MAC 校验失败";
    case BR_ERR_NO_RANDOM: return "系统随机源不可用";
    case BR_ERR_UNKNOWN_TYPE: return "TLS 记录类型未知";
    case BR_ERR_UNEXPECTED: return "TLS 握手消息意外";
    case BR_ERR_BAD_CCS: return "TLS CCS 错误";
    case BR_ERR_BAD_ALERT: return "TLS 告警错误";
    case BR_ERR_BAD_HANDSHAKE: return "TLS 握手失败";
    case BR_ERR_OVERSIZED_ID: return "TLS 会话 ID 过长";
    case BR_ERR_BAD_CIPHER_SUITE:
        return "没有共同的加密套件（本程序支持 ECDHE+AESGCM/ChaCha/CBC）";
    case BR_ERR_BAD_COMPRESSION: return "TLS 压缩协商失败";
    case BR_ERR_BAD_FRAGLEN: return "TLS 分片长度错误";
    case BR_ERR_BAD_SECRENEG: return "TLS 安全重协商错误";
    case BR_ERR_EXTRA_EXTENSION: return "TLS 扩展错误";
    case BR_ERR_BAD_SNI: return "SNI 被对方拒绝";
    case BR_ERR_BAD_HELLO_DONE: return "TLS ServerHelloDone 错误";
    case BR_ERR_LIMIT_EXCEEDED: return "TLS 超限";
    case BR_ERR_BAD_FINISHED: return "TLS Finished 校验失败";
    case BR_ERR_RESUME_MISMATCH: return "TLS 会话恢复不匹配";
    case BR_ERR_INVALID_ALGORITHM: return "TLS 算法不支持";
    case BR_ERR_BAD_SIGNATURE: return "TLS 签名校验失败";
    case BR_ERR_WRONG_KEY_USAGE: return "证书密钥用途不对";
    case BR_ERR_NO_CLIENT_AUTH: return "对方要求客户端证书";
    case BR_ERR_IO: return "连接中断";
    case BR_ERR_X509_EXPIRED: return "证书已过期或未生效（也查本机时钟）";
    case BR_ERR_X509_BAD_SERVER_NAME: return "证书域名与目标不符";
    case BR_ERR_X509_NOT_TRUSTED:
        return "证书不受信任（私有 CA 用 STOCK_WATCH_EXTRA_CA 追加）";
    default:
        if (e >= BR_ERR_X509_OK && e < BR_ERR_X509_OK + 64)
            return "证书校验失败（过期/域名不符/不受信任，私有 CA 用 STOCK_WATCH_EXTRA_CA 追加）";
        return "TLS 错误";
    }
}

static int tls_start(conn_t *c, const char *host, char *err, size_t ecap)
{
    static const uint16_t suites[] = {
        BR_TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
        BR_TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
        BR_TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256,
        BR_TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
        BR_TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
        BR_TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
        BR_TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA256,
        BR_TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA256,
        BR_TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA384,
        BR_TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384,
        BR_TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA,
        BR_TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA,
        BR_TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA,
        BR_TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA,
    };
    load_extra_ca();
    const br_x509_trust_anchor *anchors = TAs;
    size_t nanchors = TAs_NUM;
    if (g_extra_ca.n > 0) {
        if (!g_all_anchors) {
            g_all_anchors = xmalloc((TAs_NUM + (size_t)g_extra_ca.n) *
                                    sizeof(br_x509_trust_anchor));
            memcpy(g_all_anchors, TAs, TAs_NUM * sizeof(br_x509_trust_anchor));
            memcpy(g_all_anchors + TAs_NUM, g_extra_ca.anchors,
                   (size_t)g_extra_ca.n * sizeof(br_x509_trust_anchor));
        }
        anchors = g_all_anchors;
        nanchors = TAs_NUM + (size_t)g_extra_ca.n;
    }
    br_ssl_client_zero(&g_sc);
    br_ssl_engine_set_versions(&g_sc.eng, BR_TLS12, BR_TLS12);
    br_ssl_engine_set_suites(&g_sc.eng, suites, sizeof suites / sizeof suites[0]);
    br_ssl_engine_set_default_ec(&g_sc.eng);
    br_ssl_engine_set_default_rsavrfy(&g_sc.eng);
    br_ssl_engine_set_default_ecdsa(&g_sc.eng);
    br_ssl_engine_set_default_aes_gcm(&g_sc.eng);
    br_ssl_engine_set_default_chapol(&g_sc.eng);
    br_ssl_engine_set_default_aes_cbc(&g_sc.eng);
    br_ssl_engine_set_hash(&g_sc.eng, br_sha1_ID, &br_sha1_vtable);
    br_ssl_engine_set_hash(&g_sc.eng, br_sha256_ID, &br_sha256_vtable);
    br_ssl_engine_set_hash(&g_sc.eng, br_sha384_ID, &br_sha384_vtable);
    br_ssl_engine_set_hash(&g_sc.eng, br_sha512_ID, &br_sha512_vtable);
    br_ssl_engine_set_prf10(&g_sc.eng, &br_tls10_prf);
    br_ssl_engine_set_prf_sha256(&g_sc.eng, &br_tls12_sha256_prf);
    br_ssl_engine_set_prf_sha384(&g_sc.eng, &br_tls12_sha384_prf);
    br_x509_minimal_init(&g_xc, &br_sha256_vtable, anchors, nanchors);
    br_x509_minimal_set_rsa(&g_xc, &br_rsa_i31_pkcs1_vrfy);
    br_x509_minimal_set_ecdsa(&g_xc, br_ec_get_default(), &br_ecdsa_i31_vrfy_asn1);
    br_x509_minimal_set_hash(&g_xc, br_sha1_ID, &br_sha1_vtable);
    br_x509_minimal_set_hash(&g_xc, br_sha256_ID, &br_sha256_vtable);
    br_x509_minimal_set_hash(&g_xc, br_sha384_ID, &br_sha384_vtable);
    br_x509_minimal_set_hash(&g_xc, br_sha512_ID, &br_sha512_vtable);
    /* 证书有效期按系统时间校验（与旧版一致，机器时钟要准） */
    time_t now = time(NULL);
    if (now > 0)
        br_x509_minimal_set_time(&g_xc,
            (uint32_t)(now / 86400) + 719528, (uint32_t)(now % 86400));
    br_ssl_engine_set_x509(&g_sc.eng, &g_xc.vtable);
    br_ssl_engine_set_buffer(&g_sc.eng, g_iobuf, sizeof g_iobuf, 1);
    if (!br_ssl_client_reset(&g_sc, host, 0)) {
        int e = br_ssl_engine_last_error(&g_sc.eng);
        snprintf(err, ecap, "TLS 初始化失败 %s：%s（%d）", host, tls_err_text(e), e);
        return -1;
    }
    br_sslio_init(&c->io, &g_sc.eng, conn_read, &c->fd, conn_write, &c->fd);
    c->tls = 1;
    return 0;
}

static int conn_send(conn_t *c, const void *data, size_t len)
{
    if (c->tls) {
        if (br_sslio_write_all(&c->io, data, len) < 0) return -1;
        return br_sslio_flush(&c->io) < 0 ? -1 : 0;
    }
    const unsigned char *p = data;
    while (len) {
        int w = conn_write(&c->fd, p, len);
        if (w < 0) return -1;
        p += w;
        len -= (size_t)w;
    }
    return 0;
}
static int conn_recv(conn_t *c, unsigned char *buf, size_t len)
{
    if (c->tls) return br_sslio_read(&c->io, buf, len);
    return conn_read(&c->fd, buf, len);
}
static void conn_done(conn_t *c)
{
    if (c->tls) br_sslio_close(&c->io);
    if (c->fd != SOCK_INVALID) sock_close(c->fd);
    c->fd = SOCK_INVALID;
    c->tls = 0;
}

/* chunked 解码（纯函数，selftest 覆盖）；返回解码长度，-1 格式错 */
static long chunked_decode(const char *in, size_t len, char *out, size_t cap)
{
    size_t pos = 0, n = 0;
    for (;;) {
        /* chunk-size 行 */
        size_t eol = pos;
        while (eol < len && in[eol] != '\n') eol++;
        if (eol >= len) return -1;
        char szbuf[32];
        size_t sl = eol - pos;
        if (sl >= sizeof szbuf) return -1;
        memcpy(szbuf, in + pos, sl);
        szbuf[sl] = 0;
        char *semi = strchr(szbuf, ';');
        if (semi) *semi = 0;
        long chunk = strtol(szbuf, NULL, 16);
        if (chunk < 0) return -1;
        pos = eol + 1;
        if (chunk == 0) return (long)n;
        if (pos + (size_t)chunk > len) {
            /* 数据不全：有多少解多少（截断场景与旧版 LimitReader 类似） */
            size_t avail = len - pos;
            if (n + avail > cap) avail = cap - n;
            memcpy(out + n, in + pos, avail);
            return (long)(n + avail);
        }
        size_t take = (size_t)chunk;
        if (n + take > cap) take = cap - n;
        memcpy(out + n, in + pos, take);
        n += take;
        pos += (size_t)chunk;
        /* 跳过 chunk 后 CRLF */
        if (pos < len && in[pos] == '\r') pos++;
        if (pos < len && in[pos] == '\n') pos++;
        if (n >= cap) return (long)n;
    }
}

/* chunked 原始数据是否已收完整（终结 chunk + trailer 收尾） */
static int chunked_complete(const char *in, size_t len)
{
    size_t pos = 0;
    for (;;) {
        size_t eol = pos;
        while (eol < len && in[eol] != '\n') eol++;
        if (eol >= len) return 0;
        char szbuf[32];
        size_t sl = eol - pos;
        if (sl >= sizeof szbuf) return 1; /* 格式怪就别等了 */
        memcpy(szbuf, in + pos, sl);
        szbuf[sl] = 0;
        char *semi = strchr(szbuf, ';');
        if (semi) *semi = 0;
        long chunk = strtol(szbuf, NULL, 16);
        pos = eol + 1;
        if (chunk == 0) {
            /* trailer 到空行结束，或直接 CRLF */
            if (pos >= len) return 0;
            if (in[pos] == '\n') return 1;
            if (pos + 1 < len && in[pos] == '\r' && in[pos + 1] == '\n') return 1;
            return strstr(in + pos, "\r\n\r\n") != NULL ||
                   strstr(in + pos, "\n\n") != NULL;
        }
        if (chunk < 0 || pos + (size_t)chunk > len) return 0;
        pos += (size_t)chunk;
        if (pos < len && in[pos] == '\r') pos++;
        if (pos < len && in[pos] == '\n') pos++;
        else if (pos >= len) return 0;
    }
}

#define HTTP_BODY_CAP (1 << 20) /* 与旧版 LimitReader 1MB 一致 */


/* 环境代理（与旧 Go 版 http.Client 默认行为对齐）：
 * https_proxy/HTTPS_PROXY、http_proxy/HTTP_PROXY、no_proxy/NO_PROXY。
 * 只支持 http 代理（https 走 CONNECT 隧道，明文 http 走绝对 URI）；
 * socks5 代理不支持（配了会忽略走直连）。 */
static int no_proxy_match(const char *host)
{
    if (!strcmp(host, "localhost") || !strcmp(host, "127.0.0.1") ||
        !strcmp(host, "::1"))
        return 1;
    const char *np = getenv("no_proxy");
    if (!np || !np[0]) np = getenv("NO_PROXY");
    if (!np) return 0;
    char buf[1024];
    snprintf(buf, sizeof buf, "%s", np);
    char *save = NULL;
    for (char *tok = strtok_r(buf, ", ", &save); tok;
         tok = strtok_r(NULL, ", ", &save)) {
        if (!strcmp(tok, "*")) return 1;
        const char *pat = tok[0] == '.' ? tok + 1 : tok;
        /* 去掉可选端口 */
        char patbuf[256];
        snprintf(patbuf, sizeof patbuf, "%s", pat);
        char *colon = strchr(patbuf, ':');
        if (colon) *colon = 0;
        size_t hl = strlen(host), pl = strlen(patbuf);
        if (hl == pl && eq_ci(host, patbuf)) return 1;
        if (hl > pl && host[hl - pl - 1] == '.' &&
            eq_ci(host + hl - pl, patbuf)) return 1;
    }
    return 0;
}

/* 返回 1 并填 proxy url_t（https 字段表示代理本身是否 https，本实现只认 http） */
static int env_proxy(const url_t *target, url_t *proxy)
{
    if (no_proxy_match(target->host)) return 0;
    const char *p = NULL;
    if (target->https) {
        p = getenv("https_proxy");
        if (!p || !p[0]) p = getenv("HTTPS_PROXY");
    } else {
        if (getenv("REQUEST_METHOD")) return 0; /* 与 Go 一致防 CGI 注入 */
        p = getenv("http_proxy");
        if (!p || !p[0]) p = getenv("HTTP_PROXY");
    }
    if (!p || !p[0]) return 0;
    char err[128];
    if (parse_url(p, proxy, err, sizeof err) != 0) return 0;
    if (proxy->https) return 0; /* https 代理不支持，走直连 */
    return 1;
}

static int proxy_connect_tunnel(conn_t *c, const url_t *target,
                                const url_t *proxy, char *err, size_t ecap)
{
    sbuf req = {0};
    sb_printf(&req, "CONNECT %s:%d HTTP/1.1\r\n", target->host, target->port);
    sb_printf(&req, "Host: %s:%d\r\n", target->host, target->port);
    if (proxy->auth[0])
        sb_printf(&req, "Proxy-Authorization: Basic %s\r\n", proxy->auth);
    sb_puts(&req, "Proxy-Connection: close\r\n\r\n");
    int ok = conn_send(c, req.buf, req.len) == 0;
    sb_free(&req);
    if (!ok) {
        snprintf(err, ecap, "代理 CONNECT 发送失败 %s", proxy->host);
        return -1;
    }
    char buf[8192];
    size_t n = 0;
    buf[0] = 0;
    while (n + 1 < sizeof buf && !strstr(buf, "\r\n\r\n")) {
        if (time(NULL) > c->deadline) break;
        set_sock_timeout(c->fd, (int)(c->deadline - time(NULL)));
        int r = conn_recv(c, (unsigned char *)buf + n, sizeof buf - n - 1);
        if (r <= 0) break;
        n += (size_t)r;
        buf[n] = 0;
    }
    int status = 0;
    if (sscanf(buf, "HTTP/%*s %d", &status) != 1 || status / 100 != 2) {
        snprintf(err, ecap, "代理 CONNECT 失败 %s（HTTP %d）", proxy->host, status);
        return -1;
    }
    return 0;
}

/* 一次 HTTP 请求（不跟重定向）：成功返回状态码，body 填入 out（可 NULL 只丢弃）；
 * Location 填入 loc（可空）。失败返回 -1 并填 err。 */
static int http_once(const char *method, const url_t *u, const char *referer,
                     const char *ctype, const char *body, size_t bodylen,
                     char **out, char *loc, size_t loccap,
                     char *err, size_t ecap)
{
    if (out) *out = NULL;
    if (loc && loccap) loc[0] = 0;
    conn_t c;
    memset(&c, 0, sizeof c);
    c.fd = SOCK_INVALID;
    c.deadline = time(NULL) + 15;
    url_t proxy;
    int use_proxy = env_proxy(u, &proxy);
    if (use_proxy)
        c.fd = tcp_connect(proxy.host, proxy.port, c.deadline, err, ecap);
    else
        c.fd = tcp_connect(u->host, u->port, c.deadline, err, ecap);
    if (c.fd == SOCK_INVALID) return -1;
    if (use_proxy && u->https &&
        proxy_connect_tunnel(&c, u, &proxy, err, ecap) != 0) {
        conn_done(&c);
        return -1;
    }
    if (u->https && tls_start(&c, u->host, err, ecap) != 0) {
        conn_done(&c);
        return -1;
    }
    char enc_path[4096];
    encode_path(u->path, enc_path, sizeof enc_path);
    sbuf req = {0};
    if (use_proxy && !u->https)
        /* 明文 http 经代理发绝对 URI */
        sb_printf(&req, "%s http://%s%s HTTP/1.1\r\n", method,
                  u->host_header, enc_path);
    else
        sb_printf(&req, "%s %s HTTP/1.1\r\n", method, enc_path);
    sb_printf(&req, "Host: %s\r\n", u->host_header);
    sb_printf(&req, "User-Agent: %s\r\n", BROWSER_UA);
    if (referer && referer[0]) sb_printf(&req, "Referer: %s\r\n", referer);
    if (u->auth[0]) sb_printf(&req, "Authorization: Basic %s\r\n", u->auth);
    if (ctype) sb_printf(&req, "Content-Type: %s\r\n", ctype);
    if (body || !strcmp(method, "POST"))
        sb_printf(&req, "Content-Length: %zu\r\n", bodylen);
    sb_puts(&req, "Connection: close\r\n\r\n");
    if (body && bodylen) sb_putn(&req, body, bodylen);
    int send_ok = conn_send(&c, req.buf, req.len) == 0;
    sb_free(&req);
    if (!send_ok) {
        int e = c.tls ? br_ssl_engine_last_error(&g_sc.eng) : 0;
        if (c.tls)
            snprintf(err, ecap, "请求发送失败 %s：%s（%d）", u->host, tls_err_text(e), e);
        else
            snprintf(err, ecap, "请求发送失败 %s", u->host);
        conn_done(&c);
        return -1;
    }
    /* 收响应：先收满响应头，再按 framing 收 body */
    sbuf resp = {0};
    unsigned char chunk[8192];
    size_t header_end = 0;
    int status = 0;
    long content_length = -1;
    int is_chunked = 0;
    for (;;) {
        if (!header_end) {
            /* 找 \r\n\r\n 或 \n\n */
            if (resp.buf) {
                char *p = strstr(resp.buf, "\r\n\r\n");
                if (p) header_end = (size_t)(p - resp.buf) + 4;
                else {
                    p = strstr(resp.buf, "\n\n");
                    if (p) header_end = (size_t)(p - resp.buf) + 2;
                }
            }
            if (header_end) {
                /* 状态行 */
                if (sscanf(resp.buf, "HTTP/%*s %d", &status) != 1) {
                    snprintf(err, ecap, "响应解析不出 %s", u->host);
                    sb_free(&resp);
                    conn_done(&c);
                    return -1;
                }
                if (status >= 100 && status < 200 && status != 101) {
                    /* 1xx 中间响应，丢掉继续收 */
                    memmove(resp.buf, resp.buf + header_end, resp.len - header_end + 1);
                    resp.len -= header_end;
                    header_end = 0;
                    status = 0;
                    continue;
                }
                /* 逐行找关心的头 */
                char *save = NULL;
                char *copy = xstrndup(resp.buf, header_end);
                for (char *line = strtok_r(copy, "\r\n", &save); line;
                     line = strtok_r(NULL, "\r\n", &save)) {
                    char *colon = strchr(line, ':');
                    if (!colon) continue;
                    *colon = 0;
                    char *val = colon + 1;
                    while (*val == ' ' || *val == '\t') val++;
                    if (eq_ci(line, "Content-Length"))
                        content_length = strtol(val, NULL, 10);
                    else if (eq_ci(line, "Transfer-Encoding") &&
                             strstr(val, "chunked"))
                        is_chunked = 1;
                    else if (eq_ci(line, "Location") && loc && loccap)
                        snprintf(loc, loccap, "%s", val);
                }
                free(copy);
                if ((status >= 300 && status < 400) || status == 204 || status == 304)
                    break; /* 不用读 body（重定向/无内容），直接关连接 */
            }
        } else {
            size_t body_have = resp.len - header_end;
            if (is_chunked) {
                if (chunked_complete(resp.buf + header_end, body_have)) break;
            } else if (content_length >= 0) {
                if (body_have >= (size_t)content_length) break;
            }
            if (body_have > HTTP_BODY_CAP + 131072) break; /* 够了，截断 */
        }
        if (time(NULL) > c.deadline) {
            snprintf(err, ecap, "请求超时 %s", u->host);
            sb_free(&resp);
            conn_done(&c);
            return -1;
        }
        set_sock_timeout(c.fd, (int)(c.deadline - time(NULL)));
        int r = conn_recv(&c, chunk, sizeof chunk);
        if (r <= 0) break; /* EOF 或出错：已收到的按 framing 处理 */
        sb_putn(&resp, chunk, (size_t)r);
        if (resp.len > HTTP_BODY_CAP + 262144) break;
    }
    int tls_e = c.tls ? br_ssl_engine_last_error(&g_sc.eng) : 0;
    conn_done(&c);
    if (!header_end || status == 0) {
        if (tls_e && tls_e != BR_ERR_OK)
            snprintf(err, ecap, "TLS 失败 %s：%s（%d）", u->host, tls_err_text(tls_e), tls_e);
        else
            snprintf(err, ecap, "响应为空 %s", u->host);
        sb_free(&resp);
        return -1;
    }
    if (out) {
        size_t body_have = resp.len - header_end;
        char *decoded = xmalloc(HTTP_BODY_CAP + 1);
        size_t dlen;
        if (is_chunked) {
            long d = chunked_decode(resp.buf + header_end, body_have,
                                    decoded, HTTP_BODY_CAP);
            dlen = d < 0 ? 0 : (size_t)d;
        } else {
            dlen = body_have > HTTP_BODY_CAP ? HTTP_BODY_CAP : body_have;
            if (content_length >= 0 && dlen > (size_t)content_length)
                dlen = (size_t)content_length;
            memcpy(decoded, resp.buf + header_end, dlen);
        }
        decoded[dlen] = 0;
        *out = decoded;
    }
    sb_free(&resp);
    return status;
}

/* 带重定向的请求（与旧版 http.Client 一致：最多 10 跳，
 * 301/302/303 的 POST 转 GET，307/308 保留方法与 body） */
static int http_request(const char *method, const char *url, const char *referer,
                        const char *ctype, const char *body, size_t bodylen,
                        char **out, char *err, size_t ecap)
{
    char cur_url[4096];
    snprintf(cur_url, sizeof cur_url, "%s", url);
    char cur_method[16];
    snprintf(cur_method, sizeof cur_method, "%s", method);
    const char *cur_body = body;
    size_t cur_bodylen = bodylen;
    const char *cur_ctype = ctype;
    for (int hop = 0; hop <= 10; hop++) {
        url_t u;
        if (parse_url(cur_url, &u, err, ecap) != 0) return -1;
        char loc[4096];
        char *resp_body = NULL;
        int status = http_once(cur_method, &u, referer, cur_ctype,
                               cur_body, cur_bodylen,
                               out ? &resp_body : NULL,
                               loc, sizeof loc, err, ecap);
        if (status < 0) { free(resp_body); return -1; }
        if (status >= 300 && status < 400 && loc[0]) {
            free(resp_body);
            if (hop == 10) {
                snprintf(err, ecap, "重定向太多（超过 10 次）");
                return -1;
            }
            char next[4096];
            resolve_location(&u, loc, next, sizeof next);
            snprintf(cur_url, sizeof cur_url, "%s", next);
            if (status == 303 || ((status == 301 || status == 302) &&
                                  !strcmp(cur_method, "POST"))) {
                snprintf(cur_method, sizeof cur_method, "GET");
                cur_body = NULL;
                cur_bodylen = 0;
                cur_ctype = NULL;
            }
            continue;
        }
        if (out) *out = resp_body;
        if (status / 100 != 2) {
            snprintf(err, ecap, "HTTP %d", status);
            if (out) { free(*out); *out = NULL; }
            return -1;
        }
        return status;
    }
    snprintf(err, ecap, "重定向太多（超过 10 次）");
    return -1;
}

static int fetch_url(const char *url, const char *referer, char **out,
                     char *err, size_t ecap)
{
    return http_request("GET", url, referer, NULL, NULL, 0, out, err, ecap) < 0
        ? -1 : 0;
}

/* fetchQuote 新浪为主、腾讯兜底（两家免 key 公开行情，哪家通走哪家） */
static int fetch_quote(const char *code, double *price, double *pct,
                       char *err, size_t ecap)
{
    char sym[80], url[256];
    symbol_of(code, sym, sizeof sym);
    char *body = NULL;
    snprintf(url, sizeof url, "https://hq.sinajs.cn/list=%s", sym);
    if (fetch_url(url, "https://finance.sina.com.cn/", &body, err, ecap) == 0) {
        if (parse_sina(body, price, pct, err, ecap) == 0) {
            free(body);
            return 0;
        }
        free(body);
        body = NULL;
        /* err 保留新浪解析错误，腾讯也失败时报它（与旧版一致） */
    }
    char saved_err[512];
    snprintf(saved_err, sizeof saved_err, "%s", err);
    char err2[512];
    snprintf(url, sizeof url, "https://qt.gtimg.cn/q=%s", sym);
    if (fetch_url(url, "https://gu.qq.com/", &body, err2, sizeof err2) != 0) {
        snprintf(err, ecap, "%s", saved_err);
        return -1;
    }
    int rc = parse_quote(body, price, pct, err, ecap);
    free(body);
    return rc;
}

/* ---------- 通知（notify.sh 优先，notify.conf 兜底） ---------- */

typedef struct { char key[128]; char val[2048]; } kv_t;
static int read_kv(const char *path, kv_t *out, int max)
{
    char *b = read_file(path, NULL);
    if (!b) return 0;
    int n = 0;
    char *save = NULL;
    for (char *line = strtok_r(b, "\n", &save); line && n < max;
         line = strtok_r(NULL, "\n", &save)) {
        char *eq = strchr(line, '=');
        if (!eq || eq == line) continue;
        *eq = 0;
        snprintf(out[n].key, sizeof out[n].key, "%s", line);
        snprintf(out[n].val, sizeof out[n].val, "%s", eq + 1);
        trim_inplace(out[n].key);
        trim_inplace(out[n].val);
        n++;
    }
    free(b);
    return n;
}
static const char *kv_get(kv_t *kv, int n, const char *key)
{
    for (int i = 0; i < n; i++)
        if (!strcmp(kv[i].key, key)) return kv[i].val;
    return "";
}

/* 跑 sh notify.sh title content，收合并输出；返回退出码，-1 启动失败 */
static int run_notify_sh(const char *cand, const char *title,
                         const char *content, char *out, size_t cap)
{
    if (cap) out[0] = 0;
#ifdef _WIN32
    /* Windows 上有 sh（Git Bash 等）才走得通，没有就报失败与旧版一致 */
    char cmdline[8192];
    /* 简单引号包裹：标题/内容里的双引号转义 */
    char t2[2048], c2[4096];
    size_t n = 0;
    for (const char *p = title; *p && n + 2 < sizeof t2; p++) {
        if (*p == '"' || *p == '\\') t2[n++] = '\\';
        t2[n++] = *p;
    }
    t2[n] = 0;
    n = 0;
    for (const char *p = content; *p && n + 2 < sizeof c2; p++) {
        if (*p == '"' || *p == '\\') c2[n++] = '\\';
        c2[n++] = *p;
    }
    c2[n] = 0;
    snprintf(cmdline, sizeof cmdline, "sh \"%s\" \"%s\" \"%s\"", cand, t2, c2);
    SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
    HANDLE rd = NULL, wr = NULL;
    if (!CreatePipe(&rd, &wr, &sa, 0)) return -1;
    SetHandleInformation(rd, HANDLE_FLAG_INHERIT, 0);
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdOutput = wr;
    si.hStdError = wr;
    si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    BOOL ok = CreateProcessA(NULL, cmdline, NULL, NULL, TRUE,
                             CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
    CloseHandle(wr);
    if (!ok) { CloseHandle(rd); return -1; }
    size_t total = 0;
    DWORD got;
    char buf[1024];
    while (ReadFile(rd, buf, sizeof buf, &got, NULL) && got > 0) {
        if (total + 1 < cap) {
            size_t take = got;
            if (total + take >= cap) take = cap - total - 1;
            memcpy(out + total, buf, take);
            total += take;
            out[total] = 0;
        }
    }
    CloseHandle(rd);
    WaitForSingleObject(pi.hProcess, 60000);
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return (int)code;
#else
    int pipefd[2];
    if (pipe(pipefd) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) { close(pipefd[0]); close(pipefd[1]); return -1; }
    if (pid == 0) {
        dup2(pipefd[1], 1);
        dup2(pipefd[1], 2);
        close(pipefd[0]);
        close(pipefd[1]);
        execlp("sh", "sh", cand, title, content, (char *)NULL);
        _exit(127);
    }
    close(pipefd[1]);
    size_t total = 0;
    char buf[1024];
    ssize_t r;
    while ((r = read(pipefd[0], buf, sizeof buf)) > 0) {
        if (total + 1 < cap) {
            size_t take = (size_t)r;
            if (total + take >= cap) take = cap - total - 1;
            memcpy(out + total, buf, take);
            total += take;
            out[total] = 0;
        }
    }
    close(pipefd[0]);
    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    if (WIFEXITED(st)) return WEXITSTATUS(st);
    return 1;
#endif
}

/* url.Values.Encode 同款：QueryEscape，空格变 + */
static void form_escape(sbuf *b, const char *s)
{
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        unsigned char c = *p;
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~')
            sb_putn(b, p, 1);
        else if (c == ' ')
            sb_puts(b, "+");
        else
            sb_printf(b, "%%%02X", c);
    }
}

/* 通知：notes 每行一条，返回条数（与旧版文案一致） */
static int notify(const char *title, const char *content,
                  char notes[][1024], int max_notes)
{
    const char *cands[3];
    cands[0] = getenv("NOTIFY_SH");
    cands[1] = "/data/ruinyan-router/web-ui/notify.sh";
    cands[2] = "/data/ruinyan-router/tools/web-ui/notify.sh";
    for (int i = 0; i < 3; i++) {
        const char *cand = cands[i];
        if (!cand || !cand[0]) continue;
        if (!file_exists(cand)) continue;
        char out[4096];
        int rc = run_notify_sh(cand, title, content, out, sizeof out);
        trim_inplace(out);
        if (rc != 0)
            snprintf(notes[0], 1024, "notify.sh 通知失败：%s", out);
        else if (!out[0])
            snprintf(notes[0], 1024, "已走提醒通道通知");
        else
            snprintf(notes[0], 1024, "%s", out);
        return 1;
    }
    static kv_t kv[64];
    int nkv = read_kv(g_notify_conf, kv, 64);
    int n = 0;
    char err[512];
    if (!strcmp(kv_get(kv, nkv, "webhook_enabled"), "1") &&
        kv_get(kv, nkv, "webhook_url")[0] && n < max_notes) {
        sbuf b = {0};
        sb_puts(&b, "{\"content\":");
        json_escape(&b, content);
        sb_puts(&b, ",\"source\":\"RuiNyanRouter\",\"title\":");
        json_escape(&b, title);
        sb_puts(&b, "}");
        if (http_request("POST", kv_get(kv, nkv, "webhook_url"), NULL,
                         "application/json", b.buf, b.len, NULL,
                         err, sizeof err) < 0)
            snprintf(notes[n++], 1024, "webhook 通知失败：%s", err);
        else
            snprintf(notes[n++], 1024, "webhook 已通知");
        sb_free(&b);
    }
    if (!strcmp(kv_get(kv, nkv, "telegram_enabled"), "1") &&
        kv_get(kv, nkv, "telegram_bot_token")[0] &&
        kv_get(kv, nkv, "telegram_chat_id")[0] && n < max_notes) {
        sbuf form = {0};
        sb_puts(&form, "chat_id=");
        form_escape(&form, kv_get(kv, nkv, "telegram_chat_id"));
        sb_puts(&form, "&text=");
        sbuf text = {0};
        sb_printf(&text, "%s\n%s", title, content);
        form_escape(&form, text.buf);
        sb_free(&text);
        char url[1024];
        snprintf(url, sizeof url, "https://api.telegram.org/bot%s/sendMessage",
                 kv_get(kv, nkv, "telegram_bot_token"));
        if (http_request("POST", url, NULL,
                         "application/x-www-form-urlencoded",
                         form.buf, form.len, NULL, err, sizeof err) < 0)
            snprintf(notes[n++], 1024, "telegram 通知失败：%s", err);
        else
            snprintf(notes[n++], 1024, "telegram 已通知");
        sb_free(&form);
    }
    if (!strcmp(kv_get(kv, nkv, "pushplus_enabled"), "1") &&
        kv_get(kv, nkv, "pushplus_token")[0] && n < max_notes) {
        sbuf b = {0};
        sb_puts(&b, "{\"content\":");
        json_escape(&b, content);
        sb_puts(&b, ",\"title\":");
        json_escape(&b, title);
        sb_puts(&b, ",\"token\":");
        json_escape(&b, kv_get(kv, nkv, "pushplus_token"));
        sb_puts(&b, "}");
        if (http_request("POST", "https://www.pushplus.plus/send", NULL,
                         "application/json", b.buf, b.len, NULL,
                         err, sizeof err) < 0)
            snprintf(notes[n++], 1024, "pushplus 通知失败：%s", err);
        else
            snprintf(notes[n++], 1024, "pushplus 已通知");
        sb_free(&b);
    }
    if (n == 0 && max_notes > 0)
        snprintf(notes[n++], 1024,
                 "通知通道没开/没配（配置页提醒通道里配），结果只记本地");
    return n;
}

/* ---------- 命令 ---------- */

static void poll(Config *c, int force)
{
    time_t now = time(NULL);
    if (!force && !trading_now(now)) {
        printf("非交易时段，跳过盯盘（--force 强制查一次）。\n");
        return;
    }
    if (!force && c->last_poll > 0 && now - c->last_poll < 50) {
        printf("距上次查价不到 1 分钟，跳过。\n");
        return;
    }
    c->last_poll = now;
    if (c->nrules == 0) {
        printf("还没登记：add --code 代码 --buy 买入价 --sell 卖出价 先加。\n");
        save_config(c);
        return;
    }
    char day[16];
    cst_parts(now, NULL, NULL, day, sizeof day);
    struct tm tmv;
#ifdef _WIN32
    localtime_s(&tmv, &now);
#else
    localtime_r(&now, &tmv);
#endif
    char hhmm[8];
    strftime(hhmm, sizeof hhmm, "%H:%M", &tmv);
    for (int i = 0; i < c->nrules; i++) {
        Rule *r = &c->rules[i];
        char name[600];
        display_name(r, name, sizeof name);
        double price, pct;
        char err[512];
        if (fetch_quote(r->code, &price, &pct, err, sizeof err) != 0) {
            printf("%s 查价失败：%s\n", name, err);
            continue;
        }
        r->last = price;
        snprintf(r->last_time, sizeof r->last_time, "%s", hhmm);
        printf("%s 现价 %.3f（%+.2f%%）买=%.3f 卖=%.3f\n",
               name, price, pct, r->buy, r->sell);
        char msg[2048];
        if (eval_rule(r, price, pct, day, msg, sizeof msg)) {
            char title[700];
            snprintf(title, sizeof title, "股票盯盘：%s", name);
            static char notes[8][1024];
            int nn = notify(title, msg, notes, 8);
            for (int k = 0; k < nn; k++) printf("  %s\n", notes[k]);
            log_result(msg);
        }
    }
    save_config(c);
}

static void status(Config *c)
{
    printf("stock-watch %s（只提醒不下单）\n", VERSION);
    printf("enabled=%s 登记=%d 交易时段=%s\n",
           c->enabled ? "true" : "false", c->nrules,
           trading_now(time(NULL)) ? "true" : "false");
    for (int i = 0; i < c->nrules; i++) {
        Rule *r = &c->rules[i];
        char name[600];
        display_name(r, name, sizeof name);
        printf("- %s 买=%.3f 卖=%.3f 接近=%.1f%% 现价=%.3f %s\n",
               name, r->buy, r->sell, r->near_pct, r->last, r->last_time);
    }
    if (c->nrules == 0) printf("还没登记。价位自己填，只存本机。\n");
}

typedef struct { char time[64]; char text[2048]; } result_line;
static int result_field_cb(jparse *j, const char *key, void *ctx)
{
    result_line *r = ctx;
    if (!strcmp(key, "time")) j_string(j, r->time, sizeof r->time);
    else if (!strcmp(key, "text")) j_string(j, r->text, sizeof r->text);
    else j_skip(j);
    return 1;
}

static void results(int n)
{
    char path[1200];
    path_join(path, sizeof path, g_dir, "results.jsonl");
    char *b = read_file(path, NULL);
    if (!b || !b[0]) {
        printf("暂无提醒记录。\n");
        free(b);
        return;
    }
    /* 切行 */
    int cap = 16, cnt = 0;
    char **lines = xmalloc((size_t)cap * sizeof(char *));
    char *p = b;
    while (*p) {
        char *e = strchr(p, '\n');
        if (e) *e = 0;
        if (p[0]) {
            if (cnt == cap) {
                cap *= 2;
                lines = xrealloc(lines, (size_t)cap * sizeof(char *));
            }
            lines[cnt++] = p;
        }
        if (!e) break;
        p = e + 1;
    }
    int start = cnt > n ? cnt - n : 0;
    for (int i = start; i < cnt; i++) {
        result_line r = {{0}, {0}};
        jparse j = {lines[i]};
        j_object(&j, result_field_cb, &r);
        printf("%s %s\n", r.time, r.text);
    }
    free(lines);
    free(b);
}

static void usage(void)
{
    printf("用法: stock-watch [-dir 配置目录] [-notify-conf notify.conf路径] <命令>\n"
           "  status                     状态与登记列表\n"
           "  enable|disable             开关盯盘（默认关，交易时段每分钟查）\n"
           "  poll [--force]             查价一次（cron tick 调，非交易时段跳过）\n"
           "  add --code 代码 [--name 名] [--buy 买入价] [--sell 卖出价] [--near 接近百分比]\n"
           "  remove --code 代码         删登记\n"
           "  results [-n 10]            最近提醒记录\n"
           "  notify-test                测通知通道\n"
           "  version\n"
           "只提醒不下单，价位只存本机 600。\n");
}

/* ---------- selftest ---------- */

static int g_asserts, g_fails;
#define CHECK(cond, ...) do { \
    g_asserts++; \
    if (!(cond)) { g_fails++; \
        printf("selftest FAIL %s:%d: ", __FILE__, __LINE__); \
        printf(__VA_ARGS__); printf("\n"); } \
} while (0)

static time_t epoch_utc(int y, int mo, int d, int h, int mi)
{
    /* days-from-civil（Howard Hinnant 算法） */
    y -= mo <= 2;
    int era = (y >= 0 ? y : y - 399) / 400;
    unsigned yoe = (unsigned)(y - era * 400);
    unsigned doy = (153u * (unsigned)(mo + (mo > 2 ? -3 : 9)) + 2) / 5 +
                   (unsigned)d - 1;
    unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    long days = (long)era * 146097 + (long)doe - 719468;
    return (time_t)days * 86400 + h * 3600 + mi * 60;
}

static const char *SELFTEST_EC_PEM =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBkzCCATmgAwIBAgIUGD78/R9tKZhTS4SUwc4UDqTVVv8wCgYIKoZIzj0EAwIw\n"
    "HzEdMBsGA1UEAwwUc3RvY2std2F0Y2gtc2VsZnRlc3QwHhcNMjYxMjMxMTYxNTEw\n"
    "WhcNMzYxMjI4MTYxNTEwWjAfMR0wGwYDVQQDDBRzdG9jay13YXRjaC1zZWxmdGVz\n"
    "dDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABCfAXiz9M6+YDm5ggAe+N0b53xRI\n"
    "kUDpQAnzzvdiXzSMWMqe3LwYPAexrJgkBbwNPrnXJaDihdsOXpco4mnUXxSjUzBR\n"
    "MB0GA1UdDgQWBBSnuXJJ9zU8igQJcyUprx7f+5xW3jAfBgNVHSMEGDAWgBSnuXJJ\n"
    "9zU8igQJcyUprx7f+5xW3jAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gA\n"
    "MEUCIQD3NHJ+B4N3/WL8tHDDBwWkR9uv1gy0OMgjy9stV4MlPwIgK32Eiu3qZhWM\n"
    "K2jWqpHWpe4biDEzaWKnR97gTxlyNWM=\n"
    "-----END CERTIFICATE-----\n";

static int selftest(void)
{
    /* symbol（旧版 TestSymbol） */
    static const struct { const char *in, *want; } sym_cases[] = {
        {"600519", "sh600519"}, {"000001", "sz000001"}, {"159915", "sz159915"},
        {"510300", "sh510300"}, {"830799", "bj830799"}, {"sh600519", "sh600519"},
        {"sh510300", "sh510300"}, {" 000001 ", "sz000001"}, {"BJ830799", "bj830799"},
    };
    for (size_t i = 0; i < sizeof sym_cases / sizeof sym_cases[0]; i++) {
        char got[80];
        symbol_of(sym_cases[i].in, got, sizeof got);
        CHECK(!strcmp(got, sym_cases[i].want), "symbol(%s)=%s want %s",
              sym_cases[i].in, got, sym_cases[i].want);
    }
    char bare[80];
    bare_code("sh510300", bare, sizeof bare);
    CHECK(!strcmp(bare, "510300"), "bare_code=%s", bare);

    /* parseQuote（旧版 TestParseQuote） */
    {
        sbuf b = {0};
        sb_puts(&b, "v_sh600519=\"1~~600519~1500.50~1490.00");
        for (int i = 5; i < 32; i++) sb_puts(&b, "~");
        sb_puts(&b, "~0.70");
        for (int i = 33; i < 40; i++) sb_puts(&b, "~");
        sb_puts(&b, "\";");
        double price, pct;
        char err[128];
        CHECK(parse_quote(b.buf, &price, &pct, err, sizeof err) == 0 &&
              price == 1500.50 && pct == 0.70,
              "parse_quote price=%f pct=%f err=%s", price, pct, err);
        sb_free(&b);
        CHECK(parse_quote("v_x=\"\";", &price, &pct, err, sizeof err) != 0,
              "parse_quote 空应失败");
    }
    /* parseSina（旧版 TestParseSina） */
    {
        double price, pct;
        char err[128];
        CHECK(parse_sina("var hq_str_sh510300=\"x,3.981,3.988,4.032,4.039\";",
                         &price, &pct, err, sizeof err) == 0 &&
              price == 4.032 && pct > 1.09 && pct < 1.11,
              "parse_sina price=%f pct=%f", price, pct);
    }
    /* evalRule 同日只提醒一次（旧版 TestEvalRuleOncePerDay） */
    {
        Rule r;
        memset(&r, 0, sizeof r);
        snprintf(r.code, sizeof r.code, "600519");
        r.buy = 1400; r.sell = 1600; r.near_pct = 2;
        char msg[2048];
        CHECK(eval_rule(&r, 1399, -1, "2026-12-31", msg, sizeof msg),
              "到买入价应提醒");
        CHECK(strstr(msg, "到买入价 1400.000") != NULL, "文案: %s", msg);
        CHECK(!eval_rule(&r, 1398, -1, "2026-12-31", msg, sizeof msg),
              "同日同方向不重复");
        CHECK(eval_rule(&r, 1398, -1, "2027-01-01", msg, sizeof msg),
              "次日应再提醒");
        Rule r2;
        memset(&r2, 0, sizeof r2);
        snprintf(r2.code, sizeof r2.code, "000001");
        r2.buy = 10; r2.near_pct = 2;
        CHECK(eval_rule(&r2, 10.15, 0, "2026-12-31", msg, sizeof msg),
              "接近买入价应提醒");
        Rule r3;
        memset(&r3, 0, sizeof r3);
        snprintf(r3.code, sizeof r3.code, "000001");
        r3.sell = 10; r3.near_pct = 2;
        CHECK(eval_rule(&r3, 10.5, 0, "2026-12-31", msg, sizeof msg) &&
              strstr(msg, "到卖出价") != NULL, "到卖出价应提醒: %s", msg);
        CHECK(!eval_rule(&r3, 10.6, 0, "2026-12-31", msg, sizeof msg),
              "卖出同日不重复");
    }
    /* tradingNow（旧版 TestTradingNow） */
    CHECK(trading_now(epoch_utc(2026, 12, 31, 2, 0)), "周四上午应交易");
    CHECK(!trading_now(epoch_utc(2026, 12, 31, 4, 0)), "午休不交易");
    CHECK(!trading_now(epoch_utc(2027, 1, 2, 2, 0)), "周六不交易");
    CHECK(trading_now(epoch_utc(2026, 12, 31, 5, 0)), "周四下午应交易");
    CHECK(!trading_now(epoch_utc(2026, 12, 31, 7, 1)), "收盘后不交易");
    {
        char day[16];
        cst_parts(epoch_utc(2026, 12, 31, 16, 30), NULL, NULL, day, sizeof day);
        CHECK(!strcmp(day, "2027-01-01"), "cst_day=%s", day);
    }
    /* 数字格式与 Go json 一致 */
    {
        char num[64];
        fmt_num(num, sizeof num, 1400);
        CHECK(!strcmp(num, "1400"), "fmt_num 1400=%s", num);
        fmt_num(num, sizeof num, 3.8);
        CHECK(!strcmp(num, "3.8"), "fmt_num 3.8=%s", num);
        fmt_num(num, sizeof num, 1500.5);
        CHECK(!strcmp(num, "1500.5"), "fmt_num 1500.5=%s", num);
    }
    /* JSON 转义（Go HTML 转义） */
    {
        sbuf b = {0};
        json_escape(&b, "a<b>&\"c\"\n");
        CHECK(!strcmp(b.buf, "\"a\\u003cb\\u003e\\u0026\\\"c\\\"\\n\""),
              "json_escape=%s", b.buf);
        sb_free(&b);
    }
    /* config 往返 + 旧版格式兼容（临时目录，不碰真实配置） */
    {
        char saved_dir[1024];
        snprintf(saved_dir, sizeof saved_dir, "%s", g_dir);
        const char *tmpbase = getenv("TMPDIR");
#ifdef _WIN32
        if (!tmpbase) tmpbase = getenv("TEMP");
        if (!tmpbase) tmpbase = ".";
#else
        if (!tmpbase) tmpbase = "/tmp";
#endif
        snprintf(g_dir, sizeof g_dir, "%s/stock-watch-selftest-%ld",
                 tmpbase, (long)
#ifdef _WIN32
                 GetCurrentProcessId()
#else
                 getpid()
#endif
        );
        mkdir_p(g_dir);
        /* 写一份旧 Go 版格式 config 再读 */
        char path[1200];
        cfg_path(path, sizeof path);
        FILE *f = fopen(path, "wb");
        fputs("{\n \"enabled\": true,\n \"last_poll\": 1767225600,\n \"rules\": [\n"
              "  {\n   \"code\": \"510300\",\n   \"name\": \"沪深300ETF\",\n"
              "   \"buy\": 3.8,\n   \"sell\": 4.2,\n   \"near_pct\": 1,\n"
              "   \"last\": 4.032,\n   \"last_time\": \"10:30\",\n"
              "   \"buy_day\": \"2026-12-31\"\n  }\n ]\n}", f);
        fclose(f);
        Config *c = load_config();
        CHECK(c->enabled == 1 && c->last_poll == 1767225600 && c->nrules == 1,
              "load 旧格式 enabled=%d rules=%d", c->enabled, c->nrules);
        CHECK(c->nrules == 1 && !strcmp(c->rules[0].code, "510300") &&
              !strcmp(c->rules[0].name, "沪深300ETF") &&
              c->rules[0].buy == 3.8 && c->rules[0].sell == 4.2 &&
              c->rules[0].near_pct == 1 && c->rules[0].last == 4.032 &&
              !strcmp(c->rules[0].buy_day, "2026-12-31"),
              "load 字段对齐");
        CHECK(save_config(c) == 0, "save 应成功");
        char *saved = read_file(path, NULL);
        CHECK(saved && strstr(saved, "\"buy\": 3.8") &&
              strstr(saved, "\"sell\": 4.2") &&
              strstr(saved, "\"enabled\": true"),
              "save 格式: %s", saved ? saved : "(null)");
        free(saved);
        /* rules null 沿用 */
        remove(path);
        Config *c2 = load_config();
        CHECK(c2->nrules == 0 && c2->rules_null, "空配置 rules_null");
        c2->enabled = 1;
        save_config(c2);
        saved = read_file(path, NULL);
        CHECK(saved && strstr(saved, "\"rules\": null"),
              "空登记落盘 null: %s", saved ? saved : "(null)");
        free(saved);
        /* results.jsonl 往返 */
        log_result("测试提醒 <b>");
        char rpath[1200];
        path_join(rpath, sizeof rpath, g_dir, "results.jsonl");
        char *rb = read_file(rpath, NULL);
        CHECK(rb && strstr(rb, "{\"text\":\"测试提醒 \\u003cb\\u003e\""),
              "results 落盘: %s", rb ? rb : "(null)");
        free(rb);
        remove(path);
        remove(rpath);
        char lpath[1200];
        path_join(lpath, sizeof lpath, g_dir, ".lock");
        remove(lpath);
#ifdef _WIN32
        _rmdir(g_dir);
#else
        rmdir(g_dir);
#endif
        snprintf(g_dir, sizeof g_dir, "%s", saved_dir);
    }
    /* URL 解析与重定向 */
    {
        url_t u;
        char err[256];
        CHECK(parse_url("https://hq.sinajs.cn/list=sh510300", &u, err, sizeof err) == 0 &&
              u.https && u.port == 443 && !strcmp(u.host, "hq.sinajs.cn") &&
              !strcmp(u.path, "/list=sh510300") &&
              !strcmp(u.host_header, "hq.sinajs.cn"), "parse_url sina");
        CHECK(parse_url("http://127.0.0.1:8080/hook?x=1", &u, err, sizeof err) == 0 &&
              !u.https && u.port == 8080 &&
              !strcmp(u.host_header, "127.0.0.1:8080"), "parse_url port");
        CHECK(parse_url("https://user:pass@example.com/", &u, err, sizeof err) == 0 &&
              !strcmp(u.auth, "dXNlcjpwYXNz"), "parse_url auth=%s", u.auth);
        CHECK(parse_url("ftp://example.com/", &u, err, sizeof err) != 0,
              "parse_url ftp 应拒绝");
        char next[4096];
        parse_url("https://example.com/a/b?x=1", &u, err, sizeof err);
        resolve_location(&u, "/c", next, sizeof next);
        CHECK(!strcmp(next, "https://example.com/c"), "resolve /c: %s", next);
        resolve_location(&u, "d", next, sizeof next);
        CHECK(!strcmp(next, "https://example.com/a/d"), "resolve d: %s", next);
        resolve_location(&u, "//other.com/e", next, sizeof next);
        CHECK(!strcmp(next, "https://other.com/e"), "resolve //: %s", next);
    }
    /* chunked 解码 */
    {
        char out[256];
        const char *wire = "4\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n";
        long d = chunked_decode(wire, strlen(wire), out, sizeof out - 1);
        out[d < 0 ? 0 : d] = 0;
        CHECK(d == 9 && !strcmp(out, "Wikipedia"), "chunked=%s", out);
        CHECK(chunked_complete(wire, strlen(wire)), "chunked_complete 完整");
        CHECK(!chunked_complete(wire, strlen(wire) - 3), "chunked_complete 截断");
    }
    /* form 编码 */
    {
        sbuf b = {0};
        form_escape(&b, "a b+c~d");
        CHECK(!strcmp(b.buf, "a+b%2Bc~d"), "form_escape=%s", b.buf);
        sb_free(&b);
    }
    /* no_proxy 匹配 */
    {
        setenv("no_proxy", "example.com,.internal.cn", 1);
        CHECK(no_proxy_match("example.com"), "no_proxy 精确");
        CHECK(no_proxy_match("a.example.com"), "no_proxy 子域");
        CHECK(no_proxy_match("x.internal.cn"), "no_proxy 点前缀");
        CHECK(!no_proxy_match("hq.sinajs.cn"), "no_proxy 不误伤");
        CHECK(no_proxy_match("127.0.0.1"), "no_proxy 回环");
        unsetenv("no_proxy");
    }
    /* 内置 anchors 与额外 CA 解析 */
    CHECK(TAs_NUM >= 50, "内置 anchors=%d", TAs_NUM);
    {
        extra_ca ca = {0};
        int added = anchors_from_pem(&ca, SELFTEST_EC_PEM);
        CHECK(added == 1 && ca.n == 1, "extra CA 解析 added=%d", added);
        if (ca.n == 1) {
            CHECK(ca.anchors[0].pkey.key_type == BR_KEYTYPE_EC &&
                  ca.anchors[0].pkey.key.ec.curve == BR_EC_secp256r1 &&
                  ca.anchors[0].pkey.key.ec.qlen == 65,
                  "extra CA EC 字段");
            int dn_has = 0;
            for (size_t k = 0; k + 20 <= ca.anchors[0].dn.len; k++)
                if (!memcmp(ca.anchors[0].dn.data + k,
                            "stock-watch-selftest", 20)) dn_has = 1;
            CHECK(dn_has, "extra CA DN");
        }
    }
    if (g_fails == 0)
        printf("selftest ok（%d 条断言，内置 anchors %d 个）\n", g_asserts, TAs_NUM);
    else
        printf("selftest 失败 %d/%d 条\n", g_fails, g_asserts);
    return g_fails ? 1 : 0;
}

/* ---------- main ---------- */

typedef struct { char key[64]; char val[1024]; } opt_t;
static const char *opt_get(opt_t *opts, int nopts, const char *key)
{
    for (int i = 0; i < nopts; i++)
        if (!strcmp(opts[i].key, key)) return opts[i].val;
    return "";
}

int main(int argc, char **argv)
{
#ifdef _WIN32
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);
    SetConsoleOutputCP(65001);
#else
    signal(SIGPIPE, SIG_IGN);
#endif
    const char *env_dir = getenv("STOCK_WATCH_DIR");
    snprintf(g_dir, sizeof g_dir, "%s",
             env_dir && env_dir[0] ? env_dir
             : "/data/ruinyan-router/config/extras/stock-watch");
    const char *env_nc = getenv("NOTIFY_CONF");
    snprintf(g_notify_conf, sizeof g_notify_conf, "%s",
             env_nc && env_nc[0] ? env_nc
             : "/data/ruinyan-router/config/notify.conf");
    int argi = 1;
    while (argc - argi >= 2 &&
           (!strcmp(argv[argi], "-dir") || !strcmp(argv[argi], "-notify-conf"))) {
        if (!strcmp(argv[argi], "-dir"))
            snprintf(g_dir, sizeof g_dir, "%s", argv[argi + 1]);
        else
            snprintf(g_notify_conf, sizeof g_notify_conf, "%s", argv[argi + 1]);
        argi += 2;
    }
    if (argi >= argc) {
        usage();
        return 2;
    }
    const char *cmd = argv[argi++];
    /* 选项解析与旧版一致：--key value / --key（=1）；另认 -n（usage 写了） */
    static opt_t opts[32];
    int nopts = 0;
    for (int i = argi; i < argc && nopts < 32; i++) {
        if (starts_with(argv[i], "--")) {
            snprintf(opts[nopts].key, sizeof opts[0].key, "%s", argv[i] + 2);
            if (i + 1 < argc && !starts_with(argv[i + 1], "--"))
                snprintf(opts[nopts].val, sizeof opts[0].val, "%s", argv[++i]);
            else
                snprintf(opts[nopts].val, sizeof opts[0].val, "1");
            nopts++;
        } else if (!strcmp(argv[i], "-n") && i + 1 < argc) {
            snprintf(opts[nopts].key, sizeof opts[0].key, "n");
            snprintf(opts[nopts].val, sizeof opts[0].val, "%s", argv[++i]);
            nopts++;
        }
    }
    /* opt_get 闭包替代：线性查 */
#define OPT(k) opt_get(opts, nopts, k)
    if (!strcmp(cmd, "version")) {
        printf("stock-watch %s\n", VERSION);
        return 0;
    }
    if (!strcmp(cmd, "help") || !strcmp(cmd, "-h") || !strcmp(cmd, "--help")) {
        usage();
        return 0;
    }
    if (!strcmp(cmd, "selftest")) return selftest();

    acquire_lock();
    Config *c = load_config();
    if (!strcmp(cmd, "status") || !strcmp(cmd, "list")) {
        status(c);
    } else if (!strcmp(cmd, "enable")) {
        c->enabled = 1;
        save_config(c);
        printf("股票盯盘已启用（交易时段每分钟查，只提醒不下单）。\n");
    } else if (!strcmp(cmd, "disable")) {
        c->enabled = 0;
        save_config(c);
        printf("股票盯盘已关闭。\n");
    } else if (!strcmp(cmd, "poll") || !strcmp(cmd, "tick")) {
        if (!strcmp(cmd, "tick") && !c->enabled) {
            printf("stock-watch 默认关/未启用，跳过 tick。\n");
            return 0;
        }
        poll(c, !strcmp(OPT("force"), "1"));
    } else if (!strcmp(cmd, "add")) {
        char code[80];
        bare_code(OPT("code"), code, sizeof code);
        if (strlen(code) != 6) {
            fprintf(stderr, "要 --code 6位股票/ETF代码\n");
            return 2;
        }
        Rule nr;
        memset(&nr, 0, sizeof nr);
        snprintf(nr.code, sizeof nr.code, "%s", code);
        snprintf(nr.name, sizeof nr.name, "%s", OPT("name"));
        nr.buy = strtod(OPT("buy"), NULL);
        nr.sell = strtod(OPT("sell"), NULL);
        nr.near_pct = strtod(OPT("near"), NULL);
        if (nr.buy <= 0 && nr.sell <= 0) {
            fprintf(stderr, "买入价/卖出价至少填一个\n");
            return 2;
        }
        double price, pct;
        char err[512];
        if (fetch_quote(code, &price, &pct, err, sizeof err) != 0) {
            fprintf(stderr, "试查价失败没加上：%s\n", err);
            return 1;
        }
        nr.last = price;
        time_t now = time(NULL);
        struct tm tmv;
#ifdef _WIN32
        localtime_s(&tmv, &now);
#else
        localtime_r(&now, &tmv);
#endif
        strftime(nr.last_time, sizeof nr.last_time, "%H:%M", &tmv);
        int replaced = 0;
        for (int i = 0; i < c->nrules; i++) {
            if (!strcmp(c->rules[i].code, code)) {
                /* 同代码更新价位，保留当天已提醒标记防重复刷 */
                snprintf(nr.buy_day, sizeof nr.buy_day, "%s", c->rules[i].buy_day);
                snprintf(nr.sell_day, sizeof nr.sell_day, "%s", c->rules[i].sell_day);
                snprintf(nr.near_day, sizeof nr.near_day, "%s", c->rules[i].near_day);
                c->rules[i] = nr;
                replaced = 1;
            }
        }
        if (!replaced) *cfg_add_rule(c) = nr;
        save_config(c);
        char name[600];
        display_name(&nr, name, sizeof name);
        printf("已登记 %s 现价 %.3f（%+.2f%%）买=%.3f 卖=%.3f（只提醒不下单）\n",
               name, price, pct, nr.buy, nr.sell);
    } else if (!strcmp(cmd, "remove")) {
        char code[80];
        bare_code(OPT("code"), code, sizeof code);
        int found = 0, w = 0;
        for (int i = 0; i < c->nrules; i++) {
            if (!strcmp(c->rules[i].code, code)) { found = 1; continue; }
            c->rules[w++] = c->rules[i];
        }
        c->nrules = w;
        save_config(c);
        if (found) printf("已删登记 %s\n", code);
        else printf("没这个登记： %s\n", code);
    } else if (!strcmp(cmd, "results")) {
        int n = 10;
        const char *nv = OPT("n");
        if (nv[0]) n = atoi(nv);
        if (n < 0) n = 10;
        results(n);
    } else if (!strcmp(cmd, "notify-test")) {
        static char notes[8][1024];
        int nn = notify("股票盯盘通知测试", "stock-watch 通知通道测试。", notes, 8);
        for (int i = 0; i < nn; i++) printf("%s\n", notes[i]);
    } else {
        fprintf(stderr, "未知命令： %s\n", cmd);
        usage();
        return 2;
    }
    return 0;
#undef OPT
}
