package wayland

// Window lifecycle, xdg_toplevel/decoration configure, activation,
// frame callbacks, surface scaling, icons, and native surface access.

import "core:mem"
import "base:runtime"
import "core:sys/linux"
import "core:sys/posix"
import ui "chiib:ui"
import plat "chiib:platform"

// --- window lifecycle -----------------------------------------------------

window_create :: proc(disp: ^Display, title: cstring, app_id: cstring, w, h: i32, deco: Decoration_Mode = .Server) -> ^Window {
	win := new(Window, disp.allocator)
	win.disp = disp
	win.w, win.h = w, h
	win.scale = disp.output_scale
	win.last_dest_w, win.last_dest_h = -1, -1
	win.last_geom_w, win.last_geom_h = -1, -1
	win.last_buffer_scale = -1
	win.events.allocator = disp.allocator
	win.opaque_holes.allocator = disp.allocator
	win.entered_outputs.allocator = disp.allocator
	win.deco_mode = deco
	win.wm_capabilities = ALL_WM_CAPABILITIES
	win.backdrop_effective = .Opaque
	win.opaque_dirty = true

	win.surface = wl_compositor_create_surface(disp.compositor)
	wl_proxy_set_user_data(win.surface, win)
	wl_proxy_add_listener(win.surface, &surface_listener, win)
	append(&disp.windows, win)

	libdecor_backed := false
	if deco == .Server && disp.deco_manager == nil && libdecor_ensure(disp) {
		frame := libdecor_decorate(disp.libdecor, win.surface, win)
		if frame != nil {
			win.ld_frame = frame
			win.deco_mode = .Server
			win.xdg_surface = libdecor_frame_get_xdg_surface(frame)
			win.toplevel = libdecor_frame_get_xdg_toplevel(frame)
			if title != nil { libdecor_frame_set_title(frame, title) }
			if app_id != nil { libdecor_frame_set_app_id(frame, app_id) }
			libdecor_frame_map(frame)
			libdecor_backed = true
		}
	}

	if !libdecor_backed {
		win.xdg_surface = xdg_wm_base_get_xdg_surface(disp.wm_base, win.surface)
		wl_proxy_set_user_data(win.xdg_surface, win)
		wl_proxy_add_listener(win.xdg_surface, &xdg_surface_listener, win)

		win.toplevel = xdg_surface_get_toplevel(win.xdg_surface)
		wl_proxy_set_user_data(win.toplevel, win)
		wl_proxy_add_listener(win.toplevel, &toplevel_listener, win)
		if title != nil { xdg_toplevel_set_title(win.toplevel, title) }
		if app_id != nil { xdg_toplevel_set_app_id(win.toplevel, app_id) }

		// decorations: request server-side when the protocol exists;
		// without SSD and without libdecor the window is undecorated/client
		if disp.deco_manager != nil {
			win.decoration = zxdg_decoration_manager_v1_get_toplevel_decoration(disp.deco_manager, win.toplevel)
			if win.decoration != nil {
				wl_proxy_set_user_data(win.decoration, win)
				wl_proxy_add_listener(win.decoration, &toplevel_deco_listener, win)
				zxdg_toplevel_decoration_v1_set_mode(win.decoration, deco == .Client ? 1 : 2)
			}
		} else {
			win.deco_mode = .Client
		}
	}

	// viewport bound unconditionally; destination marshaled later
	if disp.viewporter != nil {
		win.viewport = wp_viewporter_get_viewport(disp.viewporter, win.surface)
	}
	if disp.frac_manager != nil {
		win.frac_scale_obj = wp_fractional_scale_manager_v1_get_fractional_scale(disp.frac_manager, win.surface)
		wl_proxy_set_user_data(win.frac_scale_obj, win)
		wl_proxy_add_listener(win.frac_scale_obj, &frac_scale_listener, win)
	}
	win.scale_frac = u32(win.scale) * 120
	if !libdecor_backed {
		wl_surface_commit(win.surface)
	}
	return win
}

window_destroy :: proc(win: ^Window) {
	if win == nil { return }
	if win.disp != nil {
		activation_cancel_for_window(win.disp, win)
		if win.disp.ime_focused == win { win.disp.ime_focused = nil }
		pointer_lock_forget_window(win.disp, win)
		tablet_forget_window(win.disp, win)
		dnd_forget_window(win.disp, win)
		if win.disp.pointer_focus == win { win.disp.pointer_focus = nil }
		if win.disp.keyboard_focus == win {
			repeat_disarm(win.disp)
			win.disp.keyboard_focus = nil
		}
		display_remove_window(win.disp, win)
	}
	backdrop_window_cleanup(win)
	window_cancel_frame_callback(win)
	if win.frac_scale_obj != nil { wp_fractional_scale_v1_destroy(win.frac_scale_obj) }
	if win.decoration != nil { zxdg_toplevel_decoration_v1_destroy(win.decoration) }
	if win.tearing_ctrl != nil {
		wp_tearing_control_v1_destroy(win.tearing_ctrl)
		win.tearing_ctrl = nil
	}
	if win.viewport != nil { wp_viewport_destroy(win.viewport) }
	if win.icon != nil { xdg_toplevel_icon_v1_destroy(win.icon); win.icon = nil }
	if win.icon_buffer != nil { wl_buffer_destroy(win.icon_buffer); win.icon_buffer = nil }
	if win.ld_frame != nil {
		// libdecor owns xdg_surface/toplevel for the decorated frame
		libdecor_frame_unref(win.ld_frame)
		win.ld_frame = nil
		win.toplevel = nil
		win.xdg_surface = nil
	} else {
		if win.toplevel != nil { xdg_toplevel_destroy(win.toplevel) }
		if win.xdg_surface != nil { xdg_surface_destroy(win.xdg_surface) }
	}
	if win.surface != nil { wl_surface_destroy(win.surface) }
	for i in 0..<len(win.events) { free_event_text(win.disp, &win.events[i]) }
	delete(win.events)
	delete(win.entered_outputs)
	delete(win.opaque_holes)
	free(win, win.disp.allocator)
}

// --- xdg-activation-v1 -----------------------------------------------------

@(private = "file")
activation_request_remove :: proc(req: ^Activation_Request) {
	disp := req.disp
	if disp != nil {
		for i in 0..<len(disp.activation_tokens) {
			if disp.activation_tokens[i] == req {
				ordered_remove(&disp.activation_tokens, i)
				break
			}
		}
	}
	if req.token != nil { xdg_activation_token_v1_destroy(req.token) }
	if disp != nil { free(req, disp.allocator) } else { free(req) }
}

on_activation_token_done :: proc "c" (data: rawptr, token: ^xdg_activation_token_v1, token_str: cstring) {
	context = runtime.default_context()
	req := cast(^Activation_Request)data
	if req == nil { return }
	disp := req.disp
	if disp != nil && disp.activation_mgr != nil && req.surface != nil && token_str != nil {
		xdg_activation_v1_activate(disp.activation_mgr, token_str, req.surface)
		_ = wl_display_flush(disp.d)
	}
	activation_request_remove(req)
}

activation_token_listener := Xdg_Activation_Token_Listener{on_activation_token_done}

// window_request_activation asks the compositor to activate `win` using
// xdg-activation-v1. Returns false when the protocol is unadvertised or
// the token request cannot be created; a compositor may still decline
// activation.
window_request_activation :: proc(win: ^Window) -> bool {
	if win == nil || win.disp == nil || win.surface == nil { return false }
	disp := win.disp
	if disp.activation_mgr == nil { return false }
	token := xdg_activation_v1_get_activation_token(disp.activation_mgr)
	if token == nil { return false }
	req := new(Activation_Request, disp.allocator)
	req.disp = disp
	req.win = win
	req.surface = win.surface
	req.token = token
	wl_proxy_set_user_data(token, req)
	wl_proxy_add_listener(token, &activation_token_listener, req)
	if disp.last_input_serial != 0 && disp.seat != nil {
		xdg_activation_token_v1_set_serial(token, disp.last_input_serial, disp.seat)
	}
	xdg_activation_token_v1_set_surface(token, win.surface)
	xdg_activation_token_v1_commit(token)
	append(&disp.activation_tokens, req)
	_ = wl_display_flush(disp.d)
	return true
}

@(private)
activation_cancel_for_window :: proc(disp: ^Display, win: ^Window) {
	if disp == nil { return }
	i := 0
	for i < len(disp.activation_tokens) {
		req := disp.activation_tokens[i]
		if req != nil && req.win == win {
			if req.token != nil { xdg_activation_token_v1_destroy(req.token) }
			ordered_remove(&disp.activation_tokens, i)
			free(req, disp.allocator)
		} else {
			i += 1
		}
	}
}

@(private)
activation_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	for req in disp.activation_tokens {
		if req != nil {
			if req.token != nil { xdg_activation_token_v1_destroy(req.token) }
			free(req, disp.allocator)
		}
	}
	delete(disp.activation_tokens)
	disp.activation_tokens = nil
	if disp.activation_mgr != nil {
		xdg_activation_v1_destroy(disp.activation_mgr)
		disp.activation_mgr = nil
	}
}

// marshal_pending_geometry is called by the committing side
// immediately before present: xdg_surface window geometry on
// configure/scale changes, viewport destination when a viewport is bound,
// or integer buffer scale when it is not; each marshaled only on change.
@(private = "file")
frame_cb_on_done :: proc "c" (data: rawptr, cb: ^wl_callback, callback_data: u32) {
	_ = callback_data
	context = runtime.default_context()
	if cb != nil { wl_callback_destroy(cb) }
	if data == nil { return }
	win := cast(^Window)data
	if win.frame_cb == cb {
		win.frame_cb = nil
	}
	win.frame_pending = false
}

@(private = "file")
frame_cb_listener := CallbackListener{
	done = frame_cb_on_done,
}

// window_request_frame_callback attaches a wl_surface.frame callback so
// the next surface commit arms compositor pacing (FIFO / wl_shm). Call
// window_cancel_frame_callback if the present is skipped without commit.
window_request_frame_callback :: proc(win: ^Window) {
	if win == nil || win.surface == nil { return }
	window_cancel_frame_callback(win)
	cb := wl_surface_frame(win.surface)
	if cb == nil { return }
	win.frame_cb = cb
	win.frame_pending = true
	wl_proxy_add_listener(cb, &frame_cb_listener, win)
}

// window_cancel_frame_callback destroys any pending wl_surface.frame
// callback and clears frame_pending (called on skipped present, resize,
// un-suspend, or teardown).
window_cancel_frame_callback :: proc(win: ^Window) {
	if win == nil { return }
	if win.frame_cb != nil {
		wl_callback_destroy(win.frame_cb)
		win.frame_cb = nil
	}
	win.frame_pending = false
}

marshal_pending_geometry :: proc(win: ^Window) {
	backdrop_marshal_pending(win)
	// libdecor owns the xdg_surface geometry when it decorates the frame
	if win.ld_frame == nil && win.xdg_surface != nil && (win.geo_dirty || win.w != win.last_geom_w || win.h != win.last_geom_h) {
		xdg_surface_set_window_geometry(win.xdg_surface, 0, 0, win.w, win.h)
		win.last_geom_w = win.w
		win.last_geom_h = win.h
		win.geo_dirty = false
	}
	if win.viewport != nil {
		// destination is in surface-local (logical) units; source crop is
		// unset (= full buffer) — the compositor scales buffer->dest.
		// Marshal only on change, immediately before present.
		if win.w != win.last_dest_w || win.h != win.last_dest_h {
			wp_viewport_set_destination(win.viewport, win.w, win.h)
			win.last_dest_w = win.w
			win.last_dest_h = win.h
		}
	} else if win.surface != nil {
		s := win.scale
		if win.scale_frac != 0 {
			s = i32(f32(win.scale_frac) / 120.0 + 0.5)
		}
		if s < 1 { s = 1 }
		if s != win.last_buffer_scale {
			wl_surface_set_buffer_scale(win.surface, s)
			win.last_buffer_scale = s
		}
	}
}

// --- surface/toplevel callbacks ------------------------------------------

@(private = "file")
window_surface_win :: proc(data: rawptr, _: ^wl_surface) -> ^Window {
	return cast(^Window)data
}

@(private = "package")
recompute_integer_scale :: proc(win: ^Window) {
	if win == nil || win.disp == nil || win.disp.frac_manager != nil { return }
	if win.pref_scale_received && win.pref_scale > 0 {
		apply_integer_scale(win, win.pref_scale)
		return
	}
	best: i32 = 0
	for o in win.entered_outputs {
		s := output_scale_for(win.disp, o)
		if s > best { best = s }
	}
	if best <= 0 { best = max(win.disp.output_scale, 1) }
	apply_integer_scale(win, best)
}

@(private = "file")
apply_integer_scale :: proc(win: ^Window, s: i32) {
	if win == nil { return }
	scale := max(s, 1)
	nf := u32(scale) * 120
	if win.scale == scale && win.scale_frac == nf { return }
	win.scale = scale
	win.scale_frac = nf
	win.resized = true
	win.geo_dirty = true
	if win.disp != nil { win.disp.cursor_dirty = true }
}

on_surface_enter :: proc "c" (data: rawptr, s: ^wl_surface, o: ^wl_output) {
	context = runtime.default_context()
	win := window_surface_win(data, s)
	if win == nil || o == nil { return }
	for e in win.entered_outputs {
		if e == o { return }
	}
	append(&win.entered_outputs, o)
	if win.disp != nil && win.disp.frac_manager == nil && !win.pref_scale_received {
		recompute_integer_scale(win)
	}
}

on_surface_leave :: proc "c" (data: rawptr, s: ^wl_surface, o: ^wl_output) {
	context = runtime.default_context()
	win := window_surface_win(data, s)
	if win == nil || o == nil { return }
	for i in 0..<len(win.entered_outputs) {
		if win.entered_outputs[i] == o {
			ordered_remove(&win.entered_outputs, i)
			break
		}
	}
	if win.disp != nil && win.disp.frac_manager == nil && !win.pref_scale_received {
		recompute_integer_scale(win)
	}
}

on_surface_pref_scale :: proc "c" (data: rawptr, s: ^wl_surface, f: i32) {
	context = runtime.default_context()
	win := window_surface_win(data, s)
	if win == nil || win.disp == nil { return }
	// wp_fractional_scale_v1 owns the scale when bound; compositors may send
	// both and the integer hint would flap the fractional scale.
	if win.disp.frac_manager != nil { return }
	if f > 0 {
		win.pref_scale_received = true
		win.pref_scale = f
		apply_integer_scale(win, f)
	}
}
on_surface_pref_transform :: proc "c" (data: rawptr, s: ^wl_surface, t: u32) { _ = data; _ = s; _ = t }

surface_listener := SurfaceListener{on_surface_enter, on_surface_leave, on_surface_pref_scale, on_surface_pref_transform}

// scale_f32 returns the effective fractional scale (1.0 fallback).
scale_f32 :: proc(win: ^Window) -> f32 {
	if win.scale_frac == 0 { return f32(win.scale) }
	return f32(win.scale_frac) / 120.0
}

// buffer_size returns the physical buffer dims for the window.
buffer_size :: proc(win: ^Window) -> (i32, i32) {
	s := scale_f32(win)
	return i32(f32(win.w) * s + 0.5), i32(f32(win.h) * s + 0.5)
}

on_frac_preferred_scale :: proc "c" (data: rawptr, obj: ^wp_fractional_scale_v1, scale120: u32) {
	context = runtime.default_context()
	win := cast(^Window)wl_proxy_get_user_data(obj)
	if win == nil { return }
	if scale120 != win.scale_frac && scale120 > 0 {
		win.scale_frac = scale120
		win.resized = true
		win.geo_dirty = true
		if win.disp != nil { win.disp.cursor_dirty = true }
	}
}

frac_scale_listener := FractionalScaleListener{on_frac_preferred_scale}

	on_xdg_configure :: proc "c" (data: rawptr, surface: ^xdg_surface, serial: u32) {
	context = runtime.default_context()
	xdg_surface_ack_configure(surface, serial)
	if win := cast(^Window)data; win != nil {
		win.configured = true
	}
}

xdg_surface_listener := XdgSurfaceListener{on_xdg_configure}

on_toplevel_configure :: proc "c" (data: rawptr, top: ^xdg_toplevel, w: i32, h: i32, states: rawptr) {
	context = runtime.default_context()
	win := cast(^Window)wl_proxy_get_user_data(top)
	if win == nil { return }
	activated := false
	maximized := false
	fullscreen := false
	resizing := false
	suspended := false
	tiled: bit_set[Window_Tile_Edge]
	if states != nil {
		arr := cast(^Wl_Array)states
		count := int(arr.size / size_of(u32))
		vals := cast([^]u32)arr.data
		if vals != nil {
			for i in 0..<count {
				switch vals[i] {
				case XDG_TOPLEVEL_STATE_MAXIMIZED: maximized = true
				case XDG_TOPLEVEL_STATE_FULLSCREEN: fullscreen = true
				case XDG_TOPLEVEL_STATE_RESIZING: resizing = true
				case XDG_TOPLEVEL_STATE_ACTIVATED: activated = true
				case XDG_TOPLEVEL_STATE_TILED_LEFT: tiled += {.Left}
				case XDG_TOPLEVEL_STATE_TILED_RIGHT: tiled += {.Right}
				case XDG_TOPLEVEL_STATE_TILED_TOP: tiled += {.Top}
				case XDG_TOPLEVEL_STATE_TILED_BOTTOM: tiled += {.Bottom}
				case XDG_TOPLEVEL_STATE_SUSPENDED: suspended = true
				}
			}
		}
	}
	win.activated = activated
	win.maximized = maximized
	win.fullscreen = fullscreen
	win.resizing = resizing
	win.tiled = tiled
	if suspended != win.suspended {
		win.suspended = suspended
		append(&win.events, Platform_Event{kind = .Visibility_Changed, pressed = !win.suspended})
	}
	if w > 0 && h > 0 && (w != win.w || h != win.h) {
		win.w = w
		win.h = h
		win.resized = true
		win.geo_dirty = true
		if win.backdrop_effective == .Opaque { win.opaque_dirty = true }
		ev := Platform_Event{kind = .Configure, w = w, h = h, scale = win.scale}
		append(&win.events, ev)
	}
}

// --- decorations ------------------------------------------------------------

on_deco_configure :: proc "c" (data: rawptr, obj: ^zxdg_toplevel_decoration_v1, mode: u32) {
	context = runtime.default_context()
	win := cast(^Window)data
	if win == nil { return }
	// 1 = CLIENT_SIDE, 2 = SERVER_SIDE
	win.deco_mode = mode == 1 ? .Client : .Server
}

toplevel_deco_listener := Toplevel_Decoration_Listener{on_deco_configure}

// window_set_decorations requests a server- or client-side decoration
// mode. libdecor-backed windows toggle native frame visibility; SSD
// windows set the decoration mode; windows with neither stay client
// (borderless).
window_set_decorations :: proc(win: ^Window, mode: Decoration_Mode) {
	if win == nil { return }
	if win.ld_frame != nil {
		libdecor_frame_set_visibility(win.ld_frame, mode == .Server)
		win.deco_mode = mode
		return
	}
	if win.decoration == nil {
		win.deco_mode = .Client
		return
	}
	zxdg_toplevel_decoration_v1_set_mode(win.decoration, mode == .Server ? 2 : 1)
	win.deco_mode = mode
}

// window_has_ssd reports whether the window currently uses server-side
// (or libdecor-native) decorations.
window_has_ssd :: proc(win: ^Window) -> bool {
	return win != nil && win.deco_mode == .Server
}

@(private = "file")
window_toplevel :: proc(win: ^Window) -> ^xdg_toplevel {
	if win == nil { return nil }
	if win.ld_frame != nil {
		if t := libdecor_frame_get_xdg_toplevel(win.ld_frame); t != nil {
			win.toplevel = t
		}
	}
	return win.toplevel
}

// window_start_move requests an interactive move using the last input
// serial. Returns false when no seat/serial/toplevel is available.
window_start_move :: proc(win: ^Window) -> bool {
	if win == nil || win.disp == nil || win.disp.seat == nil { return false }
	serial := win.disp.last_input_serial
	if serial == 0 { return false }
	if win.ld_frame != nil {
		if window_toplevel(win) == nil { return false }
		libdecor_frame_move(win.ld_frame, win.disp.seat, serial)
		return true
	}
	if win.toplevel == nil { return false }
	xdg_toplevel_move(win.toplevel, win.disp.seat, serial)
	return true
}

// window_start_resize requests an interactive resize on `edge` using the
// last input serial.
window_start_resize :: proc(win: ^Window, edge: Window_Resize_Edge) -> bool {
	if win == nil || win.disp == nil || win.disp.seat == nil { return false }
	if edge == .None { return false }
	serial := win.disp.last_input_serial
	if serial == 0 { return false }
	if win.ld_frame != nil {
		if window_toplevel(win) == nil { return false }
		libdecor_frame_resize(win.ld_frame, win.disp.seat, serial, edge)
		return true
	}
	if win.toplevel == nil { return false }
	xdg_toplevel_resize(win.toplevel, win.disp.seat, serial, xdg_resize_edge_for(edge))
	return true
}

// window_set_minimized minimizes the window.
window_set_minimized :: proc(win: ^Window) {
	if win == nil { return }
	if win.ld_frame != nil {
		if window_toplevel(win) != nil { libdecor_frame_set_minimized(win.ld_frame) }
		return
	}
	if win.toplevel != nil { xdg_toplevel_set_minimized(win.toplevel) }
}

// window_set_maximized maximizes (or restores) the window.
window_set_maximized :: proc(win: ^Window, maximized: bool = true) {
	if win == nil { return }
	if win.ld_frame != nil {
		if window_toplevel(win) == nil { return }
		if maximized {
			libdecor_frame_set_maximized(win.ld_frame)
		} else {
			libdecor_frame_unset_maximized(win.ld_frame)
		}
		return
	}
	if win.toplevel == nil { return }
	if maximized {
		xdg_toplevel_set_maximized(win.toplevel)
	} else {
		xdg_toplevel_unset_maximized(win.toplevel)
	}
}

// window_set_fullscreen enters or leaves fullscreen mode.
window_set_fullscreen :: proc(win: ^Window, fullscreen: bool = true) {
	if win == nil { return }
	top := window_toplevel(win)
	if top == nil { return }
	if fullscreen {
		xdg_toplevel_set_fullscreen(top, nil)
	} else {
		xdg_toplevel_unset_fullscreen(top)
	}
}

// window_set_parent marks `win` as a transient child of `parent` (pass nil to clear).
window_set_parent :: proc(win: ^Window, parent: ^Window) {
	if win == nil { return }
	top := window_toplevel(win)
	if top == nil { return }
	ptop := parent != nil ? window_toplevel(parent) : nil
	xdg_toplevel_set_parent(top, ptop)
}

// window_set_title updates the window title.
window_set_title :: proc(win: ^Window, title: cstring) {
	if win == nil || title == nil { return }
	if win.ld_frame != nil {
		libdecor_frame_set_title(win.ld_frame, title)
		return
	}
	if win.toplevel != nil { xdg_toplevel_set_title(win.toplevel, title) }
}

// window_set_min_size sets the minimum content size (logical px).
window_set_min_size :: proc(win: ^Window, w: i32, h: i32) {
	if win == nil { return }
	if win.ld_frame != nil {
		libdecor_frame_set_min_content_size(win.ld_frame, w, h)
		if win.configured && window_toplevel(win) != nil {
			libdecor_apply_content_size(win)
		}
		return
	}
	if win.toplevel != nil { xdg_toplevel_set_min_size(win.toplevel, w, h) }
}

// window_set_max_size sets the maximum content size (logical px).
window_set_max_size :: proc(win: ^Window, w: i32, h: i32) {
	if win == nil { return }
	if win.ld_frame != nil {
		libdecor_frame_set_max_content_size(win.ld_frame, w, h)
		if win.configured && window_toplevel(win) != nil {
			libdecor_apply_content_size(win)
		}
		return
	}
	if win.toplevel != nil { xdg_toplevel_set_max_size(win.toplevel, w, h) }
}

// window_show_menu asks the compositor to show the window menu at
// surface-local (x, y).
window_show_menu :: proc(win: ^Window, x: i32, y: i32) -> bool {
	if win == nil || win.disp == nil || win.disp.seat == nil { return false }
	serial := win.disp.last_input_serial
	if serial == 0 { return false }
	if win.ld_frame != nil {
		if window_toplevel(win) == nil { return false }
		libdecor_frame_show_window_menu(win.ld_frame, win.disp.seat, serial, x, y)
		return true
	}
	if win.toplevel == nil { return false }
	xdg_toplevel_show_window_menu(win.toplevel, win.disp.seat, serial, x, y)
	return true
}

// shm_argb_buffer copies straight-alpha RGBA pixels into a wl_shm
// ARGB8888 buffer (premultiplied, little-endian) backed by a memfd. The
// returned buffer owns the pool storage; the caller destroys it when
// done. Returns nil when shm/arguments/allocation are invalid.
@(private)
shm_argb_buffer :: proc(disp: ^Display, rgba: []u8, w, h: i32) -> ^wl_buffer {
	if disp == nil || disp.shm == nil || w <= 0 || h <= 0 { return nil }
	pixels_count := i64(w) * i64(h)
	if i64(len(rgba)) < pixels_count * 4 { return nil }
	size := i32(pixels_count * 4)
	mem, merr := linux.memfd_create("chiib-shm", {.CLOEXEC})
	if merr != .NONE { return nil }
	if linux.ftruncate(mem, i64(size)) != .NONE {
		_ = close(i32(mem))
		return nil
	}
	mapped, mmap_err := linux.mmap(0, uint(size), {.READ, .WRITE}, {.SHARED}, mem)
	if mmap_err != .NONE || mapped == nil {
		_ = close(i32(mem))
		return nil
	}
	pixels := cast([^]u8)mapped
	for i in 0..<int(pixels_count) {
		src := i * 4
		a := u32(rgba[src + 3])
		r := u32(rgba[src + 0]) * a / 255
		g := u32(rgba[src + 1]) * a / 255
		b := u32(rgba[src + 2]) * a / 255
		pixels[src + 0] = u8(b)
		pixels[src + 1] = u8(g)
		pixels[src + 2] = u8(r)
		pixels[src + 3] = u8(a)
	}
	_ = linux.munmap(mapped, uint(size))
	pool := wl_shm_create_pool(disp.shm, i32(mem), size)
	if pool == nil {
		_ = close(i32(mem))
		return nil
	}
	buf := wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, 0)
	wl_shm_pool_destroy(pool)
	_ = close(i32(mem))
	return buf
}

// window_set_icon sets the toplevel icon from straight-alpha RGBA pixels
// (w == h, `rgba` length w*h*4) via xdg-toplevel-icon-v1. Returns false
// when the protocol is unavailable, the toplevel isn't mapped, or the
// arguments/backing allocation are invalid. Pixels are at scale 1.
window_set_icon :: proc(win: ^Window, rgba: []u8, w: i32, h: i32) -> bool {
	if win == nil || win.disp == nil || win.disp.icon_manager == nil { return false }
	if w <= 0 || h <= 0 || w != h { return false }
	toplevel := window_toplevel(win)
	if toplevel == nil { return false }
	buf := shm_argb_buffer(win.disp, rgba, w, h)
	if buf == nil { return false }
	icon := xdg_toplevel_icon_manager_v1_create_icon(win.disp.icon_manager)
	if icon == nil {
		wl_buffer_destroy(buf)
		return false
	}
	xdg_toplevel_icon_v1_add_buffer(icon, buf, 1)
	xdg_toplevel_icon_manager_v1_set_icon(win.disp.icon_manager, toplevel, icon)
	old_icon := win.icon
	old_buf := win.icon_buffer
	win.icon = icon
	win.icon_buffer = buf
	if old_icon != nil { xdg_toplevel_icon_v1_destroy(old_icon) }
	if old_buf != nil { wl_buffer_destroy(old_buf) }
	return true
}

on_toplevel_close :: proc "c" (data: rawptr, top: ^xdg_toplevel) {
	context = runtime.default_context()
	win := cast(^Window)wl_proxy_get_user_data(top)
	if win == nil { return }
	win.close_requested = true
	append(&win.events, Platform_Event{kind = .Close_Request})
}

on_toplevel_bounds :: proc "c" (data: rawptr, top: ^xdg_toplevel, w: i32, h: i32) { _ = data; _ = top; _ = w; _ = h }
on_toplevel_caps :: proc "c" (data: rawptr, top: ^xdg_toplevel, caps: rawptr) {
	context = runtime.default_context()
	win := cast(^Window)wl_proxy_get_user_data(top)
	if win == nil { return }
	out: bit_set[Wm_Capability]
	if caps != nil {
		arr := cast(^Wl_Array)caps
		count := int(arr.size / size_of(u32))
		vals := cast([^]u32)arr.data
		if vals != nil {
			for i in 0..<count {
				switch vals[i] {
				case XDG_TOPLEVEL_WM_CAP_WINDOW_MENU: out += {.Window_Menu}
				case XDG_TOPLEVEL_WM_CAP_MAXIMIZE:    out += {.Maximize}
				case XDG_TOPLEVEL_WM_CAP_FULLSCREEN:  out += {.Fullscreen}
				case XDG_TOPLEVEL_WM_CAP_MINIMIZE:    out += {.Minimize}
				}
			}
		}
	}
	win.wm_capabilities = out
}

toplevel_listener := ToplevelListener{on_toplevel_configure, on_toplevel_close, on_toplevel_bounds, on_toplevel_caps}


// window_native_surface exposes the borrowed native handles for Vulkan
// surface creation without leaking Wayland types into other packages.
window_native_surface :: proc(win: ^Window) -> plat.Native_Surface {
	if win == nil || win.disp == nil || win.surface == nil { return {} }
	return plat.Native_Surface{backend = .Wayland, display = rawptr(win.disp.d), surface = rawptr(win.surface)}
}
