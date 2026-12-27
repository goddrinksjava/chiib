package http

// Built-in OkHttp-style interceptors: exponential-backoff retries and an
// in-memory thread-safe Cookie_Jar.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"

// --- Retry interceptor ------------------------------------------------------

// Retry_Config configures automatic retries on transient network or 5xx/429 errors.
Retry_Config :: struct {
	max_retries:  int, // e.g. 3
	base_delay_ms: i64, // e.g. 200ms (doubles each attempt)
	retry_non_idempotent: bool, // false (default) = only retry GET/HEAD/PUT/DELETE/OPTIONS
}

// retry_interceptor retries transient failures with exponential backoff.
// Pass a pointer to a persistent `Retry_Config` as `user` to `client_add_interceptor`.
retry_interceptor :: proc(req: ^Request, next: Next_Proc, next_ctx: rawptr, user: rawptr) -> (Response, Error) {
	cfg := user != nil ? (cast(^Retry_Config)user)^ : Retry_Config{max_retries = 2, base_delay_ms = 200}
	if cfg.max_retries <= 0 { return next(req, next_ctx) }
	idempotent := req.method != .Post && req.method != .Patch
	if !idempotent && !cfg.retry_non_idempotent {
		return next(req, next_ctx)
	}

	delay := cfg.base_delay_ms > 0 ? cfg.base_delay_ms : 200
	for attempt := 0; attempt <= cfg.max_retries; attempt += 1 {
		res, err := next(req, next_ctx)
		if attempt == cfg.max_retries { return res, err }
		retryable_err := err == .Connect_Failed || err == .Read_Failed || err == .Write_Failed || err == .Timeout
		retryable_status := err == .None && (res.status == 429 || res.status == 502 || res.status == 503 || res.status == 504)
		if !retryable_err && !retryable_status {
			return res, err
		}
		if err == .None { response_destroy(&res) }
		if req.cancel != nil && req.cancel^ { return {}, .Cancelled }
		time.sleep(time.Duration(delay) * time.Millisecond)
		delay *= 2
	}
	return {}, .Connect_Failed
}

// --- In-memory Cookie Jar interceptor ---------------------------------------

Cookie_Entry :: struct {
	host:  string,
	name:  string,
	value: string,
}

// Cookie_Jar stores cookies received via `Set-Cookie` headers and attaches them
// to subsequent requests to the same host. Thread-safe; destroy with `cookie_jar_destroy`.
Cookie_Jar :: struct {
	mu:        sync.Mutex,
	allocator: mem.Allocator,
	entries:   [dynamic]Cookie_Entry,
}

cookie_jar_init :: proc(jar: ^Cookie_Jar, allocator := context.allocator) {
	jar.allocator = allocator
	jar.entries = make([dynamic]Cookie_Entry, 0, 16, allocator)
}

cookie_jar_destroy :: proc(jar: ^Cookie_Jar) {
	if jar == nil { return }
	sync.mutex_lock(&jar.mu)
	al := jar.allocator.procedure != nil ? jar.allocator : context.allocator
	for e in jar.entries {
		delete(e.host, al)
		delete(e.name, al)
		delete(e.value, al)
	}
	delete(jar.entries)
	sync.mutex_unlock(&jar.mu)
	jar^ = {}
}

// cookie_interceptor attaches matching cookies from `Cookie_Jar` (`user`) and
// captures `Set-Cookie` response headers.
cookie_interceptor :: proc(req: ^Request, next: Next_Proc, next_ctx: rawptr, user: rawptr) -> (Response, Error) {
	jar := cast(^Cookie_Jar)user
	if jar == nil { return next(req, next_ctx) }

	pu, perr := url_parse(req.url)
	orig_hdrs := req.headers
	if perr == .None {
		sync.mutex_lock(&jar.mu)
		b := strings.builder_make(0, 64, context.temp_allocator)
		count := 0
		for e in jar.entries {
			if strings.equal_fold(e.host, pu.host) {
				if count > 0 { strings.write_string(&b, "; ") }
				strings.write_string(&b, e.name)
				strings.write_byte(&b, '=')
				strings.write_string(&b, e.value)
				count += 1
			}
		}
		sync.mutex_unlock(&jar.mu)
		if count > 0 && !header_has(req.headers, "Cookie") {
			hdrs := make([dynamic]Header, 0, len(req.headers) + 1, context.temp_allocator)
			for h in req.headers { append(&hdrs, h) }
			append(&hdrs, Header{"Cookie", strings.to_string(b)})
			req.headers = hdrs[:]
		}
	}

	res, err := next(req, next_ctx)
	req.headers = orig_hdrs
	if err != .None { return res, err }

	// Store any Set-Cookie headers against final host.
	fpu, ferr := url_parse(res.final_url)
	host := ferr == .None ? fpu.host : pu.host
	if len(host) > 0 {
		sync.mutex_lock(&jar.mu)
		al := jar.allocator.procedure != nil ? jar.allocator : context.allocator
		for h in res.headers {
			if !strings.equal_fold(h.name, "Set-Cookie") { continue }
			pair := h.value
			if semi := strings.index_byte(pair, ';'); semi >= 0 { pair = pair[:semi] }
			eq := strings.index_byte(pair, '=')
			if eq <= 0 { continue }
			cname := strings.trim_space(pair[:eq])
			cval := strings.trim_space(pair[eq + 1:])
			replaced := false
			for &e in jar.entries {
				if strings.equal_fold(e.host, host) && e.name == cname {
					delete(e.value, al)
					e.value = strings.clone(cval, al)
					replaced = true
					break
				}
			}
			if !replaced {
				append(&jar.entries, Cookie_Entry{
					host  = strings.clone(host, al),
					name  = strings.clone(cname, al),
					value = strings.clone(cval, al),
				})
			}
		}
		sync.mutex_unlock(&jar.mu)
	}
	return res, err
}
