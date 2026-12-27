package http

import "core:crypto/hash"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:strings"

// Ws_Opcode enumerates RFC 6455 WebSocket frame opcodes.
Ws_Opcode :: enum u8 {
	Continuation = 0x0,
	Text         = 0x1,
	Binary       = 0x2,
	Close        = 0x8,
	Ping         = 0x9,
	Pong         = 0xA,
}

// Ws_Message is one reassembled WebSocket message returned by `ws_recv`.
// Free `msg.data` with `ws_message_destroy(&msg)`.
Ws_Message :: struct {
	opcode:    Ws_Opcode,
	data:      []u8,
	allocator: mem.Allocator,
}

// ws_message_destroy frees the payload buffer owned by `msg`.
ws_message_destroy :: proc(msg: ^Ws_Message) {
	if msg == nil { return }
	al := msg.allocator.procedure != nil ? msg.allocator : context.allocator
	if len(msg.data) > 0 { delete(msg.data, al) }
	msg^ = {}
}

// Websocket is an active RFC 6455 client connection over a Client's Transport.
Websocket :: struct {
	client:    ^Client,
	conn:      Conn,
	req_id:    u64,
	url:       string,
	timeout_ms: i64,
	closed:    bool,
	allocator: mem.Allocator,
	read_buf:  [dynamic]u8, // leftover bytes read past the HTTP upgrade headers
	read_off:  int,
}

@(private = "file")
WS_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

// ws_compute_accept computes the RFC 6455 Sec-WebSocket-Accept value for `key`.
ws_compute_accept :: proc(key: string, allocator := context.allocator) -> string {
	combined := strings.concatenate({key, WS_GUID}, context.temp_allocator)
	digest := hash.hash_string(.Insecure_SHA1, combined, context.temp_allocator)
	return base64.encode(digest, base64.ENC_TABLE, allocator)
}

@(private = "file")
ws_read_exact :: proc(ws: ^Websocket, dst: []u8) -> Error {
	filled := 0
	// Drain buffered leftover bytes first.
	if ws.read_off < len(ws.read_buf) {
		avail := len(ws.read_buf) - ws.read_off
		take := min(avail, len(dst))
		copy(dst[:take], ws.read_buf[ws.read_off : ws.read_off + take])
		ws.read_off += take
		filled += take
		if ws.read_off == len(ws.read_buf) {
			clear(&ws.read_buf)
			ws.read_off = 0
		}
	}
	tr := &ws.client.transport
	for filled < len(dst) {
		n, err := tr.read(tr.user, ws.conn, dst[filled:], ws.timeout_ms)
		if err != .None { return err }
		if n <= 0 { return .Closed }
		filled += n
	}
	return .None
}

// ws_dial opens a WebSocket connection to `url` (ws:// or wss:// with a TLS transport).
// Call `ws_close(&ws)` when done.
ws_dial :: proc(
	c: ^Client,
	url: string,
	headers: []Header = nil,
	timeout_ms: i64 = 0,
	allocator := context.allocator,
) -> (ws: Websocket, err: Error) {
	if c == nil { return {}, .Invalid_Url }
	resolved := url_resolve(c.base_url, url, allocator)
	pu, perr := url_parse(resolved)
	if perr != .None {
		delete(resolved, allocator)
		return {}, perr
	}
	t_ms := timeout_ms > 0 ? timeout_ms : c.timeout_ms
	conn, timings, derr := c.transport.dial(c.transport.user, pu.scheme, pu.host, pu.port, t_ms)
	if derr != .None {
		delete(resolved, allocator)
		return {}, derr
	}

	// Generate random 16-byte Sec-WebSocket-Key.
	nonce: [16]u8
	for i in 0 ..< 16 { nonce[i] = u8(rand.uint32() & 0xFF) }
	ws_key := base64.encode(nonce[:], base64.ENC_TABLE, context.temp_allocator)
	expected_accept := ws_compute_accept(ws_key, context.temp_allocator)

	// Build HTTP/1.1 Upgrade request.
	req_hdrs := make([dynamic]Header, 0, len(c.default_headers) + len(headers) + 5, context.temp_allocator)
	for h in c.default_headers { append(&req_hdrs, h) }
	for h in headers { append(&req_hdrs, h) }
	append(&req_hdrs, Header{"Upgrade", "websocket"})
	append(&req_hdrs, Header{"Connection", "Upgrade"})
	append(&req_hdrs, Header{"Sec-WebSocket-Key", ws_key})
	append(&req_hdrs, Header{"Sec-WebSocket-Version", "13"})

	wire := build_http1_request(.Get, pu, req_hdrs[:], nil, context.temp_allocator)
	if werr := write_all(&c.transport, conn, wire, t_ms, nil); werr != .None {
		c.transport.close(c.transport.user, conn)
		delete(resolved, allocator)
		return {}, werr
	}

	// Read upgrade response headers.
	raw := make([dynamic]u8, 0, 1024, context.temp_allocator)
	tmp: [1024]u8
	hdr_end := -1
	for hdr_end < 0 {
		n, rerr := c.transport.read(c.transport.user, conn, tmp[:], t_ms)
		if n > 0 {
			append(&raw, ..tmp[:n])
			if idx := strings.index(string(raw[:]), "\r\n\r\n"); idx >= 0 {
				hdr_end = idx
				break
			}
			if len(raw) > 32 * 1024 {
				c.transport.close(c.transport.user, conn)
				delete(resolved, allocator)
				return {}, .Websocket_Handshake_Failed
			}
		}
		if rerr != .None || n == 0 {
			c.transport.close(c.transport.user, conn)
			delete(resolved, allocator)
			return {}, rerr != .None ? rerr : .Websocket_Handshake_Failed
		}
	}

	hdr_lines := strings.split(string(raw[:hdr_end]), "\r\n", context.temp_allocator)
	if len(hdr_lines) == 0 || !strings.contains(hdr_lines[0], " 101 ") {
		c.transport.close(c.transport.user, conn)
		delete(resolved, allocator)
		return {}, .Websocket_Handshake_Failed
	}
	got_accept := ""
	for i := 1; i < len(hdr_lines); i += 1 {
		col := strings.index_byte(hdr_lines[i], ':')
		if col <= 0 { continue }
		k := strings.trim_space(hdr_lines[i][:col])
		v := strings.trim_space(hdr_lines[i][col + 1:])
		if strings.equal_fold(k, "Sec-WebSocket-Accept") {
			got_accept = v
			break
		}
	}
	if got_accept != expected_accept {
		c.transport.close(c.transport.user, conn)
		delete(resolved, allocator)
		return {}, .Websocket_Handshake_Failed
	}

	ws.client = c
	ws.conn = conn
	ws.req_id = client_next_id(c)
	ws.url = resolved
	ws.timeout_ms = t_ms
	ws.allocator = allocator
	ws.read_buf = make([dynamic]u8, 0, 256, allocator)
	if hdr_end + 4 < len(raw) {
		append(&ws.read_buf, ..raw[hdr_end + 4:])
	}

	ev := Event{
		kind    = .Ws_Open,
		req_id  = ws.req_id,
		method  = .Get,
		url     = ws.url,
		status  = 101,
		timings = timings,
	}
	client_emit_event(c, &ev)
	return ws, .None
}

@(private = "file")
ws_send_frame :: proc(ws: ^Websocket, opcode: Ws_Opcode, payload: []u8) -> Error {
	if ws == nil || ws.closed { return .Closed }
	// RFC 6455: client-to-server frames MUST be masked.
	n := len(payload)
	hdr: [14]u8
	hdr_len := 2
	hdr[0] = 0x80 | u8(opcode) // FIN=1
	if n < 126 {
		hdr[1] = 0x80 | u8(n)
	} else if n <= 65535 {
		hdr[1] = 0x80 | 126
		endian.put_u16(hdr[2:4], .Big, u16(n))
		hdr_len = 4
	} else {
		hdr[1] = 0x80 | 127
		endian.put_u64(hdr[2:10], .Big, u64(n))
		hdr_len = 10
	}
	mask_key: [4]u8
	r := rand.uint32()
	mask_key[0] = u8(r & 0xFF)
	mask_key[1] = u8((r >> 8) & 0xFF)
	mask_key[2] = u8((r >> 16) & 0xFF)
	mask_key[3] = u8((r >> 24) & 0xFF)
	copy(hdr[hdr_len : hdr_len + 4], mask_key[:])
	hdr_len += 4

	frame := make([]u8, hdr_len + n, context.temp_allocator)
	copy(frame[:hdr_len], hdr[:hdr_len])
	for i in 0 ..< n {
		frame[hdr_len + i] = payload[i] ~ mask_key[i & 3]
	}
	err := write_all(&ws.client.transport, ws.conn, frame, ws.timeout_ms, nil)
	if err == .None && (opcode == .Text || opcode == .Binary) {
		ev := Event{
			kind       = .Ws_Send,
			req_id     = ws.req_id,
			url        = ws.url,
			ws_opcode  = u8(opcode),
			ws_payload = payload,
		}
		client_emit_event(ws.client, &ev)
	}
	return err
}

// ws_send_text sends a UTF-8 text WebSocket message.
ws_send_text :: proc(ws: ^Websocket, text: string) -> Error {
	return ws_send_frame(ws, .Text, transmute([]u8)text)
}

// ws_send_binary sends a binary WebSocket message.
ws_send_binary :: proc(ws: ^Websocket, data: []u8) -> Error {
	return ws_send_frame(ws, .Binary, data)
}

// ws_send_json marshals `val` as JSON (honoring Client.json_marshal) and sends it as a text frame.
ws_send_json :: proc(ws: ^Websocket, val: any, marshal: Marshal_Proc = nil, user: rawptr = nil) -> Error {
	if ws == nil || ws.closed { return .Closed }
	fn := marshal != nil ? marshal : (ws.client.json_marshal != nil ? ws.client.json_marshal : default_json_marshal)
	usr := marshal != nil ? user : ws.client.codec_user
	bytes, err := fn(val, context.temp_allocator, usr)
	if err != .None { return err }
	return ws_send_frame(ws, .Text, bytes)
}

// ws_recv reads the next complete WebSocket message (reassembling fragments and auto-replying to Ping).
ws_recv :: proc(ws: ^Websocket, allocator := context.allocator) -> (msg: Ws_Message, err: Error) {
	if ws == nil || ws.closed { return {}, .Closed }
	msg.allocator = allocator
	acc := make([dynamic]u8, 0, 256, allocator)
	started := false

	for {
		hdr2: [2]u8
		if rerr := ws_read_exact(ws, hdr2[:]); rerr != .None {
			delete(acc)
			return {}, rerr
		}
		fin := (hdr2[0] & 0x80) != 0
		op := Ws_Opcode(hdr2[0] & 0x0F)
		masked := (hdr2[1] & 0x80) != 0
		plen := u64(hdr2[1] & 0x7F)
		if plen == 126 {
			ext: [2]u8
			if rerr := ws_read_exact(ws, ext[:]); rerr != .None { delete(acc); return {}, rerr }
			v, _ := endian.get_u16(ext[:], .Big)
			plen = u64(v)
		} else if plen == 127 {
			ext: [8]u8
			if rerr := ws_read_exact(ws, ext[:]); rerr != .None { delete(acc); return {}, rerr }
			v, _ := endian.get_u64(ext[:], .Big)
			plen = v
		}
		if ws.client.max_body_bytes > 0 && int(plen) > ws.client.max_body_bytes {
			delete(acc)
			return {}, .Body_Too_Large
		}
		mask_key: [4]u8
		if masked {
			if rerr := ws_read_exact(ws, mask_key[:]); rerr != .None { delete(acc); return {}, rerr }
		}
		payload := make([]u8, int(plen), context.temp_allocator)
		if plen > 0 {
			if rerr := ws_read_exact(ws, payload); rerr != .None { delete(acc); return {}, rerr }
			if masked {
				for i in 0 ..< len(payload) { payload[i] ~= mask_key[i & 3] }
			}
		}

		switch op {
		case .Ping:
			_ = ws_send_frame(ws, .Pong, payload)
			continue
		case .Pong:
			continue
		case .Close:
			_ = ws_send_frame(ws, .Close, nil)
			delete(acc)
			ws.closed = true
			return {}, .Closed
		case .Text, .Binary, .Continuation:
			if op == .Continuation {
				if !started {
					delete(acc)
					return {}, .Websocket_Protocol_Error
				}
			} else {
				msg.opcode = op
				started = true
			}
			append(&acc, ..payload)
			if fin {
				msg.data = acc[:]
				ev := Event{
					kind       = .Ws_Recv,
					req_id     = ws.req_id,
					url        = ws.url,
					ws_opcode  = u8(msg.opcode),
					ws_payload = msg.data,
				}
				client_emit_event(ws.client, &ev)
				return msg, .None
			}
		}
	}
}

// ws_close sends a Close frame (if still open), closes the transport connection, and frees buffers.
ws_close :: proc(ws: ^Websocket) {
	if ws == nil { return }
	if !ws.closed && ws.client != nil && ws.conn != nil {
		_ = ws_send_frame(ws, .Close, nil)
		ev := Event{kind = .Ws_Close, req_id = ws.req_id, url = ws.url}
		client_emit_event(ws.client, &ev)
	}
	if ws.client != nil && ws.conn != nil {
		ws.client.transport.close(ws.client.transport.user, ws.conn)
	}
	al := ws.allocator.procedure != nil ? ws.allocator : context.allocator
	if len(ws.url) > 0 { delete(ws.url, al) }
	delete(ws.read_buf)
	ws^ = {}
}
