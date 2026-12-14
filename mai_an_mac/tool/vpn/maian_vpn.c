// One process owns one transfer's bound sockets. The Companion can revoke DNS,
// a pending connect or a pooled TLS connection by killing that process.
#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <net/if.h>
#include <poll.h>
#include <resolv.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#ifdef __APPLE__
#include <net/route.h>
#include <notify.h>
#else
#include <linux/rtnetlink.h>
#include <sys/inotify.h>
#endif

static _Noreturn void fail(const char *message) {
    fprintf(stderr, "%s\n", message);
    exit(1);
}

static _Noreturn void sysfail(const char *action) {
    perror(action);
    exit(1);
}

static _Noreturn void bind_error(const char *why) {
    fprintf(stderr, "VPN socket binding failed: %s\n", why);
    exit(2);
}

static unsigned number(const char *s, unsigned max) {
    char *end;
    errno = 0;
    unsigned long value = strtoul(s, &end, 10);
    if (errno || !*s || *end || !value || value > max) fail("Invalid numeric argument");
    return (unsigned)value;
}

typedef struct {
    const char *name;
    unsigned index;
    struct in_addr local;
} Link;

static int bound_socket(Link link) {
    if (!link.index || if_nametoindex(link.name) != link.index)
        bind_error("network interface changed");
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) bind_error(strerror(errno));
#ifdef __APPLE__
    unsigned value = 0;
    socklen_t len = sizeof(value);
    if (setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &link.index, sizeof(link.index)) ||
        getsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &value, &len) ||
        len != sizeof(value) || value != link.index)
        bind_error("IP_BOUND_IF verification failed");
#else
    char value[IF_NAMESIZE] = {0};
    socklen_t len = sizeof(value);
    if (setsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, link.name, strlen(link.name) + 1) ||
        getsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, value, &len) ||
        len != strlen(link.name) + 1 || memcmp(value, link.name, len))
        bind_error("SO_BINDTODEVICE verification failed");
#endif
    struct sockaddr_in local = {.sin_family = AF_INET, .sin_addr = link.local};
    if (bind(fd, (struct sockaddr *)&local, sizeof(local))) bind_error(strerror(errno));
    return fd;
}

static int dial(Link link, struct in_addr ip, unsigned port) {
    int fd = bound_socket(link);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr = ip};
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr))) sysfail("VPN TCP connect");
    return fd;
}

static void exact(int fd, void *data, size_t len, int writing) {
    unsigned char *p = data;
    while (len) {
        ssize_t n = writing ? write(fd, p, len) : read(fd, p, len);
        if (n == 0) fail("Incomplete VPN DNS message");
        if (n < 0) sysfail("VPN DNS socket");
        p += n;
        len -= (size_t)n;
    }
}

// Use libresolv only for wire encoding/decoding. The only DNS transport is
// our explicitly bound TCP socket to the already verified numeric resolver.
static struct in_addr resolve(Link link, const char *dns, unsigned port, const char *host) {
    struct in_addr ip, server;
    if (inet_pton(AF_INET, host, &ip) == 1) return ip;
    if (strchr(host, ':') || inet_pton(AF_INET, dns, &server) != 1)
        fail("VPN DNS requires IPv4");
    unsigned char query[NS_PACKETSZ], answer[UINT16_MAX];
    int n = res_mkquery(ns_o_query, host, ns_c_in, ns_t_a, NULL, 0, NULL, query, sizeof(query));
    if (n < NS_HFIXEDSZ) fail("Invalid DNS name");
    int fd = dial(link, server, port);
    uint16_t size = htons((uint16_t)n);
    exact(fd, &size, sizeof(size), 1);
    exact(fd, query, n, 1);
    exact(fd, &size, sizeof(size), 0);
    size = ntohs(size);
    exact(fd, answer, size, 0);
    close(fd);

    ns_msg msg, original;
    ns_rr question, asked;
    if (ns_initparse(query, n, &original) || ns_parserr(&original, ns_s_qd, 0, &asked) ||
        ns_initparse(answer, size, &msg) || ns_msg_id(msg) != ns_msg_id(original) ||
        !ns_msg_getflag(msg, ns_f_qr) || ns_msg_getflag(msg, ns_f_tc) ||
        ns_msg_getflag(msg, ns_f_opcode) != ns_o_query || ns_msg_getflag(msg, ns_f_rcode) ||
        ns_msg_count(msg, ns_s_qd) != 1 || ns_parserr(&msg, ns_s_qd, 0, &question) ||
        ns_rr_type(question) != ns_t_a || ns_rr_class(question) != ns_c_in ||
        strcasecmp(ns_rr_name(question), ns_rr_name(asked)))
        fail("Invalid or unsuccessful VPN DNS answer");
    char owner[NS_MAXDNAME];
    snprintf(owner, sizeof(owner), "%s", ns_rr_name(question));
    for (int depth = 0; depth <= 16; ++depth) {
        char alias[NS_MAXDNAME] = "";
        for (int i = 0; i < ns_msg_count(msg, ns_s_an); ++i) {
            ns_rr rr;
            if (ns_parserr(&msg, ns_s_an, i, &rr)) fail("Invalid VPN DNS record");
            if (ns_rr_class(rr) != ns_c_in || strcasecmp(ns_rr_name(rr), owner)) continue;
            if (ns_rr_type(rr) == ns_t_a && ns_rr_rdlen(rr) == sizeof(ip)) {
                memcpy(&ip, ns_rr_rdata(rr), sizeof(ip));
                return ip;
            }
            if (ns_rr_type(rr) == ns_t_cname &&
                ns_name_uncompress(answer, answer + size, ns_rr_rdata(rr),
                                   alias, sizeof(alias)) != ns_rr_rdlen(rr))
                fail("Invalid VPN DNS alias");
        }
        if (!*alias) break;
        snprintf(owner, sizeof(owner), "%s", alias);
    }
    fail("No IPv4 address in the VPN DNS answer");
    return ip;
}

static void nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK)) sysfail("VPN socket flags");
}

typedef struct {
    unsigned char data[32768];
    size_t start, end;
    int eof;
} Buffer;

static void pump(int client, int remote) {
    struct pollfd fds[3] = {{.fd = client}, {.fd = remote}, {.fd = STDIN_FILENO, .events = POLLIN}};
    Buffer buf[2] = {0};
    nonblock(client);
    nonblock(remote);
    while (!buf[0].eof || !buf[1].eof) {
        for (int i = 0; i < 2; ++i) {
            Buffer *in = &buf[i], *out = &buf[1-i];
            fds[i].events = (!in->eof && !in->end ? POLLIN : 0) |
                            (out->end ? POLLOUT : 0);
            // poll reports HUP even with zero requested events.
            fds[i].fd = fds[i].events ? (i == 0 ? client : remote) : -1;
        }
        if (poll(fds, 3, -1) < 0) sysfail("VPN relay");
        if (fds[2].revents) return; // Parent closed its pipe.
        for (int i = 0; i < 2; ++i) {
            Buffer *in = &buf[i], *out = &buf[1-i];
            short events = fds[i].revents;
            if (events & (POLLERR | POLLNVAL)) fail("VPN connection interrupted");
            if ((events & (POLLIN | POLLHUP)) && (fds[i].events & POLLIN)) {
                ssize_t n = read(fds[i].fd, in->data, sizeof(in->data));
                if (n == 0) {
                    in->eof = 1;
                    shutdown(i == 0 ? remote : client, SHUT_WR);
                } else if (n > 0) in->end = (size_t)n;
                else if (errno != EAGAIN && errno != EWOULDBLOCK) sysfail("VPN relay read");
            }
            if (events & POLLOUT) {
                ssize_t n = write(fds[i].fd, out->data + out->start, out->end - out->start);
                if (n > 0) {
                    out->start += (size_t)n;
                    if (out->start == out->end) out->start = out->end = 0;
                } else if (n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) sysfail("VPN relay write");
            } else if ((events & POLLHUP) && out->end) return;
        }
    }
}

static void relay(int remote, const char *path) {
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    if (strlen(path) >= sizeof(address.sun_path)) fail("VPN relay path too long");
    strcpy(address.sun_path, path);
    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (listener < 0 || bind(listener, (struct sockaddr *)&address, sizeof(address)) ||
        listen(listener, 1)) sysfail("Private VPN relay");
    puts("READY");
    int client = accept(listener, NULL, NULL);
    if (client < 0) sysfail("Private VPN relay accept");
    close(listener);
    alarm(0);
    pump(client, remote);
}

#include "monitor.h"

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGPIPE, SIG_IGN);
    if (argc == 2 && !strcmp(argv[1], "monitor")) return monitor();
    if (argc < 5) fail("Expected monitor, probe, resolve or relay");
    Link link = {.name = argv[2], .index = number(argv[3], UINT_MAX)};
    if (inet_pton(AF_INET, argv[4], &link.local) != 1) bind_error("invalid local IPv4");
    if (argc == 5 && !strcmp(argv[1], "probe")) {
        close(bound_socket(link));
        return 0;
    }
    alarm(25);
    if (argc == 8 && !strcmp(argv[1], "resolve")) {
        struct in_addr ip = resolve(link, argv[5], number(argv[6], UINT16_MAX), argv[7]);
        char result[INET_ADDRSTRLEN];
        if (!inet_ntop(AF_INET, &ip, result, sizeof(result))) sysfail("VPN DNS result");
        puts(result);
        return 0;
    }
    if (argc == 10 && !strcmp(argv[1], "relay")) {
        struct in_addr ip = resolve(link, argv[6], number(argv[7], UINT16_MAX), argv[8]);
        relay(dial(link, ip, number(argv[9], UINT16_MAX)), argv[5]);
        return 0;
    }
    fail("Invalid VPN helper arguments");
    return 1;
}
