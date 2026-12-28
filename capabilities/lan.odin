package capabilities

import "core:fmt"
import "core:mem"
import "core:net"
import plug "chiib:plugin"

// lan_tcp_probe checks whether a local LAN `host:port` accepts a TCP connection.
lan_tcp_probe :: proc(host: string, port: int) -> (bool, plug.Error) {
	if len(host) == 0 || port <= 0 || port > 65535 {
		return false, plug.Error{kind = .Invalid_Args, message = "valid host and port required"}
	}
	hp := fmt.tprintf("%s:%d", host, port)
	sock, err := net.dial_tcp_from_hostname_and_port_string(hp)
	if err != nil { return false, {} }
	net.close(sock)
	return true, {}
}

@(private)
register_lan :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "lan", "tcp_probe", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		host_s, ok := arg_str(args, "host")
		port := int(arg_i64(args, "port"))
		if !ok || port <= 0 { return nil, plug.Error{kind = .Invalid_Args, message = "host and port required"} }
		reachable, err := lan_tcp_probe(host_s, port)
		if err.kind != .None { return nil, err }
		return reachable, {}
	}, h)
}
