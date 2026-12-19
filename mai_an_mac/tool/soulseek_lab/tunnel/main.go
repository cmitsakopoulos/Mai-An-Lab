// Two disposable WireGuard endpoints with userspace IP stacks. The host OS
// sees loopback sockets only. Nothing here creates a utun or installs a route.
package main

import (
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"strconv"
	"time"

	socks "github.com/armon/go-socks5"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

type endpoint struct {
	ip      netip.Addr
	udpPort int
	key     *ecdh.PrivateKey
	stack   *netstack.Net
	wg      *device.Device
}

func create(ip string, port int) *endpoint {
	addr := netip.MustParseAddr(ip)
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{addr}, nil, 1280)
	if err != nil {
		log.Fatal(err)
	}
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		log.Fatal(err)
	}
	return &endpoint{addr, port, key, stack, device.NewDevice(tun, &loopbackBind{}, device.NewLogger(device.LogLevelError, ""))}
}
func (e *endpoint) connect(peer *endpoint) {
	config := fmt.Sprintf("private_key=%x\nlisten_port=%d\npublic_key=%x\nallowed_ip=%s/32\nendpoint=127.0.0.1:%d\n",
		e.key.Bytes(), e.udpPort, peer.key.PublicKey().Bytes(), peer.ip, peer.udpPort)
	if err := e.wg.IpcSet(config); err != nil {
		log.Fatal(err)
	}
	if err := e.wg.Up(); err != nil {
		log.Fatal(err)
	}
}

// The listener lives inside the WireGuard IP stack. Its sole destination is
// the matching physical loopback fixture port on this side of the tunnel.
func (e *endpoint) forward(port uint16) {
	listener, err := e.stack.ListenTCPAddrPort(netip.AddrPortFrom(e.ip, port))
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		for {
			in, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer in.Close()
				out, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", port), 3*time.Second)
				if err != nil {
					return
				}
				defer out.Close()
				fmt.Printf("Forwarded WireGuard TCP to loopback port %d\n", port)
				go func() { io.Copy(out, in); out.(*net.TCPConn).CloseWrite() }()
				io.Copy(in, out)
			}()
		}
	}()
}

type numericOnly struct{}

func (numericOnly) Resolve(ctx context.Context, host string) (context.Context, net.IP, error) {
	if ip := net.ParseIP(host); ip != nil {
		return ctx, ip, nil
	}
	return ctx, nil, errors.New("fixture DNS disabled")
}

// Soulseek.NET's SOCKS5 seam directs every outgoing client connection through
// the IP stack. The kernel sandbox independently rejects attempts to go direct.
func (e *endpoint) proxy(peer *endpoint, port int, secret string, allowed ...int) {
	proxy, err := socks.New(&socks.Config{
		Credentials: socks.StaticCredentials{"fixture": secret}, Resolver: numericOnly{},
		Dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, p, err := net.SplitHostPort(addr)
			if err == nil && network == "tcp" && host == "127.0.0.1" {
				for _, n := range allowed {
					if p == strconv.Itoa(n) {
						ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
						defer cancel()
						return e.stack.DialContextTCPAddrPort(ctx, netip.AddrPortFrom(peer.ip, uint16(n)))
					}
				}
			}
			return nil, errors.New("outside fixture routes")
		},
	})
	if err != nil {
		log.Fatal(err)
	}
	l, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		if err := proxy.Serve(l); err != nil {
			log.Fatal(err)
		}
	}()
}
func main() {
	secret := os.Getenv("MAIAN_TUNNEL_KEY")
	if len(secret) < 32 {
		log.Fatal("Missing fixture generation credential")
	}
	engine := create("10.77.0.1", 47370)
	world := create("10.77.0.2", 47371)
	engine.connect(world)
	world.connect(engine)
	world.forward(47361)
	world.forward(47362)
	engine.forward(47363)
	engine.proxy(world, 47367, secret, 47361, 47362)
	world.proxy(engine, 47368, secret, 47363)
	fmt.Println("WireGuard fixture ready")
	select {}
}
