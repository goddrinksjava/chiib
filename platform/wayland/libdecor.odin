package wayland

// Dynamically loaded libdecor-0.so.0 fallback decorations for compositors
// without zxdg_decoration_manager_v1 (Mutter/GNOME).
// libdecor shares our wl_display and draws chrome on Wayland subsurfaces,
// so the Vulkan swapchain stays pure app content with zero coordinate
// offset. Absence of the library or a failed decoration degrades to the
// direct xdg-shell path.
//
// INVARIANT (contained unsafe): core:dynlib symbol loading and the C ABI
// mirrors live only here; every C callback reaches Odin only through the
// listener tables below and receives opaque context structs as rawptr/
// distinct pointers validated before dereferencing.

import "base:runtime"
import "core:dynlib"

libdecor :: distinct struct{}
libdecor_frame :: distinct struct{}
libdecor_configuration :: distinct struct{}
libdecor_state :: distinct struct{}

Libdecor_Interface :: struct {
	error:     proc "c" (ctx: ^libdecor, error: i32, message: cstring),
	reserved0: proc "c" (),
	reserved1: proc "c" (),
	reserved2: proc "c" (),
	reserved3: proc "c" (),
	reserved4: proc "c" (),
	reserved5: proc "c" (),
	reserved6: proc "c" (),
	reserved7: proc "c" (),
	reserved8: proc "c" (),
	reserved9: proc "c" (),
}
Libdecor_Frame_Interface :: struct {
	configure:     proc "c" (frame: ^libdecor_frame, configuration: ^libdecor_configuration, user_data: rawptr),
	close:         proc "c" (frame: ^libdecor_frame, user_data: rawptr),
	commit:        proc "c" (frame: ^libdecor_frame, user_data: rawptr),
	dismiss_popup: proc "c" (frame: ^libdecor_frame, seat_name: cstring, user_data: rawptr),
	reserved0:     proc "c" (),
	reserved1:     proc "c" (),
	reserved2:     proc "c" (),
	reserved3:     proc "c" (),
	reserved4:     proc "c" (),
	reserved5:     proc "c" (),
	reserved6:     proc "c" (),
	reserved7:     proc "c" (),
	reserved8:     proc "c" (),
	reserved9:     proc "c" (),
}

Libdecor_New_Proc :: proc "c" (display: ^wl_display, iface: ^Libdecor_Interface) -> ^libdecor
Libdecor_Unref_Proc :: proc "c" (ctx: ^libdecor)
Libdecor_Get_Fd_Proc :: proc "c" (ctx: ^libdecor) -> i32
Libdecor_Dispatch_Proc :: proc "c" (ctx: ^libdecor, timeout: i32) -> i32
Libdecor_Decorate_Proc :: proc "c" (ctx: ^libdecor, surface: ^wl_surface, iface: ^Libdecor_Frame_Interface, user_data: rawptr) -> ^libdecor_frame
Libdecor_Frame_Map_Proc :: proc "c" (frame: ^libdecor_frame)
Libdecor_Frame_Unref_Proc :: proc "c" (frame: ^libdecor_frame)
Libdecor_Frame_Commit_Proc :: proc "c" (frame: ^libdecor_frame, state: ^libdecor_state, configuration: ^libdecor_configuration)
Libdecor_Frame_Set_Title_Proc :: proc "c" (frame: ^libdecor_frame, title: cstring)
Libdecor_Frame_Set_App_Id_Proc :: proc "c" (frame: ^libdecor_frame, app_id: cstring)
Libdecor_Frame_Set_Visibility_Proc :: proc "c" (frame: ^libdecor_frame, visible: bool)
Libdecor_Frame_Set_Min_Content_Size_Proc :: proc "c" (frame: ^libdecor_frame, w: i32, h: i32)
Libdecor_Frame_Set_Max_Content_Size_Proc :: proc "c" (frame: ^libdecor_frame, w: i32, h: i32)
Libdecor_Frame_Set_Minimized_Proc :: proc "c" (frame: ^libdecor_frame)
Libdecor_Frame_Set_Maximized_Proc :: proc "c" (frame: ^libdecor_frame)
Libdecor_Frame_Unset_Maximized_Proc :: proc "c" (frame: ^libdecor_frame)
Libdecor_Frame_Move_Proc :: proc "c" (frame: ^libdecor_frame, seat: ^wl_seat, serial: u32)
Libdecor_Frame_Resize_Proc :: proc "c" (frame: ^libdecor_frame, seat: ^wl_seat, serial: u32, edge: i32)
Libdecor_Frame_Show_Window_Menu_Proc :: proc "c" (frame: ^libdecor_frame, seat: ^wl_seat, serial: u32, x: i32, y: i32)
Libdecor_Frame_Get_Xdg_Surface_Proc :: proc "c" (frame: ^libdecor_frame) -> ^xdg_surface
Libdecor_Frame_Get_Xdg_Toplevel_Proc :: proc "c" (frame: ^libdecor_frame) -> ^xdg_toplevel
Libdecor_Configuration_Get_Content_Size_Proc :: proc "c" (configuration: ^libdecor_configuration, frame: ^libdecor_frame, width: ^i32, height: ^i32) -> bool
Libdecor_Configuration_Get_Window_State_Proc :: proc "c" (configuration: ^libdecor_configuration, window_state: ^i32) -> bool
Libdecor_State_New_Proc :: proc "c" (width: i32, height: i32) -> ^libdecor_state
Libdecor_State_Free_Proc :: proc "c" (state: ^libdecor_state)

Libdecor_Api :: struct {
	new:                         Libdecor_New_Proc,
	unref:                       Libdecor_Unref_Proc,
	get_fd:                      Libdecor_Get_Fd_Proc,
	dispatch:                    Libdecor_Dispatch_Proc,
	decorate:                    Libdecor_Decorate_Proc,
	frame_map:                   Libdecor_Frame_Map_Proc,
	frame_unref:                 Libdecor_Frame_Unref_Proc,
	frame_commit:                Libdecor_Frame_Commit_Proc,
	frame_set_title:             Libdecor_Frame_Set_Title_Proc,
	frame_set_app_id:            Libdecor_Frame_Set_App_Id_Proc,
	frame_set_visibility:        Libdecor_Frame_Set_Visibility_Proc,
	frame_set_min_content_size:  Libdecor_Frame_Set_Min_Content_Size_Proc,
	frame_set_max_content_size:  Libdecor_Frame_Set_Max_Content_Size_Proc,
	frame_set_minimized:         Libdecor_Frame_Set_Minimized_Proc,
	frame_set_maximized:         Libdecor_Frame_Set_Maximized_Proc,
	frame_unset_maximized:       Libdecor_Frame_Unset_Maximized_Proc,
	frame_move:                  Libdecor_Frame_Move_Proc,
	frame_resize:                Libdecor_Frame_Resize_Proc,
	frame_show_window_menu:      Libdecor_Frame_Show_Window_Menu_Proc,
	frame_get_xdg_surface:       Libdecor_Frame_Get_Xdg_Surface_Proc,
	frame_get_xdg_toplevel:      Libdecor_Frame_Get_Xdg_Toplevel_Proc,
	configuration_get_content_size: Libdecor_Configuration_Get_Content_Size_Proc,
	configuration_get_window_state: Libdecor_Configuration_Get_Window_State_Proc,
	state_new:                   Libdecor_State_New_Proc,
	state_free:                  Libdecor_State_Free_Proc,
}

// libdecor_window_state bit values (libdecor.h enum libdecor_window_state).
LIBDECOR_WINDOW_STATE_ACTIVE :: u32(1 << 0)
LIBDECOR_WINDOW_STATE_MAXIMIZED :: u32(1 << 1)
LIBDECOR_WINDOW_STATE_FULLSCREEN :: u32(1 << 2)
LIBDECOR_WINDOW_STATE_SUSPENDED :: u32(1 << 7)

Window_State_Flag :: enum u8 { Active, Maximized, Fullscreen, Suspended }
Window_State_Flags :: bit_set[Window_State_Flag]

// libdecor_window_state_flags translates libdecor's C window-state bitmask
// into the engine's window state flags.
libdecor_window_state_flags :: proc(state_bits: u32) -> Window_State_Flags {
	flags: Window_State_Flags
	if state_bits & LIBDECOR_WINDOW_STATE_ACTIVE != 0 { flags += {.Active} }
	if state_bits & LIBDECOR_WINDOW_STATE_MAXIMIZED != 0 { flags += {.Maximized} }
	if state_bits & LIBDECOR_WINDOW_STATE_FULLSCREEN != 0 { flags += {.Fullscreen} }
	if state_bits & LIBDECOR_WINDOW_STATE_SUSPENDED != 0 { flags += {.Suspended} }
	return flags
}

@(private = "file")
libdecor_api: Libdecor_Api
@(private = "file")
libdecor_library: dynlib.Library
@(private = "file")
libdecor_api_tried: bool
@(private = "file")
libdecor_api_ok: bool

@(private = "file")
libdecor_resolve :: proc(lib: dynlib.Library, name: string) -> rawptr {
	p, found := dynlib.symbol_address(lib, name)
	if !found { return nil }
	return p
}

@(private = "file")
libdecor_api_ready :: proc() -> bool {
	if libdecor_api_tried { return libdecor_api_ok }
	libdecor_api_tried = true
	lib, loaded := dynlib.load_library("libdecor-0.so.0")
	if !loaded { return false }
	libdecor_library = lib
	libdecor_api.new = cast(Libdecor_New_Proc)libdecor_resolve(lib, "libdecor_new")
	libdecor_api.unref = cast(Libdecor_Unref_Proc)libdecor_resolve(lib, "libdecor_unref")
	libdecor_api.get_fd = cast(Libdecor_Get_Fd_Proc)libdecor_resolve(lib, "libdecor_get_fd")
	libdecor_api.dispatch = cast(Libdecor_Dispatch_Proc)libdecor_resolve(lib, "libdecor_dispatch")
	libdecor_api.decorate = cast(Libdecor_Decorate_Proc)libdecor_resolve(lib, "libdecor_decorate")
	libdecor_api.frame_map = cast(Libdecor_Frame_Map_Proc)libdecor_resolve(lib, "libdecor_frame_map")
	libdecor_api.frame_unref = cast(Libdecor_Frame_Unref_Proc)libdecor_resolve(lib, "libdecor_frame_unref")
	libdecor_api.frame_commit = cast(Libdecor_Frame_Commit_Proc)libdecor_resolve(lib, "libdecor_frame_commit")
	libdecor_api.frame_set_title = cast(Libdecor_Frame_Set_Title_Proc)libdecor_resolve(lib, "libdecor_frame_set_title")
	libdecor_api.frame_set_app_id = cast(Libdecor_Frame_Set_App_Id_Proc)libdecor_resolve(lib, "libdecor_frame_set_app_id")
	libdecor_api.frame_set_visibility = cast(Libdecor_Frame_Set_Visibility_Proc)libdecor_resolve(lib, "libdecor_frame_set_visibility")
	libdecor_api.frame_set_min_content_size = cast(Libdecor_Frame_Set_Min_Content_Size_Proc)libdecor_resolve(lib, "libdecor_frame_set_min_content_size")
	libdecor_api.frame_set_max_content_size = cast(Libdecor_Frame_Set_Max_Content_Size_Proc)libdecor_resolve(lib, "libdecor_frame_set_max_content_size")
	libdecor_api.frame_set_minimized = cast(Libdecor_Frame_Set_Minimized_Proc)libdecor_resolve(lib, "libdecor_frame_set_minimized")
	libdecor_api.frame_set_maximized = cast(Libdecor_Frame_Set_Maximized_Proc)libdecor_resolve(lib, "libdecor_frame_set_maximized")
	libdecor_api.frame_unset_maximized = cast(Libdecor_Frame_Unset_Maximized_Proc)libdecor_resolve(lib, "libdecor_frame_unset_maximized")
	libdecor_api.frame_move = cast(Libdecor_Frame_Move_Proc)libdecor_resolve(lib, "libdecor_frame_move")
	libdecor_api.frame_resize = cast(Libdecor_Frame_Resize_Proc)libdecor_resolve(lib, "libdecor_frame_resize")
	libdecor_api.frame_show_window_menu = cast(Libdecor_Frame_Show_Window_Menu_Proc)libdecor_resolve(lib, "libdecor_frame_show_window_menu")
	libdecor_api.frame_get_xdg_surface = cast(Libdecor_Frame_Get_Xdg_Surface_Proc)libdecor_resolve(lib, "libdecor_frame_get_xdg_surface")
	libdecor_api.frame_get_xdg_toplevel = cast(Libdecor_Frame_Get_Xdg_Toplevel_Proc)libdecor_resolve(lib, "libdecor_frame_get_xdg_toplevel")
	libdecor_api.configuration_get_content_size = cast(Libdecor_Configuration_Get_Content_Size_Proc)libdecor_resolve(lib, "libdecor_configuration_get_content_size")
	libdecor_api.configuration_get_window_state = cast(Libdecor_Configuration_Get_Window_State_Proc)libdecor_resolve(lib, "libdecor_configuration_get_window_state")
	libdecor_api.state_new = cast(Libdecor_State_New_Proc)libdecor_resolve(lib, "libdecor_state_new")
	libdecor_api.state_free = cast(Libdecor_State_Free_Proc)libdecor_resolve(lib, "libdecor_state_free")
	ok := libdecor_api.new != nil &&
		libdecor_api.unref != nil &&
		libdecor_api.get_fd != nil &&
		libdecor_api.dispatch != nil &&
		libdecor_api.decorate != nil &&
		libdecor_api.frame_map != nil &&
		libdecor_api.frame_unref != nil &&
		libdecor_api.frame_commit != nil &&
		libdecor_api.frame_set_title != nil &&
		libdecor_api.frame_set_app_id != nil &&
		libdecor_api.frame_set_visibility != nil &&
		libdecor_api.frame_set_min_content_size != nil &&
		libdecor_api.frame_set_max_content_size != nil &&
		libdecor_api.frame_set_minimized != nil &&
		libdecor_api.frame_set_maximized != nil &&
		libdecor_api.frame_unset_maximized != nil &&
		libdecor_api.frame_move != nil &&
		libdecor_api.frame_resize != nil &&
		libdecor_api.frame_show_window_menu != nil &&
		libdecor_api.frame_get_xdg_surface != nil &&
		libdecor_api.frame_get_xdg_toplevel != nil &&
		libdecor_api.configuration_get_content_size != nil &&
		libdecor_api.configuration_get_window_state != nil &&
		libdecor_api.state_new != nil &&
		libdecor_api.state_free != nil
	libdecor_api_ok = ok
	return ok
}

// --- frame callbacks --------------------------------------------------------

on_libdecor_error :: proc "c" (ctx: ^libdecor, error: i32, message: cstring) {
	_ = ctx; _ = error; _ = message
}

@(private = "file")
libdecor_default_iface := Libdecor_Interface{error = on_libdecor_error}

on_libdecor_configure :: proc "c" (frame: ^libdecor_frame, configuration: ^libdecor_configuration, user_data: rawptr) {
	context = runtime.default_context()
	win := cast(^Window)user_data
	if win == nil { return }
	cw, ch := win.w, win.h
	got_w, got_h: i32
	if libdecor_api.configuration_get_content_size(configuration, frame, &got_w, &got_h) &&
		got_w > 0 && got_h > 0 {
		cw, ch = got_w, got_h
	}
	state_bits: i32
	if libdecor_api.configuration_get_window_state(configuration, &state_bits) {
		flags := libdecor_window_state_flags(u32(state_bits))
		win.activated = .Active in flags
		win.maximized = .Maximized in flags
		win.fullscreen = .Fullscreen in flags
		suspended := .Suspended in flags
		if suspended != win.suspended {
			win.suspended = suspended
			append(&win.events, Platform_Event{kind = .Visibility_Changed, pressed = !win.suspended})
		}
	}
	win.configured = true
	if cw != win.w || ch != win.h {
		win.w = cw
		win.h = ch
		win.resized = true
		win.geo_dirty = true
		if win.backdrop_effective == .Opaque { win.opaque_dirty = true }
		append(&win.events, Platform_Event{kind = .Configure, w = cw, h = ch, scale = win.scale})
	}
	state := libdecor_api.state_new(cw, ch)
	if state != nil {
		libdecor_api.frame_commit(frame, state, configuration)
		libdecor_api.state_free(state)
	}
}

on_libdecor_frame_close :: proc "c" (frame: ^libdecor_frame, user_data: rawptr) {
	context = runtime.default_context()
	win := cast(^Window)user_data
	if win == nil { return }
	win.close_requested = true
	append(&win.events, Platform_Event{kind = .Close_Request})
}

on_libdecor_frame_commit :: proc "c" (frame: ^libdecor_frame, user_data: rawptr) {
	context = runtime.default_context()
	win := cast(^Window)user_data
	if win != nil && win.surface != nil {
		wl_surface_commit(win.surface)
	}
}

on_libdecor_dismiss_popup :: proc "c" (frame: ^libdecor_frame, seat_name: cstring, user_data: rawptr) {
	_ = frame; _ = seat_name; _ = user_data
}

@(private = "file")
libdecor_frame_iface := Libdecor_Frame_Interface{
	configure     = on_libdecor_configure,
	close         = on_libdecor_frame_close,
	commit        = on_libdecor_frame_commit,
	dismiss_popup = on_libdecor_dismiss_popup,
}

// --- wrappers ---------------------------------------------------------------

// libdecor_ensure lazily creates the shared libdecor context on the first
// window that needs it. Returns false when the library is absent or
// creation failed.
libdecor_ensure :: proc(disp: ^Display) -> bool {
	if disp == nil { return false }
	if disp.libdecor != nil { return true }
	if !libdecor_api_ready() { return false }
	disp.libdecor = libdecor_api.new(disp.d, &libdecor_default_iface)
	return disp.libdecor != nil
}

libdecor_disconnect :: proc(disp: ^Display) {
	if disp == nil || disp.libdecor == nil { return }
	if libdecor_api_ready() {
		libdecor_api.unref(disp.libdecor)
	}
	disp.libdecor = nil
}

libdecor_get_fd :: proc(ctx: ^libdecor) -> i32 {
	if ctx == nil || !libdecor_api_ready() { return -1 }
	return libdecor_api.get_fd(ctx)
}

libdecor_dispatch :: proc(ctx: ^libdecor, timeout: i32) -> i32 {
	if ctx == nil || !libdecor_api_ready() { return 0 }
	return libdecor_api.dispatch(ctx, timeout)
}

libdecor_decorate :: proc(ctx: ^libdecor, surface: ^wl_surface, user_data: rawptr) -> ^libdecor_frame {
	if ctx == nil || surface == nil || !libdecor_api_ready() { return nil }
	return libdecor_api.decorate(ctx, surface, &libdecor_frame_iface, user_data)
}

libdecor_frame_map :: proc(frame: ^libdecor_frame) {
	if frame != nil { libdecor_api.frame_map(frame) }
}

libdecor_frame_unref :: proc(frame: ^libdecor_frame) {
	if frame != nil { libdecor_api.frame_unref(frame) }
}

libdecor_frame_set_title :: proc(frame: ^libdecor_frame, title: cstring) {
	if frame != nil && title != nil { libdecor_api.frame_set_title(frame, title) }
}

libdecor_frame_set_app_id :: proc(frame: ^libdecor_frame, app_id: cstring) {
	if frame != nil && app_id != nil { libdecor_api.frame_set_app_id(frame, app_id) }
}

libdecor_frame_set_visibility :: proc(frame: ^libdecor_frame, visible: bool) {
	if frame != nil { libdecor_api.frame_set_visibility(frame, visible) }
}

libdecor_frame_set_min_content_size :: proc(frame: ^libdecor_frame, w: i32, h: i32) {
	if frame != nil { libdecor_api.frame_set_min_content_size(frame, w, h) }
}

libdecor_frame_set_max_content_size :: proc(frame: ^libdecor_frame, w: i32, h: i32) {
	if frame != nil { libdecor_api.frame_set_max_content_size(frame, w, h) }
}

// libdecor_apply_content_size commits the current content size so changed
// min/max limits reach xdg_toplevel (libdecor applies limits on commit).
libdecor_apply_content_size :: proc(win: ^Window) {
	if win == nil || win.ld_frame == nil { return }
	state := libdecor_api.state_new(win.w, win.h)
	if state != nil {
		libdecor_api.frame_commit(win.ld_frame, state, nil)
		libdecor_api.state_free(state)
	}
}

libdecor_frame_set_minimized :: proc(frame: ^libdecor_frame) {
	if frame != nil { libdecor_api.frame_set_minimized(frame) }
}

libdecor_frame_set_maximized :: proc(frame: ^libdecor_frame) {
	if frame != nil { libdecor_api.frame_set_maximized(frame) }
}

libdecor_frame_unset_maximized :: proc(frame: ^libdecor_frame) {
	if frame != nil { libdecor_api.frame_unset_maximized(frame) }
}

libdecor_frame_move :: proc(frame: ^libdecor_frame, seat: ^wl_seat, serial: u32) {
	if frame != nil && seat != nil { libdecor_api.frame_move(frame, seat, serial) }
}

libdecor_frame_resize :: proc(frame: ^libdecor_frame, seat: ^wl_seat, serial: u32, edge: Window_Resize_Edge) {
	if frame != nil && seat != nil {
		libdecor_api.frame_resize(frame, seat, serial, libdecor_resize_edge_for(edge))
	}
}

libdecor_frame_show_window_menu :: proc(frame: ^libdecor_frame, seat: ^wl_seat, serial: u32, x: i32, y: i32) {
	if frame != nil && seat != nil {
		libdecor_api.frame_show_window_menu(frame, seat, serial, x, y)
	}
}

libdecor_frame_get_xdg_surface :: proc(frame: ^libdecor_frame) -> ^xdg_surface {
	if frame == nil || !libdecor_api_ready() { return nil }
	return libdecor_api.frame_get_xdg_surface(frame)
}

libdecor_frame_get_xdg_toplevel :: proc(frame: ^libdecor_frame) -> ^xdg_toplevel {
	if frame == nil || !libdecor_api_ready() { return nil }
	return libdecor_api.frame_get_xdg_toplevel(frame)
}
