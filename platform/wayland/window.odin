package wayland

// Window + event pump over the vendored bindings (plan §7).
//
// Commit discipline (load-bearing): the viewport is bound
// unconditionally at creation; destination geometry is marshaled
// ONLY by the committing side immediately before the present that
// commits the buffer, and only on change (§7). With Vulkan WSI the
// present itself attaches+commits the buffer (Mesa wsi), so geometry
// marshaling happens right before vkQueuePresentKHR via
// marshal_pending_geometry().
//
// Event pump: prepare_read/poll/read_events discipline (the slice-0
// spike proved bare dispatch_timeout segfaults; roundtrip converges
// too slowly for interactive input). poll(2) is bound directly —
// this platform module owns its foreign blocks (AGENTS.md).
//
// Input subset (v1): pointer motion/button/axis, keyboard named keys
// + letters via a small evdev table (shift from wl_keyboard
// modifiers). Full xkbcommon text/IME arrives with the IME work
// (slice 9); fractional scale likewise (integer output scale here).

import "core:c"
import "core:mem"
import "base:runtime"
import "core:sys/linux"
import "core:sys/posix"
import ui "chiib:ui"
import plat "chiib:platform"
import dbus "chiib:platform/dbus"

// INVARIANT (contained unsafe): poll(2) and close(2) go through
// core:sys/posix so Android's nfds_t (u32) and desktop Linux's (u64) share
// one ABI-correct declaration; wl_array is the libwayland ABI mirror.
Poll_Fd :: posix.pollfd

// wl_array ABI mirror (wayland-util.h): size, alloc, data.
Wl_Array :: struct {
	size:  uint,
	alloc: uint,
	data:  rawptr,
}

poll :: proc(fds: [^]Poll_Fd, nfds: posix.nfds_t, timeout_ms: i32) -> i32 {
	return i32(posix.poll(fds, nfds, c.int(timeout_ms)))
}

close :: proc "c" (fd: i32) -> i32 {
	return posix.close(posix.FD(fd)) == .OK ? 0 : -1
}

POLLIN  :: posix.Poll_Event{.IN}
POLLOUT :: posix.Poll_Event{.OUT}
POLLERR :: posix.Poll_Event{.ERR}
POLLHUP :: posix.Poll_Event{.HUP}

XDG_TOPLEVEL_STATE_MAXIMIZED    :: u32(1)
XDG_TOPLEVEL_STATE_FULLSCREEN   :: u32(2)
XDG_TOPLEVEL_STATE_RESIZING     :: u32(3)
XDG_TOPLEVEL_STATE_ACTIVATED    :: u32(4)
XDG_TOPLEVEL_STATE_TILED_LEFT   :: u32(5)
XDG_TOPLEVEL_STATE_TILED_RIGHT  :: u32(6)
XDG_TOPLEVEL_STATE_TILED_TOP    :: u32(7)
XDG_TOPLEVEL_STATE_TILED_BOTTOM :: u32(8)
XDG_TOPLEVEL_STATE_SUSPENDED    :: u32(9)

XDG_TOPLEVEL_WM_CAP_WINDOW_MENU :: u32(1)
XDG_TOPLEVEL_WM_CAP_MAXIMIZE    :: u32(2)
XDG_TOPLEVEL_WM_CAP_FULLSCREEN  :: u32(3)
XDG_TOPLEVEL_WM_CAP_MINIMIZE    :: u32(4)

// Window_Tile_Edge names which edges of a toplevel are tiled by the compositor.
Window_Tile_Edge :: enum u8 { Left, Right, Top, Bottom }

// Wm_Capability names compositor-supported toplevel operations reported via
// xdg_toplevel.wm_capabilities (xdg-shell v5+).
Wm_Capability :: enum u8 { Window_Menu, Maximize, Fullscreen, Minimize }

ALL_WM_CAPABILITIES :: bit_set[Wm_Capability]{.Window_Menu, .Maximize, .Fullscreen, .Minimize}

Platform_Event_Kind :: enum u8 {
	Pointer_Move, Pointer_Relative_Move, Pointer_Button, Pointer_Axis, Pointer_Leave,
	Key_Press, Key_Release, Text_Input,
	Configure, Close_Request, Focus_In, Focus_Out,
	Visibility_Changed, Ime_Preedit, Ime_Delete_Surrounding,
	Drag_Enter, Drag_Motion, Drag_Leave, Drag_Drop, Drag_Drop_Failed, Drag_Out_Ended,
}

Platform_Event :: struct {
	kind:   Platform_Event_Kind,
	x, y:   f32, // surface-local px (pointer/axis)
	button: i32, // BTN_LEFT=0x110 etc. (mapped at shell boundary)
	delta:  f32, // axis lines (wheel)
	discrete: bool, // axis came from axis_discrete/axis_value120 (whole lines)
	code:   u32, // evdev keycode (Key_Press/Release)
	mods:   u32, // ui.Mods_* bits
	base:   rune, // unmodified character for shortcut matching (0 if none)
	text: string, // Text_Input / Ime_Preedit / Drag_Drop (owned until consumed by shell)
	mime: string, // Drag_Drop / Drag_Drop_Failed negotiated MIME (borrowed static)
	ime_cursor: i32, // Ime_Preedit: cursor_begin byte offset (<0 = hidden)
	ime_cursor_end: i32, // Ime_Preedit: cursor_end byte offset
	before_bytes: u32, // Ime_Delete_Surrounding: UTF-8 bytes before caret
	after_bytes: u32, // Ime_Delete_Surrounding: UTF-8 bytes after caret
	w, h:   i32, // Configure size (logical px)
	scale:  i32,
	pressed: bool,
	repeat: bool, // Key_Press/Text_Input from OS repeat
	accepted: bool, // Drag_Out_Ended: drop accepted by the target
	frame:  u32, // wl_pointer frame sequence (per-frame discrete tracking)
	ui_code: ui.Key_Code, // XKB keysym mapping (Unknown -> evdev fallback)
	pointer_kind: plat.Pointer_Kind, // Mouse / Touch / Pen (tablet-v2)
	pressure: f32, // normalized 0..1 stylus pressure
	tilt_x:   f32, // stylus X tilt (degrees)
	tilt_y:   f32, // stylus Y tilt (degrees)
	time_ms:  u32, // Wayland event timestamp (ms)
}

// Raw_Pointer_Hook is an optional synchronous pre-UI callback invoked during
// pump() on pointer/relative/tablet events. Returning true consumes the event
// so it is not queued into win.events.
Raw_Pointer_Hook :: #type proc(win: ^Window, ev: Platform_Event, user: rawptr) -> bool

Display :: struct {
	d:               ^wl_display,
	registry:        ^wl_registry,
	compositor:      ^wl_compositor,
	subcompositor:   ^wl_subcompositor,
	wm_base:         ^xdg_wm_base,
	viewporter:      ^wp_viewporter,
	frac_manager:    ^wp_fractional_scale_manager_v1,
	seat:            ^wl_seat,
	shm:             ^wl_shm,
	cursor_theme:    ^wl_cursor_theme,
	cursor_surface:  ^wl_surface,
	cursor_shape_mgr: ^wp_cursor_shape_manager_v1,
	cursor_shape_dev: ^wp_cursor_shape_device_v1,
	cursor_theme_scale: i32,
	cursor_dirty:    bool,
	ptr_enter_serial: u32, // dedicated pointer-enter serial (set_cursor)
	cursor_shape:    u8,
	pointer:         ^wl_pointer,
	keyboard:        ^wl_keyboard,
	windows:         [dynamic]^Window,
	outputs:         [dynamic]^wl_output,
	output_scales:   [dynamic]i32, // parallel to outputs: wl_output.scale per output
	output_scale:    i32, // last/max observed integer scale (cursor + defaults)
	wake_fd:         i32, // eventfd: cross-thread wake into pump's poll set
	woken:           bool,
	last_input_serial:         u32,
	last_pointer_press_serial: u32, // latest pointer button press serial (start_drag)
	pointer_buttons_down:      u32,
	deco_manager:    ^zxdg_decoration_manager_v1,
	libdecor:        ^libdecor,
	icon_manager:    ^xdg_toplevel_icon_manager_v1,
	activation_mgr:  ^xdg_activation_v1,
	activation_tokens: [dynamic]^Activation_Request,
	bg_effect_mgr:   ^ext_background_effect_manager_v1,
	bg_effect_caps:  u32,
	data_device_mgr: ^wl_data_device_manager,
	data_device:     ^wl_data_device,
	drag_offer:      ^wl_data_offer,
	drag_offer_info: ^Offer_Info,
	drag_window:     ^Window,
	drag_serial:     u32,
	drag_x:          f32,
	drag_y:          f32,
	drag_accepted:   bool, // drag_answer accepted the current offer
	drag_chosen_mime: string, // canonical MIME chosen for the current drag
	drag_source:     ^Drag_Source,
	primary_mgr:     ^zwp_primary_selection_device_manager_v1,
	primary_device:  ^zwp_primary_selection_device_v1,
	clip_offer:      ^wl_data_offer,
	clip_offer_info: ^Offer_Info,
	clip_source:     ^Clip_Source,
	primary_offer:   ^zwp_primary_selection_offer_v1,
	primary_offer_info: ^Offer_Info,
	primary_source:  ^Clip_Source,
	text_input_mgr:  ^zwp_text_input_manager_v3,
	text_input:      ^zwp_text_input_v3,
	ptr_constraints_mgr: ^zwp_pointer_constraints_v1,
	rel_ptr_mgr:     ^zwp_relative_pointer_manager_v1,
	rel_pointer:     ^zwp_relative_pointer_v1,
	locked_pointer:  ^zwp_locked_pointer_v1,
	locked_window:   ^Window,
	pointer_locked:  bool,
	tablet_mgr:      ^zwp_tablet_manager_v2,
	tablet_seat:     ^zwp_tablet_seat_v2,
	tablets:         [dynamic]^zwp_tablet_v2,
	tablet_tools:    [dynamic]^Tablet_Tool_State,
	tearing_mgr:     ^wp_tearing_control_manager_v1,
	raw_pointer_cb:  Raw_Pointer_Hook,
	raw_pointer_user: rawptr,
	session_bus:     ^dbus.Connection,
	tray_state:      ^Tray_State,
	tray_events:     [dynamic]Tray_Event,
	shortcut_state:  ^Shortcut_State,
	shortcut_events: [dynamic]Shortcut_Event,
	appearance_tried: bool,
	color_scheme:    Color_Scheme,
	color_scheme_dirty: bool,
	reduced_motion:       Reduced_Motion,
	reduced_motion_dirty: bool,
	atspi_state:     ^Atspi_State,
	atspi_actions:   [dynamic]Atspi_Action,
	ime_focused:     ^Window,
	ime_sent_once:   bool,
	ime_enabled_last: bool,
	ime_cursor_last: [4]i32,
	ime_cursor_last_valid: bool,
	ime_batch_preedit: string,
	ime_batch_preedit_begin: i32,
	ime_batch_preedit_end: i32,
	ime_batch_commit: string,
	ime_batch_delete_before: u32,
	ime_batch_delete_after: u32,
	xkb_ctx:         ^xkb_context,
	xkb_keymap:      ^xkb_keymap,
	xkb_state:       ^xkb_state,
	xkb_compose_table: ^xkb_compose_table,
	xkb_compose_state: ^xkb_compose_state,
	xkb_group:       u32,
	mods:            u32, // current ui.Mods_* bits (keyboard/pointer global)
	repeat_fd:       i32, // timerfd for OS key repeat (-1 = absent)
	repeat_rate:     i32, // repeat_info rate (Hz; 0 = repeat disabled)
	repeat_delay:    i32, // repeat_info initial delay (ms)
	repeat_code:     u32, // evdev code currently repeating (0 = disarmed)
	axis120_x:       bool,
	axis120_y:       bool,
	ptr_frame_start: int,
	ptr_frame_no:    u32,
	pending_writes:  [dynamic]Pending_Write,
	pending_drop:    bool,
	offers:          [dynamic]Offer_Entry,
	allocator:       mem.Allocator,
	pointer_focus:   ^Window,
	keyboard_focus:  ^Window,
}

Window :: struct {
	disp:            ^Display,
	surface:         ^wl_surface,
	xdg_surface:     ^xdg_surface,
	toplevel:        ^xdg_toplevel,
	ld_frame:        ^libdecor_frame,
	viewport:        ^wp_viewport,
	tearing_ctrl:    ^wp_tearing_control_v1,
	tearing_async:   bool,
	frac_scale_obj:  ^wp_fractional_scale_v1,
	scale_frac:      u32, // preferred scale x120 (120 = 1.0); 0 = unset (integer fallback)
	pref_scale_received: bool, // wl_surface.preferred_buffer_scale arrived
	pref_scale:      i32,
	entered_outputs: [dynamic]^wl_output, // outputs this surface entered
	w, h:            i32, // configured logical size
	scale:           i32,
	configured:      bool, // initial xdg_surface.configure arrived
	close_requested: bool,
	resized:         bool, // configure arrived since last present
	geo_dirty:       bool, // viewport dest/geometry needs marshal at next present
	last_dest_w:     i32,
	last_dest_h:     i32,
	last_geom_w:     i32,
	last_geom_h:     i32,
	last_buffer_scale: i32,
	events:          [dynamic]Platform_Event,
	pending_serial:  u32,
	has_pending:     bool,
	mods:            u32, // current depressed modifiers (ui bits)
	last_px, last_py: f32, // last pointer surface-local position (axis events)
	bufs_w:          i32, // swapchain buffer size set by shell before present
	bufs_h:          i32,
	activated:       bool,
	maximized:       bool,
	fullscreen:      bool,
	resizing:        bool,
	suspended:       bool, // xdg_toplevel suspended (hidden) state
	tiled:           bit_set[Window_Tile_Edge],
	wm_capabilities: bit_set[Wm_Capability],
	decoration:      ^zxdg_toplevel_decoration_v1,
	deco_mode:       Decoration_Mode,
	backdrop_effective: Window_Backdrop,
	bg_effect:       ^ext_background_effect_surface_v1,
	opaque_dirty:    bool,
	opaque_holes:    [dynamic][4]i32,
	icon:            ^xdg_toplevel_icon_v1,
	icon_buffer:     ^wl_buffer,
	frame_cb:        ^wl_callback,
	frame_pending:   bool,
}

@(private)
Activation_Request :: struct {
	disp:    ^Display,
	win:     ^Window,
	surface: ^wl_surface,
	token:   ^xdg_activation_token_v1,
}

// Window_Resize_Edge names the edge for an interactive resize request.
Window_Resize_Edge :: enum u8 { None, Top, Bottom, Left, Top_Left, Bottom_Left, Right, Top_Right, Bottom_Right }

// xdg_resize_edge_for maps Window_Resize_Edge to xdg_toplevel.resize edges.
xdg_resize_edge_for :: proc(edge: Window_Resize_Edge) -> u32 {
	switch edge {
	case .None:          return 0
	case .Top:           return 1
	case .Bottom:        return 2
	case .Left:          return 4
	case .Top_Left:      return 5
	case .Bottom_Left:   return 6
	case .Right:         return 8
	case .Top_Right:     return 9
	case .Bottom_Right:  return 10
	}
	return 0
}

// libdecor_resize_edge_for maps Window_Resize_Edge to libdecor_resize_edge.
libdecor_resize_edge_for :: proc(edge: Window_Resize_Edge) -> i32 {
	switch edge {
	case .None:          return 0
	case .Top:           return 1
	case .Bottom:        return 2
	case .Left:          return 3
	case .Top_Left:      return 4
	case .Bottom_Left:   return 5
	case .Right:         return 6
	case .Top_Right:     return 7
	case .Bottom_Right:  return 8
	}
	return 0
}

// Decoration_Mode is the server/client decoration preference (Client
// means CSD; the engine itself does not draw a CSD band yet).
Decoration_Mode :: enum u8 { Server, Client }

Error :: enum { None, Connect_Failed, No_Display, Protocol_Missing }

// --- listener shapes (additions beyond bindings.odin) ---------------------

Pointer_Listener :: struct {
	enter:        proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, surface: ^wl_surface, sx: wl_fixed, sy: wl_fixed),
	leave:        proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, surface: ^wl_surface),
	motion:       proc "c" (data: rawptr, p: ^wl_pointer, time: u32, sx: wl_fixed, sy: wl_fixed),
	button:       proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, time: u32, button: u32, state: u32),
	axis:         proc "c" (data: rawptr, p: ^wl_pointer, time: u32, axis: u32, value: wl_fixed),
	frame:        proc "c" (data: rawptr, p: ^wl_pointer),
	axis_source:  proc "c" (data: rawptr, p: ^wl_pointer, axis_source: u32),
	axis_stop:    proc "c" (data: rawptr, p: ^wl_pointer, time: u32, axis: u32),
	axis_discrete: proc "c" (data: rawptr, p: ^wl_pointer, axis: u32, discrete: i32),
	axis_value120: proc "c" (data: rawptr, p: ^wl_pointer, axis: u32, value120: i32),
}

Keyboard_Listener :: struct {
	keymap:    proc "c" (data: rawptr, k: ^wl_keyboard, format: u32, fd: i32, size: u32),
	enter:     proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, surface: ^wl_surface, keys: rawptr),
	leave:     proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, surface: ^wl_surface),
	key:       proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, time: u32, key: u32, state: u32),
	modifiers: proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, depressed: u32, latched: u32, locked: u32, group: u32),
	repeat_info: proc "c" (data: rawptr, k: ^wl_keyboard, rate: i32, delay: i32),
}

Seat_Listener :: struct {
	capabilities: proc "c" (data: rawptr, s: ^wl_seat, caps: u32),
	name:         proc "c" (data: rawptr, s: ^wl_seat, name: cstring),
}

FractionalScaleListener :: struct {
	preferred_scale: proc "c" (data: rawptr, obj: ^wp_fractional_scale_v1, scale: u32),
}

Output_Listener :: struct {
	geometry:    proc "c" (data: rawptr, o: ^wl_output, x: i32, y: i32, pw: i32, ph: i32, sub: i32, make: cstring, model: cstring, trans: i32),
	mode:        proc "c" (data: rawptr, o: ^wl_output, flags: u32, w: i32, h: i32, refresh: i32),
	done:        proc "c" (data: rawptr, o: ^wl_output),
	scale:       proc "c" (data: rawptr, o: ^wl_output, factor: i32),
	name:        proc "c" (data: rawptr, o: ^wl_output, name: cstring),
	description: proc "c" (data: rawptr, o: ^wl_output, description: cstring),
}

// --- connection -----------------------------------------------------------

// ignore_sigpipe makes early-closing clipboard/D&D readers surface EPIPE
// from write() instead of terminating the process. Containment invariant:
// the only signal disposition the platform sets; process-wide by design.
ignore_sigpipe :: proc() {
	_ = posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
}

display_connect :: proc(allocator: mem.Allocator) -> (^Display, Error) {
	ignore_sigpipe()
	ensure_interfaces()
	d := wl_display_connect(nil)
	if d == nil { return nil, .Connect_Failed }
	disp := new(Display, allocator)
	disp.d = d
	disp.allocator = allocator
	disp.windows.allocator = allocator
	disp.outputs.allocator = allocator
	disp.output_scales.allocator = allocator
	disp.pending_writes.allocator = allocator
	disp.offers.allocator = allocator
	disp.output_scale = 1
	disp.wake_fd = -1
	disp.repeat_fd = -1
	disp.repeat_rate = 25
	disp.repeat_delay = 400
	disp.activation_tokens.allocator = allocator
	disp.tray_events.allocator = allocator
	disp.shortcut_events.allocator = allocator
	disp.atspi_actions.allocator = allocator
	if efd, eerr := linux.eventfd(0, {.NONBLOCK, .CLOEXEC}); eerr == .NONE {
		disp.wake_fd = i32(efd)
	}
	if tfd, terr := linux.timerfd_create(.MONOTONIC, {.NONBLOCK, .CLOEXEC}); terr == .NONE {
		disp.repeat_fd = i32(tfd)
	}
	if disp.wake_fd < 0 {
		wl_display_disconnect(d)
		free(disp, allocator)
		return nil, .Connect_Failed
	}

	reg := wl_display_get_registry(d)
	disp.registry = reg
	reg_data := disp
	wl_proxy_add_listener(reg, &registry_listener, reg_data)
	wl_proxy_set_user_data(reg, reg_data)
	// bounded roundtrips until globals arrive (compositor + xdg_wm_base)
	for _ in 0..<4 {
		if disp.compositor != nil && disp.wm_base != nil { break }
		if wl_display_roundtrip(d) < 0 { break }
	}
	if disp.compositor == nil || disp.wm_base == nil {
		display_disconnect(disp)
		return nil, .Protocol_Missing
	}
	// The seat's capabilities (pointer/keyboard) and the keyboard keymap
	// arrive in follow-up events after the registry binds the seat; drain
	// them before any window is mapped so the first key press cannot race
	// the keyboard binding.
	if disp.seat != nil && (disp.pointer == nil || disp.keyboard == nil) {
		_ = wl_display_roundtrip(d)
	}
	if disp.keyboard != nil && disp.xkb_keymap == nil {
		_ = wl_display_roundtrip(d)
	}
	optional_protocols_setup(disp)
	return disp, .None
}

display_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	for o in disp.outputs { wl_output_release(o) }
	delete(disp.outputs)
	delete(disp.output_scales)
	delete(disp.windows)
	for pw in disp.pending_writes {
		if pw.fd >= 0 { _ = close(pw.fd) }
		if pw.data != nil { delete(pw.data, disp.allocator) }
	}
	delete(disp.pending_writes)
	if disp.registry != nil { wl_proxy_destroy(disp.registry); disp.registry = nil }
	if disp.cursor_surface != nil { wl_surface_destroy(disp.cursor_surface) }
	if disp.cursor_theme != nil { wl_cursor_theme_destroy(disp.cursor_theme) }
	ime_disconnect(disp)
	pointer_lock_disconnect(disp)
	tablet_disconnect(disp)
	if disp.tearing_mgr != nil {
		wp_tearing_control_manager_v1_destroy(disp.tearing_mgr)
		disp.tearing_mgr = nil
	}
	if disp.text_input != nil { zwp_text_input_v3_destroy(disp.text_input) }
	if disp.text_input_mgr != nil { zwp_text_input_manager_v3_destroy(disp.text_input_mgr) }
	dnd_disconnect(disp)
	clipboard_disconnect(disp)
	activation_disconnect(disp)
	tray_disconnect(disp)
	shortcuts_disconnect(disp)
	atspi_disconnect(disp)
	session_disconnect(disp)
	delete(disp.tray_events)
	delete(disp.shortcut_events)
	delete(disp.atspi_actions)
	xkb_disconnect(disp)
	if disp.cursor_shape_dev != nil { wp_cursor_shape_device_v1_destroy(disp.cursor_shape_dev); disp.cursor_shape_dev = nil }
	if disp.cursor_shape_mgr != nil { wp_cursor_shape_manager_v1_destroy(disp.cursor_shape_mgr); disp.cursor_shape_mgr = nil }
	if disp.icon_manager != nil { xdg_toplevel_icon_manager_v1_destroy(disp.icon_manager); disp.icon_manager = nil }
	if disp.primary_mgr != nil { zwp_primary_selection_device_manager_v1_destroy(disp.primary_mgr) }
	if disp.data_device_mgr != nil { wl_proxy_destroy(disp.data_device_mgr) }
	if disp.bg_effect_mgr != nil { ext_background_effect_manager_v1_destroy(disp.bg_effect_mgr) }
	if disp.deco_manager != nil { zxdg_decoration_manager_v1_destroy(disp.deco_manager) }
	libdecor_disconnect(disp)
	if disp.pointer != nil { wl_proxy_destroy(disp.pointer) }
	if disp.keyboard != nil { wl_proxy_destroy(disp.keyboard) }
	if disp.seat != nil { wl_proxy_destroy(disp.seat) }
	if disp.frac_manager != nil { wp_fractional_scale_manager_v1_destroy(disp.frac_manager) }
	if disp.viewporter != nil { wp_viewporter_destroy(disp.viewporter) }
	if disp.wm_base != nil { xdg_wm_base_destroy(disp.wm_base) }
	if disp.subcompositor != nil { wl_subcompositor_destroy(disp.subcompositor) }
	if disp.compositor != nil { wl_compositor_destroy(disp.compositor) }
	if disp.shm != nil { wl_proxy_destroy(disp.shm) }
	if disp.repeat_fd >= 0 { _ = close(disp.repeat_fd) }
	if disp.wake_fd >= 0 { _ = close(disp.wake_fd) }
	if disp.d != nil { wl_display_disconnect(disp.d) }
	free(disp, disp.allocator)
}

on_registry_global :: proc "c" (data: rawptr, registry: ^wl_registry, name: u32, iface: cstring, version: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if iface == nil { return }
	// compare by bytes (no libc strcmp dependency games)
	if cstr_eq(iface, "wl_compositor") {
		v := min(version, 6)
		disp.compositor = cast(^wl_compositor)wl_registry_bind(registry, name, &wl_compositor_interface, v)
	} else if cstr_eq(iface, "wl_subcompositor") {
		disp.subcompositor = cast(^wl_subcompositor)wl_registry_bind(registry, name, &wl_subcompositor_interface, min(version, 1))
	} else if cstr_eq(iface, "xdg_wm_base") {
		v := min(version, 6)
		disp.wm_base = cast(^xdg_wm_base)wl_registry_bind(registry, name, &xdg_wm_base_interface_inst, v)
		wl_proxy_add_listener(disp.wm_base, &wm_base_listener_shim, disp)
	} else if cstr_eq(iface, "wp_fractional_scale_manager_v1") {
		disp.frac_manager = cast(^wp_fractional_scale_manager_v1)wl_registry_bind(registry, name, &wp_fractional_scale_manager_v1_interface_inst, 1)
	} else if cstr_eq(iface, "wp_viewporter") {
		v := min(version, 1)
		disp.viewporter = cast(^wp_viewporter)wl_registry_bind(registry, name, &wp_viewporter_interface_inst, v)
	} else if cstr_eq(iface, "wl_shm") {
		disp.shm = cast(^wl_shm)wl_registry_bind(registry, name, &wl_shm_interface, min(version, 1))
	} else if cstr_eq(iface, "wl_seat") {
		v := min(version, 8)
		disp.seat = cast(^wl_seat)wl_registry_bind(registry, name, &wl_seat_interface, v)
		wl_proxy_add_listener(disp.seat, &seat_listener, disp)
	} else if cstr_eq(iface, "wp_cursor_shape_manager_v1") {
		v := min(version, 1)
		disp.cursor_shape_mgr = cast(^wp_cursor_shape_manager_v1)wl_registry_bind(registry, name, &wp_cursor_shape_manager_v1_interface_inst, v)
	} else if cstr_eq(iface, "xdg_toplevel_icon_manager_v1") {
		v := min(version, 1)
		disp.icon_manager = cast(^xdg_toplevel_icon_manager_v1)wl_registry_bind(registry, name, &xdg_toplevel_icon_manager_v1_interface_inst, v)
		if disp.icon_manager != nil {
			wl_proxy_add_listener(disp.icon_manager, &xdg_icon_mgr_listener, disp)
		}
	} else if cstr_eq(iface, "wl_output") {
		v := min(version, 4)
		out := cast(^wl_output)wl_registry_bind(registry, name, &wl_output_interface, v)
		wl_proxy_add_listener(out, &output_listener, disp)
		append(&disp.outputs, out)
		append(&disp.output_scales, i32(1))
	} else if cstr_eq(iface, "zxdg_decoration_manager_v1") {
		disp.deco_manager = cast(^zxdg_decoration_manager_v1)wl_registry_bind(registry, name, &zxdg_decoration_manager_v1_interface_inst, 1)
	} else if cstr_eq(iface, "ext_background_effect_manager_v1") {
		disp.bg_effect_mgr = cast(^ext_background_effect_manager_v1)wl_registry_bind(registry, name, &ext_background_effect_manager_v1_interface_inst, 1)
		if disp.bg_effect_mgr != nil {
			wl_proxy_add_listener(disp.bg_effect_mgr, &bg_manager_listener, disp)
		}
	} else if cstr_eq(iface, "wl_data_device_manager") {
		disp.data_device_mgr = cast(^wl_data_device_manager)wl_registry_bind(registry, name, &wl_data_device_manager_interface, min(version, 3))
	} else if cstr_eq(iface, "xdg_activation_v1") {
		disp.activation_mgr = cast(^xdg_activation_v1)wl_registry_bind(registry, name, &xdg_activation_v1_interface_inst, min(version, 1))
	} else if cstr_eq(iface, "zwp_primary_selection_device_manager_v1") {
		disp.primary_mgr = cast(^zwp_primary_selection_device_manager_v1)wl_registry_bind(registry, name, &zwp_primary_selection_device_manager_v1_interface_inst, 1)
	} else if cstr_eq(iface, "zwp_text_input_manager_v3") {
		disp.text_input_mgr = cast(^zwp_text_input_manager_v3)wl_registry_bind(registry, name, &zwp_text_input_manager_v3_interface_inst, 1)
	} else if cstr_eq(iface, "zwp_pointer_constraints_v1") {
		disp.ptr_constraints_mgr = cast(^zwp_pointer_constraints_v1)wl_registry_bind(registry, name, &zwp_pointer_constraints_v1_interface_inst, 1)
	} else if cstr_eq(iface, "zwp_relative_pointer_manager_v1") {
		disp.rel_ptr_mgr = cast(^zwp_relative_pointer_manager_v1)wl_registry_bind(registry, name, &zwp_relative_pointer_manager_v1_interface_inst, 1)
	} else if cstr_eq(iface, "zwp_tablet_manager_v2") {
		disp.tablet_mgr = cast(^zwp_tablet_manager_v2)wl_registry_bind(registry, name, &zwp_tablet_manager_v2_interface_inst, 1)
	} else if cstr_eq(iface, "wp_tearing_control_manager_v1") {
		disp.tearing_mgr = cast(^wp_tearing_control_manager_v1)wl_registry_bind(registry, name, &wp_tearing_control_manager_v1_interface_inst, 1)
	}
	optional_protocols_setup(disp)
}

on_registry_remove :: proc "c" (data: rawptr, registry: ^wl_registry, name: u32) { _ = data; _ = registry; _ = name }

on_icon_mgr_size :: proc "c" (data: rawptr, mgr: ^xdg_toplevel_icon_manager_v1, size: i32) {
	_ = data; _ = mgr; _ = size
}
on_icon_mgr_done :: proc "c" (data: rawptr, mgr: ^xdg_toplevel_icon_manager_v1) {
	_ = data; _ = mgr
}

xdg_icon_mgr_listener := Xdg_Toplevel_Icon_Manager_Listener{on_icon_mgr_size, on_icon_mgr_done}

// surface_window returns the Window owning `surface`, or nil for surfaces
// owned by another client-side layer (e.g. libdecor decoration
// subsurfaces, which carry libdecor's own user_data). The lookup is the
// display's own window table, never a proxy tag/user_data: third-party
// layers (libdecor, Mesa Vulkan WSI) may clobber those on live surfaces.
@(private)
surface_window :: proc(disp: ^Display, surface: ^wl_surface) -> ^Window {
	if disp == nil || surface == nil { return nil }
	for w in disp.windows {
		if w != nil && w.surface == surface { return w }
	}
	return nil
}

// display_remove_window unregisters a destroyed window from the display's
// window table.
@(private)
display_remove_window :: proc(disp: ^Display, win: ^Window) {
	if disp == nil || win == nil { return }
	for i in 0..<len(disp.windows) {
		if disp.windows[i] == win {
			ordered_remove(&disp.windows, i)
			return
		}
	}
}

registry_listener := RegistryListener{on_registry_global, on_registry_remove}
seat_listener := Seat_Listener{on_seat_caps, on_seat_name}
output_listener := Output_Listener{on_output_geo, on_output_mode, on_output_done, on_output_scale, on_output_name, on_output_desc}
wm_base_listener_shim := WmBaseListener{on_wm_base_ping}

cstr_eq :: proc(a: cstring, b: string) -> bool {
	pa := transmute([^]u8)a
	pb := transmute([^]u8)raw_data(b)
	for i in 0..<len(b) {
		if pa[i] != pb[i] { return false }
	}
	return pa[len(b)] == 0
}

on_wm_base_ping :: proc "c" (data: rawptr, base: ^xdg_wm_base, serial: u32) {
	context = runtime.default_context()
	xdg_wm_base_pong(base, serial)
}

on_seat_name :: proc "c" (data: rawptr, s: ^wl_seat, name: cstring) { _ = data; _ = s; _ = name }

on_seat_caps :: proc "c" (data: rawptr, s: ^wl_seat, caps: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	// WL_SEAT_CAPABILITY_POINTER = 1, WL_SEAT_CAPABILITY_KEYBOARD = 2
	if caps & 1 != 0 && disp.pointer == nil {
		disp.pointer = wl_seat_get_pointer(s)
		wl_proxy_add_listener(disp.pointer, &pointer_listener, disp)
		cursor_shape_setup(disp)
		relative_pointer_setup(disp)
	} else if caps & 1 == 0 {
		pointer_lock_release(disp)
		if disp.rel_pointer != nil {
			zwp_relative_pointer_v1_destroy(disp.rel_pointer)
			disp.rel_pointer = nil
		}
		if disp.cursor_shape_dev != nil {
			wp_cursor_shape_device_v1_destroy(disp.cursor_shape_dev)
			disp.cursor_shape_dev = nil
		}
		if disp.pointer != nil {
			wl_proxy_destroy(disp.pointer)
			disp.pointer = nil
		}
		disp.pointer_focus = nil
	}
	if caps & 2 != 0 && disp.keyboard == nil {
		disp.keyboard = wl_seat_get_keyboard(s)
		wl_proxy_add_listener(disp.keyboard, &keyboard_listener, disp)
	} else if caps & 2 == 0 {
		repeat_disarm(disp)
		if disp.keyboard != nil {
			wl_proxy_destroy(disp.keyboard)
			disp.keyboard = nil
		}
		disp.keyboard_focus = nil
	}
}

on_output_geo :: proc "c" (data: rawptr, o: ^wl_output, x: i32, y: i32, pw: i32, ph: i32, sub: i32, mk: cstring, model: cstring, tr: i32) { _ = data; _ = o }
on_output_mode :: proc "c" (data: rawptr, o: ^wl_output, flags: u32, w: i32, h: i32, refresh: i32) { _ = data; _ = o }
on_output_done :: proc "c" (data: rawptr, o: ^wl_output) { _ = data; _ = o }
@(private = "file")
output_index :: proc(disp: ^Display, o: ^wl_output) -> int {
	if disp == nil || o == nil { return -1 }
	for i in 0..<len(disp.outputs) {
		if disp.outputs[i] == o { return i }
	}
	return -1
}

@(private = "file")
output_scale_for :: proc(disp: ^Display, o: ^wl_output) -> i32 {
	i := output_index(disp, o)
	if i < 0 || i >= len(disp.output_scales) { return 1 }
	return max(disp.output_scales[i], 1)
}

on_output_scale :: proc "c" (data: rawptr, o: ^wl_output, factor: i32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	scale := max(factor, 1)
	i := output_index(disp, o)
	if i >= 0 && i < len(disp.output_scales) {
		disp.output_scales[i] = scale
	} else if o != nil {
		append(&disp.outputs, o)
		append(&disp.output_scales, scale)
		i = len(disp.outputs) - 1
	}
	if disp.output_scale != scale {
		disp.output_scale = scale
		disp.cursor_dirty = true
	}
	if disp.frac_manager == nil {
		for w in disp.windows { recompute_integer_scale(w) }
	}
}
on_output_name :: proc "c" (data: rawptr, o: ^wl_output, name: cstring) { _ = data; _ = o }
on_output_desc :: proc "c" (data: rawptr, o: ^wl_output, d: cstring) { _ = data; _ = o }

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

	// viewport bound unconditionally (§7); destination marshaled later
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
// immediately before present (§7): xdg_surface window geometry on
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
		// Marshal only on change, immediately before present (§7).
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

@(private = "file")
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

// --- pointer/keyboard callbacks ------------------------------------------

on_ptr_enter :: proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, surface: ^wl_surface, sx: wl_fixed, sy: wl_fixed) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || surface == nil { return }
	disp.last_input_serial = serial
	win := surface_window(disp, surface)
	if win == nil {
		// surface belongs to libdecor chrome (or another layer): not our content
		disp.pointer_focus = nil
		return
	}
	disp.pointer_focus = win
	disp.ptr_enter_serial = serial
	disp.ptr_frame_start = len(win.events)
	win.last_px = wl_fixed_to_f32(sx)
	win.last_py = wl_fixed_to_f32(sy)
	append(&win.events, Platform_Event{kind = .Pointer_Move, x = win.last_px, y = win.last_py, pressed = false, frame = disp.ptr_frame_no})
	if !disp.pointer_locked || disp.locked_window != win {
		disp.cursor_dirty = true
		apply_cursor(disp, disp.cursor_shape)
	}
}
on_ptr_leave :: proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, surface: ^wl_surface) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || surface == nil { return }
	win := surface_window(disp, surface)
	if win == nil { return }
	if disp.pointer_focus == win { disp.pointer_focus = nil }
	disp.pointer_buttons_down = 0
	append(&win.events, Platform_Event{kind = .Pointer_Leave})
}
on_ptr_motion :: proc "c" (data: rawptr, p: ^wl_pointer, time: u32, sx: wl_fixed, sy: wl_fixed) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp.pointer_focus != nil {
		disp.pointer_focus.last_px = wl_fixed_to_f32(sx)
		disp.pointer_focus.last_py = wl_fixed_to_f32(sy)
		ev := Platform_Event{kind = .Pointer_Move, x = disp.pointer_focus.last_px, y = disp.pointer_focus.last_py, mods = disp.mods, time_ms = time, frame = disp.ptr_frame_no}
		dispatch_raw_or_queue(disp, disp.pointer_focus, ev)
	}
}
on_ptr_button :: proc "c" (data: rawptr, p: ^wl_pointer, serial: u32, time: u32, button: u32, state: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	disp.last_input_serial = serial
	if state == 1 {
		disp.last_pointer_press_serial = serial
		disp.pointer_buttons_down += 1
	} else if disp.pointer_buttons_down > 0 {
		disp.pointer_buttons_down -= 1
	}
	if disp.pointer_focus != nil {
		ev := Platform_Event{kind = .Pointer_Button, x = disp.pointer_focus.last_px, y = disp.pointer_focus.last_py, button = i32(button), pressed = state == 1, mods = disp.mods, time_ms = time, frame = disp.ptr_frame_no}
		dispatch_raw_or_queue(disp, disp.pointer_focus, ev)
	}
}
on_ptr_axis :: proc "c" (data: rawptr, p: ^wl_pointer, time: u32, axis: u32, value: wl_fixed) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp.pointer_focus != nil {
		append(&disp.pointer_focus.events, Platform_Event{kind = .Pointer_Axis, x = disp.pointer_focus.last_px, y = disp.pointer_focus.last_py, button = i32(axis), delta = wl_fixed_to_f32(value), mods = disp.mods, frame = disp.ptr_frame_no})
	}
}
on_ptr_frame :: proc "c" (data: rawptr, p: ^wl_pointer) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	if disp.pointer_focus != nil {
		disp.ptr_frame_start = len(disp.pointer_focus.events)
	}
	disp.axis120_x = false
	disp.axis120_y = false
	disp.ptr_frame_no += 1
}
on_ptr_axis_src :: proc "c" (data: rawptr, p: ^wl_pointer, s: u32) { _ = data; _ = p; _ = s }
on_ptr_axis_stop :: proc "c" (data: rawptr, p: ^wl_pointer, time: u32, axis: u32) { _ = data; _ = p; _ = time; _ = axis }
on_ptr_axis_disc :: proc "c" (data: rawptr, p: ^wl_pointer, axis: u32, d: i32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.pointer_focus == nil { return }
	if axis == 0 && disp.axis120_y { return }
	if axis == 1 && disp.axis120_x { return }
	append(&disp.pointer_focus.events, Platform_Event{kind = .Pointer_Axis, x = disp.pointer_focus.last_px, y = disp.pointer_focus.last_py, button = i32(axis), delta = f32(d), discrete = true, mods = disp.mods, frame = disp.ptr_frame_no})
}

// axis_value120_to_lines converts high-resolution wheel units (120 per
// detent) to scroll lines.
axis_value120_to_lines :: proc(value120: i32) -> f32 {
	return f32(value120) / 120.0
}

on_ptr_axis_120 :: proc "c" (data: rawptr, p: ^wl_pointer, axis: u32, v: i32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.pointer_focus == nil || v == 0 { return }
	win := disp.pointer_focus
	// axis_value120 supersedes legacy axis_discrete on the same axis/frame
	start := max(disp.ptr_frame_start, 0)
	if start > len(win.events) { start = len(win.events) }
	for i := len(win.events) - 1; i >= start; i -= 1 {
		e := win.events[i]
		if e.kind == .Pointer_Axis && e.discrete && e.button == i32(axis) {
			ordered_remove(&win.events, i)
			break
		}
	}
	if axis == 0 {
		disp.axis120_y = true
	} else {
		disp.axis120_x = true
	}
	append(&win.events, Platform_Event{kind = .Pointer_Axis, x = win.last_px, y = win.last_py, button = i32(axis), delta = axis_value120_to_lines(v), discrete = true, mods = disp.mods, frame = disp.ptr_frame_no})
}

pointer_listener := Pointer_Listener{
	on_ptr_enter, on_ptr_leave, on_ptr_motion, on_ptr_button, on_ptr_axis,
	on_ptr_frame, on_ptr_axis_src, on_ptr_axis_stop, on_ptr_axis_disc, on_ptr_axis_120,
}

wl_fixed_to_f32 :: proc(f: wl_fixed) -> f32 { return f32(f) / 256.0 }

on_kbd_keymap :: proc "c" (data: rawptr, k: ^wl_keyboard, format: u32, fd: i32, size: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	_ = k
	if disp == nil || format != 1 {
		close_fd(fd)
		return
	}
	xkb_load_keymap(disp, fd, size)
}
on_kbd_enter :: proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, surface: ^wl_surface, keys: rawptr) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	disp.last_input_serial = serial
	if surface == nil { return }
	win := surface_window(disp, surface)
	if win == nil {
		disp.keyboard_focus = nil
		return
	}
	disp.keyboard_focus = win
	win.mods = disp.mods
	append(&win.events, Platform_Event{kind = .Focus_In})
}
on_kbd_leave :: proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, surface: ^wl_surface) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	win := surface_window(disp, surface)
	if win == nil { return }
	repeat_disarm(disp)
	if disp.keyboard_focus == win { disp.keyboard_focus = nil }
	append(&win.events, Platform_Event{kind = .Focus_Out})
}

// repeat_timerspec computes the timerfd itimerspec for OS key repeat:
// initial expiration after delay_ms, then rate_hz per second. Rate <= 0
// disarms (zero spec, false).
repeat_timerspec :: proc(delay_ms: i32, rate_hz: i32) -> (spec: linux.ITimer_Spec, armed: bool) {
	if rate_hz <= 0 { return {}, false }
	delay := max(delay_ms, 0)
	spec.value.time_sec = uint(delay / 1000)
	spec.value.time_nsec = uint(delay % 1000) * 1_000_000
	interval_ns := max(u64(1_000_000_000) / u64(rate_hz), u64(1))
	spec.interval.time_sec = uint(interval_ns / 1_000_000_000)
	spec.interval.time_nsec = uint(interval_ns % 1_000_000_000)
	return spec, true
}

@(private = "file")
repeat_disarm :: proc(disp: ^Display) {
	if disp == nil { return }
	disp.repeat_code = 0
	if disp.repeat_fd >= 0 {
		zero := linux.ITimer_Spec{}
		_ = linux.timerfd_settime(linux.Fd(disp.repeat_fd), {}, &zero, nil)
	}
}

@(private = "file")
repeat_arm :: proc(disp: ^Display, code: u32) {
	if disp == nil || disp.repeat_fd < 0 { return }
	spec, armed := repeat_timerspec(disp.repeat_delay, disp.repeat_rate)
	if !armed {
		repeat_disarm(disp)
		return
	}
	if linux.timerfd_settime(linux.Fd(disp.repeat_fd), {}, &spec, nil) == .NONE {
		disp.repeat_code = code
	}
}

@(private = "file")
repeat_emit_key :: proc(disp: ^Display, win: ^Window, code: u32) {
	text, base, _ := xkb_translate_key(disp, code)
	if win.mods & (ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super) == 0 && text != "" {
		append(&win.events, Platform_Event{kind = .Text_Input, text = text, mods = win.mods, repeat = true})
	} else if text != "" {
		delete(transmute([]u8)text, disp.allocator)
	}
	append(&win.events, Platform_Event{kind = .Key_Press, code = code, mods = win.mods, base = base, repeat = true, ui_code = xkb_key_ui_code(disp, code), frame = disp.ptr_frame_no})
}

@(private)
repeat_tick :: proc(disp: ^Display, expirations: u64) {
	if disp == nil { return }
	win := disp.keyboard_focus
	if win == nil || disp.repeat_code == 0 {
		repeat_disarm(disp)
		return
	}
	if expirations == 0 { return }
	// Catch up at most one repeat per poll: a stalled loop must not burst.
	repeat_emit_key(disp, win, disp.repeat_code)
}

on_kbd_key :: proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, time: u32, key: u32, state: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	disp.last_input_serial = serial
	win := disp.keyboard_focus
	if win == nil { return }
	if state == 1 {
		text, base, repeats := xkb_translate_key(disp, key)
		if win.mods & (ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super) == 0 && text != "" {
			append(&win.events, Platform_Event{kind = .Text_Input, text = text, mods = win.mods})
		} else if text != "" {
			delete(transmute([]u8)text, disp.allocator)
		}
		append(&win.events, Platform_Event{kind = .Key_Press, code = key, mods = win.mods, base = base, ui_code = xkb_key_ui_code(disp, key)})
		if disp.repeat_rate > 0 && repeats {
			repeat_arm(disp, key)
		}
	} else {
		base := xkb_key_base(disp, key)
		append(&win.events, Platform_Event{kind = .Key_Release, code = key, mods = win.mods, base = base, ui_code = xkb_key_ui_code(disp, key)})
		if key == disp.repeat_code {
			repeat_disarm(disp)
		}
	}
}
on_kbd_mods :: proc "c" (data: rawptr, k: ^wl_keyboard, serial: u32, depressed: u32, latched: u32, locked: u32, group: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	xkb_update_modifiers(disp, depressed, latched, locked, group)
	if win := disp.keyboard_focus; win != nil {
		win.mods = disp.mods
	}
}
on_kbd_repeat :: proc "c" (data: rawptr, k: ^wl_keyboard, rate: i32, delay: i32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	disp.repeat_rate = rate
	disp.repeat_delay = delay
	if rate <= 0 {
		repeat_disarm(disp)
	}
}

keyboard_listener := Keyboard_Listener{on_kbd_keymap, on_kbd_enter, on_kbd_leave, on_kbd_key, on_kbd_mods, on_kbd_repeat}

// evdev_char maps common evdev keycodes to ASCII (v1 subset, documented
// in window.odin header). Letters and punctuation honor shift.
evdev_char :: proc(code: u32, shift: bool) -> (u8, bool) {
	// letters rows (evdev: Q=16..P=25, A=30..L=38, Z=44..M=50)
	upper := u8('A')
	lower := u8('a')
	rows := [3]struct{ start: u32, letters: string }{
		{16, "qwertyuiop"}, {30, "asdfghjkl"}, {44, "zxcvbnm"},
	}
	for row in rows {
		if code >= row.start && code < row.start + u32(len(row.letters)) {
			ch := row.letters[code - row.start]
			if shift { return upper + (ch - lower), true }
			return ch, true
		}
	}
	if code >= 2 && code <= 11 { // digits 1..0
		d := (code - 1) % 10
		if shift {
			shifted := "!@#$%^&*()"
			return shifted[d], true
		}
		return u8('0' + d), true
	}
	if shift {
		switch code {
		case 12: return '_', true
		case 13: return '+', true
		case 26: return '{', true
		case 27: return '}', true
		case 39: return ':', true
		case 40: return '"', true
		case 41: return '~', true
		case 43: return '|', true
		case 51: return '<', true
		case 52: return '>', true
		case 53: return '?', true
		}
	} else {
		switch code {
		case 12: return '-', true
		case 13: return '=', true
		case 26: return '[', true
		case 27: return ']', true
		case 39: return ';', true
		case 40: return '\'', true
		case 41: return '`', true
		case 43: return '\\', true
		case 51: return ',', true
		case 52: return '.', true
		case 53: return '/', true
		case 57: return ' ', true
		}
	}
	return 0, false
}

// evdev_named maps evdev keycodes to ui.Key_Code (shell translates;
// platform passes raw codes through Platform_Event.code).
close_fd :: proc "c" (fd: i32) { _ = close(fd) }

// --- pump ------------------------------------------------------------------

@(private)
Flush_Outcome :: enum u8 { Ok, Would_Block, Error }

@(private)
classify_flush :: proc(rc: i32, err: posix.Errno) -> Flush_Outcome {
	if rc >= 0 { return .Ok }
	if err == .EAGAIN || err == .EWOULDBLOCK { return .Would_Block }
	return .Error
}

@(private)
Poll_Outcome :: enum u8 { Ready, Timeout, Interrupted, Error }

@(private)
classify_poll :: proc(rc: i32, err: posix.Errno) -> Poll_Outcome {
	if rc > 0 { return .Ready }
	if rc == 0 { return .Timeout }
	if err == .EINTR { return .Interrupted }
	return .Error
}

@(private)
display_poll_events :: proc(want_out: bool) -> posix.Poll_Event {
	if want_out { return {.IN, .OUT} }
	return {.IN}
}

// pump waits up to timeout_ms for events, dispatching everything
// available into window queues. Returns number dispatched (or -1 on
// display error). prepare_read discipline (spike-proven; never bare
// dispatch_timeout). The display fd is polled alongside the wake eventfd,
// the key-repeat timerfd, and libdecor's fd when active; an idle loop
// blocks with no timeout and zero wakeups until real input arrives.
pump :: proc(disp: ^Display, timeout_ms: i32) -> i32 {
	d := disp.d
	service_pending_writes(disp)
	dispatched: i32 = 0
	for wl_display_prepare_read(d) == -1 {
		nd := wl_display_dispatch_pending(d)
		if nd < 0 { return -1 }
		dispatched += nd
	}
	want_out := false
	flush_rc := wl_display_flush(d)
	switch classify_flush(flush_rc, flush_rc < 0 ? posix.errno() : .NONE) {
	case .Ok:
	case .Would_Block:
		want_out = true
	case .Error:
		wl_display_cancel_read(d)
		return -1
	}
	if dispatched > 0 {
		// Pending events (e.g. an initial configure queued while Mesa WSI
		// touched the socket) were already dispatched above; polling with
		// the stale timeout could block forever before the caller sees them.
		wl_display_cancel_read(d)
		if disp.libdecor != nil {
			if dr := libdecor_dispatch(disp.libdecor, 0); dr < 0 { return -1 }
		}
		service_pending_drop(disp)
		service_pending_writes(disp)
		return dispatched
	}
	fd := wl_display_get_fd(d)
	pfds: [16]Poll_Fd
	np := 0
	pfds[np] = Poll_Fd{fd = posix.FD(fd), events = display_poll_events(want_out)}
	np += 1 // index 0 is always the libwayland display fd
	idx_wake := -1
	if disp.wake_fd >= 0 {
		idx_wake = np
		pfds[np] = Poll_Fd{fd = posix.FD(disp.wake_fd), events = {.IN}}
		np += 1
	}
	idx_repeat := -1
	if disp.repeat_fd >= 0 {
		idx_repeat = np
		pfds[np] = Poll_Fd{fd = posix.FD(disp.repeat_fd), events = {.IN}}
		np += 1
	}
	if disp.libdecor != nil {
		lfd := libdecor_get_fd(disp.libdecor)
		if lfd >= 0 && lfd != fd && np < len(pfds) {
			pfds[np] = Poll_Fd{fd = posix.FD(lfd), events = {.IN}}
			np += 1
		}
	}
	idx_session := -1
	if disp.session_bus != nil {
		dfd := dbus.connection_fd(disp.session_bus)
		if dfd >= 0 && dfd != fd && np < len(pfds) {
			idx_session = np
			pfds[np] = Poll_Fd{fd = posix.FD(dfd), events = {.IN}}
			np += 1
		}
	}
	idx_a11y := -1
	if dfd := atspi_fd(disp); dfd >= 0 && dfd != fd && np < len(pfds) {
		idx_a11y = np
		pfds[np] = Poll_Fd{fd = posix.FD(dfd), events = {.IN}}
		np += 1
	}
	pw_overflow := false
	for pw in disp.pending_writes {
		if np >= len(pfds) {
			pw_overflow = true
			break
		}
		pfds[np] = Poll_Fd{fd = posix.FD(pw.fd), events = {.OUT}}
		np += 1
	}
	eff_timeout := timeout_ms
	if pwt := pending_write_timeout_ms(disp); pwt >= 0 {
		if eff_timeout < 0 || pwt < eff_timeout { eff_timeout = pwt }
	}
	if pw_overflow {
		if eff_timeout < 0 || eff_timeout > 16 { eff_timeout = 16 }
	}
	n := poll(&pfds[0], posix.nfds_t(np), eff_timeout)
	switch classify_poll(n, n < 0 ? posix.errno() : .NONE) {
	case .Interrupted:
		wl_display_cancel_read(d)
		return 0
	case .Error:
		wl_display_cancel_read(d)
		return -1
	case .Timeout, .Ready:
	}
	if n > 0 && pfds[0].revents & {.ERR, .HUP} != {} {
		wl_display_cancel_read(d)
		return -1
	}
	if n > 0 && .IN in pfds[0].revents {
		if wl_display_read_events(d) < 0 { return -1 }
	} else {
		wl_display_cancel_read(d)
	}
	if want_out && n > 0 && .OUT in pfds[0].revents {
		frc := wl_display_flush(d)
		if classify_flush(frc, frc < 0 ? posix.errno() : .NONE) == .Error { return -1 }
	}
	if n > 0 && idx_wake >= 0 && pfds[idx_wake].revents & {.IN, .ERR, .HUP} != {} {
		counter: u64
		_, _ = linux.read(linux.Fd(disp.wake_fd), (cast([^]u8)&counter)[:size_of(u64)])
		disp.woken = true
	}
	if n > 0 && idx_repeat >= 0 && pfds[idx_repeat].revents & {.IN, .ERR, .HUP} != {} {
		expirations: u64
		got, rerr := linux.read(linux.Fd(disp.repeat_fd), (cast([^]u8)&expirations)[:size_of(u64)])
		if got == size_of(u64) && rerr == .NONE {
			repeat_tick(disp, expirations)
		}
	}
	if n > 0 && idx_session >= 0 && pfds[idx_session].revents & {.IN, .ERR, .HUP} != {} {
		disp.woken = true
	}
	if n > 0 && idx_a11y >= 0 && pfds[idx_a11y].revents & {.IN, .ERR, .HUP} != {} {
		disp.woken = true
	}
	nd := wl_display_dispatch_pending(d)
	if nd < 0 { return -1 }
	if disp.libdecor != nil {
		// Drain libdecor's GTK main loop and any display events it
		// already queued. Non-blocking (timeout 0).
		if dr := libdecor_dispatch(disp.libdecor, 0); dr < 0 { return -1 }
	}
	service_pending_drop(disp)
	service_pending_writes(disp)
	return nd
}

// display_wake writes to the display eventfd from any thread; poll in
// pump returns immediately and marks disp.woken.
display_wake :: proc(disp: ^Display) {
	if disp == nil || disp.wake_fd < 0 { return }
	one := u64(1)
	_, _ = linux.write(linux.Fd(disp.wake_fd), (cast([^]u8)&one)[:size_of(u64)])
}

// display_take_woken consumes the pending cross-thread wake flag.
display_take_woken :: proc(disp: ^Display) -> bool {
	if disp == nil || !disp.woken { return false }
	disp.woken = false
	return true
}

free_event_text :: proc(disp: ^Display, ev: ^Platform_Event) {
	if (ev.kind == .Text_Input || ev.kind == .Ime_Preedit || ev.kind == .Drag_Drop) && ev.text != "" {
		delete(transmute([]u8)ev.text, disp.allocator)
	}
}

// window_native_surface exposes the borrowed native handles for Vulkan
// surface creation without leaking Wayland types into other packages.
window_native_surface :: proc(win: ^Window) -> plat.Native_Surface {
	if win == nil || win.disp == nil || win.surface == nil { return {} }
	return plat.Native_Surface{backend = .Wayland, display = rawptr(win.disp.d), surface = rawptr(win.surface)}
}
