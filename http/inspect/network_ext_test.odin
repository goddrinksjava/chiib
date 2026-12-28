package http_inspect

import "core:fmt"
import "core:net"
import "core:testing"
import "core:thread"
import http "chiib:http"
import ins "chiib:inspect"

@(private = "package")
Echo_Srv :: struct {
	listener: net.TCP_Socket,
	port:     int,
	thr:      ^thread.Thread,
}

@(private = "package")
echo_srv_proc :: proc(t: ^thread.Thread) {
	s := cast(^Echo_Srv)t.data
	for _ in 0 ..< 2 {
		c, _, err := net.accept_tcp(s.listener)
		if err != nil { break }
		buf: [4096]u8
		_, _ = net.recv_tcp(c, buf[:])
		resp := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Demo: 1\r\nContent-Length: 11\r\n\r\n{\"ok\":true}"
		_, _ = net.send_tcp(c, transmute([]u8)resp)
		net.close(c)
	}
}

@(test)
test_network_extension_retention_toggle_and_log_crosslink :: proc(tst: ^testing.T) {
	srv := new(Echo_Srv)
	defer free(srv)
	sock, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(tst, lerr == nil)
	ep, _ := net.bound_endpoint(sock)
	srv.listener = sock
	srv.port = ep.port
	srv.thr = thread.create(echo_srv_proc)
	srv.thr.data = srv
	thread.start(srv.thr)
	defer {
		net.close(srv.listener)
		thread.join(srv.thr)
		thread.destroy(srv.thr)
	}

	ctrl: ins.Controller
	ins.inspect_init(&ctrl)
	defer ins.inspect_destroy(&ctrl)

	client: http.Client
	http.client_init(&client, http.Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer http.client_destroy(&client)

	ni := attach(&client, &ctrl, Network_Config{retain_details = true, max_entries = 100})
	testing.expect(tst, ni != nil)

	// 1. Request with retain_details = true stores headers + body + emits cross-linked log.
	r1, e1 := http.get(&client, "/first")
	defer http.response_destroy(&r1)
	testing.expect(tst, e1 == .None && r1.status == 200)
	net_on_frame(100, ni)
	testing.expect(tst, len(ni.entries) == 1 && ni.entries[0].has_details)
	testing.expect(tst, string(ni.entries[0].res_body) == `{"ok":true}`)
	testing.expect(tst, len(ni.entries[0].res_headers) >= 2)

	// Log line carries Log_Ref pointing to NETWORK_EXT_ID + r1.req_id.
	lines, _ := ins.log_ring_sync_ui(&ctrl.log_ring)
	testing.expect(tst, len(lines) == 1 && lines[0].ref.ext_id == NETWORK_EXT_ID && lines[0].ref.item_id == r1.req_id)

	// Jumping from the log line selects the request and switches to the Net tab.
	jumped := ins.inspect_focus_extension_item(&ctrl, lines[0].ref.ext_id, lines[0].ref.item_id)
	testing.expect(tst, jumped && ni.selected_id == r1.req_id && ctrl.active_tab == ins.BUILTIN_TAB_COUNT)

	// 2. Toggle retain_details OFF: simple log still emits, headers/bodies are NOT stored.
	ni.cfg.retain_details = false
	r2, e2 := http.get(&client, "/second")
	defer http.response_destroy(&r2)
	testing.expect(tst, e2 == .None && r2.status == 200)
	net_on_frame(200, ni)
	testing.expect(tst, len(ni.entries) == 2 && !ni.entries[1].has_details)
	testing.expect(tst, len(ni.entries[1].res_body) == 0 && len(ni.entries[1].res_headers) == 0)
	lines2, _ := ins.log_ring_sync_ui(&ctrl.log_ring)
	testing.expect(tst, len(lines2) == 2, "simple 1-line log still emitted when retain_details is OFF")
}
