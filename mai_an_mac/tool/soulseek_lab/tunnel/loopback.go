package main

import (
	"errors"
	"net"
	"net/netip"
	"sync/atomic"

	"golang.zx2c4.com/wireguard/conn"
)

// Bind the encrypted UDP transport to 127.0.0.1 even when the Companion
// controller listens on Wi-Fi. Each WireGuard device owns one socket.
type loopbackBind struct {
	socket atomic.Pointer[net.UDPConn]
}

func (b *loopbackBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: int(port)})
	if err != nil {
		return nil, 0, err
	}
	if !b.socket.CompareAndSwap(nil, socket) {
		socket.Close()
		return nil, 0, conn.ErrBindAlreadyOpen
	}
	receive := func(packets [][]byte, sizes []int, endpoints []conn.Endpoint) (int, error) {
		n, from, err := socket.ReadFromUDPAddrPort(packets[0])
		if err != nil {
			return 0, err
		}
		sizes[0] = n
		endpoints[0] = &conn.StdNetEndpoint{AddrPort: from}
		return 1, nil
	}
	return []conn.ReceiveFunc{receive}, socket.LocalAddr().(*net.UDPAddr).AddrPort().Port(), nil
}

func (b *loopbackBind) Close() error {
	if socket := b.socket.Swap(nil); socket != nil {
		return socket.Close()
	}
	return nil
}

func (*loopbackBind) BatchSize() int { return 1 }

func (*loopbackBind) SetMark(mark uint32) error {
	if mark != 0 {
		return errors.New("fixture does not set routing marks")
	}
	return nil
}

func (*loopbackBind) ParseEndpoint(address string) (conn.Endpoint, error) {
	dst, err := netip.ParseAddrPort(address)
	if err != nil || !dst.Addr().IsLoopback() {
		return nil, errors.New("expected a loopback WireGuard endpoint")
	}
	return &conn.StdNetEndpoint{AddrPort: dst}, nil
}

func (b *loopbackBind) Send(buffers [][]byte, endpoint conn.Endpoint) error {
	socket := b.socket.Load()
	if socket == nil {
		return net.ErrClosed
	}
	dst, ok := endpoint.(*conn.StdNetEndpoint)
	if !ok || !dst.Addr().IsLoopback() {
		return conn.ErrWrongEndpointType
	}
	for _, buffer := range buffers {
		if _, err := socket.WriteToUDPAddrPort(buffer, dst.AddrPort); err != nil {
			return err
		}
	}
	return nil
}
