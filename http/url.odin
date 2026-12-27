package http

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"

// Parsed_Url holds borrowed slices into the input URL string plus resolved port.
Parsed_Url :: struct {
	scheme: string, // lowercase-compared: "http", "https", "ws", "wss"
	host:   string,
	port:   int,
	path:   string, // always starts with "/" (defaults to "/")
	query:  string, // raw query without leading "?"
	is_tls: bool,
	is_ws:  bool,
}

// url_parse parses an absolute http/https/ws/wss URL into its components.
url_parse :: proc(raw: string) -> (out: Parsed_Url, err: Error) {
	s := strings.trim_space(raw)
	if len(s) == 0 { return {}, .Invalid_Url }

	sep := strings.index(s, "://")
	if sep <= 0 { return {}, .Invalid_Url }
	out.scheme = s[:sep]
	rest := s[sep + 3:]

	if strings.equal_fold(out.scheme, "http") {
		out.port = 80
	} else if strings.equal_fold(out.scheme, "https") {
		out.port = 443
		out.is_tls = true
	} else if strings.equal_fold(out.scheme, "ws") {
		out.port = 80
		out.is_ws = true
	} else if strings.equal_fold(out.scheme, "wss") {
		out.port = 443
		out.is_tls = true
		out.is_ws = true
	} else {
		return {}, .Unsupported_Scheme
	}

	// Strip fragment (#...)
	if hash := strings.index_byte(rest, '#'); hash >= 0 {
		rest = rest[:hash]
	}

	// Split authority vs path/query
	path_idx := -1
	for i in 0 ..< len(rest) {
		if rest[i] == '/' || rest[i] == '?' {
			path_idx = i
			break
		}
	}
	authority := rest
	if path_idx >= 0 {
		authority = rest[:path_idx]
		tail := rest[path_idx:]
		if q := strings.index_byte(tail, '?'); q >= 0 {
			out.path = q == 0 ? "/" : tail[:q]
			out.query = tail[q + 1:]
		} else {
			out.path = len(tail) == 0 ? "/" : tail
		}
	} else {
		out.path = "/"
	}

	if len(authority) == 0 { return {}, .Invalid_Url }

	// Handle IPv6 bracketed host [::1]:8080 or host:port
	if authority[0] == '[' {
		close_b := strings.index_byte(authority, ']')
		if close_b < 0 { return {}, .Invalid_Url }
		out.host = authority[1:close_b]
		after := authority[close_b + 1:]
		if len(after) > 0 {
			if after[0] != ':' { return {}, .Invalid_Url }
			p, ok := strconv.parse_int(after[1:])
			if !ok || p <= 0 || p > 65535 { return {}, .Invalid_Url }
			out.port = p
		}
	} else if colon := strings.last_index_byte(authority, ':'); colon >= 0 {
		out.host = authority[:colon]
		p, ok := strconv.parse_int(authority[colon + 1:])
		if !ok || p <= 0 || p > 65535 { return {}, .Invalid_Url }
		out.port = p
	} else {
		out.host = authority
	}

	if len(out.host) == 0 { return {}, .Invalid_Url }
	return out, .None
}

// url_encode percent-encodes `s` according to RFC 3986 unreserved characters.
url_encode :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(s) + 8, allocator)
	HEX := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
		   c == '-' || c == '_' || c == '.' || c == '~' {
			strings.write_byte(&b, c)
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, HEX[c >> 4])
			strings.write_byte(&b, HEX[c & 0x0F])
		}
	}
	return strings.to_string(b)
}

// url_resolve combines `base_url` and a possibly relative `target` URL.
url_resolve :: proc(base_url, target: string, allocator := context.allocator) -> string {
	if strings.contains(target, "://") || len(base_url) == 0 {
		return strings.clone(target, allocator)
	}
	if strings.has_prefix(target, "/") {
		// Resolve relative to scheme://host[:port]
		if pu, err := url_parse(base_url); err == .None {
			def_port := pu.is_tls ? 443 : 80
			if pu.port != def_port {
				return fmt.aprintf("%s://%s:%d%s", pu.scheme, pu.host, pu.port, target, allocator = allocator)
			}
			return fmt.aprintf("%s://%s%s", pu.scheme, pu.host, target, allocator = allocator)
		}
	}
	base := strings.trim_right(base_url, "/")
	t := strings.trim_left(target, "/")
	return fmt.aprintf("%s/%s", base, t, allocator = allocator)
}

// url_append_query appends URL-encoded `params` to `raw_url`.
url_append_query :: proc(raw_url: string, params: []Query_Param, allocator := context.allocator) -> string {
	if len(params) == 0 { return strings.clone(raw_url, allocator) }
	b := strings.builder_make(0, len(raw_url) + len(params) * 16, allocator)
	strings.write_string(&b, raw_url)
	has_q := strings.index_byte(raw_url, '?') >= 0
	for p, i in params {
		strings.write_byte(&b, (!has_q && i == 0) ? '?' : '&')
		ek := url_encode(p.key, context.temp_allocator)
		ev := url_encode(p.value, context.temp_allocator)
		strings.write_string(&b, ek)
		strings.write_byte(&b, '=')
		strings.write_string(&b, ev)
	}
	return strings.to_string(b)
}

// encode_form encodes `fields` as application/x-www-form-urlencoded bytes.
encode_form :: proc(fields: []Form_Field, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(0, len(fields) * 24, allocator)
	for f, i in fields {
		if i > 0 { strings.write_byte(&b, '&') }
		ek := url_encode(f.key, context.temp_allocator)
		ev := url_encode(f.value, context.temp_allocator)
		strings.write_string(&b, ek)
		strings.write_byte(&b, '=')
		strings.write_string(&b, ev)
	}
	return transmute([]u8)strings.to_string(b)
}

// encode_multipart encodes `parts` as multipart/form-data and returns body bytes + Content-Type header.
encode_multipart :: proc(
	parts: []Multipart_Part,
	boundary := "",
	allocator := context.allocator,
) -> (body: []u8, content_type: string) {
	bnd := len(boundary) > 0 ? boundary : "----chiibHttpBoundary7f9a3c2e"
	buf := make([dynamic]u8, 0, 256, allocator)
	for p in parts {
		append(&buf, "--")
		append(&buf, bnd)
		append(&buf, "\r\nContent-Disposition: form-data; name=\"")
		append(&buf, p.name)
		append(&buf, "\"")
		if len(p.filename) > 0 {
			append(&buf, "; filename=\"")
			append(&buf, p.filename)
			append(&buf, "\"")
		}
		append(&buf, "\r\n")
		ct := p.content_type
		if len(ct) == 0 && len(p.filename) > 0 {
			ct = "application/octet-stream"
		}
		if len(ct) > 0 {
			append(&buf, "Content-Type: ")
			append(&buf, ct)
			append(&buf, "\r\n")
		}
		append(&buf, "\r\n")
		if len(p.data) > 0 {
			append(&buf, ..p.data)
		}
		append(&buf, "\r\n")
	}
	append(&buf, "--")
	append(&buf, bnd)
	append(&buf, "--\r\n")
	content_type = fmt.aprintf("multipart/form-data; boundary=%s", bnd, allocator = allocator)
	return buf[:], content_type
}
