// Embedded so the same helper ships in both AOT host executables. Invoke the
// system Python in isolated mode. Only numeric IPv4 addresses reach connect().
const vpnSocketHelper = r'''
import asyncio, secrets, socket, struct, sys

class BindingError(Exception):
    pass

def bound_socket():
    try:
        return create_bound_socket()
    except (OSError, ValueError) as error:
        raise BindingError(str(error)) from error

def create_bound_socket():
    name, index, local = sys.argv[2:5]
    index = int(index)
    if socket.if_nametoindex(name) != index:
        raise OSError("VPN interface changed")
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        if sys.platform == "darwin":
            s.setsockopt(socket.IPPROTO_IP, 25, index)  # IP_BOUND_IF
            if s.getsockopt(socket.IPPROTO_IP, 25) != index:
                raise OSError("IP_BOUND_IF verification failed")
        elif sys.platform == "linux":
            option = socket.SO_BINDTODEVICE
            s.setsockopt(socket.SOL_SOCKET, option, name.encode() + b"\0")
            if s.getsockopt(socket.SOL_SOCKET, option, 16).rstrip(b"\0") != name.encode():
                raise OSError("SO_BINDTODEVICE verification failed")
        else:
            raise OSError("Unsupported VPN binding")
        s.bind((socket.inet_ntop(socket.AF_INET, socket.inet_pton(socket.AF_INET, local)), 0))
        s.settimeout(12)
        return s
    except BaseException:
        s.close()
        raise

def exact(stream, n):
    data = stream.read(n)
    if len(data) != n:
        raise OSError("Incomplete VPN DNS answer")
    return data

def resolve(host, dns, port):
    try:
        return socket.inet_ntop(socket.AF_INET, socket.inet_pton(socket.AF_INET, host))
    except OSError:
        pass
    if ":" in host:
        raise ValueError("The VPN download transport requires IPv4")
    labels = host.rstrip(".").encode("idna").lower().split(b".")
    if not all(0 < len(label) <= 63 for label in labels):
        raise ValueError("Invalid DNS name")
    name = b"".join(bytes([len(label)]) + label for label in labels) + b"\0"
    question = name + b"\0\1\0\1"
    ident = secrets.token_bytes(2)
    query = ident + struct.pack("!5H", 256, 1, 0, 0, 0) + question
    with bound_socket() as s:
        s.connect((socket.inet_ntop(socket.AF_INET, socket.inet_pton(socket.AF_INET, dns)), port))
        s.sendall(struct.pack("!H", len(query)) + query)
        with s.makefile("rb") as stream:
            data = exact(stream, struct.unpack("!H", exact(stream, 2))[0])
    flags, qd, an, _, _ = struct.unpack_from("!5H", data, 2)
    if (data[:2] != ident or flags & 0xfa0f != 0x8000 or qd != 1
            or data[12:12+len(question)].lower() != question):
        raise OSError("Invalid or unsuccessful VPN DNS answer")

    def read_name(pos):
        parts, end, visited = [], None, set()
        while pos not in visited and len(visited) <= 128:
            visited.add(pos)
            size = data[pos]
            pos += 1
            if size == 0:
                return tuple(parts), end or pos
            if size & 0xc0 == 0xc0:
                end = end or pos + 1
                pos = ((size & 63) << 8) | data[pos]
                continue
            if size > 63 or pos + size > len(data):
                break
            parts.append(data[pos:pos+size].lower())
            pos += size
        raise OSError("Invalid VPN DNS name")

    pos = 12 + len(question)
    addresses, aliases = {}, {}
    for _ in range(an):
        owner, pos = read_name(pos)
        typ, cls, _, size = struct.unpack_from("!HHIH", data, pos)
        pos += 10
        if pos + size > len(data):
            raise OSError("Incomplete VPN DNS record")
        if cls == 1 and typ == 1 and size == 4:
            addresses[owner] = socket.inet_ntop(socket.AF_INET, data[pos:pos+4])
        elif cls == 1 and typ == 5:
            aliases[owner], end = read_name(pos)
            if end != pos + size:
                raise OSError("Invalid VPN DNS alias")
        pos += size
    owner = tuple(labels)
    for _ in range(len(aliases) + 1):
        if owner in addresses:
            return addresses[owner]
        if owner not in aliases:
            break
        owner = aliases[owner]
    raise OSError("The VPN DNS server returned no IPv4 address")

async def relay(sock, path):
    remote_r, remote_w = await asyncio.open_connection(sock=sock)
    # Only the guard can access this socket (parent directory mode 0700).
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
        listener.bind(path)
        listener.listen(1)
        listener.setblocking(False)
        print("READY", flush=True)
        client, _ = await asyncio.wait_for(asyncio.get_running_loop().sock_accept(listener), 10)
    local_r, local_w = await asyncio.open_unix_connection(sock=client)

    async def copy(reader, writer):
        while True:
            chunk = await reader.read(65536)
            if not chunk:
                writer.write_eof()
                return
            writer.write(chunk)
            await writer.drain()
    await asyncio.gather(copy(local_r, remote_w), copy(remote_r, local_w))

try:
    if sys.argv[1] == "probe":
        bound_socket().close()
    else:
        path, dns, dns_port, host, port = sys.argv[5:]
        address = resolve(host, dns, int(dns_port))
        with bound_socket() as remote:
            remote.connect((address, int(port)))
            remote.setblocking(False)
            asyncio.run(relay(remote, path))
except BindingError as error:
    print(str(error), file=sys.stderr)
    sys.exit(2)
except Exception as error:
    print(str(error), file=sys.stderr)
    sys.exit(1)
''';

// Register before checking the route snapshot, so changes during inspection
// invalidate that check too. An overflowing or closed watcher is fatal.
const vpnNetworkMonitor = r'''
import ctypes, os, select, socket, struct, sys

lib = ctypes.CDLL(None, use_errno=True)
if sys.platform == "darwin":
    routes = socket.socket(socket.AF_ROUTE, socket.SOCK_RAW, 0)
    dns_fd, token = ctypes.c_int(), ctypes.c_int()
    if lib.notify_register_file_descriptor(b"com.apple.system.config.network_change",
            ctypes.byref(dns_fd), 0, ctypes.byref(token)) != 0:
        raise OSError("Cannot monitor DNS configuration")
    config = dns_fd.value
elif sys.platform == "linux":
    routes = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, socket.NETLINK_ROUTE)
    routes.bind((0, 1 | 0x10 | 0x40 | 0x80))  # link, IPv4 address, route, rule
    config = lib.inotify_init1(0)
    if config < 0:
        raise OSError("Cannot monitor DNS configuration")
    # Watch the file inode (including its removal), and rename of a replacement
    # resolv.conf symlink/file in /etc.
    file_watch = lib.inotify_add_watch(config, b"/etc/resolv.conf", 0x2 | 0x4 | 0x400 | 0x800)
    etc_watch = lib.inotify_add_watch(config, b"/etc", 0x80 | 0x100 | 0x200)
    resolver_dir = os.path.dirname(os.path.realpath("/etc/resolv.conf"))
    dns_dir_watch = lib.inotify_add_watch(config, os.fsencode(resolver_dir), 0x80 | 0x100 | 0x200)
    if min(file_watch, etc_watch, dns_dir_watch) < 0:
        raise OSError("Cannot watch resolv.conf")
else:
    raise OSError("Unsupported VPN monitor")
print("READY", flush=True)
while True:
    ready, _, _ = select.select([routes, config, sys.stdin], [], [])
    if sys.stdin in ready:
        break
    if config in ready:
        if sys.platform == "darwin":
            break
        data = os.read(config, 65536)
        offset = 0
        relevant = False
        while offset < len(data):
            wd, mask, _, length = struct.unpack_from("iIII", data, offset)
            name = data[offset+16:offset+16+length].rstrip(b"\0")
            relevant |= (wd not in (etc_watch, dns_dir_watch)
                         or name in (b"resolv.conf", b"stub-resolv.conf",
                                     os.fsencode(os.path.basename(os.path.realpath("/etc/resolv.conf")))))
            offset += 16 + length
        if relevant:
            break
    if routes in ready:
        data = routes.recv(65536)
        if sys.platform == "darwin":
            typ = data[3]
            if typ in (1, 2, 3):  # add/delete/change, skip neighbor cache churn
                flags = struct.unpack_from("i", data, 8)[0]
                if flags & (0x400 | 0x20000):
                    continue
            elif typ not in (4, 12, 13, 14, 17, 18):
                continue
        break
print("CHANGED", flush=True)
''';
