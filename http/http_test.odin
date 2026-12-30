package http

import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// --- Test loopback HTTP/1.1 + WebSocket server ------------------------------

@(private = "file")
Test_Server :: struct {
	listener: net.TCP_Socket,
	port:     int,
	thr:      ^thread.Thread,
	handler:  proc(sock: net.TCP_Socket, raw_req: string),
	max_conn: int,
}

@(private = "file")
test_server_proc :: proc(t: ^thread.Thread) {
	srv := cast(^Test_Server)t.data
	for i in 0 ..< srv.max_conn {
		client_sock, _, aerr := net.accept_tcp(srv.listener)
		if aerr != nil { break }
		buf: [8192]u8
		n, rerr := net.recv_tcp(client_sock, buf[:])
		if rerr == nil && n > 0 {
			srv.handler(client_sock, string(buf[:n]))
		}
		net.close(client_sock)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
start_test_server :: proc(handler: proc(sock: net.TCP_Socket, raw_req: string), max_conn := 1) -> ^Test_Server {
	srv := new(Test_Server)
	srv.handler = handler
	srv.max_conn = max_conn
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	sock, err := net.listen_tcp(ep)
	assert(err == nil, "listen_tcp loopback failed")
	bound, berr := net.bound_endpoint(sock)
	assert(berr == nil, "bound_endpoint failed")
	srv.listener = sock
	srv.port = bound.port
	srv.thr = thread.create(test_server_proc)
	srv.thr.data = srv
	thread.start(srv.thr)
	return srv
}

@(private = "file")
stop_test_server :: proc(srv: ^Test_Server) {
	if srv == nil { return }
	net.close(srv.listener)
	if srv.thr != nil {
		thread.join(srv.thr)
		thread.destroy(srv.thr)
	}
	free(srv)
}

@(test)
test_url_parse_and_resolve :: proc(tst: ^testing.T) {
	pu, err := url_parse("http://api.example.com:8080/v1/users?active=true#frag")
	testing.expect(tst, err == .None)
	testing.expect(tst, pu.scheme == "http" && pu.host == "api.example.com" && pu.port == 8080)
	testing.expect(tst, pu.path == "/v1/users" && pu.query == "active=true")

	res := url_resolve("http://127.0.0.1:9000/api/", "/v2/items")
	defer delete(res)
	testing.expect(tst, res == "http://127.0.0.1:9000/v2/items")

	q := url_append_query("http://127.0.0.1/search", []Query_Param{{"q", "hello world"}, {"page", "2"}})
	defer delete(q)
	testing.expect(tst, q == "http://127.0.0.1/search?q=hello%20world&page=2")
}

@(test)
test_http_get_chunked_and_redirect :: proc(tst: ^testing.T) {
	handler :: proc(sock: net.TCP_Socket, raw_req: string) {
		if strings.has_prefix(raw_req, "GET /old ") {
			resp := "HTTP/1.1 302 Found\r\nLocation: /new\r\nContent-Length: 0\r\n\r\n"
			_, _ = net.send_tcp(sock, transmute([]u8)resp)
		} else {
			resp := "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nX-Test: yes\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
			_, _ = net.send_tcp(sock, transmute([]u8)resp)
		}
	}
	srv := start_test_server(handler, 2)
	defer stop_test_server(srv)

	c: Client
	client_init(&c, Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer client_destroy(&c)

	res, err := get(&c, "/old")
	defer response_destroy(&res)
	testing.expect(tst, err == .None)
	testing.expect(tst, response_ok(&res) && res.status == 200)
	testing.expect(tst, response_text(&res) == "hello world")
	v, ok := response_header(&res, "x-test")
	testing.expect(tst, ok && v == "yes")
}

@(test)
test_http_json_default_and_custom_override :: proc(tst: ^testing.T) {
	Item :: struct {
		id:   int    `json:"id"`,
		name: string `json:"name"`,
	}

	handler :: proc(sock: net.TCP_Socket, raw_req: string) {
		// Echo back the request body as JSON response.
		sep := strings.index(raw_req, "\r\n\r\n")
		body := sep >= 0 ? raw_req[sep + 4:] : "{}"
		resp := fmt.tprintf("HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s", len(body), body)
		_, _ = net.send_tcp(sock, transmute([]u8)resp)
	}
	srv := start_test_server(handler, 2)
	defer stop_test_server(srv)

	c: Client
	client_init(&c, Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer client_destroy(&c)

	// 1. Default JSON marshal + unmarshal.
	in_item := Item{id = 42, name = "chiib"}
	out_item: Item
	st, err := post_json(&c, "/items", in_item, &out_item)
	defer delete(out_item.name)
	testing.expect(tst, err == .None && st == 201)
	testing.expect(tst, out_item.id == 42 && out_item.name == "chiib")

	// 2. Per-request custom marshal + unmarshal override.
	custom_marshal :: proc(val: any, al: mem.Allocator, user: rawptr) -> ([]u8, Error) {
		s := `{"custom":true}`
		out := make([]u8, len(s), al)
		copy(out, transmute([]u8)s)
		return out, .None
	}
	custom_unmarshal :: proc(data: []u8, dst: any, al: mem.Allocator, user: rawptr) -> Error {
		if string(data) != `{"custom":true}` { return .Deserialize_Failed }
		(cast(^int)dst.data)^ = 999
		return .None
	}
	marker := 0
	st2, err2 := post_json(&c, "/custom", in_item, &marker, nil, custom_marshal, custom_unmarshal)
	testing.expect(tst, err2 == .None && st2 == 201 && marker == 999)
}

@(test)
test_http_form_multipart_interceptors_and_async :: proc(tst: ^testing.T) {
	handler :: proc(sock: net.TCP_Socket, raw_req: string) {
		has_auth := strings.contains(raw_req, "Authorization: Bearer tok123")
		body := has_auth ? "authed" : "noauth"
		resp := fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s", len(body), body)
		_, _ = net.send_tcp(sock, transmute([]u8)resp)
	}
	srv := start_test_server(handler, 2)
	defer stop_test_server(srv)

	c: Client
	client_init(&c, Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer client_destroy(&c)

	auth_ic :: proc(req: ^Request, next: Next_Proc, next_ctx: rawptr, user: rawptr) -> (Response, Error) {
		hdrs := make([dynamic]Header, 0, len(req.headers) + 1, context.temp_allocator)
		for h in req.headers { append(&hdrs, h) }
		append(&hdrs, Header{"Authorization", "Bearer tok123"})
		req.headers = hdrs[:]
		return next(req, next_ctx)
	}
	client_add_interceptor(&c, auth_ic)

	// Multipart POST through interceptor.
	res, err := post(&c, "/upload", body_multipart([]Multipart_Part{
		{name = "title", data = transmute([]u8)string("demo")},
		{name = "file", filename = "a.txt", data = transmute([]u8)string("abc")},
	}))
	defer response_destroy(&res)
	testing.expect(tst, err == .None && response_text(&res) == "authed")

	// Async non-blocking Call.
	call := call_start(&c, Request{method = .Post, url = "/form", body = body_form([]Form_Field{{"a", "1"}, {"b", "2"}})})
	defer call_destroy(call)
	got := false
	for _ in 0 ..< 200 {
		ares, aerr, ready := call_poll(call)
		if ready {
			defer response_destroy(&ares)
			testing.expect(tst, aerr == .None && response_text(&ares) == "authed")
			got = true
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(tst, got, "async call completed")
}

@(test)
test_websocket_handshake_text_and_ping :: proc(tst: ^testing.T) {
	ws_server :: proc(sock: net.TCP_Socket, raw_req: string) {
		// Extract Sec-WebSocket-Key and reply with 101 Switching Protocols.
		ws_key := ""
		for ln in strings.split(raw_req, "\r\n", context.temp_allocator) {
			if strings.has_prefix(ln, "Sec-WebSocket-Key:") {
				ws_key = strings.trim_space(ln[len("Sec-WebSocket-Key:"):])
				break
			}
		}
		acc := ws_compute_accept(ws_key, context.temp_allocator)
		resp := fmt.tprintf("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", acc)
		_, _ = net.send_tcp(sock, transmute([]u8)resp)

		// Read one masked client text frame.
		buf: [256]u8
		n, rerr := net.recv_tcp(sock, buf[:])
		if rerr != nil || n < 6 { return }
		plen := int(buf[1] & 0x7F)
		mask := buf[2:6]
		msg := make([]u8, plen, context.temp_allocator)
		for i in 0 ..< plen { msg[i] = buf[6 + i] ~ mask[i & 3] }

		// Send a server Ping first (client should auto-Pong), then echo Text frame.
		ping_frame := [4]u8{0x89, 0x02, 'h', 'i'}
		_, _ = net.send_tcp(sock, ping_frame[:])

		out := make([]u8, 2 + plen, context.temp_allocator)
		out[0] = 0x81 // FIN + Text
		out[1] = u8(plen)
		copy(out[2:], msg)
		_, _ = net.send_tcp(sock, out)

		// Drain auto-pong + close frame briefly.
		_, _ = net.recv_tcp(sock, buf[:])
	}
	srv := start_test_server(ws_server, 1)
	defer stop_test_server(srv)

	c: Client
	client_init(&c)
	defer client_destroy(&c)

	ws, err := ws_dial(&c, fmt.tprintf("ws://127.0.0.1:%d/chat", srv.port))
	defer ws_close(&ws)
	testing.expect(tst, err == .None)

	serr := ws_send_text(&ws, "hello ws")
	testing.expect(tst, serr == .None)

	msg, rerr := ws_recv(&ws)
	defer ws_message_destroy(&msg)
	testing.expect(tst, rerr == .None)
	testing.expect(tst, msg.opcode == .Text && string(msg.data) == "hello ws")
}

@(test)
test_http_gzip_streaming_retry_and_cookies :: proc(tst: ^testing.T) {
	// Valid gzip-compressed payload for "hello gzip".
	GZIP_HELLO :: [?]u8{
		0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff,
		0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0x48, 0xaf, 0xca, 0x2c,
		0x00, 0x00, 0x19, 0x6a, 0xd2, 0xdf, 0x0a, 0x00, 0x00, 0x00,
	}

	@(static) attempt_count: int = 0
	attempt_count = 0

	handler :: proc(sock: net.TCP_Socket, raw_req: string) {
		if strings.has_prefix(raw_req, "GET /gz ") {
			gz := GZIP_HELLO
			hdr := fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\n\r\n", len(gz))
			_, _ = net.send_tcp(sock, transmute([]u8)hdr)
			_, _ = net.send_tcp(sock, gz[:])
		} else if strings.has_prefix(raw_req, "GET /flaky ") {
			attempt_count += 1
			if attempt_count == 1 {
				resp := "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n"
				_, _ = net.send_tcp(sock, transmute([]u8)resp)
			} else {
				resp := "HTTP/1.1 200 OK\r\nSet-Cookie: sid=xyz; Path=/\r\nContent-Length: 2\r\n\r\nok"
				_, _ = net.send_tcp(sock, transmute([]u8)resp)
			}
		} else if strings.has_prefix(raw_req, "GET /check ") {
			has_c := strings.contains(raw_req, "Cookie: sid=xyz")
			body := has_c ? "got-cookie" : "missing"
			resp := fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s", len(body), body)
			_, _ = net.send_tcp(sock, transmute([]u8)resp)
		}
	}
	srv := start_test_server(handler, 4)
	defer stop_test_server(srv)

	c: Client
	client_init(&c, Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer client_destroy(&c)

	retry_cfg := Retry_Config{max_retries = 2, base_delay_ms = 5}
	jar: Cookie_Jar
	cookie_jar_init(&jar)
	defer cookie_jar_destroy(&jar)
	client_add_interceptor(&c, retry_interceptor, &retry_cfg)
	client_add_interceptor(&c, cookie_interceptor, &jar)

	// 1. Transparent gzip decode.
	r_gz, e_gz := get(&c, "/gz")
	defer response_destroy(&r_gz)
	testing.expect(tst, e_gz == .None && response_text(&r_gz) == "hello gzip")

	// 2. Retry 503 -> 200 + capture Set-Cookie.
	r_fl, e_fl := get(&c, "/flaky")
	defer response_destroy(&r_fl)
	testing.expect(tst, e_fl == .None && r_fl.status == 200 && attempt_count == 2)

	// 3. Streaming on_chunk + Cookie jar attached.
	acc := make([dynamic]u8)
	defer delete(acc)
	chunk_cb :: proc(chunk: []u8, total: i64, user: rawptr) -> bool {
		a := cast(^[dynamic]u8)user
		append(a, ..chunk)
		return true
	}
	r_st, e_st := send(&c, Request{
		method     = .Get,
		url        = fmt.tprintf("http://127.0.0.1:%d/check", srv.port),
		on_chunk   = chunk_cb,
		chunk_user = &acc,
	})
	defer response_destroy(&r_st)
	testing.expect(tst, e_st == .None && len(r_st.body) == 0 && string(acc[:]) == "got-cookie")
}

@(test)
test_dispatcher_per_host_limit_wake_and_idle_shrink :: proc(tst: ^testing.T) {
	Probe :: struct {
		cur:   int,
		peak:  int,
		wakes: int,
		mu:    sync.Mutex,
	}
	probe: Probe

	Mock_Conn :: struct {
		resp:   string,
		offset: int,
	}
	mock_tr := Transport{
		user = &probe,
		dial = proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error) {
			p := cast(^Probe)user
			sync.mutex_lock(&p.mu)
			p.cur += 1
			if p.cur > p.peak { p.peak = p.cur }
			sync.mutex_unlock(&p.mu)
			time.sleep(15 * time.Millisecond)
			mc := new(Mock_Conn)
			mc.resp = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
			return Conn(mc), {}, .None
		},
		read = proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
			mc := cast(^Mock_Conn)conn
			if mc.offset >= len(mc.resp) { return 0, .None }
			n := copy(buf, mc.resp[mc.offset:])
			mc.offset += n
			return n, .None
		},
		write = proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
			return len(buf), .None
		},
		close = proc(user: rawptr, conn: Conn) {
			p := cast(^Probe)user
			sync.mutex_lock(&p.mu)
			p.cur -= 1
			sync.mutex_unlock(&p.mu)
			free(cast(^Mock_Conn)conn)
		},
	}

	c: Client
	client_init(&c, Client_Config{
		transport              = mock_tr,
		max_requests           = 4,
		max_requests_per_host  = 2,
		worker_idle_timeout_ms = 40,
		on_wake = proc(user: rawptr) {
			p := cast(^Probe)user
			sync.atomic_add(&p.wakes, 1)
		},
		wake_user = &probe,
	})
	defer client_destroy(&c)

	// Starts with 0 worker threads (lazy spawn).
	testing.expect_value(tst, client_dispatcher_stats(&c).worker_threads, 0)

	// Launch 5 calls to the same host; max_requests_per_host=2 must hold.
	calls: [5]^Call
	for i in 0 ..< 5 {
		calls[i] = call_start(&c, Request{method = .Get, url = "http://api.example.com/item"})
	}
	defer for call in calls { call_destroy(call) }

	done_cnt := 0
	for _ in 0 ..< 200 {
		done_cnt = 0
		for call in calls {
			if sync.atomic_load(&call.done) { done_cnt += 1 }
		}
		if done_cnt == 5 { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(tst, done_cnt, 5)
	for call in calls {
		res, err, ready := call_poll(call)
		defer response_destroy(&res)
		testing.expect(tst, ready && err == .None && res.status == 200 && response_text(&res) == "ok")
	}

	// Never exceeded max_requests_per_host == 2, and on_wake fired for all 5 jobs.
	testing.expectf(tst, probe.peak <= 2 && probe.peak >= 1, "expected peak <= 2, got %d", probe.peak)
	testing.expect(tst, sync.atomic_load(&probe.wakes) >= 5, "on_wake fired for completed jobs")

	// Wait past worker_idle_timeout_ms (40ms) and verify workers shrink back to 0.
	for _ in 0 ..< 60 {
		if client_dispatcher_stats(&c).worker_threads == 0 { break }
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(tst, client_dispatcher_stats(&c).worker_threads, 0)
}
