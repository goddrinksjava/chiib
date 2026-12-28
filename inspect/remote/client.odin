package inspect_remote

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:time"

// Client connects to a live Remote Inspector `Server` over TCP (including
// `adb forward tcp:<port> tcp:<port>` for Android targets).
Client :: struct {
	allocator: mem.Allocator,
	sock:      net.TCP_Socket,
	connected: bool,
	token:     string,
	next_id:   u64,
}

// DEFAULT_CLIENT_TIMEOUT bounds blocking connect/send/receive operations so a
// stalled or parked target cannot hang callers indefinitely.
DEFAULT_CLIENT_TIMEOUT :: 2 * time.Second

// client_connect_with_timeout opens a TCP connection to `host:port` using
// `token` and sets socket send/receive timeouts to `timeout` (0 = default).
client_connect_with_timeout :: proc(
	c: ^Client,
	host: string,
	port: int,
	token: string,
	timeout: time.Duration,
	allocator := context.allocator,
) -> bool {
	c^ = {}
	c.allocator = allocator
	c.next_id = 1
	host_port := fmt.tprintf("%s:%d", host, port)
	sock, err := net.dial_tcp_from_hostname_and_port_string(host_port)
	if err != nil { return false }
	t := timeout
	if t <= 0 { t = DEFAULT_CLIENT_TIMEOUT }
	_ = net.set_option(sock, .Receive_Timeout, t)
	_ = net.set_option(sock, .Send_Timeout, t)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	c.sock = sock
	c.connected = true
	c.token = strings.clone(token, allocator)
	return true
}

// client_connect opens a TCP connection to `host:port` using `token` with the
// default socket timeout.
client_connect :: proc(c: ^Client, host: string, port: int, token: string, allocator := context.allocator) -> bool {
	return client_connect_with_timeout(c, host, port, token, DEFAULT_CLIENT_TIMEOUT, allocator)
}

// client_close disconnects `c` and frees its token string.
client_close :: proc(c: ^Client) {
	if c == nil { return }
	if c.connected {
		net.close(c.sock)
		c.connected = false
	}
	delete(c.token, c.allocator)
	c.token = ""
}

// client_call_raw sends `req` and returns the raw JSON response bytes owned by
// `allocator` (useful for CLI `--cli` mode or external tools).
client_call_raw :: proc(c: ^Client, req: Rpc_Request, allocator := context.allocator) -> ([]u8, bool) {
	if c == nil || !c.connected { return nil, false }
	r := req
	r.id = c.next_id
	c.next_id += 1
	r.token = c.token
	jb, merr := json.marshal(r, allocator = context.temp_allocator)
	if merr != nil { return nil, false }
	if !send_frame(c.sock, jb) {
		client_close(c)
		return nil, false
	}
	raw, ok := recv_frame(c.sock, allocator)
	if !ok {
		client_close(c)
		return nil, false
	}
	return raw, true
}

// client_call sends `req` and unmarshals the `Rpc_Response` using `allocator`.
// Caller frees the response with `response_destroy`.
client_call :: proc(c: ^Client, req: Rpc_Request, allocator := context.allocator) -> (Rpc_Response, bool) {
	raw, ok := client_call_raw(c, req, context.temp_allocator)
	if !ok { return {}, false }
	resp: Rpc_Response
	if uerr := json.unmarshal(raw, &resp, allocator = allocator); uerr != nil {
		return {}, false
	}
	return resp, true
}

// response_destroy frees heap strings and slices inside an `Rpc_Response`.
response_destroy :: proc(r: ^Rpc_Response, allocator := context.allocator) {
	if r == nil { return }
	delete(r.error, allocator)
	delete(r.hello.app, allocator)
	delete(r.hello.platform, allocator)
	for n in r.tree {
		delete(n.text, allocator)
		delete(n.debug_name, allocator)
		delete(n.file, allocator)
	}
	delete(r.tree, allocator)
	for s in r.state {
		delete(s.name, allocator)
		delete(s.type_name, allocator)
		delete(s.value, allocator)
	}
	delete(r.state, allocator)
	for l in r.logs {
		delete(l.level, allocator)
		delete(l.tag, allocator)
		delete(l.text, allocator)
		delete(l.detail, allocator)
	}
	delete(r.logs, allocator)
	for sp in r.profile.spans {
		delete(sp.name, allocator)
		delete(sp.file, allocator)
	}
	delete(r.profile.spans, allocator)
	for sp in r.profile_spans {
		delete(sp.name, allocator)
		delete(sp.file, allocator)
	}
	delete(r.profile_spans, allocator)
	for t in r.log_tags { delete(t, allocator) }
	delete(r.log_tags, allocator)
	for e in r.extensions {
		delete(e.name, allocator)
		delete(e.tab_label, allocator)
		delete(e.tab_tooltip, allocator)
	}
	delete(r.extensions, allocator)
	delete(r.capture_blob, allocator)
	delete(r.capture_rgba, allocator)
	delete(r.ext_out, allocator)
	delete(r.debug.source, allocator)
	delete(r.debug_json, allocator)
	r^ = {}
}
