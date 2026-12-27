package plugins

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import http "chiib:http"
import plug "chiib:plugin"

// ---------------------------------------------------------------------------
// Clipboard
// ---------------------------------------------------------------------------

// clipboard_get reads UTF-8 text from the OS clipboard.
clipboard_get :: proc(h: ^Host, allocator := context.allocator) -> (string, plug.Error) {
	if h != nil && h.hooks.clipboard_get != nil {
		return h.hooks.clipboard_get(h.hooks.user, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		st, out, _, err := os.process_exec(os.Process_Desc{command = {"wl-paste", "--no-newline"}}, context.temp_allocator)
		if err == nil && st.exit_code == 0 {
			return strings.clone(string(out), allocator), {}
		}
		st2, out2, _, err2 := os.process_exec(os.Process_Desc{command = {"xclip", "-o", "-selection", "clipboard"}}, context.temp_allocator)
		if err2 == nil && st2.exit_code == 0 {
			return strings.clone(string(out2), allocator), {}
		}
	}
	return "", plug.Error{kind = .Unsupported_Platform, message = "clipboard unavailable on this host"}
}

// clipboard_set writes UTF-8 `text` to the OS clipboard.
clipboard_set :: proc(h: ^Host, text: string) -> plug.Error {
	if h != nil && h.hooks.clipboard_set != nil {
		return h.hooks.clipboard_set(h.hooks.user, text)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		st, _, _, err := os.process_exec(os.Process_Desc{command = {"wl-copy", "--", text}}, context.temp_allocator)
		if err == nil && st.exit_code == 0 { return {} }
	}
	return plug.Error{kind = .Unsupported_Platform, message = "clipboard write unavailable on this host"}
}

// ---------------------------------------------------------------------------
// Launcher, Share, and Android Intents
// ---------------------------------------------------------------------------

// open_url opens `url` in the system browser or handler app.
open_url :: proc(h: ^Host, url: string) -> plug.Error {
	if len(url) == 0 { return plug.Error{kind = .Invalid_Args, message = "url required"} }
	if h != nil && h.hooks.open_url != nil {
		return h.hooks.open_url(h.hooks.user, url)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		_, err := os.process_start(os.Process_Desc{command = {"xdg-open", url}})
		if err == nil { return {} }
		return plug.Error{kind = .Failed, message = "xdg-open failed"}
	} else when ODIN_OS == .Darwin {
		_, err := os.process_start(os.Process_Desc{command = {"open", url}})
		if err == nil { return {} }
		return plug.Error{kind = .Failed, message = "open failed"}
	}
	return plug.Error{kind = .Unsupported_Platform, message = "open_url unavailable on this host"}
}

// share_text opens the OS share sheet (Android `ACTION_SEND`) or copies to
// clipboard as a desktop fallback.
share_text :: proc(h: ^Host, text: string, title := "") -> plug.Error {
	if len(text) == 0 { return plug.Error{kind = .Invalid_Args, message = "text required"} }
	if h != nil && h.hooks.share_text != nil {
		return h.hooks.share_text(h.hooks.user, text, title)
	}
	return clipboard_set(h, text)
}

// android_start_activity launches an Android Activity intent (`ACTION_VIEW`,
// deep links, third-party app launches). Returns `.Unsupported_Platform` on
// non-Android hosts unless a custom hook is wired.
android_start_activity :: proc(h: ^Host, spec: Intent_Spec) -> plug.Error {
	if len(spec.action) == 0 && len(spec.uri) == 0 && len(spec.pkg) == 0 {
		return plug.Error{kind = .Invalid_Args, message = "intent requires action, uri, or package"}
	}
	if h != nil && h.hooks.start_activity != nil {
		return h.hooks.start_activity(h.hooks.user, spec)
	}
	return plug.Error{kind = .Unsupported_Platform, message = "android.intent is only supported on Android"}
}

// ---------------------------------------------------------------------------
// Device Info & Connectivity
// ---------------------------------------------------------------------------

// device_info queries host OS, arch, battery, and network connectivity.
device_info :: proc(h: ^Host, allocator := context.allocator) -> Device_Info {
	if h != nil && h.hooks.device_info != nil {
		return h.hooks.device_info(h.hooks.user, allocator)
	}
	arch := "x86_64"
	when ODIN_ARCH == .arm64 { arch = "arm64" }
	app_ver := (h != nil && len(h.app_version) > 0) ? h.app_version : "0.1.0"
	info := Device_Info{
		platform    = strings.clone(plug.platform_name(), allocator),
		os_version  = strings.clone("unknown", allocator),
		model       = strings.clone("desktop", allocator),
		app_version = strings.clone(app_ver, allocator),
		arch        = strings.clone(arch, allocator),
		network     = .Unknown,
		battery_pct = -1,
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		if data, err := os.read_entire_file_from_path("/etc/os-release", context.temp_allocator); err == nil {
			for line in strings.split_lines(string(data), context.temp_allocator) {
				if strings.has_prefix(line, "PRETTY_NAME=") {
					v := strings.trim(strings.trim_prefix(line, "PRETTY_NAME="), "\"'")
					delete(info.os_version, allocator)
					info.os_version = strings.clone(v, allocator)
					break
				}
			}
		}
		if cap_b, err := os.read_entire_file_from_path("/sys/class/power_supply/BAT0/capacity", context.temp_allocator); err == nil {
			pct := 0
			for ch in strings.trim_space(string(cap_b)) {
				if ch >= '0' && ch <= '9' { pct = pct * 10 + int(ch - '0') }
			}
			info.battery_pct = i32(pct)
		}
		if st_b, err := os.read_entire_file_from_path("/sys/class/power_supply/BAT0/status", context.temp_allocator); err == nil {
			info.charging = strings.trim_space(string(st_b)) == "Charging"
		}
	}
	return info
}

// ---------------------------------------------------------------------------
// Secure Storage (Keystore / Secret Service / 0600 fallback)
// ---------------------------------------------------------------------------

@(private = "file")
secure_store_path :: proc(h: ^Host, ns: string, allocator := context.allocator) -> string {
	base := ""
	if h != nil && len(h.secure_dir) > 0 {
		base = h.secure_dir
	} else if xdg, ok := os.lookup_env("XDG_DATA_HOME", context.temp_allocator); ok && len(xdg) > 0 {
		base = fmt.tprintf("%s/chiib/secure", xdg)
	} else if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		base = fmt.tprintf("%s/.local/share/chiib/secure", home)
	} else {
		base = "/tmp/chiib-secure"
	}
	_ = os.make_directory_all(base)
	safe_ns := "default"
	if len(ns) > 0 {
		safe_ns, _ = strings.replace_all(ns, "/", "_", context.temp_allocator)
	}
	return fmt.aprintf("%s/%s.json", base, safe_ns, allocator = allocator)
}

@(private = "file")
secure_load_map :: proc(path: string, al: mem.Allocator) -> map[string]string {
	m := make(map[string]string, 8, al)
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil { return m }
	_ = json.unmarshal(data, &m, allocator = al)
	return m
}

@(private = "file")
secure_save_map :: proc(path: string, m: map[string]string) -> bool {
	b, err := json.marshal(m, {}, context.temp_allocator)
	if err != nil { return false }
	if os.write_entire_file(path, b) != nil { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		cp := strings.clone_to_cstring(path, context.temp_allocator)
		_ = posix.chmod(cp, {.IRUSR, .IWUSR})
	}
	return true
}

// secure_get retrieves a secret from `ns`/`key`.
secure_get :: proc(h: ^Host, ns, key: string, allocator := context.allocator) -> (string, bool, plug.Error) {
	if len(key) == 0 { return "", false, plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_get != nil {
		return h.hooks.secure_get(h.hooks.user, ns, key, allocator)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	if v, ok := m[key]; ok {
		return strings.clone(v, allocator), true, {}
	}
	return "", false, {}
}

// secure_set stores a secret at `ns`/`key` with mode-0600 protection (or OS Keystore via hook).
secure_set :: proc(h: ^Host, ns, key, val: string) -> plug.Error {
	if len(key) == 0 { return plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_set != nil {
		return h.hooks.secure_set(h.hooks.user, ns, key, val)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	m[key] = val
	if !secure_save_map(path, m) {
		return plug.Error{kind = .Failed, message = "failed to persist secure storage"}
	}
	return {}
}

// secure_delete removes `ns`/`key` from secure storage.
secure_delete :: proc(h: ^Host, ns, key: string) -> plug.Error {
	if len(key) == 0 { return plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_delete != nil {
		return h.hooks.secure_delete(h.hooks.user, ns, key)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	delete_key(&m, key)
	_ = secure_save_map(path, m)
	return {}
}

// ---------------------------------------------------------------------------
// File Picker
// ---------------------------------------------------------------------------

// pick_files opens a user-approved file selection dialog.
pick_files :: proc(h: ^Host, multi := false, allocator := context.allocator) -> (File_Pick_Result, plug.Error) {
	if h != nil && h.hooks.pick_files != nil {
		return h.hooks.pick_files(h.hooks.user, multi, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		cmd := make([dynamic]string, 0, 4, context.temp_allocator)
		append(&cmd, "zenity", "--file-selection")
		if multi { append(&cmd, "--multiple", "--separator=\n") }
		st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err == nil {
			if st.exit_code != 0 { return File_Pick_Result{cancelled = true}, {} }
			lines := strings.split_lines(strings.trim_space(string(out)), context.temp_allocator)
			paths := make([]string, len(lines), allocator)
			for l, i in lines { paths[i] = strings.clone(l, allocator) }
			return File_Pick_Result{paths = paths}, {}
		}
	}
	return {}, plug.Error{kind = .Unsupported_Platform, message = "file_picker unavailable on this host"}
}

// save_file opens a user-approved save-file dialog.
save_file :: proc(h: ^Host, suggested_name := "", allocator := context.allocator) -> (string, bool, plug.Error) {
	if h != nil && h.hooks.save_file != nil {
		return h.hooks.save_file(h.hooks.user, suggested_name, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		cmd := make([dynamic]string, 0, 4, context.temp_allocator)
		append(&cmd, "zenity", "--file-selection", "--save")
		if len(suggested_name) > 0 {
			append(&cmd, fmt.tprintf("--filename=%s", suggested_name))
		}
		st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err == nil {
			if st.exit_code != 0 { return "", false, {} }
			return strings.clone(strings.trim_space(string(out)), allocator), true, {}
		}
	}
	return "", false, plug.Error{kind = .Unsupported_Platform, message = "save_file unavailable on this host"}
}

// ---------------------------------------------------------------------------
// WebSockets (bridged to chiib:http/websocket.odin)
// ---------------------------------------------------------------------------

@(private = "file")
ensure_http_client :: proc(h: ^Host) -> ^http.Client {
	if h.http_client == nil {
		c := new(http.Client, h.allocator)
		http.client_init(c, {}, h.allocator)
		h.http_client = c
		h.own_http_client = true
	}
	return h.http_client
}

// ws_connect opens an RFC 6455 WebSocket connection via `chiib:http`.
ws_connect :: proc(h: ^Host, url: string) -> (Ws_Handle, plug.Error) {
	if h == nil || len(url) == 0 {
		return 0, plug.Error{kind = .Invalid_Args, message = "url required"}
	}
	c := ensure_http_client(h)
	ws_val, err := http.ws_dial(c, url, nil, 0, h.allocator)
	if err != .None {
		return 0, plug.Error{kind = .Failed, message = "websocket connect failed"}
	}
	ws := new(http.Websocket, h.allocator)
	ws^ = ws_val
	sync.mutex_lock(&h.ws_mu)
	id := Ws_Handle(h.ws_next_id)
	h.ws_next_id += 1
	h.ws_conns[id] = ws
	sync.mutex_unlock(&h.ws_mu)
	return id, {}
}

// ws_send_text sends a UTF-8 text frame on `id`.
ws_send_text :: proc(h: ^Host, id: Ws_Handle, text: string) -> plug.Error {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return plug.Error{kind = .Invalid_Args, message = "unknown websocket handle"} }
	if http.ws_send_text(ws, text) != .None {
		return plug.Error{kind = .Failed, message = "websocket send failed"}
	}
	return {}
}

// ws_recv reads the next message from `id`.
ws_recv :: proc(h: ^Host, id: Ws_Handle, allocator := context.allocator) -> (string, plug.Error) {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return "", plug.Error{kind = .Invalid_Args, message = "unknown websocket handle"} }
	msg, err := http.ws_recv(ws, allocator)
	if err != .None { return "", plug.Error{kind = .Failed, message = "websocket recv failed"} }
	return string(msg.data), {}
}

// ws_close closes and frees WebSocket `id`.
ws_close :: proc(h: ^Host, id: Ws_Handle) -> plug.Error {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	if ok { delete_key(&h.ws_conns, id) }
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return {} }
	http.ws_close(ws)
	free(ws, h.allocator)
	return {}
}

// ---------------------------------------------------------------------------
// Plugin Registry Wiring (Tier 1)
// ---------------------------------------------------------------------------

@(private)
arg_str :: proc(args: plug.Value, key: string) -> (string, bool) {
	if s, ok := plug.value_as_string(args); ok && len(key) == 0 { return s, true }
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			return plug.value_as_string(v)
		}
	}
	return "", false
}

@(private)
arg_bool :: proc(args: plug.Value, key: string, def := false) -> bool {
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			if b, bok := v.(bool); bok { return b }
		}
	}
	return def
}

@(private)
arg_i64 :: proc(args: plug.Value, key: string, def: i64 = 0) -> i64 {
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			if n, nok := plug.value_as_i64(v); nok { return n }
		}
	}
	return def
}

@(private)
register_tier1 :: proc(reg: ^plug.Registry, h: ^Host) {
	// clipboard
	plug.register_method(reg, "clipboard", "get_text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, err := clipboard_get(cast(^Host)user, al)
		if err.kind != .None { return nil, err }
		return s, {}
	}, h)
	plug.register_method(reg, "clipboard", "set_text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		txt, ok := plug.value_as_string(args)
		if !ok { txt, ok = arg_str(args, "text") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "text required"} }
		return true, clipboard_set(cast(^Host)user, txt)
	}, h)

	// launcher & share
	plug.register_method(reg, "launcher", "open_url", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "url") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "url required"} }
		return true, open_url(cast(^Host)user, u)
	}, h)
	plug.register_method(reg, "share", "text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		txt, ok := plug.value_as_string(args)
		title := ""
		if !ok {
			txt, ok = arg_str(args, "text")
			title, _ = arg_str(args, "title")
		}
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "text required"} }
		return true, share_text(cast(^Host)user, txt, title)
	}, h)
	plug.register_method(reg, "android.intent", "start_activity", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		spec := Intent_Spec{}
		spec.action, _ = arg_str(args, "action")
		spec.uri, _ = arg_str(args, "uri")
		spec.pkg, _ = arg_str(args, "package")
		spec.component, _ = arg_str(args, "component")
		spec.mime_type, _ = arg_str(args, "mime_type")
		return true, android_start_activity(cast(^Host)user, spec)
	}, h)

	// device
	plug.register_method(reg, "device", "info", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		d := device_info(cast(^Host)user, al)
		obj := make(map[string]plug.Value, 9, al)
		obj[strings.clone("platform", al)]    = d.platform
		obj[strings.clone("os_version", al)]  = d.os_version
		obj[strings.clone("model", al)]       = d.model
		obj[strings.clone("app_version", al)] = d.app_version
		obj[strings.clone("arch", al)]        = d.arch
		obj[strings.clone("network", al)]     = strings.clone(network_type_name(d.network), al)
		obj[strings.clone("battery_pct", al)] = i64(d.battery_pct)
		obj[strings.clone("charging", al)]    = d.charging
		obj[strings.clone("dark_mode", al)]   = d.dark_mode
		return obj, {}
	}, h)

	// secure_storage
	plug.register_method(reg, "secure_storage", "get", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok := arg_str(args, "key")
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "key required"} }
		v, found, err := secure_get(cast(^Host)user, ns, key, al)
		if err.kind != .None { return nil, err }
		if !found { return nil, {} }
		return v, {}
	}, h)
	plug.register_method(reg, "secure_storage", "set", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok1 := arg_str(args, "key")
		val, ok2 := arg_str(args, "value")
		if !ok1 || !ok2 { return nil, plug.Error{kind = .Invalid_Args, message = "key and value required"} }
		return true, secure_set(cast(^Host)user, ns, key, val)
	}, h)
	plug.register_method(reg, "secure_storage", "delete", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok := arg_str(args, "key")
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "key required"} }
		return true, secure_delete(cast(^Host)user, ns, key)
	}, h)

	// file_picker
	plug.register_method(reg, "file_picker", "open", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		res, err := pick_files(cast(^Host)user, arg_bool(args, "multiple", false), al)
		if err.kind != .None { return nil, err }
		arr := make([]plug.Value, len(res.paths), al)
		for p, i in res.paths { arr[i] = p }
		delete(res.paths, al)
		obj := make(map[string]plug.Value, 2, al)
		obj[strings.clone("cancelled", al)] = res.cancelled
		obj[strings.clone("paths", al)] = arr
		return obj, {}
	}, h)
	plug.register_method(reg, "file_picker", "save", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		sug, _ := arg_str(args, "suggested_name")
		p, ok, err := save_file(cast(^Host)user, sug, al)
		if err.kind != .None { return nil, err }
		if !ok { return nil, {} }
		return p, {}
	}, h)

	// ws (WebSockets)
	plug.register_method(reg, "ws", "connect", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "url") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "url required"} }
		id, err := ws_connect(cast(^Host)user, u)
		if err.kind != .None { return nil, err }
		return i64(id), {}
	}, h)
	plug.register_method(reg, "ws", "send", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		txt, ok := arg_str(args, "text")
		if id == 0 || !ok { return nil, plug.Error{kind = .Invalid_Args, message = "id and text required"} }
		return true, ws_send_text(cast(^Host)user, id, txt)
	}, h)
	plug.register_method(reg, "ws", "recv", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		if id == 0 { return nil, plug.Error{kind = .Invalid_Args, message = "id required"} }
		s, err := ws_recv(cast(^Host)user, id, al)
		if err.kind != .None { return nil, err }
		return s, {}
	}, h)
	plug.register_method(reg, "ws", "close", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		return true, ws_close(cast(^Host)user, id)
	}, h)
}
