// One process owns one transfer's bound sockets. The Companion can revoke DNS,
// a pending connect or a pooled TLS connection by killing that process.
#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <ctype.h>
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
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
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

static void check_link(Link link) {
    if (!link.index || if_nametoindex(link.name) != link.index)
        bind_error("network interface changed");
}

static int bound_socket(Link link, int type) {
    check_link(link);
    int fd = socket(AF_INET, type, 0);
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
    int fd = bound_socket(link, SOCK_STREAM);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr = ip};
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr))) sysfail("VPN TCP connect");
    return fd;
}

static void nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK)) sysfail("VPN socket flags");
}

// DNS. Every socket is bound to the VPN interface and goes to one of the
// resolvers the Companion verified. libresolv only encodes and decodes.
enum {
    MAX_RESOLVERS = 4,
    DNS_MS = 12000, // For the whole lookup. Leaves the alarm time to connect.
    UDP_ROUNDS = 2, // Then one over TCP, for a resolver without UDP.
};

typedef struct {
    unsigned char data[NS_PACKETSZ];
    int size;
} Query;

static int64_t now_ms(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) sysfail("VPN DNS clock");
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

// False once the time is up. Socket errors show in the call that follows.
static int ready(int fd, short events, int64_t until) {
    struct pollfd p = {.fd = fd, .events = events};
    int64_t left = until - now_ms();
    return left > 0 && poll(&p, 1, (int)left) == 1;
}

// 1 when done, 0 when the time is up, -1 when the connection failed.
static int exact(int fd, void *data, size_t len, int writing, int64_t until) {
    unsigned char *p = data;
    while (len) {
        if (!ready(fd, writing ? POLLOUT : POLLIN, until)) return 0;
        ssize_t n = writing ? write(fd, p, len) : read(fd, p, len);
        if (n < 0 && errno == EAGAIN) continue;
        if (n <= 0) return -1;
        p += n;
        len -= (size_t)n;
    }
    return 1;
}

static void new_id(Query *q) {
    if (getentropy(q->data, 2)) sysfail("VPN DNS transaction");
}

// Same transaction and question, one question, and a reply to a query.
static int matches(const Query *q, const unsigned char *a, size_t size) {
    if (size < (size_t)q->size || memcmp(a, q->data, 2) ||
        (a[2] & 0xf8) != 0x80 || a[4] || a[5] != 1) return 0;
    for (int i = NS_HFIXEDSZ; i < q->size; ++i)
        if (tolower(a[i]) != tolower(q->data[i])) return 0;
    return 1;
}

// Both return the size of a matching reply, 0 for none in time, -1 if the
// resolver could not be asked. A stray datagram never ends the wait.
static int ask_udp(Link link, const struct sockaddr_in *server, Query *q,
                   unsigned char *answer, int64_t until) {
    int fd = bound_socket(link, SOCK_DGRAM), on = 1, result = 0;
    if (setsockopt(fd, IPPROTO_IP, IP_PKTINFO, &on, sizeof(on))) bind_error(strerror(errno));
    nonblock(fd);
    new_id(q);
    if (connect(fd, (const struct sockaddr *)server, sizeof(*server)) ||
        send(fd, q->data, (size_t)q->size, 0) != q->size) result = -1;
    while (!result && ready(fd, POLLIN, until)) {
        struct sockaddr_in from = {0};
        union { char data[CMSG_SPACE(sizeof(struct in_pktinfo))]; struct cmsghdr align; } control;
        struct iovec data = {.iov_base = answer, .iov_len = UINT16_MAX};
        struct msghdr msg = {.msg_name = &from, .msg_namelen = sizeof(from),
            .msg_iov = &data, .msg_iovlen = 1,
            .msg_control = &control, .msg_controllen = sizeof(control)};
        ssize_t n = recvmsg(fd, &msg, 0);
        if (n < 0 && errno == EAGAIN) continue;
        if (n < 0) { result = -1; break; }
        unsigned arrived = 0;
        for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
            if (c->cmsg_level != IPPROTO_IP || c->cmsg_type != IP_PKTINFO) continue;
            struct in_pktinfo info;
            memcpy(&info, CMSG_DATA(c), sizeof(info));
            arrived = (unsigned)info.ipi_ifindex;
        }
        if (arrived == link.index && from.sin_addr.s_addr == server->sin_addr.s_addr &&
            from.sin_port == server->sin_port && matches(q, answer, (size_t)n))
            result = (int)n;
    }
    close(fd);
    return result;
}

static int ask_tcp(Link link, const struct sockaddr_in *server, Query *q,
                   unsigned char *answer, int64_t until) {
    int fd = bound_socket(link, SOCK_STREAM), result = -1;
    unsigned char frame[2 + NS_PACKETSZ];
    uint16_t size = htons((uint16_t)q->size);
    nonblock(fd);
    new_id(q);
    memcpy(frame, &size, 2);
    memcpy(frame + 2, q->data, (size_t)q->size);
    if (!connect(fd, (const struct sockaddr *)server, sizeof(*server)) || errno == EINPROGRESS)
        result = exact(fd, frame, 2 + (size_t)q->size, 1, until);
    if (result > 0) result = exact(fd, &size, sizeof(size), 0, until);
    if (result > 0) result = exact(fd, answer, ntohs(size), 0, until);
    close(fd);
    if (result <= 0) return result;
    return matches(q, answer, ntohs(size)) ? ntohs(size) : -1;
}

// 1 with the address, 0 without one, -1 for a malformed answer.
static int address_in(const unsigned char *answer, int size, struct in_addr *ip) {
    ns_msg msg;
    ns_rr rr;
    if (ns_initparse(answer, size, &msg) || ns_parserr(&msg, ns_s_qd, 0, &rr)) return -1;
    char owner[NS_MAXDNAME];
    snprintf(owner, sizeof(owner), "%s", ns_rr_name(rr));
    for (int depth = 0; depth <= 16; ++depth) {
        char alias[NS_MAXDNAME] = "";
        for (int i = 0; i < ns_msg_count(msg, ns_s_an); ++i) {
            if (ns_parserr(&msg, ns_s_an, i, &rr)) return -1;
            if (ns_rr_class(rr) != ns_c_in || strcasecmp(ns_rr_name(rr), owner)) continue;
            if (ns_rr_type(rr) == ns_t_a && ns_rr_rdlen(rr) == sizeof(*ip)) {
                memcpy(ip, ns_rr_rdata(rr), sizeof(*ip));
                return 1;
            }
            if (ns_rr_type(rr) == ns_t_cname &&
                ns_name_uncompress(answer, answer + size, ns_rr_rdata(rr),
                                   alias, sizeof(alias)) != ns_rr_rdlen(rr))
                return -1;
        }
        if (!*alias) break;
        snprintf(owner, sizeof(owner), "%s", alias);
    }
    return 0;
}

// An even share of the time that is left, for this try and those after it.
static int64_t share(int64_t end, int tries) {
    int64_t now = now_ms();
    return now + (end - now) / tries;
}

// Messages carry no address or name: the Companion shows them.
static struct in_addr resolve(Link link, const char *dns, unsigned port, const char *host) {
    struct in_addr ip;
    if (inet_pton(AF_INET, host, &ip) == 1) return ip;
    if (strchr(host, ':')) fail("VPN DNS requires IPv4");
    struct sockaddr_in servers[MAX_RESOLVERS];
    int count = 0;
    for (const char *next = dns; next && count < MAX_RESOLVERS; ++count) {
        char one[INET_ADDRSTRLEN];
        size_t len = strcspn(next, ",");
        if (len >= sizeof(one)) fail("VPN DNS requires IPv4");
        memcpy(one, next, len);
        one[len] = 0;
        servers[count] = (struct sockaddr_in){.sin_family = AF_INET, .sin_port = htons(port)};
        if (inet_pton(AF_INET, one, &servers[count].sin_addr) != 1) fail("VPN DNS requires IPv4");
        next = next[len] ? next + len + 1 : NULL;
    }
    Query query;
    query.size = res_mkquery(ns_o_query, host, ns_c_in, ns_t_a, NULL, 0, NULL,
                             query.data, sizeof(query.data));
    if (query.size < NS_HFIXEDSZ) fail("Invalid DNS name");

    static unsigned char answer[UINT16_MAX];
    const char *problem = "The VPN's DNS didn't answer in time.";
    int64_t end = now_ms() + DNS_MS;
    int tries = count * (UDP_ROUNDS + 1);
    for (int i = 0; i < tries; ++i) {
        const struct sockaddr_in *server = &servers[i % count];
        int udp = i / count < UDP_ROUNDS;
        int size = (udp ? ask_udp : ask_tcp)(link, server, &query, answer, share(end, tries - i));
        if (udp && size > 0 && answer[2] & 2) // Truncated
            size = ask_tcp(link, server, &query, answer, share(end, tries - i));
        if (!size) continue;
        int code = size > 0 ? answer[3] & 15 : 0;
        if (size < 0) {
            problem = "The VPN's DNS couldn't be reached or gave an unusable answer.";
        } else if (answer[2] & 2) {
            problem = "The VPN's DNS gave an incomplete answer.";
        } else if (code == ns_r_nxdomain) {
            fail("The VPN's DNS doesn't know that server.");
        } else if (code) {
            problem = "The VPN's DNS refused or failed the lookup.";
        } else {
            int found = address_in(answer, size, &ip);
            if (!found) fail("No IPv4 address in the VPN DNS answer");
            if (found > 0) {
                check_link(link);
                return ip;
            }
            problem = "The VPN's DNS gave a malformed answer.";
        }
    }
    fail(problem);
    return ip;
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

// A backstop for the connection and the relay. A lookup has its own deadline.
static void timed_out(int signal) {
    static const char message[] = "The VPN helper took too long.\n";
    (void)signal;
    if (write(STDERR_FILENO, message, sizeof(message) - 1)) {}
    _exit(1);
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
        close(bound_socket(link, SOCK_STREAM));
        return 0;
    }
    signal(SIGALRM, timed_out);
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
