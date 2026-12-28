package http_inspect

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import "core:sync"
import http "chiib:http"
import ins "chiib:inspect"
import ui "chiib:ui"
import wdg "chiib:widgets"
import t "chiib:text"

// NETWORK_EXT_ID is the stable inspector extension identifier used for Log_Ref jumps.
NETWORK_EXT_ID :: u64(0x4E455457_4F524B01)

// Exchange_Status tracks the lifecycle state of a recorded HTTP/WS exchange.
Exchange_Status :: enum u8 {
	Pending,
	Done,
	Error,
	Ws_Open,
	Ws_Closed,
}

// Exchange stores one recorded HTTP request/response or WebSocket session.
Exchange :: struct {
	req_id:       u64,
	state:        Exchange_Status,
	is_ws:        bool,
	method:       http.Method,
	url:          string,
	status:       int,
	status_text:  string,
	err:          http.Error,
	req_headers:  [dynamic]http.Header,
	res_headers:  [dynamic]http.Header,
	req_body:     []u8,
	res_body:     []u8,
	req_size:     int,
	res_size:     int,
	ws_sent:      int,
	ws_recv:      int,
	timings:      http.Timings,
	started_ms:   i64,
	has_details:  bool, // false if recorded while retain_details was OFF
}

// Detail_Tab selects the active sub-tab in the Network detail drawer.
Detail_Tab :: enum i32 {
	Headers  = 0,
	Payload  = 1,
	Response = 2,
	Timing   = 3,
}

// Status_Filter filters the Network request table.
Status_Filter :: enum u8 {
	All,
	Ok_2xx,
	Err_4xx_5xx,
	Ws,
}

// Network_Config controls retention and memory budgets (editable in Inspector Settings).
Network_Config :: struct {
	retain_details: bool, // when false: zero headers/bodies retained; only simple 1-line logs emit
	max_entries:    int,  // default 250
	max_body_bytes: int,  // per-body preview cap, default 64 KiB
}

@(private = "package")
Pending_Event :: struct {
	kind:        http.Event_Kind,
	req_id:      u64,
	timestamp_ms: i64,
	method:      http.Method,
	url:         string,
	status:      int,
	status_text: string,
	err:         http.Error,
	timings:     http.Timings,
	req_size:    int,
	res_size:    int,
	req_headers: [dynamic]http.Header,
	res_headers: [dynamic]http.Header,
	req_body:    []u8,
	res_body:    []u8,
	has_details: bool,
}

// Network_Inspector bridges `http.Client` events to an `inspect.Controller` tab,
// Settings section, and cross-linked Logs entries.
Network_Inspector :: struct {
	allocator:     mem.Allocator,
	client:        ^http.Client,
	ctrl:          ^ins.Controller,
	cfg:           Network_Config,
	mu:            sync.Mutex,
	inbox:         [dynamic]Pending_Event,
	entries:       [dynamic]Exchange,
	selected_id:   u64,
	detail_tab:    Detail_Tab,
	status_filter: Status_Filter,
	search:        wdg.Text_Input_State,
	list_scroll:   ui.Scroll_State,
	detail_scroll: ui.Scroll_State,

	// Remote-view hooks (companion renders from snapshots via RPC).
	remote_mode:   bool,
	remote_user:   rawptr,
	remote_clear:  proc(user: rawptr),
	remote_config: proc(user: rawptr, retain_details: bool, max_entries: int),
}

@(private = "package")
free_headers :: proc(hdrs: ^[dynamic]http.Header, al: mem.Allocator) {
	for h in hdrs {
		if len(h.name) > 0 { delete(h.name, al) }
		if len(h.value) > 0 { delete(h.value, al) }
	}
	delete(hdrs^)
}

@(private = "package")
free_exchange :: proc(ex: ^Exchange, al: mem.Allocator) {
	if len(ex.url) > 0 { delete(ex.url, al) }
	if len(ex.status_text) > 0 { delete(ex.status_text, al) }
	free_headers(&ex.req_headers, al)
	free_headers(&ex.res_headers, al)
	if len(ex.req_body) > 0 { delete(ex.req_body, al) }
	if len(ex.res_body) > 0 { delete(ex.res_body, al) }
	ex^ = {}
}

@(private = "package")
free_pending :: proc(pe: ^Pending_Event, al: mem.Allocator) {
	if len(pe.url) > 0 { delete(pe.url, al) }
	if len(pe.status_text) > 0 { delete(pe.status_text, al) }
	free_headers(&pe.req_headers, al)
	free_headers(&pe.res_headers, al)
	if len(pe.req_body) > 0 { delete(pe.req_body, al) }
	if len(pe.res_body) > 0 { delete(pe.res_body, al) }
	pe^ = {}
}

// attach hooks `client.observer` and registers the "Net" extension on `ctrl`.
// The returned `Network_Inspector` is owned by the extension and freed automatically
// when unregistered (including on `chiib-hot` reload via `owner_gen`) or `inspect_destroy`.
attach :: proc(
	client: ^http.Client,
	ctrl: ^ins.Controller,
	cfg: Network_Config = {retain_details = true, max_entries = 250, max_body_bytes = 64 * 1024},
	owner_gen: u64 = 0,
	allocator := context.allocator,
) -> ^Network_Inspector {
	if client == nil || ctrl == nil { return nil }
	ni := new(Network_Inspector, allocator)
	ni.allocator = allocator
	ni.client = client
	ni.ctrl = ctrl
	ni.cfg = cfg
	if ni.cfg.max_entries <= 0 { ni.cfg.max_entries = 250 }
	if ni.cfg.max_body_bytes <= 0 { ni.cfg.max_body_bytes = 64 * 1024 }
	ni.inbox = make([dynamic]Pending_Event, 0, 16, allocator)
	ni.entries = make([dynamic]Exchange, 0, 64, allocator)

	http.client_set_observer(client, net_observer_cb, ni)

	ins.inspect_register_extension(ctrl, ins.Extension{
		id            = NETWORK_EXT_ID,
		name          = "Network",
		user          = ni,
		owner_gen     = owner_gen,
		tab           = ins.Extension_Tab{
			label    = "Net",
			tooltip  = "Network Requests (HTTP / WebSocket)",
			icon     = .Tab_Network,
			draw     = net_draw_tab,
			on_focus = net_on_focus,
			badge    = net_badge,
		},
		draw_settings = net_draw_settings,
		on_frame      = net_on_frame,
		on_clear      = net_on_clear,
		on_destroy    = net_on_destroy,
	})
	return ni
}

// detach unregisters the Network extension from `ni.ctrl` (which invokes `on_destroy`).
detach :: proc(ni: ^Network_Inspector) {
	if ni == nil || ni.ctrl == nil { return }
	ins.inspect_unregister_extension(ni.ctrl, NETWORK_EXT_ID)
}

@(private = "package")
net_observer_cb :: proc(ev: ^http.Event, user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil || ev == nil { return }

	// Always emit a concise 1-line structured log (with Log_Ref) on terminal events.
	if ni.ctrl != nil {
		ref := wdg.Log_Ref{ext_id = NETWORK_EXT_ID, item_id = ev.req_id}
		switch ev.kind {
		case .Request_Start:
			// Keep Logs clean: log on completion or error.
		case .Request_Done:
			lvl := ev.status >= 500 ? log.Level.Error : (ev.status >= 400 ? log.Level.Warning : log.Level.Info)
			ms := f64(ev.timings.total_us) / 1000.0
			msg := fmt.tprintf("%s %s -> %d (%.1f ms, %d B)", http.method_string(ev.method), ev.url, ev.status, ms, len(ev.res_body))
			ins.inspect_log_push(ni.ctrl, lvl, "http", msg, "", ref)
		case .Request_Error:
			msg := fmt.tprintf("%s %s -> ERROR: %s", http.method_string(ev.method), ev.url, http.error_string(ev.err))
			ins.inspect_log_push(ni.ctrl, .Error, "http", msg, "", ref)
		case .Ws_Open:
			ins.inspect_log_push(ni.ctrl, .Info, "ws", fmt.tprintf("WS OPEN %s", ev.url), "", ref)
		case .Ws_Close:
			ins.inspect_log_push(ni.ctrl, .Info, "ws", fmt.tprintf("WS CLOSE %s", ev.url), "", ref)
		case .Ws_Send, .Ws_Recv:
		}
	}

	// Enqueue for UI thread drain.
	sync.mutex_lock(&ni.mu)
	defer sync.mutex_unlock(&ni.mu)
	al := ni.allocator
	retain := ni.cfg.retain_details
	cap_b := ni.cfg.max_body_bytes

	pe := Pending_Event{
		kind         = ev.kind,
		req_id       = ev.req_id,
		timestamp_ms = ev.timestamp_ms,
		method       = ev.method,
		url          = len(ev.url) > 0 ? strings.clone(ev.url, al) : "",
		status       = ev.status,
		status_text  = len(ev.status_text) > 0 ? strings.clone(ev.status_text, al) : "",
		err          = ev.err,
		timings      = ev.timings,
		req_size     = len(ev.req_body),
		res_size     = len(ev.res_body),
		has_details  = retain,
	}
	if retain {
		if len(ev.req_headers) > 0 {
			pe.req_headers = make([dynamic]http.Header, 0, len(ev.req_headers), al)
			for h in ev.req_headers { http.header_add(&pe.req_headers, h.name, h.value) }
		}
		if len(ev.res_headers) > 0 {
			pe.res_headers = make([dynamic]http.Header, 0, len(ev.res_headers), al)
			for h in ev.res_headers { http.header_add(&pe.res_headers, h.name, h.value) }
		}
		if len(ev.req_body) > 0 {
			n := min(len(ev.req_body), cap_b)
			pe.req_body = make([]u8, n, al)
			copy(pe.req_body, ev.req_body[:n])
		}
		if len(ev.res_body) > 0 {
			n := min(len(ev.res_body), cap_b)
			pe.res_body = make([]u8, n, al)
			copy(pe.res_body, ev.res_body[:n])
		}
	}
	append(&ni.inbox, pe)
}

@(private = "file")
find_exchange :: proc(ni: ^Network_Inspector, req_id: u64) -> ^Exchange {
	for i := len(ni.entries) - 1; i >= 0; i -= 1 {
		if ni.entries[i].req_id == req_id {
			return &ni.entries[i]
		}
	}
	return nil
}

@(private = "package")
net_on_frame :: proc(now_ms: i64, user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }

	sync.mutex_lock(&ni.mu)
	if len(ni.inbox) == 0 {
		sync.mutex_unlock(&ni.mu)
		return
	}
	// Swap out inbox quickly under lock.
	batch := make([dynamic]Pending_Event, 0, len(ni.inbox), context.temp_allocator)
	for pe in ni.inbox { append(&batch, pe) }
	clear(&ni.inbox)
	sync.mutex_unlock(&ni.mu)

	al := ni.allocator
	for &pe in batch {
		ex := find_exchange(ni, pe.req_id)
		switch pe.kind {
		case .Request_Start:
			if ni.cfg.max_entries > 0 && len(ni.entries) >= ni.cfg.max_entries {
				free_exchange(&ni.entries[0], al)
				ordered_remove(&ni.entries, 0)
			}
			append(&ni.entries, Exchange{
				req_id      = pe.req_id,
				state       = .Pending,
				method      = pe.method,
				url         = pe.url,
				req_headers = pe.req_headers,
				req_body    = pe.req_body,
				req_size    = pe.req_size,
				started_ms  = pe.timestamp_ms,
				has_details = pe.has_details,
			})
			pe.url = ""; pe.req_headers = nil; pe.req_body = nil
		case .Request_Done:
			if ex == nil {
				if ni.cfg.max_entries > 0 && len(ni.entries) >= ni.cfg.max_entries {
					free_exchange(&ni.entries[0], al)
					ordered_remove(&ni.entries, 0)
				}
				append(&ni.entries, Exchange{req_id = pe.req_id, started_ms = pe.timestamp_ms})
				ex = &ni.entries[len(ni.entries) - 1]
			}
			ex.state = .Done
			ex.method = pe.method
			if len(pe.url) > 0 {
				if len(ex.url) > 0 { delete(ex.url, al) }
				ex.url = pe.url; pe.url = ""
			}
			ex.status = pe.status
			if len(ex.status_text) > 0 { delete(ex.status_text, al) }
			ex.status_text = pe.status_text; pe.status_text = ""
			ex.timings = pe.timings
			ex.res_size = pe.res_size
			if pe.has_details {
				ex.has_details = true
				free_headers(&ex.res_headers, al)
				ex.res_headers = pe.res_headers; pe.res_headers = nil
				if len(ex.res_body) > 0 { delete(ex.res_body, al) }
				ex.res_body = pe.res_body; pe.res_body = nil
			}
		case .Request_Error:
			if ex == nil {
				append(&ni.entries, Exchange{req_id = pe.req_id, started_ms = pe.timestamp_ms})
				ex = &ni.entries[len(ni.entries) - 1]
			}
			ex.state = .Error
			ex.method = pe.method
			ex.err = pe.err
			ex.timings = pe.timings
			if len(pe.url) > 0 {
				if len(ex.url) > 0 { delete(ex.url, al) }
				ex.url = pe.url; pe.url = ""
			}
		case .Ws_Open:
			append(&ni.entries, Exchange{
				req_id     = pe.req_id,
				state      = .Ws_Open,
				is_ws      = true,
				method     = .Get,
				url        = pe.url,
				status     = 101,
				timings    = pe.timings,
				started_ms = pe.timestamp_ms,
			})
			pe.url = ""
		case .Ws_Send:
			if ex != nil { ex.ws_sent += 1 }
		case .Ws_Recv:
			if ex != nil { ex.ws_recv += 1 }
		case .Ws_Close:
			if ex != nil { ex.state = .Ws_Closed }
		}
		free_pending(&pe, al)
	}
}

@(private = "file")
net_on_focus :: proc(item_id: u64, user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }
	ni.selected_id = item_id
}

@(private = "package")
net_badge :: proc(user: rawptr) -> (int, ui.Packed_Color) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return 0, 0 }
	errs := 0
	pending := 0
	for &ex in ni.entries {
		if ex.state == .Error || ex.status >= 400 { errs += 1 }
		if ex.state == .Pending { pending += 1 }
	}
	if errs > 0 { return errs, ui.pack_srgb8(235, 87, 87, 255) }
	if pending > 0 { return pending, ui.pack_srgb8(90, 165, 255, 255) }
	return 0, 0
}

@(private = "package")
net_on_clear :: proc(user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }
	al := ni.allocator
	for &ex in ni.entries { free_exchange(&ex, al) }
	clear(&ni.entries)
	ni.selected_id = 0
}

@(private = "package")
net_on_destroy :: proc(user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }
	if ni.client != nil && ni.client.observer_user == ni {
		http.client_set_observer(ni.client, nil, nil)
	}
	sync.mutex_lock(&ni.mu)
	for &pe in ni.inbox { free_pending(&pe, ni.allocator) }
	delete(ni.inbox)
	sync.mutex_unlock(&ni.mu)
	for &ex in ni.entries { free_exchange(&ex, ni.allocator) }
	delete(ni.entries)
	delete(ni.search.text)
	free(ni, ni.allocator)
}

// --- Settings popover section -----------------------------------------------

@(private = "file")
net_pill :: proc(ctx: ^ui.Context, key: u64, label: string, active: bool) -> bool {
	theme := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	bg := active ? wdg.with_alpha(theme.colors.accent, 42) : (sig.hovering ? wdg.with_alpha(theme.colors.on_surface, 16) : theme.colors.field)
	bdr := active ? theme.colors.accent : theme.colors.border
	fg := active ? theme.colors.on_surface : theme.colors.on_surface_dim
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fit(),
		height    = ui.sizing_fixed(ui.dp(ctx, 20)),
		pad       = ui.dp_inset(ctx, 6, 0, 6, 0),
		bg        = bg,
		border    = bdr,
		border_w  = 1,
		radius    = ui.dp(ctx, 4),
		clickable = true,
		cross     = .Center,
	}) {
		_ = ui.label(ctx, label, ui.Options{
			font       = theme.fonts.body,
			font_size  = ui.dp(ctx, 10),
			text_color = fg,
			wrap       = .None,
			no_select  = true,
			hit        = .Ignore,
		})
	}
	return sig.left_clicked
}

@(private = "package")
net_draw_settings :: proc(ctx: ^ui.Context, key: u64, user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }
	theme := wdg.current_theme(ctx)

	// Toggle full request/response retention vs simple 1-line logs only.
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
		wdg.settings_row_label(ctx, "Retain request details", "Store headers & bodies; when OFF only 1-line logs emit")
		if net_pill(ctx, ui.key_from(key, "ret"), ni.cfg.retain_details ? "ON" : "OFF", ni.cfg.retain_details) {
			sync.mutex_lock(&ni.mu)
			ni.cfg.retain_details = !ni.cfg.retain_details
			new_retain := ni.cfg.retain_details
			sync.mutex_unlock(&ni.mu)
			if ni.remote_mode && ni.remote_config != nil {
				ni.remote_config(ni.remote_user, new_retain, ni.cfg.max_entries)
			}
		}
	}

	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(1),
		bg     = wdg.with_alpha(theme.colors.border_raised, 140),
		hit    = .Ignore,
	})

	// Max retained request entries via wdg.segmented_control.
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
		wdg.settings_row_label(ctx, "History limit", "Maximum retained HTTP/WebSocket exchanges")
		hist_sel: i32 = ni.cfg.max_entries == 100 ? 0 : (ni.cfg.max_entries == 1000 ? 2 : 1)
		hist_items := [3]wdg.Segmented_Item{{label = "100"}, {label = "250"}, {label = "1000"}}
		if wdg.segmented_control(ctx, ui.key_from(key, "hist"), hist_items[:], &hist_sel) {
			caps := [3]int{100, 250, 1000}
			ni.cfg.max_entries = caps[clamp(int(hist_sel), 0, 2)]
			if ni.remote_mode && ni.remote_config != nil {
				ni.remote_config(ni.remote_user, ni.cfg.retain_details, ni.cfg.max_entries)
			}
		}
	}
}

// --- Network Tab UI ---------------------------------------------------------

@(private = "file")
format_bytes :: proc(buf: []u8, n: int) -> string {
	if n >= 1024 * 1024 { return fmt.bprintf(buf, "%.1fMB", f64(n) / (1024.0 * 1024.0)) }
	if n >= 1024 { return fmt.bprintf(buf, "%.1fKB", f64(n) / 1024.0) }
	return fmt.bprintf(buf, "%dB", n)
}

@(private = "file")
short_path :: proc(raw_url: string) -> string {
	if pu, err := http.url_parse(raw_url); err == .None {
		if len(pu.query) > 0 {
			return fmt.tprintf("%s?%s", pu.path, pu.query)
		}
		return pu.path
	}
	return raw_url
}

@(private = "file")
Timing_Bar_Draw :: struct {
	timings: http.Timings,
	colors:  [4]ui.Packed_Color, // dns, connect, ttfb, download
	bg:      ui.Packed_Color,
}

@(private = "file")
timing_bar_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Timing_Bar_Draw)user
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), {2, 2, 2, 2})
	tot := max(d.timings.total_us, 1)
	vals := [4]i64{d.timings.dns_us, d.timings.connect_us, d.timings.ttfb_us, d.timings.download_us}
	x: ui.Px = 0
	for v, i in vals {
		if v <= 0 { continue }
		w := max(vp.w * ui.Px(f32(f64(v) / f64(tot))), 1.5)
		if x + w > vp.w { w = max(vp.w - x, 0) }
		if w > 0 {
			ui.dl_rect(dl, {x, 0, w, vp.h}, ui.linear(d.colors[i]), {1, 1, 1, 1})
			x += w
		}
	}
}

@(private = "file")
Phase_Bar_Draw :: struct {
	start_frac: f32,
	dur_frac:   f32,
	color:      ui.Packed_Color,
	bg:         ui.Packed_Color,
}

@(private = "file")
phase_bar_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Phase_Bar_Draw)user
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), {2, 2, 2, 2})
	if d.dur_frac <= 0 { return }
	x := clamp(vp.w * ui.Px(d.start_frac), 0, vp.w)
	w := max(vp.w * ui.Px(d.dur_frac), 2.5)
	if x + w > vp.w { w = max(vp.w - x, 1) }
	ui.dl_rect(dl, {x, 0, w, vp.h}, ui.linear(d.color), {2, 2, 2, 2})
}

@(private = "file")
net_section_title :: proc(ctx: ^ui.Context, mono: t.Font_Id, title: string) {
	theme := wdg.current_theme(ctx)
	if ui.row_scope(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		pad    = ui.dp_inset(ctx, 0, 5, 0, 2),
		cross  = .Center,
	}) {
		_ = ui.label(ctx, title, ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 9.5),
			text_color = theme.colors.on_surface_faint,
			wrap       = .None,
			no_select  = true,
		})
	}
}

@(private = "package")
net_draw_tab :: proc(ctx: ^ui.Context, key: u64, user: rawptr) {
	ni := cast(^Network_Inspector)user
	if ni == nil { return }
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	pal := theme.colors.chart_palette

	// Pre-count buckets for filter badges.
	cnt_all := len(ni.entries)
	cnt_2xx, cnt_err, cnt_ws := 0, 0, 0
	for &ex in ni.entries {
		if ex.is_ws { cnt_ws += 1 }
		if ex.status >= 200 && ex.status < 300 { cnt_2xx += 1 }
		if ex.state == .Error || ex.status >= 400 { cnt_err += 1 }
	}

	// 1. Top row: Search input + dedicated Clear icon button (distinct from filters).
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5), cross = .Center}) {
		f_opts := wdg.text_input_default()
		f_opts.placeholder = "Filter URL or method…"
		_ = wdg.text_input(ctx, ui.key_from(key, "srch"), ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 24)),
		}, f_opts, &ni.search)
		_ = ui.box(ctx, ui.Options{
			width  = ui.sizing_fixed(1),
			height = ui.sizing_fixed(ui.dp(ctx, 16)),
			bg     = wdg.with_alpha(theme.colors.border_raised, 150),
			hit    = .Ignore,
		})
		if ins.icon_button(ctx, ui.key_from(key, "clr"), .Clear, "Clear network requests", false, theme.colors.error, cnt_all == 0, 24, ni.ctrl) {
			if ni.remote_mode && ni.remote_clear != nil {
				ni.remote_clear(ni.remote_user)
			} else {
				net_on_clear(ni)
			}
		}
	}

	// 2. Segmented status filter bar + total count.
	if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
		flt_sel := i32(ni.status_filter)
		flt_items := [4]wdg.Segmented_Item{
			{label = "All", count = cnt_all},
			{label = "2xx", dot_color = theme.colors.ok, count = cnt_2xx},
			{label = "Err", dot_color = theme.colors.error, count = cnt_err},
			{label = "WS",  dot_color = theme.colors.info, count = cnt_ws},
		}
		if wdg.segmented_control(ctx, ui.key_from(key, "flt_seg"), flt_items[:], &flt_sel) {
			ni.status_filter = Status_Filter(clamp(int(flt_sel), 0, 3))
		}
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
		_ = ui.label(ctx, fmt.aprintf("%d reqs", cnt_all, allocator = al), ui.Options{
			font       = mono,
			font_size  = ui.dp(ctx, 9.5),
			text_color = theme.colors.on_surface_faint,
			wrap       = .None,
			no_select  = true,
		})
	}

	if !ni.cfg.retain_details {
		if ui.row_scope(ctx, ui.Options{
			width    = ui.sizing_fill(1),
			height   = ui.sizing_fit(),
			bg       = wdg.with_alpha(theme.colors.warn, 28),
			border   = wdg.with_alpha(theme.colors.warn, 120),
			border_w = 1,
			radius   = ui.dp(ctx, 4),
			pad      = ui.dp_inset(ctx, 6, 3, 6, 3),
			cross    = .Center,
		}) {
			wdg.text(ctx, "Detail retention OFF (Settings) — headers & bodies not stored", .Caption)
		}
	}

	// Table column header strip.
	if ui.row_scope(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(ui.dp(ctx, 18)),
		pad    = ui.dp_inset(ctx, 6, 0, 6, 0),
		gap    = ui.dp(ctx, 6),
		cross  = .Center,
	}) {
		hdr_lbl :: proc(ctx: ^ui.Context, mono: t.Font_Id, col: ui.Packed_Color, text: string, w: ui.Sizing) {
			_ = ui.label(ctx, text, ui.Options{
				width      = w,
				font       = mono,
				font_size  = ui.dp(ctx, 9.5),
				text_color = col,
				wrap       = .None,
				no_select  = true,
				hit        = .Ignore,
			})
		}
		faint := theme.colors.on_surface_faint
		hdr_lbl(ctx, mono, faint, "ST", ui.sizing_fixed(ui.dp(ctx, 30)))
		hdr_lbl(ctx, mono, faint, "METH", ui.sizing_fixed(ui.dp(ctx, 36)))
		hdr_lbl(ctx, mono, faint, "PATH", ui.sizing_fill(1))
		hdr_lbl(ctx, mono, faint, "SIZE", ui.sizing_fixed(ui.dp(ctx, 44)))
		hdr_lbl(ctx, mono, faint, "TIME", ui.sizing_fixed(ui.dp(ctx, 42)))
		hdr_lbl(ctx, mono, faint, "PHASE", ui.sizing_fixed(ui.dp(ctx, 48)))
	}
	_ = ui.box(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fixed(1),
		bg     = wdg.with_alpha(theme.colors.border_raised, 120),
		hit    = .Ignore,
	})

	// 2. Request list (scrollable).
	q_low := len(ni.search.text) > 0 ? strings.to_lower(string(ni.search.text[:]), al) : ""
	list_sopts := ui.Scroll_Opts{
		key    = ui.key_from(key, "list_scr"),
		width  = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes   = {.Y},
	}
	lp := ui.scroll_begin(ctx, list_sopts, &ni.list_scroll)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}) {
		shown := 0
		for i := len(ni.entries) - 1; i >= 0; i -= 1 {
			ex := &ni.entries[i]
			switch ni.status_filter {
			case .All:
			case .Ok_2xx:      if ex.status < 200 || ex.status >= 300 { continue }
			case .Err_4xx_5xx: if ex.state != .Error && ex.status < 400 { continue }
			case .Ws:          if !ex.is_ws { continue }
			}
			if len(q_low) > 0 {
				ul := strings.to_lower(ex.url, al)
				ml := strings.to_lower(http.method_string(ex.method), al)
				if !strings.contains(ul, q_low) && !strings.contains(ml, q_low) { continue }
			}
			shown += 1

			rk := ui.key_from_i(key, "row", ex.req_id)
			rsig := ui.signal(ctx, rk)
			if rsig.hovering { ui.cursor_request(ctx, .Hand) }
			if rsig.left_clicked { ni.selected_id = ex.req_id }

			is_sel := ni.selected_id == ex.req_id
			row_bg := is_sel ? wdg.with_alpha(theme.colors.accent, 34) : (rsig.hovering ? wdg.with_alpha(theme.colors.on_surface, 14) : 0)

			st_col := theme.colors.on_surface_dim
			st_txt := "…"
			if ex.is_ws {
				st_col = theme.colors.info
				st_txt = ex.state == .Ws_Open ? "WS" : "WS×"
			} else if ex.state == .Error {
				st_col = theme.colors.error
				st_txt = "ERR"
			} else if ex.state == .Done {
				st_txt = fmt.aprintf("%d", ex.status, allocator = al)
				if ex.status >= 200 && ex.status < 300 { st_col = theme.colors.ok } else if ex.status >= 300 && ex.status < 400 { st_col = theme.colors.info } else if ex.status >= 400 && ex.status < 500 { st_col = theme.colors.warn } else { st_col = theme.colors.error }
			}

			if ui.row_scope(ctx, ui.Options{
				key       = rk,
				width     = ui.sizing_fill(1),
				height    = ui.sizing_fixed(ui.dp(ctx, 24)),
				pad       = ui.dp_inset(ctx, 6, 0, 6, 0),
				gap       = ui.dp(ctx, 6),
				bg        = row_bg,
				radius    = ui.dp(ctx, 4),
				clickable = true,
				cross     = .Center,
			}) {
				// Status badge.
				_ = ui.label(ctx, st_txt, ui.Options{
					width      = ui.sizing_fixed(ui.dp(ctx, 30)),
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = st_col,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
				// Method token.
				_ = ui.label(ctx, ex.is_ws ? "WS" : http.method_string(ex.method), ui.Options{
					width      = ui.sizing_fixed(ui.dp(ctx, 36)),
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = theme.colors.accent,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
				// Short path (ellipsized so it never bleeds into Size/Time/Waterfall).
				_ = ui.label(ctx, short_path(ex.url), ui.Options{
					width      = ui.sizing_fill(1),
					font       = mono,
					font_size  = ui.dp(ctx, 11),
					text_color = theme.colors.on_surface,
					wrap       = .None,
					ellipsize  = true,
					max_lines  = 1,
					no_select  = true,
					hit        = .Ignore,
				})
				// Size.
				sbuf: [16]u8
				sz_txt := ex.is_ws ? fmt.aprintf("↑%d ↓%d", ex.ws_sent, ex.ws_recv, allocator = al) : format_bytes(sbuf[:], ex.res_size)
				_ = ui.label(ctx, sz_txt, ui.Options{
					width      = ui.sizing_fixed(ui.dp(ctx, 44)),
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = theme.colors.on_surface_faint,
					wrap       = .None,
					ellipsize  = true,
					max_lines  = 1,
					no_select  = true,
					hit        = .Ignore,
				})
				// Duration.
				dur_txt := ex.state == .Pending ? "…" : fmt.aprintf("%.0fms", f64(ex.timings.total_us) / 1000.0, allocator = al)
				_ = ui.label(ctx, dur_txt, ui.Options{
					width      = ui.sizing_fixed(ui.dp(ctx, 42)),
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = theme.colors.on_surface_dim,
					wrap       = .None,
					ellipsize  = true,
					max_lines  = 1,
					no_select  = true,
					hit        = .Ignore,
				})
				// Mini waterfall bar.
				tbd := new(Timing_Bar_Draw, al)
				tbd.timings = ex.timings
				tbd.colors = {pal[0], pal[1], pal[2], pal[3]}
				tbd.bg = theme.colors.field
				_ = ui.custom_draw(ctx, ui.Options{
					width  = ui.sizing_fixed(ui.dp(ctx, 48)),
					height = ui.sizing_fixed(ui.dp(ctx, 6)),
					hit    = .Ignore,
				}, timing_bar_draw, tbd)
			}
		}
		if shown == 0 {
			wdg.text(ctx, "No network requests recorded yet.", .Caption)
		}
	}
	ui.scrollbar_thumb(ctx, list_sopts, &ni.list_scroll, true)
	ui.scroll_end(ctx, list_sopts, &ni.list_scroll, lp)

	// 3. Selected request detail drawer (proportional split so headers/bodies breathe).
	sel := ni.selected_id != 0 ? find_exchange(ni, ni.selected_id) : nil
	if sel == nil { return }

	if ui.column_scope(ctx, ui.Options{
		width    = ui.sizing_fill(1),
		height   = ui.sizing_fill(1),
		bg       = theme.colors.surface,
		border   = theme.colors.border,
		border_w = 1,
		radius   = ui.dp(ctx, 6),
		pad      = ui.dp_inset(ctx, 8, 6, 8, 6),
		gap      = ui.dp(ctx, 6),
		clip     = .Local,
	}) {
		// Detail sub-tab bar + close.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			if net_pill(ctx, ui.key_from(key, "dt_hdr"), "Headers", ni.detail_tab == .Headers) { ni.detail_tab = .Headers }
			if net_pill(ctx, ui.key_from(key, "dt_pay"), "Payload", ni.detail_tab == .Payload) { ni.detail_tab = .Payload }
			if net_pill(ctx, ui.key_from(key, "dt_res"), "Response", ni.detail_tab == .Response) { ni.detail_tab = .Response }
			if net_pill(ctx, ui.key_from(key, "dt_tim"), "Timing", ni.detail_tab == .Timing) { ni.detail_tab = .Timing }
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			if net_pill(ctx, ui.key_from(key, "dt_x"), "×", false) {
				ni.selected_id = 0
			}
		}

		_ = ui.box(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(1),
			bg     = wdg.with_alpha(theme.colors.border_raised, 120),
			hit    = .Ignore,
		})

		// Scrollable, fully selectable detail content.
		dsopts := ui.Scroll_Opts{
			key    = ui.key_from(key, "det_scr"),
			width  = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			axes   = {.Y},
		}
		dp_pnl := ui.scroll_begin(ctx, dsopts, &ni.detail_scroll)
		sel_area_key := ui.key_from_i(key, "det_sel", sel.req_id * 8 + u64(ni.detail_tab))
		if ui.selection_area_scope(ctx, ui.Options{
			key            = sel_area_key,
			width          = ui.sizing_fill(1),
			height         = ui.sizing_fit(),
			sel_color      = theme.colors.selection,
			sel_text_color = theme.colors.on_selection,
		}) {
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4)}) {
				switch ni.detail_tab {
				case .Headers:
					net_section_title(ctx, mono, "GENERAL")
					kv_line(ctx, mono, ui.key_from(sel_area_key, "url"), "Request URL", sel.url)
					kv_line(ctx, mono, ui.key_from(sel_area_key, "meth"), "Method", fmt.aprintf("%s  (req #%d)", http.method_string(sel.method), sel.req_id, allocator = al))
					if sel.state == .Error {
						kv_line(ctx, mono, ui.key_from(sel_area_key, "err"), "Error", http.error_string(sel.err))
					} else {
						kv_line(ctx, mono, ui.key_from(sel_area_key, "st"), "Status", fmt.aprintf("%d %s", sel.status, sel.status_text, allocator = al))
					}
					if !sel.has_details {
						wdg.text(ctx, "Headers not retained (enable 'Retain request details' in Settings).", .Caption)
					} else {
						if len(sel.req_headers) > 0 {
							net_section_title(ctx, mono, fmt.aprintf("REQUEST HEADERS (%d)", len(sel.req_headers), allocator = al))
							for h, hi in sel.req_headers {
								kv_line(ctx, mono, ui.key_from_i(sel_area_key, "rqh", u64(hi)), h.name, h.value)
							}
						}
						if len(sel.res_headers) > 0 {
							net_section_title(ctx, mono, fmt.aprintf("RESPONSE HEADERS (%d)", len(sel.res_headers), allocator = al))
							for h, hi in sel.res_headers {
								kv_line(ctx, mono, ui.key_from_i(sel_area_key, "rsh", u64(hi)), h.name, h.value)
							}
						}
					}
				case .Payload, .Response:
					is_res := ni.detail_tab == .Response
					body := is_res ? sel.res_body : sel.req_body
					total_sz := is_res ? sel.res_size : sel.req_size
					if !sel.has_details {
						wdg.text(ctx, is_res ? "Response body not retained (enable 'Retain request details' in Settings)." : "Payload not retained (enable 'Retain request details' in Settings).", .Caption)
					} else if len(body) == 0 {
						wdg.text(ctx, is_res ? "(empty response body)" : "(empty request body)", .Caption)
					} else {
						sbuf: [16]u8
						trunc := is_res && total_sz > len(body) ? " (truncated)" : ""
						hdr := is_res ? "RESPONSE BODY" : "REQUEST BODY"
						net_section_title(ctx, mono, fmt.aprintf("%s · %s%s", hdr, format_bytes(sbuf[:], total_sz), trunc, allocator = al))
						if ui.column_scope(ctx, ui.Options{
							width    = ui.sizing_fill(1),
							height   = ui.sizing_fit(),
							bg       = theme.colors.field,
							border   = theme.colors.border,
							border_w = 1,
							radius   = ui.dp(ctx, 4),
							pad      = ui.dp_inset(ctx, 8, 6, 8, 6),
						}) {
							_ = ui.label(ctx, string(body), ui.Options{
								key            = ui.key_from(sel_area_key, is_res ? "res_txt" : "pay_txt"),
								width          = ui.sizing_fill(1),
								font           = mono,
								font_size      = ui.dp(ctx, 10.5),
								text_color     = theme.colors.on_surface,
								sel_color      = theme.colors.selection,
								sel_text_color = theme.colors.on_selection,
								wrap           = .Word,
							})
						}
					}
				case .Timing:
					// Full stacked overview bar.
					tbd := new(Timing_Bar_Draw, al)
					tbd.timings = sel.timings
					tbd.colors = {pal[0], pal[1], pal[2], pal[3]}
					tbd.bg = theme.colors.field
					_ = ui.custom_draw(ctx, ui.Options{
						width  = ui.sizing_fill(1),
						height = ui.sizing_fixed(ui.dp(ctx, 12)),
						hit    = .Ignore,
					}, timing_bar_draw, tbd)

					// Labeled phase waterfall breakdown with matching color swatches.
					net_section_title(ctx, mono, "PHASE BREAKDOWN")
					Phase_Info :: struct {
						name: string,
						us:   i64,
						col:  ui.Packed_Color,
					}
					phases := [4]Phase_Info{
						{name = "DNS Lookup",       us = sel.timings.dns_us,      col = pal[0]},
						{name = "Connect / TLS",    us = sel.timings.connect_us,  col = pal[1]},
						{name = "Waiting (TTFB)",   us = sel.timings.ttfb_us,     col = pal[2]},
						{name = "Content Download", us = sel.timings.download_us, col = pal[3]},
					}
					tot_us := max(sel.timings.total_us, 1)
					cum_us: i64 = 0
					for ph, pi in phases {
						pk := ui.key_from_i(sel_area_key, "ph", u64(pi))
						dur_us := max(ph.us, 0)
						start_f := f32(f64(cum_us) / f64(tot_us))
						dur_f := f32(f64(dur_us) / f64(tot_us))
						pct := (f64(dur_us) / f64(tot_us)) * 100.0
						cum_us += dur_us

						if ui.row_scope(ctx, ui.Options{
							width  = ui.sizing_fill(1),
							height = ui.sizing_fit(),
							gap    = ui.dp(ctx, 6),
							cross  = .Center,
							pad    = ui.dp_inset(ctx, 0, 2, 0, 2),
						}) {
							// Color swatch dot matching the overview & mini waterfall bar.
							_ = ui.box(ctx, ui.Options{
								width  = ui.sizing_fixed(ui.dp(ctx, 8)),
								height = ui.sizing_fixed(ui.dp(ctx, 8)),
								bg     = ph.col,
								radius = ui.dp(ctx, 2),
								hit    = .Ignore,
							})
							// Phase name.
							_ = ui.label(ctx, ph.name, ui.Options{
								key            = ui.key_from(pk, "n"),
								width          = ui.sizing_fixed(ui.dp(ctx, 114)),
								font           = mono,
								font_size      = ui.dp(ctx, 10),
								text_color     = dur_us > 0 ? theme.colors.on_surface : theme.colors.on_surface_faint,
								sel_color      = theme.colors.selection,
								sel_text_color = theme.colors.on_selection,
								wrap           = .None,
								ellipsize      = true,
								max_lines      = 1,
								text_sep       = ": ",
							})
							// Staggered phase bar.
							pbd := new(Phase_Bar_Draw, al)
							pbd.start_frac = start_f
							pbd.dur_frac = dur_f
							pbd.color = ph.col
							pbd.bg = theme.colors.field
							_ = ui.custom_draw(ctx, ui.Options{
								width  = ui.sizing_fill(1),
								height = ui.sizing_fixed(ui.dp(ctx, 8)),
								hit    = .Ignore,
							}, phase_bar_draw, pbd)
							// Exact duration + percentage.
							_ = ui.label(ctx, fmt.aprintf("%.2f ms", f64(dur_us) / 1000.0, allocator = al), ui.Options{
								key            = ui.key_from(pk, "v"),
								width          = ui.sizing_fixed(ui.dp(ctx, 64)),
								font           = mono,
								font_size      = ui.dp(ctx, 10),
								text_color     = dur_us > 0 ? theme.colors.on_surface : theme.colors.on_surface_faint,
								sel_color      = theme.colors.selection,
								sel_text_color = theme.colors.on_selection,
								wrap           = .None,
								text_sep       = " ",
							})
							_ = ui.label(ctx, fmt.aprintf("%3.0f%%", pct, allocator = al), ui.Options{
								key            = ui.key_from(pk, "p"),
								width          = ui.sizing_fixed(ui.dp(ctx, 30)),
								font           = mono,
								font_size      = ui.dp(ctx, 9.5),
								text_color     = theme.colors.on_surface_faint,
								sel_color      = theme.colors.selection,
								sel_text_color = theme.colors.on_selection,
								wrap           = .None,
							})
						}
					}

					_ = ui.box(ctx, ui.Options{
						width  = ui.sizing_fill(1),
						height = ui.sizing_fixed(1),
						bg     = wdg.with_alpha(theme.colors.border_raised, 120),
						hit    = .Ignore,
					})
					rq_buf, rs_buf: [16]u8
					kv_line(ctx, mono, ui.key_from(sel_area_key, "tot"), "Total", fmt.aprintf("%.2f ms  (↑ %s · ↓ %s)",
						f64(sel.timings.total_us) / 1000.0,
						format_bytes(rq_buf[:], sel.req_size),
						format_bytes(rs_buf[:], sel.res_size),
						allocator = al))
				}
			}
		}
		ui.scrollbar_thumb(ctx, dsopts, &ni.detail_scroll, true)
		ui.scroll_end(ctx, dsopts, &ni.detail_scroll, dp_pnl)
	}
}

@(private = "file")
kv_line :: proc(ctx: ^ui.Context, mono: t.Font_Id, key: u64, k, v: string) {
	_ = mono
	wdg.kv_row(ctx, key, k, v, wdg.KV_Row_Opts{
		key_width  = ui.dp(ctx, 132),
		font_size  = ui.dp(ctx, 10),
		divider    = true,
		mono_key   = true,
		mono_value = true,
		selectable = true,
	})
}
