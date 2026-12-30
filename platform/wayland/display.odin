package wayland

// Window + event pump over the vendored bindings.
//
// Commit discipline (load-bearing): the viewport is bound
// unconditionally at creation; destination geometry is marshaled
// ONLY by the committing side immediately before the present that
// commits the buffer, and only on change. With Vulkan WSI the
// present itself attaches+commits the buffer (Mesa wsi), so geometry
// marshaling happens right before vkQueuePresentKHR via
// marshal_pending_geometry().
//
// Event pump: prepare_read/poll/read_events discipline (a bare
// dispatch_timeout segfaults, and a roundtrip converges too slowly for
// interactive input). poll(2) is bound directly —
// this platform module owns its foreign blocks (AGENTS.md).
//
// Input subset (v1): pointer motion/button/axis, keyboard named keys
// + letters via a small evdev table (shift from wl_keyboard
// modifiers). Text/IME input is handled by ime.odin; output scale is
// integer-only here.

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

@(private = "package")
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
// display error). prepare_read discipline (never bare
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

