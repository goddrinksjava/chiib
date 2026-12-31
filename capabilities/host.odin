package capabilities

import "core:mem"
import "core:strings"
import "core:sync"
import http "chiib:http"
import plug "chiib:plugin"

// Host_Hooks lets platform hosts (Android `ChiibBridge`, Wayland `Shell`, or
// headless unit tests) plug in native OS implementations without pulling
// platform/JNI dependencies into `chiib:capabilities`.
Host_Hooks :: struct {
	user: rawptr,

	clipboard_get: proc(user: rawptr, al: mem.Allocator) -> (string, plug.Error),
	clipboard_set: proc(user: rawptr, text: string) -> plug.Error,

	open_url:          proc(user: rawptr, url: string) -> plug.Error,
	open_app_settings: proc(user: rawptr) -> plug.Error,
	share_text:        proc(user: rawptr, text, title: string) -> plug.Error,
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

	pick_launch:            proc(user: rawptr, h: ^Host, id: Pick_Request_Id, kind: Pick_Kind, opts: Pick_Options) -> plug.Error,
	uri_open_fd:            proc(user: rawptr, uri: string, mode: Uri_Mode) -> (i32, plug.Error),
	uri_stat:               proc(user: rawptr, uri: string, al: mem.Allocator) -> (Uri_Stat, plug.Error),
	uri_list_dir:           proc(user: rawptr, tree_uri: string, al: mem.Allocator) -> ([]Uri_Entry, plug.Error),
	uri_create_file:        proc(user: rawptr, tree_uri, name, mime_type: string, al: mem.Allocator) -> (string, plug.Error),
	uri_create_dir:         proc(user: rawptr, tree_uri, name: string, al: mem.Allocator) -> (string, plug.Error),
	uri_delete:             proc(user: rawptr, uri: string) -> plug.Error,
	uri_persist_permission: proc(user: rawptr, uri: string, mode: Uri_Mode) -> plug.Error,

	device_info: proc(user: rawptr, al: mem.Allocator) -> Device_Info,

	connectivity_query:       proc(user: rawptr) -> Connectivity_State,
	connectivity_watch_start: proc(user: rawptr, h: ^Host),
	connectivity_watch_stop:  proc(user: rawptr, h: ^Host),

	job_schedule:     proc(user: rawptr, spec: Job_Spec) -> plug.Error,
	job_cancel:       proc(user: rawptr, id: string) -> plug.Error,
	job_cancel_all:   proc(user: rawptr) -> plug.Error,
	job_is_scheduled: proc(user: rawptr, id: string) -> (bool, plug.Error),

	media_play:  proc(user: rawptr, uri: string) -> plug.Error,
	media_stop:  proc(user: rawptr) -> plug.Error,
	camera_pick: proc(user: rawptr, capture: bool, al: mem.Allocator) -> (string, plug.Error),
	location_get: proc(user: rawptr) -> (Location_Fix, plug.Error),
}

// Host owns runtime state for standard native capabilities (WebSockets,
// fallback secure storage path, optional HTTP client, and platform hooks).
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

	pick_mu:      sync.Mutex,
	pick_next_id: Pick_Request_Id,
	pick_done:    [dynamic]Pick_Result,
	on_wake:      proc(user: rawptr),
	wake_user:    rawptr,

	conn_mu:        sync.Mutex,
	conn_state:     Connectivity_State,
	conn_has_state: bool,
	conn_dirty:     bool,
	conn_watching:  bool,
	conn_next_sub:  Connectivity_Sub,
	conn_subs:      [dynamic]Connectivity_Entry,
}

// Host_Config configures `host_init`.
Host_Config :: struct {
	hooks:       Host_Hooks,
	app_version: string,
	secure_dir:  string,      // optional override for desktop fallback secure store
	http_client: ^http.Client, // optional shared HTTP client for WebSockets
	on_wake:     proc(user: rawptr),
	wake_user:   rawptr,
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
	h.pick_next_id = 1
	h.pick_done = make([dynamic]Pick_Result, 0, 4, allocator)
	h.on_wake = cfg.on_wake
	h.wake_user = cfg.wake_user
	h.conn_next_sub = 1
	h.conn_subs = make([dynamic]Connectivity_Entry, 0, 4, allocator)
}

// host_destroy closes any open WebSockets and frees resources owned by `h`.
host_destroy :: proc(h: ^Host) {
	if h == nil { return }
	stop_conn := false
	sync.mutex_lock(&h.conn_mu)
	if h.conn_watching {
		h.conn_watching = false
		stop_conn = true
	}
	delete(h.conn_subs)
	sync.mutex_unlock(&h.conn_mu)
	if stop_conn && h.hooks.connectivity_watch_stop != nil {
		h.hooks.connectivity_watch_stop(h.hooks.user, h)
	}

	sync.mutex_lock(&h.ws_mu)
	for _, ws in h.ws_conns {
		if ws != nil {
			http.ws_close(ws)
			free(ws, h.allocator)
		}
	}
	delete(h.ws_conns)
	sync.mutex_unlock(&h.ws_mu)

	sync.mutex_lock(&h.pick_mu)
	for &r in h.pick_done {
		pick_result_destroy(&r)
	}
	delete(h.pick_done)
	sync.mutex_unlock(&h.pick_mu)

	if h.own_http_client && h.http_client != nil {
		http.client_destroy(h.http_client)
		free(h.http_client, h.allocator)
	}
	delete(h.app_version, h.allocator)
	delete(h.secure_dir, h.allocator)
	h^ = {}
}
