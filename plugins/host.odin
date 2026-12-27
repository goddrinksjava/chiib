package plugins

import "core:mem"
import "core:strings"
import "core:sync"
import http "chiib:http"
import plug "chiib:plugin"

// Host_Hooks lets platform hosts (Android `ChiibBridge`, Wayland `Shell`, or
// headless unit tests) plug in native OS implementations without pulling
// platform/JNI dependencies into `chiib:plugins`.
Host_Hooks :: struct {
	user: rawptr,

	clipboard_get: proc(user: rawptr, al: mem.Allocator) -> (string, plug.Error),
	clipboard_set: proc(user: rawptr, text: string) -> plug.Error,

	open_url:       proc(user: rawptr, url: string) -> plug.Error,
	share_text:     proc(user: rawptr, text, title: string) -> plug.Error,
	start_activity: proc(user: rawptr, spec: Intent_Spec) -> plug.Error,

	permission_check:   proc(user: rawptr, p: Permission) -> Permission_Status,
	permission_request: proc(user: rawptr, p: Permission) -> Permission_Status,

	haptics_impact:  proc(user: rawptr, kind: Haptic_Kind) -> plug.Error,
	haptics_vibrate: proc(user: rawptr, ms: i32) -> plug.Error,

	notification_show:   proc(user: rawptr, spec: Notification_Spec) -> plug.Error,
	notification_cancel: proc(user: rawptr, id: string) -> plug.Error,

	biometrics_available:    proc(user: rawptr) -> bool,
	biometrics_authenticate: proc(user: rawptr, reason: string) -> (bool, plug.Error),

	secure_get:    proc(user: rawptr, ns, key: string, al: mem.Allocator) -> (string, bool, plug.Error),
	secure_set:    proc(user: rawptr, ns, key, val: string) -> plug.Error,
	secure_delete: proc(user: rawptr, ns, key: string) -> plug.Error,

	pick_files: proc(user: rawptr, multi: bool, al: mem.Allocator) -> (File_Pick_Result, plug.Error),
	save_file:  proc(user: rawptr, suggested_name: string, al: mem.Allocator) -> (string, bool, plug.Error),

	device_info: proc(user: rawptr, al: mem.Allocator) -> Device_Info,

	media_play:  proc(user: rawptr, uri: string) -> plug.Error,
	media_stop:  proc(user: rawptr) -> plug.Error,
	camera_pick: proc(user: rawptr, capture: bool, al: mem.Allocator) -> (string, plug.Error),
	location_get: proc(user: rawptr) -> (Location_Fix, plug.Error),
}

// Host owns runtime state for standard native plugins (WebSockets, fallback
// secure storage path, optional HTTP client, and platform hooks).
Host :: struct {
	allocator:       mem.Allocator,
	hooks:           Host_Hooks,
	app_version:     string,
	secure_dir:      string,
	http_client:     ^http.Client,
	own_http_client: bool,

	ws_mu:      sync.Mutex,
	ws_next_id: u64,
	ws_conns:   map[Ws_Handle]^http.Websocket,
}

// Host_Config configures `host_init`.
Host_Config :: struct {
	hooks:       Host_Hooks,
	app_version: string,
	secure_dir:  string,      // optional override for desktop fallback secure store
	http_client: ^http.Client, // optional shared HTTP client for WebSockets
}

// host_init initializes `h` with `cfg`. Free with `host_destroy`.
host_init :: proc(h: ^Host, cfg: Host_Config = {}, allocator := context.allocator) {
	h^ = {}
	h.allocator = allocator
	h.hooks = cfg.hooks
	h.app_version = strings.clone(len(cfg.app_version) > 0 ? cfg.app_version : "0.1.0", allocator)
	if len(cfg.secure_dir) > 0 {
		h.secure_dir = strings.clone(cfg.secure_dir, allocator)
	}
	h.http_client = cfg.http_client
	h.ws_next_id = 1
	h.ws_conns = make(map[Ws_Handle]^http.Websocket, 4, allocator)
}

// host_destroy closes any open WebSockets and frees resources owned by `h`.
host_destroy :: proc(h: ^Host) {
	if h == nil { return }
	sync.mutex_lock(&h.ws_mu)
	for _, ws in h.ws_conns {
		if ws != nil {
			http.ws_close(ws)
			free(ws, h.allocator)
		}
	}
	delete(h.ws_conns)
	sync.mutex_unlock(&h.ws_mu)

	if h.own_http_client && h.http_client != nil {
		http.client_destroy(h.http_client)
		free(h.http_client, h.allocator)
	}
	delete(h.app_version, h.allocator)
	delete(h.secure_dir, h.allocator)
	h^ = {}
}

// register_all registers all Tier 1, Tier 2, and Tier 3 native plugin channels
// onto `reg` backed by `h`.
register_all :: proc(reg: ^plug.Registry, h: ^Host) {
	if reg == nil || h == nil { return }
	register_tier1(reg, h)
	register_tier2_3(reg, h)
}
