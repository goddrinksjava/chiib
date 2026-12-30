package http

import "core:mem"
import "core:strings"
import "core:sync"

// Call is an asynchronous, non-blocking HTTP request handle suitable for UI frames.
// Start with `call_start`, poll each frame with `call_poll`, and free with `call_destroy`.
Call :: struct {
	client:     ^Client,
	allocator:  mem.Allocator,
	req_url:    string,
	req_hdrs:   [dynamic]Header,
	req_body:   []u8,
	req_ct:     string,
	method:     Method,
	timeout_ms: i64,
	cancel:     bool,
	done:       bool, // atomic + guarded by done_mu for call_destroy wait
	done_mu:    sync.Mutex,
	done_cond:  sync.Cond,
	res:        Response,
	err:        Error,
}

@(private = "file")
call_worker :: proc(user: rawptr) {
	call := cast(^Call)user
	if sync.atomic_load(&call.cancel) {
		call.err = .Cancelled
	} else {
		req := Request{
			method     = call.method,
			url        = call.req_url,
			headers    = call.req_hdrs[:],
			body       = len(call.req_body) > 0 ? body_raw(call.req_body, call.req_ct) : Body_None{},
			timeout_ms = call.timeout_ms,
			cancel     = &call.cancel,
		}
		res, err := send(call.client, req, call.allocator)
		call.res = res
		call.err = err
	}
	sync.mutex_lock(&call.done_mu)
	sync.atomic_store(&call.done, true)
	sync.cond_broadcast(&call.done_cond)
	sync.mutex_unlock(&call.done_mu)
}

// call_start launches `req` on a background thread and returns a heap-allocated Call handle.
// Call `call_destroy(call)` after `call_poll` returns `ready == true` (or to cancel & join).
call_start :: proc(c: ^Client, req: Request, allocator := context.allocator) -> ^Call {
	call := new(Call, allocator)
	call.client = c
	call.allocator = allocator
	call.method = req.method
	call.timeout_ms = req.timeout_ms
	resolved := url_resolve(c.base_url, req.url, context.temp_allocator)
	call.req_url = url_append_query(resolved, req.query, allocator)
	call.req_hdrs = make([dynamic]Header, 0, len(req.headers), allocator)
	for h in req.headers {
		header_add(&call.req_hdrs, h.name, h.value)
	}
	// Pre-encode body on caller thread so `Body_Json.value` (stack pointers) never dangles.
	switch b in req.body {
	case Body_None:
	case Body_Raw:
		call.req_body = make([]u8, len(b.bytes), allocator)
		copy(call.req_body, b.bytes)
		call.req_ct = strings.clone(len(b.content_type) > 0 ? b.content_type : "application/octet-stream", allocator)
	case Body_Text:
		call.req_body = make([]u8, len(b.text), allocator)
		copy(call.req_body, transmute([]u8)b.text)
		call.req_ct = strings.clone(len(b.content_type) > 0 ? b.content_type : "text/plain; charset=utf-8", allocator)
	case Body_Json:
		fn := b.marshal != nil ? b.marshal : (c != nil && c.json_marshal != nil ? c.json_marshal : default_json_marshal)
		usr := b.marshal != nil ? b.user : (c != nil ? c.codec_user : nil)
		enc, merr := fn(b.value, allocator, usr)
		if merr != .None {
			call.err = merr
			sync.atomic_store(&call.done, true)
			return call
		}
		call.req_body = enc
		call.req_ct = strings.clone("application/json; charset=utf-8", allocator)
	case Body_Form:
		call.req_body = encode_form(b.fields, allocator)
		call.req_ct = strings.clone("application/x-www-form-urlencoded", allocator)
	case Body_Multipart:
		enc, ct := encode_multipart(b.parts, b.boundary, allocator)
		call.req_body = enc
		call.req_ct = ct
	}
	if !client_enqueue(c, call.req_url, call_worker, call) {
		call.err = .Closed
		sync.atomic_store(&call.done, true)
	}
	return call
}

// call_poll checks whether `call` has completed without blocking.
// When `ready` is true, ownership of `res` transfers to the caller (call `response_destroy(&res)`).
call_poll :: proc(call: ^Call) -> (res: Response, err: Error, ready: bool) {
	if call == nil { return {}, .Closed, true }
	if !sync.atomic_load(&call.done) {
		return {}, .None, false
	}
	res = call.res
	call.res = {}
	err = call.err
	return res, err, true
}

// call_cancel signals cooperative cancellation for an in-flight Call.
call_cancel :: proc(call: ^Call) {
	if call == nil { return }
	sync.atomic_store(&call.cancel, true)
}

// call_destroy cancels any in-flight work, waits for completion, and frees `call`
// (and any unclaimed Response).
call_destroy :: proc(call: ^Call) {
	if call == nil { return }
	sync.atomic_store(&call.cancel, true)
	sync.mutex_lock(&call.done_mu)
	for !sync.atomic_load(&call.done) {
		sync.cond_wait(&call.done_cond, &call.done_mu)
	}
	sync.mutex_unlock(&call.done_mu)
	response_destroy(&call.res)
	al := call.allocator.procedure != nil ? call.allocator : context.allocator
	if len(call.req_url) > 0 { delete(call.req_url, al) }
	for h in call.req_hdrs {
		if len(h.name) > 0 { delete(h.name, al) }
		if len(h.value) > 0 { delete(h.value, al) }
	}
	delete(call.req_hdrs)
	if len(call.req_body) > 0 { delete(call.req_body, al) }
	if len(call.req_ct) > 0 { delete(call.req_ct, al) }
	free(call, al)
}
