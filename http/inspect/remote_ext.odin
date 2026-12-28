package http_inspect

// Remote Network extension: target-side snapshot provider for
// `chiib:inspect/remote` plus companion-side view adapter. The same
// `net_draw_tab` / `net_draw_settings` rendering code runs in both the in-app
// overlay and the DevTools Companion.

import "core:encoding/base64"
import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:sync"
import http "chiib:http"
import ins "chiib:inspect"
import remote "chiib:inspect/remote"
import ui "chiib:ui"
import wdg "chiib:widgets"

Remote_Header_Dto :: struct {
	name:  string `json:"name"`,
	value: string `json:"value"`,
}

Remote_Exchange_Dto :: struct {
	req_id:      u64                 `json:"req_id"`,
	state:       u8                  `json:"state"`,
	is_ws:       bool                `json:"is_ws,omitempty"`,
	method:      u8                  `json:"method,omitempty"`,
	url:         string              `json:"url"`,
	status:      int                 `json:"status,omitempty"`,
	status_text: string              `json:"status_text,omitempty"`,
	err:         u8                  `json:"err,omitempty"`,
	req_headers: []Remote_Header_Dto `json:"req_headers,omitempty"`,
	res_headers: []Remote_Header_Dto `json:"res_headers,omitempty"`,
	req_body:    string              `json:"req_body,omitempty"`,
	res_body:    string              `json:"res_body,omitempty"`,
	req_size:    int                 `json:"req_size,omitempty"`,
	res_size:    int                 `json:"res_size,omitempty"`,
	ws_sent:     int                 `json:"ws_sent,omitempty"`,
	ws_recv:     int                 `json:"ws_recv,omitempty"`,
	dns_us:      i64                 `json:"dns_us,omitempty"`,
	connect_us:  i64                 `json:"connect_us,omitempty"`,
	ttfb_us:     i64                 `json:"ttfb_us,omitempty"`,
	download_us: i64                 `json:"download_us,omitempty"`,
	total_us:    i64                 `json:"total_us,omitempty"`,
	started_ms:  i64                 `json:"started_ms,omitempty"`,
	has_details: bool                `json:"has_details,omitempty"`,
}

Remote_Config_Dto :: struct {
	retain_details: bool `json:"retain_details"`,
	max_entries:    int  `json:"max_entries,omitempty"`,
	max_body_bytes: int  `json:"max_body_bytes,omitempty"`,
}

Remote_Network_Snapshot :: struct {
	config:  Remote_Config_Dto     `json:"config"`,
	entries: []Remote_Exchange_Dto `json:"entries,omitempty"`,
}

@(private = "file")
encode_headers :: proc(hdrs: []http.Header, allocator: mem.Allocator) -> []Remote_Header_Dto {
	if len(hdrs) == 0 { return nil }
	out := make([]Remote_Header_Dto, len(hdrs), allocator)
	for h, i in hdrs {
		out[i] = Remote_Header_Dto{name = h.name, value = h.value}
	}
	return out
}

@(private = "file")
build_snapshot_json :: proc(ni: ^Network_Inspector, allocator: mem.Allocator) -> (string, bool) {
	if ni == nil { return "", false }
	net_on_frame(0, ni)
	out := Remote_Network_Snapshot{
		config = Remote_Config_Dto{
			retain_details = ni.cfg.retain_details,
			max_entries    = ni.cfg.max_entries,
			max_body_bytes = ni.cfg.max_body_bytes,
		},
		entries = make([]Remote_Exchange_Dto, len(ni.entries), allocator),
	}
	for &ex, i in ni.entries {
		req_b64 := len(ex.req_body) > 0 ? base64.encode(ex.req_body, allocator = allocator) : ""
		res_b64 := len(ex.res_body) > 0 ? base64.encode(ex.res_body, allocator = allocator) : ""
		out.entries[i] = Remote_Exchange_Dto{
			req_id      = ex.req_id,
			state       = u8(ex.state),
			is_ws       = ex.is_ws,
			method      = u8(ex.method),
			url         = ex.url,
			status      = ex.status,
			status_text = ex.status_text,
			err         = u8(ex.err),
			req_headers = encode_headers(ex.req_headers[:], allocator),
			res_headers = encode_headers(ex.res_headers[:], allocator),
			req_body    = req_b64,
			res_body    = res_b64,
			req_size    = ex.req_size,
			res_size    = ex.res_size,
			ws_sent     = ex.ws_sent,
			ws_recv     = ex.ws_recv,
			dns_us      = ex.timings.dns_us,
			connect_us  = ex.timings.connect_us,
			ttfb_us     = ex.timings.ttfb_us,
			download_us = ex.timings.download_us,
			total_us    = ex.timings.total_us,
			started_ms  = ex.started_ms,
			has_details = ex.has_details,
		}
	}
	bytes, err := json.marshal(out, {}, allocator)
	if err != nil { return "", false }
	return string(bytes), true
}

@(private = "file")
net_remote_handler :: proc(cmd, arg: string, user: rawptr, allocator: mem.Allocator) -> (string, bool) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return "", false }
	switch cmd {
	case "", "snapshot":
		return build_snapshot_json(ni, allocator)
	case "clear":
		net_on_clear(ni)
		return build_snapshot_json(ni, allocator)
	case "config":
		cfg: Remote_Config_Dto
		if uerr := json.unmarshal(transmute([]u8)arg, &cfg, allocator = context.temp_allocator); uerr == nil {
			sync.mutex_lock(&ni.mu)
			ni.cfg.retain_details = cfg.retain_details
			if cfg.max_entries > 0 { ni.cfg.max_entries = cfg.max_entries }
			if cfg.max_body_bytes > 0 { ni.cfg.max_body_bytes = cfg.max_body_bytes }
			sync.mutex_unlock(&ni.mu)
		}
		return build_snapshot_json(ni, allocator)
	}
	return "", false
}

// attach_remote hooks an http.Client to a remote inspector Server and
// advertises the Network extension ("net") for companions.
attach_remote :: proc(
	client: ^http.Client,
	srv: ^remote.Server,
	cfg: Network_Config = {retain_details = true, max_entries = 250, max_body_bytes = 64 * 1024},
	allocator := context.allocator,
) -> ^Network_Inspector {
	if client == nil || srv == nil { return nil }
	ni := new(Network_Inspector, allocator)
	ni.allocator = allocator
	ni.client = client
	ni.cfg = cfg
	if ni.cfg.max_entries <= 0 { ni.cfg.max_entries = 250 }
	if ni.cfg.max_body_bytes <= 0 { ni.cfg.max_body_bytes = 64 * 1024 }
	ni.inbox = make([dynamic]Pending_Event, 0, 16, allocator)
	ni.entries = make([dynamic]Exchange, 0, 64, allocator)
	http.client_set_observer(client, net_observer_cb, ni)
	remote.server_register_ext(srv, "net", net_remote_handler, ni)
	remote.server_register_ext_info(srv, {
		id          = NETWORK_EXT_ID,
		name        = "Network",
		tab_label   = "Net",
		tab_tooltip = "Network Requests (HTTP / WebSocket)",
		icon        = u8(ins.Icon_Kind.Tab_Network),
	}, allocator)
	return ni
}

// attach_remote_bridge registers an existing local Network_Inspector with a
// remote inspector Server (e.g. chiib-hot's built-in server) so companions can
// show the same Network tab for hot-reloaded apps.
attach_remote_bridge :: proc(ni: ^Network_Inspector, srv: ^remote.Server) {
	if ni == nil || srv == nil { return }
	remote.server_register_ext(srv, "net", net_remote_handler, ni)
	remote.server_register_ext_info(srv, {
		id          = NETWORK_EXT_ID,
		name        = "Network",
		tab_label   = "Net",
		tab_tooltip = "Network Requests (HTTP / WebSocket)",
		icon        = u8(ins.Icon_Kind.Tab_Network),
	})
}

// detach_remote_bridge unregisters a remote bridge without freeing `ni`.
detach_remote_bridge :: proc(srv: ^remote.Server) {
	if srv == nil { return }
	remote.server_unregister_ext(srv, "net")
	remote.server_unregister_ext_info(srv, NETWORK_EXT_ID)
}

// detach_remote unregisters and frees a bridge created by `attach_remote`.
detach_remote :: proc(ni: ^Network_Inspector, srv: ^remote.Server) {
	if ni == nil { return }
	if srv != nil {
		remote.server_unregister_ext(srv, "net")
		remote.server_unregister_ext_info(srv, NETWORK_EXT_ID)
	}
	net_on_destroy(ni)
}

// --- Companion-side view adapter -------------------------------------------

network_view_init :: proc(ni: ^Network_Inspector, allocator := context.allocator) {
	if ni == nil { return }
	ni^ = {}
	ni.allocator = allocator
	ni.remote_mode = true
	ni.cfg = Network_Config{retain_details = true, max_entries = 250, max_body_bytes = 64 * 1024}
	ni.inbox = make([dynamic]Pending_Event, 0, 4, allocator)
	ni.entries = make([dynamic]Exchange, 0, 32, allocator)
}

network_view_destroy :: proc(ni: ^Network_Inspector) {
	if ni == nil { return }
	al := ni.allocator.procedure != nil ? ni.allocator : context.allocator
	for &ex in ni.entries { free_exchange(&ex, al) }
	delete(ni.entries)
	for &pe in ni.inbox { free_pending(&pe, al) }
	delete(ni.inbox)
	delete(ni.search.text)
	ni^ = {}
}

network_view_set_hooks :: proc(
	ni: ^Network_Inspector,
	user: rawptr,
	clear_proc: proc(user: rawptr),
	config_proc: proc(user: rawptr, retain_details: bool, max_entries: int),
) {
	if ni == nil { return }
	ni.remote_mode = true
	ni.remote_user = user
	ni.remote_clear = clear_proc
	ni.remote_config = config_proc
}

network_view_apply_json :: proc(ni: ^Network_Inspector, src: string, allocator := context.allocator) -> bool {
	if ni == nil || len(src) == 0 { return false }
	dto: Remote_Network_Snapshot
	if uerr := json.unmarshal(transmute([]u8)src, &dto, allocator = context.temp_allocator); uerr != nil { return false }
	al := ni.allocator.procedure != nil ? ni.allocator : allocator
	for &ex in ni.entries { free_exchange(&ex, al) }
	clear(&ni.entries)
	ni.cfg.retain_details = dto.config.retain_details
	if max_entries := dto.config.max_entries; max_entries > 0 { ni.cfg.max_entries = max_entries }
	if max_body := dto.config.max_body_bytes; max_body > 0 { ni.cfg.max_body_bytes = max_body }
	for e in dto.entries {
		ex := Exchange{
			req_id       = e.req_id,
			state        = Exchange_Status(e.state),
			is_ws        = e.is_ws,
			method       = http.Method(e.method),
			url          = strings.clone(e.url, al),
			status       = e.status,
			status_text  = len(e.status_text) > 0 ? strings.clone(e.status_text, al) : "",
			err          = http.Error(e.err),
			req_size     = e.req_size,
			res_size     = e.res_size,
			ws_sent      = e.ws_sent,
			ws_recv      = e.ws_recv,
			timings      = http.Timings{dns_us = e.dns_us, connect_us = e.connect_us, ttfb_us = e.ttfb_us, download_us = e.download_us, total_us = e.total_us},
			started_ms   = e.started_ms,
			has_details  = e.has_details,
		}
		if len(e.req_headers) > 0 {
			ex.req_headers = make([dynamic]http.Header, 0, len(e.req_headers), al)
			for h in e.req_headers { http.header_add(&ex.req_headers, h.name, h.value) }
		}
		if len(e.res_headers) > 0 {
			ex.res_headers = make([dynamic]http.Header, 0, len(e.res_headers), al)
			for h in e.res_headers { http.header_add(&ex.res_headers, h.name, h.value) }
		}
		if len(e.req_body) > 0 {
			if raw, derr := base64.decode(e.req_body, allocator = al); derr == nil { ex.req_body = raw }
		}
		if len(e.res_body) > 0 {
			if raw, derr := base64.decode(e.res_body, allocator = al); derr == nil { ex.res_body = raw }
		}
		append(&ni.entries, ex)
	}
	return true
}

network_view_draw :: proc(ctx: ^ui.Context, key: u64, ni: ^Network_Inspector) {
	net_draw_tab(ctx, key, ni)
}

network_view_settings :: proc(ctx: ^ui.Context, key: u64, ni: ^Network_Inspector) {
	net_draw_settings(ctx, key, ni)
}

network_view_badge :: proc(ni: ^Network_Inspector) -> (int, ui.Packed_Color) {
	return net_badge(ni)
}
