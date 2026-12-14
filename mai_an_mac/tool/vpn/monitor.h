// Register all subscriptions before READY. Any event loss or watcher failure
// closes stdout, which revokes the guard, just as a CHANGED message does.
#ifdef __APPLE__
static int route_changed(int fd) {
    struct rt_msghdr msg;
    ssize_t n = read(fd, &msg, sizeof(msg));
    if (n < 4) return 1;
    switch (msg.rtm_type) {
        case RTM_ADD: case RTM_DELETE: case RTM_CHANGE:
            return n < (ssize_t)sizeof(msg) || !(msg.rtm_flags & (RTF_LLINFO | RTF_WASCLONED));
        case RTM_REDIRECT: case RTM_NEWADDR: case RTM_DELADDR:
        case RTM_IFINFO: case RTM_IFINFO2:
            return 1;
        default:
            return 0;
    }
}
#else
typedef struct {
    int fd, etc, parent;
    char target[PATH_MAX];
} DnsWatch;

static DnsWatch watch_dns(void) {
    DnsWatch w;
    char path[PATH_MAX];
    if (!realpath("/etc/resolv.conf", path)) sysfail("VPN DNS configuration");
    char *last = strrchr(path, '/');
    if (!last) fail("Invalid resolver path");
    strcpy(w.target, last + 1);
    *last = 0;
    w.fd = inotify_init1(IN_CLOEXEC);
    unsigned dir_events = IN_MOVED_TO | IN_CREATE | IN_DELETE | IN_MOVE_SELF | IN_DELETE_SELF;
    if (w.fd < 0 || inotify_add_watch(w.fd, "/etc/resolv.conf",
            IN_MODIFY | IN_ATTRIB | IN_MOVE_SELF | IN_DELETE_SELF) < 0 ||
        (w.etc = inotify_add_watch(w.fd, "/etc", dir_events)) < 0 ||
        (w.parent = inotify_add_watch(w.fd, *path ? path : "/", dir_events)) < 0)
        sysfail("VPN DNS monitor");
    return w;
}

static int dns_changed(DnsWatch *w) {
    union { char data[16384]; struct inotify_event alignment; } buf;
    ssize_t n = read(w->fd, buf.data, sizeof(buf.data));
    if (n <= 0) return 1;
    for (size_t i = 0; i < (size_t)n;) {
        const struct inotify_event *e = (const void *)(buf.data + i);
        if (!e->len || (e->wd != w->etc && e->wd != w->parent) ||
            !strcmp(e->name, "resolv.conf") || !strcmp(e->name, "stub-resolv.conf") ||
            !strcmp(e->name, w->target)) return 1;
        i += sizeof(*e) + e->len;
    }
    return 0;
}
#endif

static int monitor(void) {
    int routes, dns;
#ifdef __APPLE__
    routes = socket(PF_ROUTE, SOCK_RAW, 0);
    int token;
    if (routes < 0 || notify_register_file_descriptor("com.apple.system.config.network_change",
            &dns, 0, &token) != NOTIFY_STATUS_OK) fail("Cannot monitor the Mac network");
#else
    routes = socket(AF_NETLINK, SOCK_RAW, NETLINK_ROUTE);
    struct sockaddr_nl addr = {.nl_family = AF_NETLINK,
        .nl_groups = RTMGRP_LINK | RTMGRP_IPV4_IFADDR | RTMGRP_IPV4_ROUTE | RTMGRP_IPV4_RULE};
    if (routes < 0 || bind(routes, (struct sockaddr *)&addr, sizeof(addr)))
        sysfail("VPN route monitor");
    DnsWatch watch = watch_dns();
    dns = watch.fd;
#endif
    struct pollfd fds[] = {{routes, POLLIN, 0}, {dns, POLLIN, 0}, {STDIN_FILENO, POLLIN, 0}};
    puts("READY");
    for (;;) {
        if (poll(fds, 3, -1) < 0) sysfail("VPN network monitor");
        if (fds[2].revents) return 0;
        if ((fds[0].revents | fds[1].revents) & (POLLERR | POLLHUP | POLLNVAL))
            fail("VPN monitoring interrupted");
#ifdef __APPLE__
        if (fds[1].revents || (fds[0].revents && route_changed(routes))) break;
#else
        if (fds[0].revents || (fds[1].revents && dns_changed(&watch))) break;
#endif
    }
    puts("CHANGED");
    return 0;
}
