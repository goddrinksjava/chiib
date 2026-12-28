package dev

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import hot "chiib:hot"
import remote "chiib:inspect/remote"

// Session_Kind distinguishes a `chiib-hot` desktop reload host from a
// `chiib:inspect/remote` target server.
Session_Kind :: enum {
	Hot_Host,
	Remote_Inspect,
}

// Session represents one live, addressable chiib runtime discovered on the
// host (or forwarded from Android).
Session :: struct {
	id:       string       `json:"id"`,
	kind:     Session_Kind `json:"kind"`,
	pid:      int          `json:"pid"`,
	app:      string       `json:"app"`,
	platform: string       `json:"platform"`,
	host:     string       `json:"host"`,
	port:     int          `json:"port"`,
	token:    string       `json:"token"`,
}

// session_destroy frees heap strings owned by `s`.
session_destroy :: proc(s: ^Session, allocator := context.allocator) {
	if s == nil { return }
	delete(s.id, allocator)
	delete(s.app, allocator)
	delete(s.platform, allocator)
	delete(s.host, allocator)
	delete(s.token, allocator)
	s^ = {}
}

// sessions_destroy frees every `Session` in `list` and deletes the array.
sessions_destroy :: proc(list: ^[dynamic]Session, allocator := context.allocator) {
	if list == nil { return }
	for &s in list { session_destroy(&s, allocator) }
	delete(list^)
	list^ = nil
}

@(private = "file")
probe_android_session :: proc(
	out: ^[dynamic]Session,
	serial: string,
	host_port: int,
	token, fallback_app: string,
	allocator := context.allocator,
) -> bool {
	if host_port <= 0 { return false }
	c: remote.Client
	if !remote.client_connect_with_timeout(&c, "127.0.0.1", host_port, token, 250 * time.Millisecond, context.temp_allocator) {
		return false
	}
	defer remote.client_close(&c)
	r, rok := remote.client_call(&c, {method = "hello"}, context.temp_allocator)
	if !rok { return false }
	defer remote.response_destroy(&r, context.temp_allocator)
	if !r.ok { return false }
	app_src := len(fallback_app) > 0 ? fallback_app : (len(r.hello.app) > 0 ? r.hello.app : "android")
	append(out, Session{
		id       = fmt.aprintf("inspect:android:%s:%d", serial, host_port, allocator = allocator),
		kind     = .Remote_Inspect,
		pid      = 0,
		app      = strings.clone(app_src, allocator),
		platform = strings.clone("android", allocator),
		host     = strings.clone("127.0.0.1", allocator),
		port     = host_port,
		token    = strings.clone(len(token) > 0 ? token : remote.DEV_TOKEN, allocator),
	})
	return true
}

// discover_sessions scans runtime discovery directories for both live
// `chiib-hot` hosts and live `chiib:inspect/remote` targets.
discover_sessions :: proc(allocator := context.allocator) -> [dynamic]Session {
	out := make([dynamic]Session, 0, 8, allocator)

	// 1. Live chiib-hot hosts.
	hot_discs := hot.ipc_find_live_discoveries(context.temp_allocator)
	for d in hot_discs {
		plat := "linux"
		when ODIN_OS == .Darwin  { plat = "macos" }
		when ODIN_OS == .Windows { plat = "windows" }
		append(&out, Session{
			id       = fmt.aprintf("hot:%d", d.pid, allocator = allocator),
			kind     = .Hot_Host,
			pid      = d.pid,
			app      = strings.clone(d.app, allocator),
			platform = strings.clone(plat, allocator),
			host     = strings.clone("127.0.0.1", allocator),
			port     = d.port,
			token    = strings.clone(d.token, allocator),
		})
	}

	// 2. Live inspect/remote servers discovered on disk.
	seen_ports := make(map[int]bool, 8, context.temp_allocator)
	rem_discs := remote.find_live_discoveries(context.temp_allocator)
	for d in rem_discs {
		if d.port > 0 { seen_ports[d.port] = true }
		append(&out, Session{
			id       = fmt.aprintf("inspect:%d:%d", d.pid, d.port, allocator = allocator),
			kind     = .Remote_Inspect,
			pid      = d.pid,
			app      = strings.clone(d.app, allocator),
			platform = strings.clone(d.platform, allocator),
			host     = strings.clone("127.0.0.1", allocator),
			port     = d.port,
			token    = strings.clone(d.token, allocator),
		})
	}

	// 3. Host-side records for forwarded Android inspector sessions.
	records := find_forward_records(context.temp_allocator)
	for &rec in records {
		if rec.host_port <= 0 || seen_ports[rec.host_port] { continue }
		if probe_android_session(&out, rec.serial, rec.host_port, rec.token, rec.app, allocator) {
			seen_ports[rec.host_port] = true
		}
	}
	for &rec in records { forward_record_destroy(&rec, context.temp_allocator) }
	delete(records)

	// 4. Any other adb-forwarded loopback ports carrying a dev-token target.
	forwards := adb_forward_list(context.temp_allocator)
	for f in forwards {
		if f.local_port <= 0 || seen_ports[f.local_port] { continue }
		if probe_android_session(&out, f.serial, f.local_port, remote.DEV_TOKEN, "", allocator) {
			seen_ports[f.local_port] = true
		}
	}
	adb_forwards_destroy(&forwards, context.temp_allocator)

	// 5. Legacy fallback: probe the conventional forwarded port 9229.
	if !seen_ports[9229] {
		if probe_android_session(&out, "forwarded", 9229, remote.DEV_TOKEN, "", allocator) {
			seen_ports[9229] = true
		}
	}
	return out
}

// resolve_session selects one `Session` from `sessions` matching `selector`
// (exact `id`, numeric `pid`, or app-name substring). When `selector` is empty,
// returns the unique session of `prefer_kind` (if set) or the unique session
// overall. Returns a shallow copy pointing into `sessions`.
resolve_session :: proc(
	sessions: []Session,
	selector: string = "",
	prefer_kind: Maybe(Session_Kind) = nil,
) -> (Session, bool) {
	if len(sessions) == 0 { return {}, false }
	want_kind, has_kind := prefer_kind.?

	if len(selector) == 0 {
		match_idx := -1
		match_cnt := 0
		for s, i in sessions {
			if has_kind && s.kind != want_kind { continue }
			match_idx = i
			match_cnt += 1
		}
		if match_cnt == 1 { return sessions[match_idx], true }
		return {}, false
	}

	// 1. Exact ID match.
	for s in sessions {
		if s.id == selector { return s, true }
	}
	// 2. Numeric PID match.
	if pid, ok := strconv.parse_int(selector); ok {
		for s in sessions {
			if has_kind && s.kind != want_kind { continue }
			if s.pid == pid { return s, true }
		}
	}
	// 3. App name substring match.
	sel_lo := strings.to_lower(selector, context.temp_allocator)
	for s in sessions {
		if has_kind && s.kind != want_kind { continue }
		if strings.contains(strings.to_lower(s.app, context.temp_allocator), sel_lo) {
			return s, true
		}
	}
	return {}, false
}

// resolve_android_session selects the Remote_Inspect session forwarded from
// Android device `serial` (session IDs are `inspect:android:<serial>:<port>`).
resolve_android_session :: proc(sessions: []Session, serial: string) -> (Session, bool) {
	if len(serial) == 0 { return {}, false }
	prefix := fmt.tprintf("inspect:android:%s:", serial)
	for s in sessions {
		if s.kind == .Remote_Inspect && strings.has_prefix(s.id, prefix) {
			return s, true
		}
	}
	return {}, false
}

// hot_ipc_call sends a framed JSON command to a live `chiib-hot` `Session` and
// returns the raw JSON reply owned by `allocator`.
hot_ipc_call :: proc(
	s: Session,
	cmd: string,
	so_path: string = "",
	mode: string = "",
	allocator := context.allocator,
) -> (reply: []u8, ok: bool) {
	if s.kind != .Hot_Host || s.port <= 0 { return nil, false }
	ep := net.Endpoint{address = net.IP4_Loopback, port = s.port}
	sock, cerr := net.dial_tcp(ep)
	if cerr != nil { return nil, false }
	defer net.close(sock)

	Hot_Req :: struct {
		token: string `json:"token"`,
		cmd:   string `json:"cmd"`,
		so:    string `json:"so,omitempty"`,
		mode:  string `json:"mode,omitempty"`,
	}
	req_bytes, merr := json.marshal(Hot_Req{
		token = s.token,
		cmd   = cmd,
		so    = so_path,
		mode  = mode,
	}, {}, context.temp_allocator)
	if merr != nil { return nil, false }
	if !hot.ipc_send_json(sock, req_bytes) { return nil, false }
	return hot.ipc_recv_json(sock, allocator)
}

// remote_rpc_call sends one `Rpc_Request` to a `Remote_Inspect` `Session` and
// returns the raw JSON response owned by `allocator`.
remote_rpc_call :: proc(
	s: Session,
	req: remote.Rpc_Request,
	allocator := context.allocator,
) -> (raw: []u8, ok: bool) {
	if s.port <= 0 { return nil, false }
	host := len(s.host) > 0 ? s.host : "127.0.0.1"
	c: remote.Client
	if !remote.client_connect(&c, host, s.port, s.token, context.temp_allocator) {
		return nil, false
	}
	defer remote.client_close(&c)
	return remote.client_call_raw(&c, req, allocator)
}

// push_luau_bundle sends a full namespace script set to `s` via
// `script.reload`. The target atomically rebuilds all modules in the namespace.
push_luau_bundle :: proc(
	s: Session,
	namespace, entry: string,
	files: []remote.Script_File_Dto,
	allocator := context.allocator,
	reset_state := false,
) -> (ok: bool, err_msg: string) {
	if s.port <= 0 { return false, strings.clone("invalid session port", allocator) }
	host := len(s.host) > 0 ? s.host : "127.0.0.1"
	c: remote.Client
	if !remote.client_connect(&c, host, s.port, s.token, context.temp_allocator) {
		return false, fmt.aprintf("failed to connect to %s:%d", host, s.port, allocator = allocator)
	}
	defer remote.client_close(&c)
	resp, call_ok := remote.client_call(&c, {
		method           = "script.reload",
		script_namespace = namespace,
		script_entry     = entry,
		scripts          = files,
		reset_state      = reset_state,
	}, context.temp_allocator)
	if !call_ok {
		return false, strings.clone("RPC call failed", allocator)
	}
	if !resp.ok {
		return false, strings.clone(len(resp.error) > 0 ? resp.error : "reload rejected", allocator)
	}
	return true, ""
}

// push_luau_source is a single-file convenience wrapper over push_luau_bundle.
push_luau_source :: proc(
	s: Session,
	module_name: string,
	source: string,
	allocator := context.allocator,
	reset_state := false,
) -> (ok: bool, err_msg: string) {
	files := []remote.Script_File_Dto{{name = module_name, source = source}}
	return push_luau_bundle(s, "app", module_name, files, allocator, reset_state)
}

// push_luau_file reads `file_path` from disk and pushes its contents as a
// single-file app namespace bundle.
push_luau_file :: proc(
	s: Session,
	file_path: string,
	module_name: string = "",
	allocator := context.allocator,
	reset_state := false,
) -> (ok: bool, err_msg: string) {
	data, rerr := os.read_entire_file_from_path(file_path, context.temp_allocator)
	if rerr != nil {
		return false, fmt.aprintf("failed to read %s: %v", file_path, rerr, allocator = allocator)
	}
	name := len(module_name) > 0 ? module_name : filepath.base(file_path)
	return push_luau_source(s, name, string(data), allocator, reset_state)
}
