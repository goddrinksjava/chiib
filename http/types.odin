package http

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"

// Method enumerates standard HTTP request methods.
Method :: enum u8 {
	Get,
	Post,
	Put,
	Patch,
	Delete,
	Head,
	Options,
}

// method_string returns the uppercase HTTP wire token for `m`.
method_string :: proc(m: Method) -> string {
	switch m {
	case .Get:     return "GET"
	case .Post:    return "POST"
	case .Put:     return "PUT"
	case .Patch:   return "PATCH"
	case .Delete:  return "DELETE"
	case .Head:    return "HEAD"
	case .Options: return "OPTIONS"
	}
	return "GET"
}

// Error classifies expected network, protocol, and codec failures.
Error :: enum u8 {
	None = 0,
	Invalid_Url,
	Unsupported_Scheme,
	Dns_Failed,
	Connect_Failed,
	Tls_Unavailable,
	Tls_Verify_Failed,
	Write_Failed,
	Read_Failed,
	Timeout,
	Malformed_Response,
	Too_Many_Redirects,
	Body_Too_Large,
	Serialize_Failed,
	Deserialize_Failed,
	Cancelled,
	Websocket_Handshake_Failed,
	Websocket_Protocol_Error,
	Closed,
}

// Header is a single HTTP header name/value pair.
Header :: struct {
	name:  string,
	value: string,
}

// Query_Param is a single URL query key/value pair encoded onto the request URL.
Query_Param :: struct {
	key:   string,
	value: string,
}

// Form_Field is a key/value entry for application/x-www-form-urlencoded bodies.
Form_Field :: struct {
	key:   string,
	value: string,
}

// Multipart_Part is one field or file upload part in a multipart/form-data body.
Multipart_Part :: struct {
	name:         string,
	filename:     string, // optional; when non-empty, emits filename="..."
	content_type: string, // optional; defaults to application/octet-stream when filename is set
	data:         []u8,
}

// Marshal_Proc serializes an arbitrary Odin value into request body bytes.
// Returned bytes must be allocated with `allocator`.
Marshal_Proc :: #type proc(val: any, allocator: mem.Allocator, user: rawptr) -> ([]u8, Error)

// Unmarshal_Proc deserializes response body bytes into `dst` (a pointer to the target value).
Unmarshal_Proc :: #type proc(data: []u8, dst: any, allocator: mem.Allocator, user: rawptr) -> Error

// Body_None represents an empty request body.
Body_None :: struct {}

// Body_Raw sends raw bytes with an optional Content-Type (defaults to application/octet-stream).
Body_Raw :: struct {
	bytes:        []u8,
	content_type: string,
}

// Body_Text sends UTF-8 text with an optional Content-Type (defaults to text/plain; charset=utf-8).
Body_Text :: struct {
	text:         string,
	content_type: string,
}

// Body_Json serializes `value` using `marshal` (or Client.json_marshal, or core:encoding/json).
Body_Json :: struct {
	value:   any,
	marshal: Marshal_Proc, // optional per-request override
	user:    rawptr,
}

// Body_Form encodes `fields` as application/x-www-form-urlencoded.
Body_Form :: struct {
	fields: []Form_Field,
}

// Body_Multipart encodes `parts` as multipart/form-data.
Body_Multipart :: struct {
	parts:    []Multipart_Part,
	boundary: string, // optional; auto-generated when empty
}

// Body is the discriminated union of supported request body representations.
Body :: union {
	Body_None,
	Body_Raw,
	Body_Text,
	Body_Json,
	Body_Form,
	Body_Multipart,
}

// body_raw constructs a raw-bytes request body.
body_raw :: proc(bytes: []u8, content_type := "application/octet-stream") -> Body {
	return Body_Raw{bytes = bytes, content_type = content_type}
}

// body_text constructs a UTF-8 text request body.
body_text :: proc(text: string, content_type := "text/plain; charset=utf-8") -> Body {
	return Body_Text{text = text, content_type = content_type}
}

// body_json constructs a JSON request body from any value, with optional custom serializer.
body_json :: proc(val: any, marshal: Marshal_Proc = nil, user: rawptr = nil) -> Body {
	return Body_Json{value = val, marshal = marshal, user = user}
}

// body_form constructs a URL-encoded form body.
body_form :: proc(fields: []Form_Field) -> Body {
	return Body_Form{fields = fields}
}

// body_multipart constructs a multipart/form-data body.
body_multipart :: proc(parts: []Multipart_Part, boundary := "") -> Body {
	return Body_Multipart{parts = parts, boundary = boundary}
}

// Timings records per-phase durations in microseconds for one HTTP exchange.
Timings :: struct {
	dns_us:      i64,
	connect_us:  i64,
	ttfb_us:     i64,
	download_us: i64,
	total_us:    i64,
}

// Tls_Config controls TLS certificate verification and client identity.
// Zero value uses the host OS trusted CA store with TLS 1.2+ and strict hostname verification.
Tls_Config :: struct {
	disable_system_roots: bool,   // false (default) = trust host OS root CAs
	ca_file:              string, // optional path to additional PEM root CA bundle
	ca_pem:               []u8,   // optional in-memory PEM root CA cert(s) (e.g. corporate/dev CA)
	client_cert_file:     string, // optional mTLS client certificate PEM path
	client_key_file:      string, // optional mTLS client private key PEM path
	insecure_skip_verify: bool,   // dev-only: skip CA & hostname verification (never use in prod)
}

// Chunk_Proc receives response body chunks as they arrive on the wire.
// `total_expected` is the Content-Length or -1 if unknown/chunked.
// Return false to abort the download early (returns Error.Cancelled).
Chunk_Proc :: #type proc(chunk: []u8, total_expected: i64, user: rawptr) -> bool

// Request describes one outgoing HTTP request.
Request :: struct {
	method:                  Method,
	url:                     string,
	query:                   []Query_Param,
	headers:                 []Header,
	body:                    Body,
	timeout_ms:              i64,         // <= 0 uses Client default
	follow_redirects:        Maybe(bool), // nil uses Client default (true)
	max_redirects:           int,         // <= 0 uses Client default
	disable_auto_decompress: bool,        // false (default) = advertise & decode gzip
	on_chunk:                Chunk_Proc,  // optional streaming sink; when set, Response.body stays empty
	chunk_user:              rawptr,
	cancel:                  ^bool,       // optional cooperative cancel flag
}

// Response owns the decoded HTTP response headers, body, and metadata.
// Call `response_destroy(&res)` when finished.
Response :: struct {
	status:      int,
	status_text: string,
	headers:     [dynamic]Header,
	body:        []u8,
	final_url:   string,
	timings:     Timings,
	req_id:      u64,
	allocator:   mem.Allocator,
}

// response_ok reports whether `res.status` is in the 2xx success range.
response_ok :: proc(res: ^Response) -> bool {
	if res == nil { return false }
	return res.status >= 200 && res.status < 300
}

// response_text returns `res.body` reinterpreted as a UTF-8 string view (borrowed from `res`).
response_text :: proc(res: ^Response) -> string {
	if res == nil || len(res.body) == 0 { return "" }
	return string(res.body)
}

// response_header returns the first header matching `name` (ASCII case-insensitive).
response_header :: proc(res: ^Response, name: string) -> (string, bool) {
	if res == nil { return "", false }
	return header_get(res.headers[:], name)
}

// response_json deserializes `res.body` into `dst` using `unmarshal` (or default core:encoding/json).
response_json :: proc(
	res: ^Response,
	dst: ^$T,
	unmarshal: Unmarshal_Proc = nil,
	user: rawptr = nil,
	allocator := context.allocator,
) -> Error {
	if res == nil { return .Deserialize_Failed }
	if unmarshal != nil {
		return unmarshal(res.body, dst^, allocator, user)
	}
	return default_json_unmarshal(res.body, dst, allocator, nil)
}

// response_destroy frees all memory owned by `res`.
response_destroy :: proc(res: ^Response) {
	if res == nil { return }
	al := res.allocator.procedure != nil ? res.allocator : context.allocator
	if len(res.status_text) > 0 { delete(res.status_text, al) }
	if len(res.final_url) > 0 { delete(res.final_url, al) }
	for h in res.headers {
		if len(h.name) > 0 { delete(h.name, al) }
		if len(h.value) > 0 { delete(h.value, al) }
	}
	delete(res.headers)
	if len(res.body) > 0 { delete(res.body, al) }
	res^ = {}
}

// --- Header helpers ---------------------------------------------------------

// header_get returns the first header value matching `name` (case-insensitive).
header_get :: proc(headers: []Header, name: string) -> (string, bool) {
	for h in headers {
		if strings.equal_fold(h.name, name) {
			return h.value, true
		}
	}
	return "", false
}

// header_has reports whether any header matches `name` (case-insensitive).
header_has :: proc(headers: []Header, name: string) -> bool {
	_, ok := header_get(headers, name)
	return ok
}

// header_set replaces the first matching header or appends a new one (cloning strings with `headers.allocator`).
header_set :: proc(headers: ^[dynamic]Header, name, value: string) {
	al := headers.allocator.procedure != nil ? headers.allocator : context.allocator
	for &h in headers {
		if strings.equal_fold(h.name, name) {
			delete(h.value, al)
			h.value = strings.clone(value, al)
			return
		}
	}
	append(headers, Header{
		name  = strings.clone(name, al),
		value = strings.clone(value, al),
	})
}

// header_add appends a header without replacing existing ones.
header_add :: proc(headers: ^[dynamic]Header, name, value: string) {
	al := headers.allocator.procedure != nil ? headers.allocator : context.allocator
	append(headers, Header{
		name  = strings.clone(name, al),
		value = strings.clone(value, al),
	})
}

// --- Default JSON codec -----------------------------------------------------

// default_json_marshal serializes `val` using core:encoding/json.
default_json_marshal :: proc(val: any, allocator: mem.Allocator, user: rawptr) -> ([]u8, Error) {
	bytes, err := json.marshal(val, {}, allocator)
	if err != nil {
		return nil, .Serialize_Failed
	}
	return bytes, .None
}

// default_json_unmarshal deserializes JSON `data` into pointer `dst` using core:encoding/json.
default_json_unmarshal :: proc(data: []u8, dst: any, allocator: mem.Allocator, user: rawptr) -> Error {
	if len(data) == 0 { return .Deserialize_Failed }
	err := json.unmarshal_any(data, dst, .JSON, allocator)
	if err != nil {
		return .Deserialize_Failed
	}
	return .None
}

// --- Observer & Interceptor types -------------------------------------------

// Event_Kind identifies lifecycle notifications emitted to an optional Client observer.
Event_Kind :: enum u8 {
	Request_Start,
	Request_Done,
	Request_Error,
	Ws_Open,
	Ws_Send,
	Ws_Recv,
	Ws_Close,
}

// Event carries zero-copy borrowed request/response metadata for an observer callback.
// Observers that retain data beyond the callback must copy what they need.
Event :: struct {
	kind:         Event_Kind,
	req_id:       u64,
	timestamp_ms: i64,
	method:       Method,
	url:          string,
	req_headers:  []Header,
	req_body:     []u8,
	status:       int,
	status_text:  string,
	res_headers:  []Header,
	res_body:     []u8,
	timings:      Timings,
	err:          Error,
	ws_opcode:    u8,
	ws_payload:   []u8,
}

// Observer_Proc receives HTTP and WebSocket lifecycle events when configured on a Client.
Observer_Proc :: #type proc(ev: ^Event, user: rawptr)

// Next_Proc continues execution down the interceptor chain toward the transport.
Next_Proc :: #type proc(req: ^Request, next_ctx: rawptr) -> (Response, Error)

// Interceptor_Proc wraps request execution (auth, retries, headers, mocking).
Interceptor_Proc :: #type proc(req: ^Request, next: Next_Proc, next_ctx: rawptr, user: rawptr) -> (Response, Error)

// Interceptor pairs an Interceptor_Proc with optional caller state.
Interceptor :: struct {
	proc_fn: Interceptor_Proc,
	user:    rawptr,
}

// --- Pluggable Transport seam -----------------------------------------------

// Conn is an opaque transport connection handle (e.g., TCP socket or mock stream).
Conn :: distinct rawptr

// Transport abstracts dialing and stream I/O so TLS, proxies, and mock servers
// plug into Client without changing HTTP/WebSocket framing.
Transport :: struct {
	user:    rawptr,
	dial:    proc(user: rawptr, scheme, host: string, port: int, timeout_ms: i64) -> (Conn, Timings, Error),
	read:    proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error),
	write:   proc(user: rawptr, conn: Conn, buf: []u8, timeout_ms: i64) -> (int, Error),
	close:   proc(user: rawptr, conn: Conn),
	destroy: proc(user: rawptr), // optional cleanup invoked on client_destroy
}

// error_string returns a short human-readable label for `e`.
error_string :: proc(e: Error) -> string {
	switch e {
	case .None:                       return "ok"
	case .Invalid_Url:                return "invalid URL"
	case .Unsupported_Scheme:         return "unsupported URL scheme"
	case .Dns_Failed:                 return "DNS lookup failed"
	case .Connect_Failed:             return "connection failed"
	case .Tls_Unavailable:            return "TLS transport not configured"
	case .Tls_Verify_Failed:          return "TLS certificate verification failed"
	case .Write_Failed:               return "write failed"
	case .Read_Failed:                return "read failed"
	case .Timeout:                    return "request timed out"
	case .Malformed_Response:         return "malformed HTTP response"
	case .Too_Many_Redirects:         return "too many redirects"
	case .Body_Too_Large:             return "response body exceeds limit"
	case .Serialize_Failed:           return "body serialization failed"
	case .Deserialize_Failed:         return "body deserialization failed"
	case .Cancelled:                  return "request cancelled"
	case .Websocket_Handshake_Failed: return "WebSocket handshake failed"
	case .Websocket_Protocol_Error:   return "WebSocket protocol error"
	case .Closed:                     return "connection closed"
	}
	return fmt.tprintf("%v", e)
}
