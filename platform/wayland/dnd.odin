package wayland

// Wayland drag-and-drop in/out (plan §7, slice 9 wave 2).
//
// Incoming: wl_data_device.enter/motion/leave/drop negotiate an offer
// (text/uri-list or text/plain;charset=utf-8) and deliver surface-local
// Drag_* Platform_Events to the target window. Drop payload reads use
// the same bounded pipe/poll helper as clipboard_read with a 5 s bound.
//
// Outgoing: window_start_drag creates a wl_data_source, copies the
// payloads, starts the drag with the last input serial, and optionally
// presents a straight-alpha RGBA icon as a premultiplied ARGB8888 shm
// buffer on its own wl_surface. Source lifecycle ends at cancelled or
// dnd_finished; payloads and icon are owned until then.

import "core:mem"
import "base:runtime"

// Drag_Event_Kind names the inbound drag phases.
Drag_Event_Kind :: enum u8 { Enter, Motion, Leave, Drop }

// Drag_Action is the negotiated drag-and-drop action.
Drag_Action :: enum u8 { None, Copy, Move }

// Drag_Offer describes an offered drag source (MIME types and action mask).
Drag_Offer :: struct {
	mime_types: []string,
	actions:    u32,
}

// Drag_Icon is an optional custom drag image (straight-alpha RGBA, w*h*4
// bytes). w == 0 means no icon; hotspot is in icon pixels.
Drag_Icon :: struct {
	rgba:      []u8,
	w, h:      i32,
	hotspot_x: i32,
	hotspot_y: i32,
}

// Drag_Payload is one outgoing MIME payload; the data is copied at
// window_start_drag, so the caller keeps ownership of the originals.
Drag_Payload :: struct {
	mime: string,
	data: []u8,
}

DRAG_ACTION_NONE :: u32(0)
DRAG_ACTION_COPY :: u32(1)
DRAG_ACTION_MOVE :: u32(2)

@(private)
Drag_Source :: struct {
	disp:         ^Display,
	proxy:        ^wl_data_source,
	origin:       ^Window,
	payloads:     []Drag_Payload,
	icon_surface: ^wl_surface,
	icon_viewport: ^wp_viewport,
	icon_buffer:  ^wl_buffer,
	accepted_action: u32,
}

@(private = "file")
DND_MIME_URI_LIST :: "text/uri-list"
@(private = "file")
DND_MIME_UTF8 :: "text/plain;charset=utf-8"
@(private = "file")
DND_MIME_UTF8_STRING :: "UTF8_STRING"
@(private = "file")
DND_MIME_PLAIN :: "text/plain"
@(private = "file")
DND_MIME_LEGACY_TEXT :: "TEXT"

@(private = "file")
dnd_mime_for_str :: proc(info: ^Offer_Info) -> string {
	if info == nil { return "" }
	if info.uri_list { return DND_MIME_URI_LIST }
	if info.utf8 { return DND_MIME_UTF8 }
	if info.utf8_string { return DND_MIME_UTF8_STRING }
	if info.plain { return DND_MIME_PLAIN }
	if info.legacy_text { return DND_MIME_LEGACY_TEXT }
	return ""
}

@(private = "file")
dnd_mime_supported :: proc(info: ^Offer_Info, mime: string) -> bool {
	if info == nil || mime == "" { return false }
	switch mime {
	case DND_MIME_URI_LIST: return info.uri_list
	case DND_MIME_UTF8: return info.utf8
	case DND_MIME_UTF8_STRING: return info.utf8_string
	case DND_MIME_PLAIN: return info.plain
	case DND_MIME_LEGACY_TEXT: return info.legacy_text
	}
	return false
}

@(private = "file")
dnd_mime_cstr :: proc(mime: string) -> cstring {
	switch mime {
	case DND_MIME_URI_LIST: return DND_MIME_URI_LIST
	case DND_MIME_UTF8: return DND_MIME_UTF8
	case DND_MIME_UTF8_STRING: return DND_MIME_UTF8_STRING
	case DND_MIME_PLAIN: return DND_MIME_PLAIN
	case DND_MIME_LEGACY_TEXT: return DND_MIME_LEGACY_TEXT
	}
	return nil
}

@(private)
dnd_choose_mime :: proc(info: ^Offer_Info, requested: string) -> string {
	if info == nil { return "" }
	if requested != "" && dnd_mime_supported(info, requested) { return requested }
	return dnd_mime_for_str(info)
}

@(private = "file")
dnd_mime_for :: proc(info: ^Offer_Info) -> cstring {
	return dnd_mime_cstr(dnd_mime_for_str(info))
}

// dnd_offered_mimes fills `buf` with the active drag offer's supported MIME
// types in preference order and returns the populated slice (zero allocations).
dnd_offered_mimes :: proc(disp: ^Display, buf: []string) -> []string {
	if disp == nil || disp.drag_offer_info == nil || len(buf) == 0 { return nil }
	info := disp.drag_offer_info
	n := 0
	if info.uri_list    && n < len(buf) { buf[n] = DND_MIME_URI_LIST;    n += 1 }
	if info.utf8        && n < len(buf) { buf[n] = DND_MIME_UTF8;        n += 1 }
	if info.utf8_string && n < len(buf) { buf[n] = DND_MIME_UTF8_STRING; n += 1 }
	if info.plain       && n < len(buf) { buf[n] = DND_MIME_PLAIN;       n += 1 }
	if info.legacy_text && n < len(buf) { buf[n] = DND_MIME_LEGACY_TEXT; n += 1 }
	return buf[:n]
}

// dnd_answer delivers the app/shell hit-test response for the active drag
// offer: true accepts `requested_mime` when offered (else the preferred
// text mime), false rejects (null accept). Returns false when there is no
// active drag offer.
dnd_answer :: proc(disp: ^Display, take: bool, requested_mime: string = "") -> bool {
	if disp == nil || disp.drag_offer == nil || disp.drag_window == nil { return false }
	info := disp.drag_offer_info
	chosen := ""
	if take { chosen = dnd_choose_mime(info, requested_mime) }
	disp.drag_accepted = take && chosen != ""
	disp.drag_chosen_mime = chosen
	mime := dnd_mime_cstr(chosen)
	wl_data_offer_accept(disp.drag_offer, disp.drag_serial, mime)
	if proxy_version(disp.drag_offer) >= 3 {
		if disp.drag_accepted && info != nil && info.source_actions != 0 {
			allowed := info.source_actions & (DRAG_ACTION_COPY | DRAG_ACTION_MOVE)
			if allowed != 0 {
				preferred := DRAG_ACTION_MOVE
				if (allowed & DRAG_ACTION_COPY) != 0 { preferred = DRAG_ACTION_COPY }
				wl_data_offer_set_actions(disp.drag_offer, allowed, preferred)
			}
		} else {
			wl_data_offer_set_actions(disp.drag_offer, DRAG_ACTION_NONE, DRAG_ACTION_NONE)
		}
	}
	_ = wl_display_flush(disp.d)
	return true
}

@(private = "file")
dnd_incoming_end :: proc(disp: ^Display, finish: bool) {
	if disp == nil { return }
	offer := disp.drag_offer
	if offer != nil {
		if finish && proxy_version(offer) >= 3 { wl_data_offer_finish(offer) }
		wl_data_offer_destroy(offer)
	}
	if disp.drag_offer_info != nil {
		free(disp.drag_offer_info, disp.allocator)
	}
	disp.drag_offer = nil
	disp.drag_offer_info = nil
	disp.drag_window = nil
	disp.drag_serial = 0
	disp.drag_x = 0
	disp.drag_y = 0
	disp.drag_accepted = false
	disp.drag_chosen_mime = ""
}

// --- incoming drag callbacks (installed on data_device_listener) ----------

on_dd_enter :: proc "c" (data: rawptr, dev: ^wl_data_device, serial: u32, surface: ^wl_surface, x: wl_fixed, y: wl_fixed, id: ^wl_data_offer) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	if disp.drag_offer != nil && disp.drag_offer != id {
		dnd_incoming_end(disp, false)
	}
	win := surface_window(disp, surface)
	disp.drag_serial = serial
	disp.drag_window = win
	disp.drag_x = wl_fixed_to_f32(x)
	disp.drag_y = wl_fixed_to_f32(y)
	disp.drag_accepted = false
	disp.drag_chosen_mime = ""
	if id != nil {
		disp.drag_offer = id
		info := take_offer(disp, rawptr(id))
		if info == nil { info = cast(^Offer_Info)wl_proxy_get_user_data(id) }
		disp.drag_offer_info = info
	}
	if win != nil {
		append(&win.events, Platform_Event{kind = .Drag_Enter, x = disp.drag_x, y = disp.drag_y})
	}
}

on_dd_motion :: proc "c" (data: rawptr, dev: ^wl_data_device, time: u32, x: wl_fixed, y: wl_fixed) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.drag_window == nil { return }
	disp.drag_x = wl_fixed_to_f32(x)
	disp.drag_y = wl_fixed_to_f32(y)
	append(&disp.drag_window.events, Platform_Event{kind = .Drag_Motion, x = disp.drag_x, y = disp.drag_y})
}

on_dd_leave :: proc "c" (data: rawptr, dev: ^wl_data_device) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	// A post-drop leave must not destroy the offer before the payload is read.
	if disp.pending_drop { return }
	if disp.drag_window != nil {
		append(&disp.drag_window.events, Platform_Event{kind = .Drag_Leave})
	}
	dnd_incoming_end(disp, false)
	cleanup_tracked_offers(disp, nil)
}

on_dd_drop :: proc "c" (data: rawptr, dev: ^wl_data_device) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.pending_drop { return }
	// Reading the payload inside the libwayland callback can deadlock (the
	// source's send event needs this same dispatch loop); record and read
	// right after pump() returns.
	disp.pending_drop = true
}

// service_pending_drop completes a recorded drop after pump() returns:
// reads the offer payload, emits Drag_Drop, finishes the offer.
@(private)
service_pending_drop :: proc(disp: ^Display) {
	if disp == nil || !disp.pending_drop { return }
	disp.pending_drop = false
	win := disp.drag_window
	offer := disp.drag_offer
	info := disp.drag_offer_info
	if !disp.drag_accepted || win == nil || offer == nil || disp.drag_chosen_mime == "" {
		dnd_incoming_end(disp, false)
		return
	}
	mime := dnd_mime_cstr(disp.drag_chosen_mime)
	if mime == nil { mime = dnd_mime_for(info) }
	payload: string
	read_ok := false
	if mime != nil {
		if text, err := offer_read_text(disp, rawptr(offer), false, mime, disp.allocator, DND_READ_TIMEOUT_MS); err == .None {
			payload = text
			read_ok = true
		}
	}
	chosen_mime := disp.drag_chosen_mime
	if read_ok {
		append(&win.events, Platform_Event{kind = .Drag_Drop, x = disp.drag_x, y = disp.drag_y, text = payload, mime = chosen_mime})
	} else {
		append(&win.events, Platform_Event{kind = .Drag_Drop_Failed, x = disp.drag_x, y = disp.drag_y, mime = chosen_mime})
	}
	dnd_incoming_end(disp, read_ok)
}

// --- outgoing drag source --------------------------------------------------

@(private = "file")
dup_bytes :: proc(allocator: mem.Allocator, src: []u8) -> []u8 {
	if len(src) == 0 { return nil }
	dst := make([]u8, len(src), allocator)
	copy(dst, src)
	return dst
}

@(private = "file")
destroy_drag_source :: proc(ds: ^Drag_Source) {
	if ds == nil { return }
	disp := ds.disp
	if disp != nil && disp.drag_source == ds { disp.drag_source = nil }
	if ds.proxy != nil { wl_data_source_destroy(ds.proxy) }
	if ds.icon_viewport != nil { wp_viewport_destroy(ds.icon_viewport) }
	if ds.icon_surface != nil { wl_surface_destroy(ds.icon_surface) }
	if ds.icon_buffer != nil { wl_buffer_destroy(ds.icon_buffer) }
	if ds.payloads != nil {
		for p in ds.payloads {
			if len(p.mime) > 0 { delete(transmute([]u8)p.mime, disp.allocator) }
			if p.data != nil { delete(p.data, disp.allocator) }
		}
		delete(ds.payloads, disp.allocator)
	}
	if disp != nil { free(ds, disp.allocator) } else { free(ds) }
}

on_drag_source_target :: proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring) { _ = data; _ = src; _ = mime }

on_drag_source_send :: proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring, fd: i32) {
	context = runtime.default_context()
	ds := cast(^Drag_Source)data
	if ds != nil && ds.disp != nil && mime != nil {
		for p in ds.payloads {
			if len(p.mime) > 0 && cstr_eq(mime, p.mime) {
				if len(p.data) > 0 { start_pipe_write(ds.disp, fd, p.data); return }
				break
			}
		}
	}
	_ = close(fd)
}

@(private = "file")
drag_source_end :: proc(ds: ^Drag_Source, accepted: bool) {
	if ds == nil { return }
	if origin := ds.origin; origin != nil {
		append(&origin.events, Platform_Event{kind = .Drag_Out_Ended, accepted = accepted})
	}
	destroy_drag_source(ds)
}

on_drag_source_cancelled :: proc "c" (data: rawptr, src: ^wl_data_source) {
	context = runtime.default_context()
		ds := cast(^Drag_Source)data
	if ds != nil { drag_source_end(ds, false) }
}

on_drag_source_drop_performed :: proc "c" (data: rawptr, src: ^wl_data_source) { _ = data; _ = src }

on_drag_source_finished :: proc "c" (data: rawptr, src: ^wl_data_source) {
	context = runtime.default_context()
	ds := cast(^Drag_Source)data
	if ds != nil { drag_source_end(ds, true) }
}

on_drag_source_action :: proc "c" (data: rawptr, src: ^wl_data_source, action: u32) {
	context = runtime.default_context()
	ds := cast(^Drag_Source)data
	if ds != nil { ds.accepted_action = action }
}

drag_source_listener := Data_Source_Listener{
	on_drag_source_target, on_drag_source_send, on_drag_source_cancelled,
	on_drag_source_drop_performed, on_drag_source_finished, on_drag_source_action,
}

// window_start_drag begins an outgoing drag-and-drop from `win` with the
// given MIME payloads and optional icon. Returns false when the seat,
// data device, input serial, or payloads are unavailable/invalid; the
// payload bytes and icon are copied before starting.
window_start_drag :: proc(win: ^Window, payloads: []Drag_Payload, icon: Drag_Icon = {}) -> bool {
	if win == nil || win.disp == nil || win.surface == nil { return false }
	disp := win.disp
	if disp.data_device_mgr == nil || disp.data_device == nil { return false }
	if len(payloads) == 0 { return false }
	serial := disp.last_pointer_press_serial
	if serial == 0 || disp.pointer_buttons_down == 0 { return false }
	if disp.drag_source != nil { destroy_drag_source(disp.drag_source) }

	ds := new(Drag_Source, disp.allocator)
	ds.disp = disp
	ds.origin = win
	owned := make([]Drag_Payload, len(payloads), disp.allocator)
	for p, i in payloads {
		owned[i] = Drag_Payload{
			mime = string(dup_bytes(disp.allocator, transmute([]u8)p.mime)),
			data = dup_bytes(disp.allocator, p.data),
		}
	}
	ds.payloads = owned

	src := wl_data_device_manager_create_data_source(disp.data_device_mgr)
	if src == nil {
		destroy_drag_source(ds)
		return false
	}
	ds.proxy = src
	wl_proxy_set_user_data(src, ds)
	wl_proxy_add_listener(src, &drag_source_listener, ds)
	for p in ds.payloads {
		if len(p.mime) == 0 { continue }
		cbuf := make([]u8, len(p.mime)+1, disp.allocator)
		copy(cbuf, transmute([]u8)p.mime)
		cbuf[len(p.mime)] = 0
		wl_data_source_offer(src, cstring(raw_data(cbuf)))
		delete(cbuf, disp.allocator)
	}
	if proxy_version(src) >= 3 {
		wl_data_source_set_actions(src, DRAG_ACTION_COPY | DRAG_ACTION_MOVE)
	}

	icon_surface: ^wl_surface
	icon_viewport: ^wp_viewport
	icon_buffer: ^wl_buffer
	if icon.w > 0 && icon.h > 0 {
		icon_buffer = shm_argb_buffer(disp, icon.rgba, icon.w, icon.h)
		if icon_buffer != nil {
			icon_surface = wl_compositor_create_surface(disp.compositor)
			if icon_surface != nil {
				scale := scale_f32(win)
				if scale <= 0 { scale = 1 }
				hx := i32(f32(icon.hotspot_x) / scale + 0.5)
				hy := i32(f32(icon.hotspot_y) / scale + 0.5)
				if disp.viewporter != nil {
					icon_viewport = wp_viewporter_get_viewport(disp.viewporter, icon_surface)
					if icon_viewport != nil {
						lw := i32(f32(icon.w) / scale + 0.5)
						lh := i32(f32(icon.h) / scale + 0.5)
						if lw < 1 { lw = 1 }
						if lh < 1 { lh = 1 }
						wp_viewport_set_destination(icon_viewport, lw, lh)
					}
				}
				if proxy_version(icon_surface) >= 5 {
					wl_surface_offset(icon_surface, -hx, -hy)
					wl_surface_attach(icon_surface, icon_buffer, 0, 0)
				} else {
					wl_surface_attach(icon_surface, icon_buffer, -hx, -hy)
				}
				wl_surface_damage_buffer(icon_surface, 0, 0, icon.w, icon.h)
			} else {
				wl_buffer_destroy(icon_buffer)
				icon_buffer = nil
			}
		}
	}
	ds.icon_surface = icon_surface
	ds.icon_viewport = icon_viewport
	ds.icon_buffer = icon_buffer
	disp.drag_source = ds

	wl_data_device_start_drag(disp.data_device, src, win.surface, icon_surface, serial)
	// The compositor assigns the drag-icon role at start_drag; only commits
	// after it carry the picture.
	if icon_surface != nil { wl_surface_commit(icon_surface) }
	_ = wl_display_flush(disp.d)
	return true
}

@(private)
dnd_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	disp.pending_drop = false
	dnd_incoming_end(disp, false)
	if disp.drag_source != nil { destroy_drag_source(disp.drag_source) }
}

// dnd_forget_window clears a destroyed window out of active drag state.
@(private)
dnd_forget_window :: proc(disp: ^Display, win: ^Window) {
	if disp == nil || win == nil { return }
	if disp.drag_window == win { dnd_incoming_end(disp, false) }
	if disp.drag_source != nil && disp.drag_source.origin == win {
		destroy_drag_source(disp.drag_source)
	}
}
