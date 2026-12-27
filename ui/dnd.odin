package ui

// uri_list_paths decodes local file: paths from a text/uri-list payload
// (RFC 2483): one URI per line, CR stripped, '#' comments and non-file or
// remote-host URIs skipped. Percent escapes decode to raw bytes; invalid
// escapes stay literal. Returned paths and the slice use allocator; release
// them with uri_list_paths_destroy when the allocator supports free.
uri_list_paths :: proc(payload: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, 0, 4, allocator)
	i := 0
	for i <= len(payload) {
		start := i
		for i < len(payload) && payload[i] != '\n' { i += 1 }
		end := i
		if end > start && payload[end - 1] == '\r' { end -= 1 }
		line := payload[start:end]
		if len(line) >= 7 && line[:7] == "file://" {
			rest := line[7:]
			slash := -1
			for j in 0..<len(rest) {
				if rest[j] == '/' { slash = j; break }
			}
			if slash >= 0 {
				host := rest[:slash]
				if len(host) == 0 || host == "localhost" {
					raw := rest[slash:]
					path := make([dynamic]u8, 0, len(raw), allocator)
					uri_percent_decode(&path, raw)
					when ODIN_OS == .Windows {
						bytes := path[:]
						if len(bytes) >= 3 && bytes[0] == '/' &&
						   ((bytes[1] >= 'A' && bytes[1] <= 'Z') || (bytes[1] >= 'a' && bytes[1] <= 'z')) &&
						   bytes[2] == ':' {
							for k in 1..<len(path) { path[k - 1] = path[k] }
							resize(&path, len(path) - 1)
						}
					}
					append(&out, string(path[:]))
				}
			}
		}
		if i >= len(payload) { break }
		i += 1
	}
	return out[:]
}

// uri_list_paths_destroy frees a result from uri_list_paths allocated with
// allocator. No-op when the allocator does not support individual frees.
uri_list_paths_destroy :: proc(paths: []string, allocator := context.allocator) {
	if !allocator_can_free(allocator) { return }
	for p in paths {
		if len(p) > 0 { delete(transmute([]u8)p, allocator) }
	}
	delete(paths, allocator)
}

// path_to_uri returns the file: URI of a local path (allocated from
// allocator; caller frees). On Unix every non-unreserved byte except '/'
// is percent-encoded uppercase; on Windows the path follows
// windows_path_to_uri.
path_to_uri :: proc(path: string, allocator := context.allocator) -> string {
	when ODIN_OS == .Windows {
		return windows_path_to_uri(path, allocator)
	} else {
		out := make([dynamic]u8, 0, len(path) + 16, allocator)
		append(&out, 'f', 'i', 'l', 'e', ':', '/', '/')
		for i in 0..<len(path) {
			b := path[i]
			if uri_unreserved(b) || b == '/' {
				append(&out, b)
			} else {
				uri_append_percent(&out, b)
			}
		}
		return string(out[:])
	}
}

// windows_path_to_uri returns the file: URI of a Windows path: forward
// slashes, unreserved bytes plus '/' and ':' kept, others percent-encoded;
// drive paths become file:///C:/... and network paths file:////server/share/.
windows_path_to_uri :: proc(path: string, allocator := context.allocator) -> string {
	slashed := make([dynamic]u8, 0, len(path) + 1, allocator)
	has_leading_slash := len(path) > 0 && (path[0] == '/' || path[0] == '\\')
	if !has_leading_slash { append(&slashed, '/') }
	for i in 0..<len(path) {
		b := path[i]
		if b == '\\' { b = '/' }
		append(&slashed, b)
	}
	out := make([dynamic]u8, 0, len(slashed) + 8, allocator)
	append(&out, 'f', 'i', 'l', 'e', ':', '/', '/')
	for b in slashed {
		if uri_unreserved(b) || b == '/' || b == ':' {
			append(&out, b)
		} else {
			uri_append_percent(&out, b)
		}
	}
	if allocator_can_free(allocator) { delete(slashed[:], allocator) }
	return string(out[:])
}

@(private = "file")
uri_unreserved :: proc(b: u8) -> bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
	       (b >= '0' && b <= '9') || b == '-' || b == '.' || b == '_' || b == '~'
}

@(private = "file")
uri_append_percent :: proc(out: ^[dynamic]u8, b: u8) {
	hex := "0123456789ABCDEF"
	append(out, u8('%'), hex[b >> 4], hex[b & 0x0F])
}

@(private = "file")
uri_hex_value :: proc(b: u8) -> (u8, bool) {
	switch {
	case b >= '0' && b <= '9': return b - '0', true
	case b >= 'a' && b <= 'f': return b - 'a' + 10, true
	case b >= 'A' && b <= 'F': return b - 'A' + 10, true
	}
	return 0, false
}

@(private = "file")
uri_percent_decode :: proc(out: ^[dynamic]u8, raw: string) {
	i := 0
	for i < len(raw) {
		b := raw[i]
		if b == '%' && i + 2 < len(raw) {
			hi, hok := uri_hex_value(raw[i + 1])
			lo, lok := uri_hex_value(raw[i + 2])
			if hok && lok {
				append(out, (hi << 4) | lo)
				i += 3
				continue
			}
		}
		append(out, b)
		i += 1
	}
}
