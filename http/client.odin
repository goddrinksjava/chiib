package http

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"

// Client_Config configures defaults, codecs, transport, and hooks for a Client.
Client_Config :: struct {
	base_url:         string,
	default_headers:  []Header,
	timeout_ms:       i64,  // <= 0 defaults to 30_000 ms
	follow_redirects: bool, // zero-value note: client_init defaults to true unless disable_redirects is set
	disable_redirects: bool,
	max_redirects:    int,  // <= 0 defaults to 10
	max_body_bytes:   int,  // <= 0 defaults to 32 MiB
	tls:              Tls_Config,
	transport:        Transport, // zero = default_transport(cfg.tls)
	json_marshal:     Marshal_Proc,   // nil = default_json_marshal
	json_unmarshal:   Unmarshal_Proc, // nil = default_json_unmarshal
	codec_user:       rawptr,
	observer:               Observer_Proc,
	observer_user:          rawptr,
	max_requests:           int,       // <= 0 defaults to 64 (OkHttp default)
	max_requests_per_host:  int,       // <= 0 defaults to 5 (OkHttp default)
	worker_idle_timeout_ms: i64,       // <= 0 defaults to 60_000 ms (60s)
	on_wake:                Wake_Proc, // optional UI-loop wake hook fired when an async job completes
	wake_user:              rawptr,
}

// Client executes HTTP and WebSocket requests with shared configuration,
// default headers, interceptors, and optional diagnostics observer.
Client :: struct {
	allocator:        mem.Allocator,
	base_url:         string,
	default_headers:  [dynamic]Header,
	interceptors:     [dynamic]Interceptor,
	timeout_ms:       i64,
	follow_redirects: bool,
	max_redirects:    int,
	max_body_bytes:   int,
	transport:        Transport,
	json_marshal:     Marshal_Proc,
	json_unmarshal:   Unmarshal_Proc,
	codec_user:       rawptr,
	observer:         Observer_Proc,
	observer_user:    rawptr,
	on_wake:          Wake_Proc,
	wake_user:        rawptr,
	next_req_id:      u64, // accessed atomically
	dispatcher:       Dispatcher,
}

// client_init initializes `c` with `cfg`. Call `client_destroy(&c)` when done.
client_init :: proc(c: ^Client, cfg: Client_Config = {}, allocator := context.allocator) {
	c^ = {}
	c.allocator = allocator
	if len(cfg.base_url) > 0 {
		c.base_url = strings.clone(cfg.base_url, allocator)
	}
	c.default_headers = make([dynamic]Header, 0, len(cfg.default_headers), allocator)
	for h in cfg.default_headers {
		header_add(&c.default_headers, h.name, h.value)
	}
	c.interceptors = make([dynamic]Interceptor, 0, 4, allocator)
	c.timeout_ms = cfg.timeout_ms > 0 ? cfg.timeout_ms : 30_000
	c.follow_redirects = !cfg.disable_redirects
	c.max_redirects = cfg.max_redirects > 0 ? cfg.max_redirects : 10
	c.max_body_bytes = cfg.max_body_bytes > 0 ? cfg.max_body_bytes : 32 * 1024 * 1024
	c.transport = cfg.transport.dial != nil ? cfg.transport : default_transport(cfg.tls)
	c.json_marshal = cfg.json_marshal
	c.json_unmarshal = cfg.json_unmarshal
	c.codec_user = cfg.codec_user
	c.observer = cfg.observer
	c.observer_user = cfg.observer_user
	c.on_wake = cfg.on_wake
	c.wake_user = cfg.wake_user
	dispatcher_init(&c.dispatcher, c, cfg, allocator)
}

// client_destroy joins all async dispatcher workers and frees all memory owned by `c`.
client_destroy :: proc(c: ^Client) {
	if c == nil { return }
	dispatcher_destroy(&c.dispatcher)
	if c.transport.destroy != nil {
		c.transport.destroy(c.transport.user)
	}
	al := c.allocator.procedure != nil ? c.allocator : context.allocator
	if len(c.base_url) > 0 { delete(c.base_url, al) }
	for h in c.default_headers {
		if len(h.name) > 0 { delete(h.name, al) }
		if len(h.value) > 0 { delete(h.value, al) }
	}
	delete(c.default_headers)
	delete(c.interceptors)
	c^ = {}
}

// client_add_interceptor appends an OkHttp-style interceptor to `c`.
client_add_interceptor :: proc(c: ^Client, fn: Interceptor_Proc, user: rawptr = nil) {
	if c == nil || fn == nil { return }
	append(&c.interceptors, Interceptor{proc_fn = fn, user = user})
}

// client_set_observer installs or clears the diagnostics observer on `c`.
client_set_observer :: proc(c: ^Client, obs: Observer_Proc, user: rawptr = nil) {
	if c == nil { return }
	c.observer = obs
	c.observer_user = user
}

// client_set_wake installs or clears the UI wake callback fired whenever an
// asynchronous HTTP job finishes.
client_set_wake :: proc(c: ^Client, on_wake: Wake_Proc, user: rawptr = nil) {
	if c == nil { return }
	sync.mutex_lock(&c.dispatcher.mu)
	c.on_wake = on_wake
	c.wake_user = user
	sync.mutex_unlock(&c.dispatcher.mu)
}

@(private = "package")
client_next_id :: proc(c: ^Client) -> u64 {
	return sync.atomic_add(&c.next_req_id, 1) + 1
}

@(private = "package")
client_emit_event :: proc(c: ^Client, ev: ^Event) {
	if c == nil || c.observer == nil { return }
	ev.timestamp_ms = time.now()._nsec / 1_000_000
	c.observer(ev, c.observer_user)
}

@(private = "file")
Chain_Ctx :: struct {
	client:    ^Client,
	idx:       int,
	allocator: mem.Allocator,
}

@(private = "file")
chain_proceed :: proc(req: ^Request, ctx_ptr: rawptr) -> (Response, Error) {
	cc := cast(^Chain_Ctx)ctx_ptr
	if cc.idx < len(cc.client.interceptors) {
		ic := cc.client.interceptors[cc.idx]
		next_cc := Chain_Ctx{client = cc.client, idx = cc.idx + 1, allocator = cc.allocator}
		return ic.proc_fn(req, chain_proceed, &next_cc, ic.user)
	}
	return execute_wire(cc.client, req, cc.allocator)
}

// send executes `req` through `c`'s interceptor chain and transport.
// Caller owns the returned Response and must call `response_destroy(&res)`.
send :: proc(c: ^Client, req: Request, allocator := context.allocator) -> (Response, Error) {
	if c == nil { return {}, .Invalid_Url }
	r_copy := req
	cc := Chain_Ctx{client = c, idx = 0, allocator = allocator}
	return chain_proceed(&r_copy, &cc)
}

// --- Convenience shorthand procs --------------------------------------------

get :: proc(
	c: ^Client,
	url: string,
	query: []Query_Param = nil,
	headers: []Header = nil,
	allocator := context.allocator,
) -> (Response, Error) {
	return send(c, Request{method = .Get, url = url, query = query, headers = headers}, allocator)
}

post :: proc(
	c: ^Client,
	url: string,
	body: Body = Body_None{},
	headers: []Header = nil,
	allocator := context.allocator,
) -> (Response, Error) {
	return send(c, Request{method = .Post, url = url, headers = headers, body = body}, allocator)
}

put :: proc(
	c: ^Client,
	url: string,
	body: Body = Body_None{},
	headers: []Header = nil,
	allocator := context.allocator,
) -> (Response, Error) {
	return send(c, Request{method = .Put, url = url, headers = headers, body = body}, allocator)
}

patch :: proc(
	c: ^Client,
	url: string,
	body: Body = Body_None{},
	headers: []Header = nil,
	allocator := context.allocator,
) -> (Response, Error) {
	return send(c, Request{method = .Patch, url = url, headers = headers, body = body}, allocator)
}

del :: proc(
	c: ^Client,
	url: string,
	headers: []Header = nil,
	allocator := context.allocator,
) -> (Response, Error) {
	return send(c, Request{method = .Delete, url = url, headers = headers}, allocator)
}

// get_json performs a GET request and unmarshals the JSON body into `dst`.
// Uses `unmarshal` if provided, otherwise `c.json_unmarshal`, otherwise `default_json_unmarshal`.
get_json :: proc(
	c: ^Client,
	url: string,
	dst: ^$T,
	query: []Query_Param = nil,
	headers: []Header = nil,
	unmarshal: Unmarshal_Proc = nil,
	allocator := context.allocator,
) -> (status: int, err: Error) {
	res, derr := get(c, url, query, headers, allocator)
	defer response_destroy(&res)
	if derr != .None { return 0, derr }
	um := unmarshal != nil ? unmarshal : (c != nil ? c.json_unmarshal : nil)
	um_user := unmarshal != nil ? nil : (c != nil ? c.codec_user : nil)
	uerr := response_json(&res, dst, um, um_user, allocator)
	return res.status, uerr
}

// post_json serializes `payload` as JSON, POSTs it, and unmarshals the response into `dst`.
post_json :: proc(
	c: ^Client,
	url: string,
	payload: any,
	dst: ^$T,
	headers: []Header = nil,
	marshal: Marshal_Proc = nil,
	unmarshal: Unmarshal_Proc = nil,
	allocator := context.allocator,
) -> (status: int, err: Error) {
	res, derr := post(c, url, body_json(payload, marshal), headers, allocator)
	defer response_destroy(&res)
	if derr != .None { return 0, derr }
	um := unmarshal != nil ? unmarshal : (c != nil ? c.json_unmarshal : nil)
	um_user := unmarshal != nil ? nil : (c != nil ? c.codec_user : nil)
	uerr := response_json(&res, dst, um, um_user, allocator)
	return res.status, uerr
}

// --- Core wire execution with redirects & observer --------------------------

@(private = "file")
encode_body :: proc(
	c: ^Client,
	body: Body,
	allocator: mem.Allocator,
) -> (bytes: []u8, content_type: string, err: Error) {
	switch b in body {
	case Body_None:
		return nil, "", .None
	case Body_Raw:
		ct := len(b.content_type) > 0 ? b.content_type : "application/octet-stream"
		out := make([]u8, len(b.bytes), allocator)
		copy(out, b.bytes)
		return out, strings.clone(ct, allocator), .None
	case Body_Text:
		ct := len(b.content_type) > 0 ? b.content_type : "text/plain; charset=utf-8"
		out := make([]u8, len(b.text), allocator)
		copy(out, transmute([]u8)b.text)
		return out, strings.clone(ct, allocator), .None
	case Body_Json:
		fn := b.marshal
		usr := b.user
		if fn == nil && c != nil && c.json_marshal != nil {
			fn = c.json_marshal
			usr = c.codec_user
		}
		if fn == nil {
			fn = default_json_marshal
		}
		encoded, merr := fn(b.value, allocator, usr)
		if merr != .None { return nil, "", merr }
		return encoded, strings.clone("application/json; charset=utf-8", allocator), .None
	case Body_Form:
		encoded := encode_form(b.fields, allocator)
		return encoded, strings.clone("application/x-www-form-urlencoded", allocator), .None
	case Body_Multipart:
		encoded, ct := encode_multipart(b.parts, b.boundary, allocator)
		return encoded, ct, .None
	}
	return nil, "", .None
}

@(private = "file")
execute_wire :: proc(c: ^Client, req: ^Request, allocator: mem.Allocator) -> (Response, Error) {
	req_id := client_next_id(c)
	t_total_start := time.tick_now()

	// Resolve URL + query params.
	resolved := url_resolve(c.base_url, req.url, context.temp_allocator)
	cur_url := url_append_query(resolved, req.query, allocator)
	defer if len(cur_url) > 0 { delete(cur_url, allocator) }

	// Encode request body once.
	body_bytes, auto_ct, berr := encode_body(c, req.body, context.temp_allocator)
	if berr != .None {
		ev := Event{kind = .Request_Error, req_id = req_id, method = req.method, url = cur_url, err = berr}
		client_emit_event(c, &ev)
		return {}, berr
	}

	// Merge default headers + request headers + auto Content-Type.
	merged := make([dynamic]Header, 0, len(c.default_headers) + len(req.headers) + 2, context.temp_allocator)
	for h in c.default_headers {
		append(&merged, h)
	}
	for h in req.headers {
		// Override matching default header.
		replaced := false
		for &mh in merged {
			if strings.equal_fold(mh.name, h.name) {
				mh.value = h.value
				replaced = true
				break
			}
		}
		if !replaced { append(&merged, h) }
	}
	if len(auto_ct) > 0 && !header_has(merged[:], "Content-Type") {
		append(&merged, Header{name = "Content-Type", value = auto_ct})
	}
	auto_decomp := !req.disable_auto_decompress && req.on_chunk == nil && !header_has(merged[:], "Accept-Encoding")
	if auto_decomp {
		append(&merged, Header{name = "Accept-Encoding", value = "gzip"})
	}

	// Notify Request_Start.
	start_ev := Event{
		kind        = .Request_Start,
		req_id      = req_id,
		method      = req.method,
		url         = cur_url,
		req_headers = merged[:],
		req_body    = body_bytes,
	}
	client_emit_event(c, &start_ev)

	timeout_ms := req.timeout_ms > 0 ? req.timeout_ms : c.timeout_ms
	follow := c.follow_redirects
	if f, ok := req.follow_redirects.?; ok { follow = f }
	max_redir := req.max_redirects > 0 ? req.max_redirects : c.max_redirects
	cur_method := req.method
	cur_body := body_bytes

	emit_err := proc(c: ^Client, req_id: u64, method: Method, url: string, timings: Timings, err: Error) -> (Response, Error) {
		ev := Event{kind = .Request_Error, req_id = req_id, method = method, url = url, timings = timings, err = err}
		client_emit_event(c, &ev)
		return {}, err
	}

	for hop := 0; hop <= max_redir; hop += 1 {
		if req.cancel != nil && req.cancel^ {
			return emit_err(c, req_id, cur_method, cur_url, {}, .Cancelled)
		}

		pu, perr := url_parse(cur_url)
		if perr != .None {
			return emit_err(c, req_id, cur_method, cur_url, {}, perr)
		}

		conn, dial_timings, derr := c.transport.dial(c.transport.user, pu.scheme, pu.host, pu.port, timeout_ms)
		if derr != .None {
			return emit_err(c, req_id, cur_method, cur_url, dial_timings, derr)
		}

		wire_req := build_http1_request(cur_method, pu, merged[:], cur_body, context.temp_allocator)
		werr := write_all(&c.transport, conn, wire_req, timeout_ms, req.cancel)
		if werr != .None {
			c.transport.close(c.transport.user, conn)
			return emit_err(c, req_id, cur_method, cur_url, dial_timings, werr)
		}

		res, ttfb_us, dl_us, rerr := read_http1_response(&c.transport, conn, cur_method, timeout_ms, c.max_body_bytes, auto_decomp, req.on_chunk, req.chunk_user, req.cancel, allocator)
		c.transport.close(c.transport.user, conn)
		if rerr != .None {
			return emit_err(c, req_id, cur_method, cur_url, dial_timings, rerr)
		}

		// Handle 301/302/303/307/308 redirects.
		is_redir := res.status == 301 || res.status == 302 || res.status == 303 || res.status == 307 || res.status == 308
		if follow && is_redir {
			if loc, ok_loc := header_get(res.headers[:], "Location"); ok_loc && len(loc) > 0 {
				next_url := url_resolve(cur_url, loc, allocator)
				response_destroy(&res)
				if hop == max_redir {
					delete(next_url, allocator)
					return emit_err(c, req_id, cur_method, cur_url, {}, .Too_Many_Redirects)
				}
				delete(cur_url, allocator)
				cur_url = next_url
				if res.status == 303 || ((res.status == 301 || res.status == 302) && cur_method == .Post) {
					cur_method = .Get
					cur_body = nil
				}
				continue
			}
		}

		res.req_id = req_id
		res.final_url = cur_url
		cur_url = "" // ownership transferred to res.final_url
		res.timings = Timings{
			dns_us      = dial_timings.dns_us,
			connect_us  = dial_timings.connect_us,
			ttfb_us     = ttfb_us,
			download_us = dl_us,
			total_us    = i64(time.duration_microseconds(time.tick_diff(t_total_start, time.tick_now()))),
		}

		done_ev := Event{
			kind        = .Request_Done,
			req_id      = req_id,
			method      = cur_method,
			url         = res.final_url,
			req_headers = merged[:],
			req_body    = body_bytes,
			status      = res.status,
			status_text = res.status_text,
			res_headers = res.headers[:],
			res_body    = res.body,
			timings     = res.timings,
		}
		client_emit_event(c, &done_ev)
		return res, .None
	}

	return emit_err(c, req_id, cur_method, cur_url, {}, .Too_Many_Redirects)
}
