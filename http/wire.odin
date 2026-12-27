package http

import "core:compress/deflate"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:time"

// --- Default core:net TCP transport (pure Odin, zero foreign imports) -------

@(private = "file")
Tcp_Conn :: struct {
	sock: net.TCP_Socket,
}

@(private = "file")
tcp_dial :: proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error) {
	if strings.equal_fold(scheme, "https") || strings.equal_fold(scheme, "wss") {
		return nil, {}, .Tls_Unavailable
	}
	timings: Timings
	t0 := time.tick_now()
	ep, ep_err := net.resolve_ip4(fmt.tprintf("%s:%d", host, port))
	if ep_err != nil {
		// Fall back to IPv6 / dual-stack resolution.
		ep6, ep6_err := net.resolve_ip6(fmt.tprintf("[%s]:%d", host, port))
		if ep6_err != nil {
			return nil, {}, .Dns_Failed
		}
		ep = ep6
	}
	t1 := time.tick_now()
	timings.dns_us = i64(time.duration_microseconds(time.tick_diff(t0, t1)))

	sock, derr := net.dial_tcp(ep)
	if derr != nil {
		return nil, timings, .Connect_Failed
	}
	t2 := time.tick_now()
	timings.connect_us = i64(time.duration_microseconds(time.tick_diff(t1, t2)))

	if timeout_ms > 0 {
		dur := time.Duration(timeout_ms) * time.Millisecond
		_ = net.set_option(sock, .Receive_Timeout, dur)
		_ = net.set_option(sock, .Send_Timeout, dur)
	}
	_ = net.set_option(sock, .TCP_Nodelay, true)

	tc := new(Tcp_Conn)
	tc.sock = sock
	return Conn(tc), timings, .None
}

@(private = "file")
tcp_read :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
	tc := cast(^Tcp_Conn)conn
	if tc == nil { return 0, .Closed }
	if timeout_ms > 0 {
		_ = net.set_option(tc.sock, .Receive_Timeout, time.Duration(timeout_ms) * time.Millisecond)
	}
	n, rerr := net.recv_tcp(tc.sock, buf)
	if rerr != nil {
		if rerr == net.TCP_Recv_Error.Timeout {
			return n, .Timeout
		}
		return n, .Read_Failed
	}
	return n, .None
}

@(private = "file")
tcp_write :: proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error) {
	tc := cast(^Tcp_Conn)conn
	if tc == nil { return 0, .Closed }
	if timeout_ms > 0 {
		_ = net.set_option(tc.sock, .Send_Timeout, time.Duration(timeout_ms) * time.Millisecond)
	}
	n, werr := net.send_tcp(tc.sock, buf)
	if werr != nil {
		if werr == net.TCP_Send_Error.Timeout {
			return n, .Timeout
		}
		return n, .Write_Failed
	}
	return n, .None
}

@(private = "file")
tcp_close :: proc(user: rawptr, conn: Conn) {
	tc := cast(^Tcp_Conn)conn
	if tc == nil { return }
	net.close(tc.sock)
	free(tc)
}

// default_tcp_transport returns the built-in pure-Odin TCP transport (http:// and ws://).
default_tcp_transport :: proc() -> Transport {
	return Transport{
		dial  = tcp_dial,
		read  = tcp_read,
		write = tcp_write,
		close = tcp_close,
	}
}

// --- HTTP/1.1 wire helpers --------------------------------------------------

@(private = "package")
write_all :: proc(tr: ^Transport, conn: Conn, data: []u8, timeout_ms: i64, cancel: ^bool) -> Error {
	off := 0
	for off < len(data) {
		if cancel != nil && cancel^ { return .Cancelled }
		n, err := tr.write(tr.user, conn, data[off:], timeout_ms)
		if err != .None { return err }
		if n <= 0 { return .Write_Failed }
		off += n
	}
	return .None
}

@(private = "package")
build_http1_request :: proc(
	method: Method,
	pu: Parsed_Url,
	headers: []Header,
	body: []u8,
	allocator := context.allocator,
) -> []u8 {
	b := make([dynamic]u8, 0, 256 + len(body), allocator)
	append(&b, method_string(method))
	append(&b, " ")
	append(&b, pu.path)
	if len(pu.query) > 0 {
		append(&b, "?")
		append(&b, pu.query)
	}
	append(&b, " HTTP/1.1\r\n")

	if !header_has(headers, "Host") {
		def_port := pu.is_tls ? 443 : 80
		append(&b, "Host: ")
		append(&b, pu.host)
		if pu.port != def_port {
			append(&b, fmt.tprintf(":%d", pu.port))
		}
		append(&b, "\r\n")
	}
	if !header_has(headers, "User-Agent") {
		append(&b, "User-Agent: chiib-http/1.0\r\n")
	}
	if !header_has(headers, "Connection") {
		append(&b, "Connection: close\r\n")
	}
	if len(body) > 0 && !header_has(headers, "Content-Length") {
		append(&b, fmt.tprintf("Content-Length: %d\r\n", len(body)))
	}
	for h in headers {
		append(&b, h.name)
		append(&b, ": ")
		append(&b, h.value)
		append(&b, "\r\n")
	}
	append(&b, "\r\n")
	if len(body) > 0 {
		append(&b, ..body)
	}
	return b[:]
}

@(private = "package")
read_http1_response :: proc(
	tr: ^Transport,
	conn: Conn,
	method: Method,
	timeout_ms: i64,
	max_body_bytes: int,
	auto_decompress: bool,
	on_chunk: Chunk_Proc,
	chunk_user: rawptr,
	cancel: ^bool,
	allocator: mem.Allocator,
) -> (res: Response, ttfb_us: i64, dl_us: i64, err: Error) {
	res.allocator = allocator
	res.headers = make([dynamic]Header, 0, 16, allocator)

	raw := make([dynamic]u8, 0, 4096, context.temp_allocator)
	tmp: [4096]u8
	hdr_end := -1
	t_start := time.tick_now()
	got_first := false
	t_first := t_start

	// 1. Read until \r\n\r\n header terminator.
	for hdr_end < 0 {
		if cancel != nil && cancel^ {
			response_destroy(&res)
			return {}, 0, 0, .Cancelled
		}
		n, rerr := tr.read(tr.user, conn, tmp[:], timeout_ms)
		if !got_first && n > 0 {
			got_first = true
			t_first = time.tick_now()
			ttfb_us = i64(time.duration_microseconds(time.tick_diff(t_start, t_first)))
		}
		if n > 0 {
			append(&raw, ..tmp[:n])
			if idx := strings.index(string(raw[:]), "\r\n\r\n"); idx >= 0 {
				hdr_end = idx
				break
			}
			if len(raw) > 128 * 1024 {
				response_destroy(&res)
				return {}, ttfb_us, 0, .Malformed_Response
			}
		}
		if rerr != .None {
			response_destroy(&res)
			return {}, ttfb_us, 0, rerr
		}
		if n == 0 {
			response_destroy(&res)
			return {}, ttfb_us, 0, .Malformed_Response
		}
	}

	// 2. Parse status line + headers.
	hdr_str := string(raw[:hdr_end])
	lines := strings.split(hdr_str, "\r\n", context.temp_allocator)
	if len(lines) == 0 {
		response_destroy(&res)
		return {}, ttfb_us, 0, .Malformed_Response
	}
	// Status line: HTTP/1.1 200 OK
	sp1 := strings.index_byte(lines[0], ' ')
	if sp1 < 0 {
		response_destroy(&res)
		return {}, ttfb_us, 0, .Malformed_Response
	}
	after_ver := strings.trim_left(lines[0][sp1 + 1:], " ")
	sp2 := strings.index_byte(after_ver, ' ')
	code_str := sp2 >= 0 ? after_ver[:sp2] : after_ver
	status_txt := sp2 >= 0 ? strings.trim_space(after_ver[sp2 + 1:]) : ""
	code, ok_code := strconv.parse_int(code_str)
	if !ok_code || code < 100 || code > 599 {
		response_destroy(&res)
		return {}, ttfb_us, 0, .Malformed_Response
	}
	res.status = code
	res.status_text = strings.clone(status_txt, allocator)

	for i := 1; i < len(lines); i += 1 {
		ln := lines[i]
		if len(ln) == 0 { continue }
		col := strings.index_byte(ln, ':')
		if col <= 0 { continue }
		k := strings.trim_space(ln[:col])
		v := strings.trim_space(ln[col + 1:])
		header_add(&res.headers, k, v)
	}

	// HEAD, 204, 304 have no body.
	if method == .Head || res.status == 204 || res.status == 304 || (res.status >= 100 && res.status < 200) {
		return res, ttfb_us, 0, .None
	}

	// 3. Read body (chunked vs Content-Length vs read-to-EOF).
	body_start := hdr_end + 4
	is_chunked := false
	if te, ok_te := header_get(res.headers[:], "Transfer-Encoding"); ok_te {
		if strings.contains(strings.to_lower(te, context.temp_allocator), "chunked") {
			is_chunked = true
		}
	}
	content_len := -1
	if !is_chunked {
		if cl, ok_cl := header_get(res.headers[:], "Content-Length"); ok_cl {
			if v, ok_v := strconv.parse_int(cl); ok_v && v >= 0 {
				content_len = v
			}
		}
	}

	if content_len >= 0 && max_body_bytes > 0 && content_len > max_body_bytes {
		response_destroy(&res)
		return {}, ttfb_us, 0, .Body_Too_Large
	}

	body_buf := make([dynamic]u8, 0, content_len > 0 ? content_len : 1024, allocator)
	if is_chunked {
		// Buffer remaining bytes and decode HTTP/1.1 chunked framing.
		stream := make([dynamic]u8, 0, len(raw) - body_start + 1024, context.temp_allocator)
		if body_start < len(raw) {
			append(&stream, ..raw[body_start:])
		}
		cursor := 0
		for {
			// Ensure we have a chunk-size line ending in \r\n.
			crlf := -1
			for {
				if cursor < len(stream) {
					if idx := strings.index(string(stream[cursor:]), "\r\n"); idx >= 0 {
						crlf = cursor + idx
						break
					}
				}
				if cancel != nil && cancel^ {
					delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
				}
				n, rerr := tr.read(tr.user, conn, tmp[:], timeout_ms)
				if n > 0 { append(&stream, ..tmp[:n]) }
				if rerr != .None { delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, rerr }
				if n == 0 { delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Malformed_Response }
			}
			sz_line := strings.trim_space(string(stream[cursor:crlf]))
			if semi := strings.index_byte(sz_line, ';'); semi >= 0 {
				sz_line = strings.trim_space(sz_line[:semi])
			}
			chunk_sz, ok_sz := strconv.parse_int(sz_line, 16)
			if !ok_sz || chunk_sz < 0 {
				delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Malformed_Response
			}
			cursor = crlf + 2
			if chunk_sz == 0 { break }
			if max_body_bytes > 0 && len(body_buf) + chunk_sz > max_body_bytes {
				delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Body_Too_Large
			}
			need := cursor + chunk_sz + 2 // chunk payload + trailing \r\n
			for len(stream) < need {
				if cancel != nil && cancel^ {
					delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
				}
				n, rerr := tr.read(tr.user, conn, tmp[:], timeout_ms)
				if n > 0 { append(&stream, ..tmp[:n]) }
				if rerr != .None { delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, rerr }
				if n == 0 { delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Malformed_Response }
			}
			if on_chunk != nil {
				if !on_chunk(stream[cursor : cursor + chunk_sz], -1, chunk_user) {
					delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
				}
			} else {
				append(&body_buf, ..stream[cursor : cursor + chunk_sz])
			}
			cursor += chunk_sz + 2
		}
	} else {
		if body_start < len(raw) {
			extra := raw[body_start:]
			if content_len >= 0 && len(extra) > content_len {
				extra = extra[:content_len]
			}
			if max_body_bytes > 0 && len(extra) > max_body_bytes {
				delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Body_Too_Large
			}
			if on_chunk != nil {
				if len(extra) > 0 && !on_chunk(extra, i64(content_len), chunk_user) {
					delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
				}
			} else {
				append(&body_buf, ..extra)
			}
		}
		streamed := body_start < len(raw) ? min(len(raw) - body_start, content_len >= 0 ? content_len : len(raw) - body_start) : 0
		for content_len < 0 || (on_chunk != nil ? streamed : len(body_buf)) < content_len {
			if cancel != nil && cancel^ {
				delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
			}
			want := len(tmp)
			if content_len >= 0 {
				rem := content_len - (on_chunk != nil ? streamed : len(body_buf))
				if rem < want { want = rem }
			}
			n, rerr := tr.read(tr.user, conn, tmp[:want], timeout_ms)
			if n > 0 {
				if on_chunk != nil {
					streamed += n
					if !on_chunk(tmp[:n], i64(content_len), chunk_user) {
						delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Cancelled
					}
				} else {
					if max_body_bytes > 0 && len(body_buf) + n > max_body_bytes {
						delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, .Body_Too_Large
					}
					append(&body_buf, ..tmp[:n])
				}
			}
			if rerr != .None {
				delete(body_buf); response_destroy(&res); return {}, ttfb_us, 0, rerr
			}
			if n == 0 { break }
		}
	}

	t_end := time.tick_now()
	dl_us = i64(time.duration_microseconds(time.tick_diff(t_first, t_end)))
	if len(body_buf) == 0 {
		delete(body_buf)
		res.body = nil
	} else {
		// Transparent gzip decompression when enabled and Content-Encoding: gzip.
		decompressed := false
		if auto_decompress && on_chunk == nil {
			if ce, ok_ce := header_get(res.headers[:], "Content-Encoding"); ok_ce {
				if strings.contains(strings.to_lower(ce, context.temp_allocator), "gzip") {
					out_b := make([dynamic]u8, 0, len(body_buf) * 2, allocator)
					if gerr := deflate.decompress_gzip(&out_b, body_buf[:], allocator = allocator); gerr == nil {
						delete(body_buf)
						res.body = out_b[:]
						decompressed = true
					} else {
						delete(out_b)
					}
				}
			}
		}
		if !decompressed {
			res.body = body_buf[:]
		}
	}
	return res, ttfb_us, dl_us, .None
}
