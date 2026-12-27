// Hand-written minimal Wayland client bindings (promoted from the
// slice-0 spike, spikes/odin-wayland, where every marshal form and
// descriptor table below was proven against live KWin).
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all foreign
// calls and all C-layout mirrors live in this file. The marshal
// discipline is load-bearing — Odin #c_vararg mis-boxes integer
// varargs, so requests go through wl_proxy_marshal_* with explicit
// slot order == signature order (what scanner-generated C passes).
// Interface descriptors: core interfaces come from libwayland's
// exported *_interface symbols; xdg/viewporter descriptors are
// hand-built tables identical to scanner output (decision recorded
// in docs/decisions.md: no scanner at build).
//
// Link: foreign import "libwayland-client.so.0" (soname form; the
// unversioned -dev symlink is absent on this distro class).

package wayland

// ---------------------------------------------------------------------------
// Opaque proxy types (libwayland proxies are opaque pointers).
// ---------------------------------------------------------------------------
wl_display :: distinct struct{}
wl_registry :: distinct struct{}
wl_compositor :: distinct struct{}
wl_surface :: distinct struct{}
wl_callback :: distinct struct{}
wl_shm :: distinct struct{}
wl_shm_pool :: distinct struct{}
wl_buffer :: distinct struct{}
wl_region :: distinct struct{}
wl_subcompositor :: distinct struct{}
wl_subsurface :: distinct struct{}
wl_output :: distinct struct{}
wl_seat :: distinct struct{}
wl_pointer :: distinct struct{}
wl_keyboard :: distinct struct{}
xdg_wm_base :: distinct struct{}
xdg_surface :: distinct struct{}
xdg_toplevel :: distinct struct{}
xdg_positioner :: distinct struct{}
wp_viewporter :: distinct struct{}
wp_viewport :: distinct struct{}
wp_fractional_scale_manager_v1 :: distinct struct{}
wp_fractional_scale_v1 :: distinct struct{}
zxdg_decoration_manager_v1 :: distinct struct{}
zxdg_toplevel_decoration_v1 :: distinct struct{}
ext_background_effect_manager_v1 :: distinct struct{}
ext_background_effect_surface_v1 :: distinct struct{}
wl_data_device_manager :: distinct struct{}
wl_data_device :: distinct struct{}
wl_data_source :: distinct struct{}
wl_data_offer :: distinct struct{}
zwp_primary_selection_device_manager_v1 :: distinct struct{}
zwp_primary_selection_device_v1 :: distinct struct{}
zwp_primary_selection_source_v1 :: distinct struct{}
zwp_primary_selection_offer_v1 :: distinct struct{}
zwp_text_input_manager_v3 :: distinct struct{}
zwp_text_input_v3 :: distinct struct{}
wp_cursor_shape_manager_v1 :: distinct struct{}
wp_cursor_shape_device_v1 :: distinct struct{}
xdg_toplevel_icon_manager_v1 :: distinct struct{}
xdg_toplevel_icon_v1 :: distinct struct{}
xdg_activation_v1 :: distinct struct{}
xdg_activation_token_v1 :: distinct struct{}
zwp_pointer_constraints_v1 :: distinct struct{}
zwp_locked_pointer_v1 :: distinct struct{}
zwp_relative_pointer_manager_v1 :: distinct struct{}
zwp_relative_pointer_v1 :: distinct struct{}
zwp_tablet_manager_v2 :: distinct struct{}
zwp_tablet_seat_v2 :: distinct struct{}
zwp_tablet_v2 :: distinct struct{}
zwp_tablet_tool_v2 :: distinct struct{}
zwp_tablet_pad_v2 :: distinct struct{}
wp_tearing_control_manager_v1 :: distinct struct{}
wp_tearing_control_v1 :: distinct struct{}

// ---------------------------------------------------------------------------
// wl_interface / wl_message layout (must match libwayland-client ABI).
// ---------------------------------------------------------------------------
// union wl_argument (wayland-util.h): one 8-byte slot per signature arg.
Wl_Argument :: struct #raw_union {
	i: i32,
	u: u32,
	f: i32, // wl_fixed_t
	s: cstring,
	o: rawptr,
	n: u32,
	a: rawptr,
	h: i32,
}

Interface :: struct {
	name:         cstring,
	version:      i32,
	method_count: i32,
	methods:      [^]Message,
	event_count:  i32,
	events:       [^]Message,
}
Message :: struct {
	name:      cstring,
	signature: cstring,
	types:     [^]^Interface,
}

// Listener shapes (C callbacks invoked by libwayland during dispatch).
RegistryListener :: struct {
	global:        proc "c" (data: rawptr, registry: ^wl_registry, name: u32, interface_cstr: cstring, version: u32),
	global_remove: proc "c" (data: rawptr, registry: ^wl_registry, name: u32),
}
CallbackListener :: struct {
	done: proc "c" (data: rawptr, callback: ^wl_callback, callback_data: u32),
}
SurfaceListener :: struct {
	enter: proc "c" (data: rawptr, surface: ^wl_surface, output: ^wl_output),
	leave: proc "c" (data: rawptr, surface: ^wl_surface, output: ^wl_output),
	preferred_buffer_scale: proc "c" (data: rawptr, surface: ^wl_surface, factor: i32),
	preferred_buffer_transform: proc "c" (data: rawptr, surface: ^wl_surface, transform: u32),
}
BufferListener :: struct {
	release: proc "c" (data: rawptr, buffer: ^wl_buffer),
}
WmBaseListener :: struct {
	ping: proc "c" (data: rawptr, wm_base: ^xdg_wm_base, serial: u32),
}
XdgSurfaceListener :: struct {
	configure: proc "c" (data: rawptr, surface: ^xdg_surface, serial: u32),
}
ToplevelListener :: struct {
	configure: proc "c" (data: rawptr, toplevel: ^xdg_toplevel, width: i32, height: i32, states: rawptr),
	close: proc "c" (data: rawptr, toplevel: ^xdg_toplevel),
	configure_bounds: proc "c" (data: rawptr, toplevel: ^xdg_toplevel, width: i32, height: i32),
	wm_capabilities: proc "c" (data: rawptr, toplevel: ^xdg_toplevel, capabilities: rawptr),
}
Toplevel_Decoration_Listener :: struct {
	configure: proc "c" (data: rawptr, obj: ^zxdg_toplevel_decoration_v1, mode: u32),
}
Background_Effect_Manager_Listener :: struct {
	capabilities: proc "c" (data: rawptr, mgr: ^ext_background_effect_manager_v1, flags: u32),
}
Data_Device_Listener :: struct {
	data_offer: proc "c" (data: rawptr, dev: ^wl_data_device, offer: ^wl_data_offer),
	enter:      proc "c" (data: rawptr, dev: ^wl_data_device, serial: u32, surface: ^wl_surface, x: wl_fixed, y: wl_fixed, id: ^wl_data_offer),
	leave:      proc "c" (data: rawptr, dev: ^wl_data_device),
	motion:     proc "c" (data: rawptr, dev: ^wl_data_device, time: u32, x: wl_fixed, y: wl_fixed),
	drop:       proc "c" (data: rawptr, dev: ^wl_data_device),
	selection:  proc "c" (data: rawptr, dev: ^wl_data_device, id: ^wl_data_offer),
}
Data_Source_Listener :: struct {
	target:             proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring),
	send:               proc "c" (data: rawptr, src: ^wl_data_source, mime: cstring, fd: i32),
	cancelled:          proc "c" (data: rawptr, src: ^wl_data_source),
	dnd_drop_performed: proc "c" (data: rawptr, src: ^wl_data_source),
	dnd_finished:       proc "c" (data: rawptr, src: ^wl_data_source),
	action:             proc "c" (data: rawptr, src: ^wl_data_source, action: u32),
}
Data_Offer_Listener :: struct {
	offer:          proc "c" (data: rawptr, offer: ^wl_data_offer, mime: cstring),
	source_actions: proc "c" (data: rawptr, offer: ^wl_data_offer, actions: u32),
	action:         proc "c" (data: rawptr, offer: ^wl_data_offer, action: u32),
}
Primary_Device_Listener :: struct {
	data_offer: proc "c" (data: rawptr, dev: ^zwp_primary_selection_device_v1, offer: ^zwp_primary_selection_offer_v1),
	selection:  proc "c" (data: rawptr, dev: ^zwp_primary_selection_device_v1, id: ^zwp_primary_selection_offer_v1),
}
Primary_Source_Listener :: struct {
	send:      proc "c" (data: rawptr, src: ^zwp_primary_selection_source_v1, mime: cstring, fd: i32),
	cancelled: proc "c" (data: rawptr, src: ^zwp_primary_selection_source_v1),
}
Primary_Offer_Listener :: struct {
	offer: proc "c" (data: rawptr, offer: ^zwp_primary_selection_offer_v1, mime: cstring),
}
Text_Input_Listener :: struct {
	enter:                  proc "c" (data: rawptr, obj: ^zwp_text_input_v3, surface: ^wl_surface),
	leave:                  proc "c" (data: rawptr, obj: ^zwp_text_input_v3, surface: ^wl_surface),
	preedit_string:         proc "c" (data: rawptr, obj: ^zwp_text_input_v3, text: cstring, cursor_begin: i32, cursor_end: i32),
	commit_string:          proc "c" (data: rawptr, obj: ^zwp_text_input_v3, text: cstring),
	delete_surrounding_text: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, before_length: u32, after_length: u32),
	done:                   proc "c" (data: rawptr, obj: ^zwp_text_input_v3, serial: u32),
}
Xdg_Toplevel_Icon_Manager_Listener :: struct {
	icon_size: proc "c" (data: rawptr, mgr: ^xdg_toplevel_icon_manager_v1, size: i32),
	done:      proc "c" (data: rawptr, mgr: ^xdg_toplevel_icon_manager_v1),
}
Xdg_Activation_Token_Listener :: struct {
	done: proc "c" (data: rawptr, token: ^xdg_activation_token_v1, token_str: cstring),
}
Locked_Pointer_Listener :: struct {
	locked:   proc "c" (data: rawptr, lp: ^zwp_locked_pointer_v1),
	unlocked: proc "c" (data: rawptr, lp: ^zwp_locked_pointer_v1),
}
Relative_Pointer_Listener :: struct {
	relative_motion: proc "c" (
		data: rawptr,
		rp: ^zwp_relative_pointer_v1,
		utime_hi, utime_lo: u32,
		dx, dy, dx_unaccel, dy_unaccel: wl_fixed,
	),
}
Tablet_Seat_Listener :: struct {
	tablet_added: proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_v2),
	tool_added:   proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_tool_v2),
	pad_added:    proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_pad_v2),
}
Tablet_Listener :: struct {
	name:    proc "c" (data: rawptr, tab: ^zwp_tablet_v2, name: cstring),
	id:      proc "c" (data: rawptr, tab: ^zwp_tablet_v2, vid, pid: u32),
	path:    proc "c" (data: rawptr, tab: ^zwp_tablet_v2, path: cstring),
	done:    proc "c" (data: rawptr, tab: ^zwp_tablet_v2),
	removed: proc "c" (data: rawptr, tab: ^zwp_tablet_v2),
}
Tablet_Tool_Listener :: struct {
	type:              proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, tool_type: u32),
	hardware_serial:   proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, hi, lo: u32),
	hardware_id_wacom: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, hi, lo: u32),
	capability:        proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, cap: u32),
	done:              proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2),
	removed:           proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2),
	proximity_in:      proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial: u32, tablet: ^zwp_tablet_v2, surface: ^wl_surface),
	proximity_out:     proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2),
	down:              proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial: u32),
	up:                proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2),
	motion:            proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, x, y: wl_fixed),
	pressure:          proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, pressure: u32),
	distance:          proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, distance: u32),
	tilt:              proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, tilt_x, tilt_y: wl_fixed),
	rotation:          proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, degrees: wl_fixed),
	slider:            proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, position: i32),
	wheel:             proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, degrees: wl_fixed, clicks: i32),
	button:            proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial, button, state: u32),
	frame:             proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, time: u32),
}

// ---------------------------------------------------------------------------
// Foreign imports.
// ---------------------------------------------------------------------------
foreign import wl "libwayland-client.so.0"

@(default_calling_convention="c")
foreign wl {
	// display lifecycle / dispatch
	wl_display_connect :: proc(name: cstring) -> ^wl_display ---
	wl_display_disconnect :: proc(display: ^wl_display) ---
	wl_display_roundtrip :: proc(display: ^wl_display) -> i32 ---
	wl_display_dispatch :: proc(display: ^wl_display) -> i32 ---
	wl_display_dispatch_pending :: proc(display: ^wl_display) -> i32 ---
	wl_display_dispatch_timeout :: proc(display: ^wl_display, timeout_ms: i32) -> i32 ---
	wl_display_flush :: proc(display: ^wl_display) -> i32 ---
	wl_display_prepare_read :: proc(display: ^wl_display) -> i32 ---
	wl_display_read_events :: proc(display: ^wl_display) -> i32 ---
	wl_display_cancel_read :: proc(display: ^wl_display) ---
	wl_display_get_fd :: proc(display: ^wl_display) -> i32 ---
	wl_display_get_error :: proc(display: ^wl_display) -> i32 ---
	wl_display_get_protocol_error :: proc(display: ^wl_display, interface_: [^][^]rawptr, id: ^u32) -> u32 ---

	// proxy plumbing
	wl_proxy_add_listener :: proc(proxy: rawptr, implementation: rawptr, data: rawptr) -> i32 ---
	wl_proxy_get_id :: proc(proxy: rawptr) -> u32 ---
	wl_proxy_get_version :: proc(proxy: rawptr) -> u32 ---
	wl_proxy_get_interface :: proc(proxy: rawptr) -> ^Interface ---
	wl_proxy_set_user_data :: proc(proxy: rawptr, user_data: rawptr) ---
	wl_proxy_get_user_data :: proc(proxy: rawptr) -> rawptr ---
	wl_proxy_set_tag :: proc(proxy: rawptr, tag: ^cstring) ---
	wl_proxy_get_tag :: proc(proxy: rawptr) -> ^cstring ---
	wl_proxy_destroy :: proc(proxy: rawptr) ---
	wl_proxy_marshal_array_flags :: proc(proxy: rawptr, opcode: uint, interface_: ^Interface, version: uint, flags: uint, args: [^]Wl_Argument) -> rawptr ---
	wl_proxy_marshal_array_constructor_versioned :: proc(proxy: rawptr, opcode: uint, args: [^]Wl_Argument, interface_: ^Interface, version: uint) -> rawptr ---
	wl_proxy_create :: proc(display: ^wl_display, interface_: ^Interface) -> rawptr ---

	// libwayland-exported interface descriptors (core protocol only)
	@(link_name="wl_display_interface") wl_display_interface: Interface
	@(link_name="wl_registry_interface") wl_registry_interface: Interface
	@(link_name="wl_compositor_interface") wl_compositor_interface: Interface
	@(link_name="wl_surface_interface") wl_surface_interface: Interface
	@(link_name="wl_callback_interface") wl_callback_interface: Interface
	@(link_name="wl_shm_interface") wl_shm_interface: Interface
	@(link_name="wl_shm_pool_interface") wl_shm_pool_interface: Interface
	@(link_name="wl_buffer_interface") wl_buffer_interface: Interface
	@(link_name="wl_region_interface") wl_region_interface: Interface
	@(link_name="wl_subcompositor_interface") wl_subcompositor_interface: Interface
	@(link_name="wl_subsurface_interface") wl_subsurface_interface: Interface
	@(link_name="wl_output_interface") wl_output_interface: Interface
	@(link_name="wl_seat_interface") wl_seat_interface: Interface
	@(link_name="wl_pointer_interface") wl_pointer_interface: Interface
	@(link_name="wl_keyboard_interface") wl_keyboard_interface: Interface
	@(link_name="wl_data_device_manager_interface") wl_data_device_manager_interface: Interface
	@(link_name="wl_data_device_interface") wl_data_device_interface: Interface
	@(link_name="wl_data_source_interface") wl_data_source_interface: Interface
	@(link_name="wl_data_offer_interface") wl_data_offer_interface: Interface
}

// ---------------------------------------------------------------------------
// Hand-built descriptors for scanner-generated interfaces.
// Message `types` slots: scanner emits one slot per signature arg
// (null for scalars/strings/arrays, &iface for object/new_id args).
// ---------------------------------------------------------------------------
_t_surface: [^]^Interface
_t_callback: [^]^Interface
_t_shm_pool: [^]^Interface
_t_buffer: [^]^Interface
_t_output: [^]^Interface
_t_seat: [^]^Interface
_t_xdg_surface: [^]^Interface
_t_xdg_toplevel: [^]^Interface
_t_xdg_positioner: [^]^Interface
_t_wp_viewport: [^]^Interface
_t_null4: [^]^Interface

// xdg_wm_base v6: requests destroy, create_positioner, get_xdg_surface, pong; event ping
xdg_wm_base_messages: [4]Message
xdg_wm_base_events: [1]Message
xdg_wm_base_interface_inst: Interface

// xdg_surface v6: destroy, get_toplevel, get_popup, set_window_geometry, ack_configure; event configure
xdg_surface_messages: [5]Message
xdg_surface_events: [1]Message
xdg_surface_interface_inst: Interface

// xdg_toplevel v6
xdg_toplevel_messages: [14]Message
xdg_toplevel_events: [4]Message
xdg_toplevel_interface_inst: Interface

// xdg_positioner v6 (needed by create_positioner; not bound by main, descriptor only)
xdg_positioner_messages: [10]Message
xdg_positioner_interface_inst: Interface

// wp_viewporter v1: destroy, get_viewport
wp_viewporter_messages: [2]Message
wp_viewporter_interface_inst: Interface

// wp_viewport v1: destroy, set_source, set_destination
wp_viewport_messages: [3]Message
wp_viewport_interface_inst: Interface

// wp_fractional_scale_manager_v1 v1: destroy, get_fractional_scale
wp_fractional_scale_manager_v1_messages: [2]Message
wp_fractional_scale_manager_v1_interface_inst: Interface

// wp_fractional_scale_v1 v1: destroy; event preferred_scale(u)
wp_fractional_scale_v1_messages: [1]Message
wp_fractional_scale_v1_events: [1]Message
wp_fractional_scale_v1_interface_inst: Interface

// zxdg_decoration_manager_v1 v1: destroy, get_toplevel_decoration; no events
zxdg_decoration_manager_v1_messages: [2]Message
zxdg_decoration_manager_v1_interface_inst: Interface
// zxdg_toplevel_decoration_v1 v1: destroy, set_mode, unset_mode; event configure(u)
zxdg_toplevel_decoration_v1_messages: [3]Message
zxdg_toplevel_decoration_v1_events: [1]Message
zxdg_toplevel_decoration_v1_interface_inst: Interface

// ext_background_effect_manager_v1 v1: destroy, get_background_effect; event capabilities(u)
ext_background_effect_manager_v1_messages: [2]Message
ext_background_effect_manager_v1_events: [1]Message
ext_background_effect_manager_v1_interface_inst: Interface
// ext_background_effect_surface_v1 v1: destroy, set_blur_region; no events
ext_background_effect_surface_v1_messages: [2]Message
ext_background_effect_surface_v1_interface_inst: Interface

// zwp_primary_selection_device_manager_v1 v1: create_source, get_device, destroy
zwp_primary_selection_device_manager_v1_messages: [3]Message
zwp_primary_selection_device_manager_v1_interface_inst: Interface
// zwp_primary_selection_device_v1 v1: set_selection, destroy; events data_offer, selection
zwp_primary_selection_device_v1_messages: [2]Message
zwp_primary_selection_device_v1_events: [2]Message
zwp_primary_selection_device_v1_interface_inst: Interface
// zwp_primary_selection_source_v1 v1: offer, destroy; events send, cancelled
zwp_primary_selection_source_v1_messages: [2]Message
zwp_primary_selection_source_v1_events: [2]Message
zwp_primary_selection_source_v1_interface_inst: Interface
// zwp_primary_selection_offer_v1 v1: receive, destroy; event offer
zwp_primary_selection_offer_v1_messages: [2]Message
zwp_primary_selection_offer_v1_events: [1]Message
zwp_primary_selection_offer_v1_interface_inst: Interface

// zwp_text_input_manager_v3 v1: destroy, get_text_input
zwp_text_input_manager_v3_messages: [2]Message
zwp_text_input_manager_v3_interface_inst: Interface
// zwp_text_input_v3 v1: 8 requests; 6 events (enter..done)
zwp_text_input_v3_messages: [8]Message
zwp_text_input_v3_events: [6]Message
zwp_text_input_v3_interface_inst: Interface

// wp_cursor_shape_manager_v1 v2: destroy, get_pointer, get_tablet_tool_v2
wp_cursor_shape_manager_v1_messages: [3]Message
wp_cursor_shape_manager_v1_interface_inst: Interface
// wp_cursor_shape_device_v1 v2: destroy, set_shape
wp_cursor_shape_device_v1_messages: [2]Message
wp_cursor_shape_device_v1_interface_inst: Interface

// xdg_toplevel_icon_manager_v1 v1: destroy, create_icon, set_icon; events icon_size, done
xdg_toplevel_icon_manager_v1_messages: [3]Message
xdg_toplevel_icon_manager_v1_events: [2]Message
xdg_toplevel_icon_manager_v1_interface_inst: Interface
// xdg_toplevel_icon_v1 v1: destroy, set_name, add_buffer
xdg_toplevel_icon_v1_messages: [3]Message
xdg_toplevel_icon_v1_interface_inst: Interface
// xdg_activation_v1 v1: destroy, get_activation_token, activate; no events
xdg_activation_v1_messages: [3]Message
xdg_activation_v1_interface_inst: Interface
// xdg_activation_token_v1 v1: set_serial, set_app_id, set_surface, commit, destroy; event done
xdg_activation_token_v1_messages: [5]Message
xdg_activation_token_v1_events: [1]Message
xdg_activation_token_v1_interface_inst: Interface

// zwp_pointer_constraints_v1 v1: destroy, lock_pointer, confine_pointer
zwp_pointer_constraints_v1_messages: [3]Message
zwp_pointer_constraints_v1_interface_inst: Interface
// zwp_locked_pointer_v1 v1: destroy, set_cursor_position_hint, set_region; events locked, unlocked
zwp_locked_pointer_v1_messages: [3]Message
zwp_locked_pointer_v1_events: [2]Message
zwp_locked_pointer_v1_interface_inst: Interface
// zwp_relative_pointer_manager_v1 v1: destroy, get_relative_pointer
zwp_relative_pointer_manager_v1_messages: [2]Message
zwp_relative_pointer_manager_v1_interface_inst: Interface
// zwp_relative_pointer_v1 v1: destroy; event relative_motion
zwp_relative_pointer_v1_messages: [1]Message
zwp_relative_pointer_v1_events: [1]Message
zwp_relative_pointer_v1_interface_inst: Interface

// zwp_tablet_manager_v2 v1: get_tablet_seat, destroy
zwp_tablet_manager_v2_messages: [2]Message
zwp_tablet_manager_v2_interface_inst: Interface
// zwp_tablet_seat_v2 v1: destroy; events tablet_added, tool_added, pad_added
zwp_tablet_seat_v2_messages: [1]Message
zwp_tablet_seat_v2_events: [3]Message
zwp_tablet_seat_v2_interface_inst: Interface
// zwp_tablet_v2 v1: destroy; events name, id, path, done, removed
zwp_tablet_v2_messages: [1]Message
zwp_tablet_v2_events: [5]Message
zwp_tablet_v2_interface_inst: Interface
// zwp_tablet_tool_v2 v1: set_cursor, destroy; 19 events (type..frame)
zwp_tablet_tool_v2_messages: [2]Message
zwp_tablet_tool_v2_events: [19]Message
zwp_tablet_tool_v2_interface_inst: Interface
// zwp_tablet_pad_v2 v1: set_feedback, destroy (unused pads destroyed immediately)
zwp_tablet_pad_v2_messages: [2]Message
zwp_tablet_pad_v2_interface_inst: Interface

// wp_tearing_control_manager_v1 v1: destroy, get_tearing_control
wp_tearing_control_manager_v1_messages: [2]Message
wp_tearing_control_manager_v1_interface_inst: Interface
// wp_tearing_control_v1 v1: set_presentation_hint, destroy
wp_tearing_control_v1_messages: [2]Message
wp_tearing_control_v1_interface_inst: Interface

// init_hand_built_interfaces must be called once before any xdg/viewporter
// traffic. Idempotent-ish: safe to call again (rewrites same values).
init_hand_built_interfaces :: proc() {
	_t_null4 = cast([^]^Interface)&_null_slots[0]
	_t_surface = cast([^]^Interface)&_t_surface_arr[0]
	_t_callback = cast([^]^Interface)&_t_callback_arr[0]
	_t_shm_pool = cast([^]^Interface)&_t_shm_pool_arr[0]
	_t_buffer = cast([^]^Interface)&_t_buffer_arr[0]
	_t_output = cast([^]^Interface)&_t_output_arr[0]
	_t_seat = cast([^]^Interface)&_t_seat_arr[0]
	_t_xdg_surface = cast([^]^Interface)&_t_xdg_surface_arr[0]
	_t_xdg_toplevel = cast([^]^Interface)&_t_xdg_toplevel_arr[0]
	_t_xdg_positioner = cast([^]^Interface)&_t_xdg_positioner_arr[0]
	_t_wp_viewport = cast([^]^Interface)&_t_wp_viewport_arr[0]
	_t_xdg_surface_obj = cast([^]^Interface)&_t_xdg_surface_obj_slots[0]
	_t_xdg_popup_types = cast([^]^Interface)&_t_xdg_popup_slots[0]
	_t_wp_viewport_obj = cast([^]^Interface)&_t_wp_viewport_obj_slots[0]
	_t_frac_scale_obj = cast([^]^Interface)&_t_frac_scale_obj_slots[0]
	_t_show_menu_types = cast([^]^Interface)&_t_show_menu_slots[0]
	_t_move_types = cast([^]^Interface)&_t_move_slots[0]
	_t_resize_types = cast([^]^Interface)&_t_resize_slots[0]
	_t_deco_mgr_get = cast([^]^Interface)&_t_deco_mgr_get_slots[0]
	_t_bg_mgr_get = cast([^]^Interface)&_t_bg_mgr_get_slots[0]
	_t_bg_blur = cast([^]^Interface)&_t_bg_blur_slots[0]
	_t_psrc = cast([^]^Interface)&_t_psrc_slots[0]
	_t_pdev = cast([^]^Interface)&_t_pdev_slots[0]
	_t_pdev_sel = cast([^]^Interface)&_t_pdev_sel_slots[0]
	_t_poffer = cast([^]^Interface)&_t_poffer_slots[0]
	_t_ti_get = cast([^]^Interface)&_t_ti_get_slots[0]
	_t_ptr_lock = cast([^]^Interface)&_t_ptr_lock_slots[0]
	_t_ptr_confine = cast([^]^Interface)&_t_ptr_confine_slots[0]
	_t_rel_ptr_get = cast([^]^Interface)&_t_rel_ptr_get_slots[0]
	_t_tab_seat_get = cast([^]^Interface)&_t_tab_seat_get_slots[0]
	_t_tab_added = cast([^]^Interface)&_t_tab_added_slots[0]
	_t_tool_added = cast([^]^Interface)&_t_tool_added_slots[0]
	_t_pad_added = cast([^]^Interface)&_t_pad_added_slots[0]
	_t_tool_cursor = cast([^]^Interface)&_t_tool_cursor_slots[0]
	_t_tool_prox_in = cast([^]^Interface)&_t_tool_prox_in_slots[0]
	_t_tear_get = cast([^]^Interface)&_t_tear_get_slots[0]
	_t_ti_obj = cast([^]^Interface)&_t_ti_obj_slots[0]
	_t_cursor_get_pointer = cast([^]^Interface)&_t_cursor_get_pointer_slots[0]
	_t_cursor_get_tablet = cast([^]^Interface)&_t_cursor_get_tablet_slots[0]
	_t_icon_mgr_destroy = cast([^]^Interface)&_t_icon_mgr_destroy_slots[0]
	_t_icon_create = cast([^]^Interface)&_t_icon_create_slots[0]
	_t_icon_set = cast([^]^Interface)&_t_icon_set_slots[0]
	_t_icon_add_buffer = cast([^]^Interface)&_t_icon_add_buffer_slots[0]
	_t_act_token = cast([^]^Interface)&_t_act_token_slots[0]
	_t_act_activate = cast([^]^Interface)&_t_act_activate_slots[0]
	_t_act_set_serial = cast([^]^Interface)&_t_act_set_serial_slots[0]

	// -- xdg_wm_base --
	xdg_wm_base_messages = {
		{"destroy", "", _t_null4},
		{"create_positioner", "n", _t_xdg_positioner},
		{"get_xdg_surface", "no", _t_xdg_surface_obj},
		{"pong", "u", _t_null4},
	}
	xdg_wm_base_events = {{"ping", "u", _t_null4}}
	xdg_wm_base_interface_inst = {"xdg_wm_base", 6, 4, &xdg_wm_base_messages[0], 1, &xdg_wm_base_events[0]}

	// -- xdg_surface --
	xdg_surface_messages = {
		{"destroy", "", _t_null4},
		{"get_toplevel", "n", _t_xdg_toplevel},
		{"get_popup", "noo", _t_xdg_popup_types},
		{"set_window_geometry", "iiii", _t_null4},
		{"ack_configure", "u", _t_null4},
	}
	xdg_surface_events = {{"configure", "u", _t_null4}}
	xdg_surface_interface_inst = {"xdg_surface", 6, 5, &xdg_surface_messages[0], 1, &xdg_surface_events[0]}

	// -- xdg_toplevel --
	xdg_toplevel_messages = {
		{"destroy", "", _t_null4},
		{"set_parent", "?o", _t_xdg_toplevel},
		{"set_title", "s", _t_null4},
		{"set_app_id", "s", _t_null4},
		{"show_window_menu", "ouii", _t_show_menu_types},
		{"move", "ou", _t_move_types},
		{"resize", "ouu", _t_resize_types},
		{"set_max_size", "ii", _t_null4},
		{"set_min_size", "ii", _t_null4},
		{"set_maximized", "", _t_null4},
		{"unset_maximized", "", _t_null4},
		{"set_fullscreen", "?o", _t_output},
		{"unset_fullscreen", "", _t_null4},
		{"set_minimized", "", _t_null4},
	}
	xdg_toplevel_events = {
		{"configure", "iia", _t_null4},
		{"close", "", _t_null4},
		{"configure_bounds", "4ii", _t_null4},
		{"wm_capabilities", "5a", _t_null4},
	}
	xdg_toplevel_interface_inst = {"xdg_toplevel", 6, 14, &xdg_toplevel_messages[0], 4, &xdg_toplevel_events[0]}

	// -- xdg_positioner --
	xdg_positioner_messages = {
		{"destroy", "", _t_null4},
		{"set_size", "ii", _t_null4},
		{"set_anchor_rect", "iiii", _t_null4},
		{"set_anchor", "u", _t_null4},
		{"set_gravity", "u", _t_null4},
		{"set_constraint_adjustment", "u", _t_null4},
		{"set_offset", "ii", _t_null4},
		{"set_reactive", "3", _t_null4},
		{"set_parent_size", "3ii", _t_null4},
		{"set_parent_configure", "3u", _t_null4},
	}
	xdg_positioner_interface_inst = {"xdg_positioner", 6, 10, &xdg_positioner_messages[0], 0, nil}

	// -- wp_viewporter / wp_viewport --
	wp_viewporter_messages = {
		{"destroy", "", _t_null4},
		{"get_viewport", "no", _t_wp_viewport_obj},
	}
	wp_viewporter_interface_inst = {"wp_viewporter", 1, 2, &wp_viewporter_messages[0], 0, nil}
	wp_viewport_messages = {
		{"destroy", "", _t_null4},
		{"set_source", "ffff", _t_null4},
		{"set_destination", "ii", _t_null4},
	}
	wp_fractional_scale_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_fractional_scale", "no", _t_frac_scale_obj},
	}
	wp_fractional_scale_manager_v1_interface_inst = {"wp_fractional_scale_manager_v1", 1, 2, &wp_fractional_scale_manager_v1_messages[0], 0, nil}
	wp_fractional_scale_v1_messages = {
		{"destroy", "", _t_null4},
	}
	wp_fractional_scale_v1_events = {
		{"preferred_scale", "u", _t_null4},
	}
	wp_fractional_scale_v1_interface_inst = {"wp_fractional_scale_v1", 1, 1, &wp_fractional_scale_v1_messages[0], 1, &wp_fractional_scale_v1_events[0]}
	wp_viewport_interface_inst = {"wp_viewport", 1, 3, &wp_viewport_messages[0], 0, nil}

	// -- zxdg_decoration_manager_v1 / zxdg_toplevel_decoration_v1 --
	zxdg_decoration_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_toplevel_decoration", "no", _t_deco_mgr_get},
	}
	zxdg_decoration_manager_v1_interface_inst = {"zxdg_decoration_manager_v1", 1, 2, &zxdg_decoration_manager_v1_messages[0], 0, nil}
	zxdg_toplevel_decoration_v1_messages = {
		{"destroy", "", _t_null4},
		{"set_mode", "u", _t_null4},
		{"unset_mode", "", _t_null4},
	}
	zxdg_toplevel_decoration_v1_events = {
		{"configure", "u", _t_null4},
	}
	zxdg_toplevel_decoration_v1_interface_inst = {"zxdg_toplevel_decoration_v1", 1, 3, &zxdg_toplevel_decoration_v1_messages[0], 1, &zxdg_toplevel_decoration_v1_events[0]}

	// -- ext_background_effect_manager_v1 / ext_background_effect_surface_v1 --
	ext_background_effect_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_background_effect", "no", _t_bg_mgr_get},
	}
	ext_background_effect_manager_v1_events = {
		{"capabilities", "u", _t_null4},
	}
	ext_background_effect_manager_v1_interface_inst = {"ext_background_effect_manager_v1", 1, 2, &ext_background_effect_manager_v1_messages[0], 1, &ext_background_effect_manager_v1_events[0]}
	ext_background_effect_surface_v1_messages = {
		{"destroy", "", _t_null4},
		{"set_blur_region", "?o", _t_bg_blur},
	}
	ext_background_effect_surface_v1_interface_inst = {"ext_background_effect_surface_v1", 1, 2, &ext_background_effect_surface_v1_messages[0], 0, nil}

	// -- primary selection --
	zwp_primary_selection_device_manager_v1_messages = {
		{"create_source", "n", _t_psrc},
		{"get_device", "no", _t_pdev},
		{"destroy", "", _t_null4},
	}
	zwp_primary_selection_device_manager_v1_interface_inst = {"zwp_primary_selection_device_manager_v1", 1, 3, &zwp_primary_selection_device_manager_v1_messages[0], 0, nil}
	zwp_primary_selection_device_v1_messages = {
		{"set_selection", "?ou", _t_pdev_sel},
		{"destroy", "", _t_null4},
	}
	zwp_primary_selection_device_v1_events = {
		{"data_offer", "n", _t_poffer},
		{"selection", "?o", _t_poffer},
	}
	zwp_primary_selection_device_v1_interface_inst = {"zwp_primary_selection_device_v1", 1, 2, &zwp_primary_selection_device_v1_messages[0], 2, &zwp_primary_selection_device_v1_events[0]}
	zwp_primary_selection_source_v1_messages = {
		{"offer", "s", _t_null4},
		{"destroy", "", _t_null4},
	}
	zwp_primary_selection_source_v1_events = {
		{"send", "sh", _t_null4},
		{"cancelled", "", _t_null4},
	}
	zwp_primary_selection_source_v1_interface_inst = {"zwp_primary_selection_source_v1", 1, 2, &zwp_primary_selection_source_v1_messages[0], 2, &zwp_primary_selection_source_v1_events[0]}
	zwp_primary_selection_offer_v1_messages = {
		{"receive", "sh", _t_null4},
		{"destroy", "", _t_null4},
	}
	zwp_primary_selection_offer_v1_events = {
		{"offer", "s", _t_null4},
	}
	zwp_primary_selection_offer_v1_interface_inst = {"zwp_primary_selection_offer_v1", 1, 2, &zwp_primary_selection_offer_v1_messages[0], 1, &zwp_primary_selection_offer_v1_events[0]}

	// -- zwp_text_input_manager_v3 / zwp_text_input_v3 --
	zwp_text_input_manager_v3_messages = {
		{"destroy", "", _t_null4},
		{"get_text_input", "no", _t_ti_get},
	}
	zwp_text_input_manager_v3_interface_inst = {"zwp_text_input_manager_v3", 1, 2, &zwp_text_input_manager_v3_messages[0], 0, nil}
	zwp_text_input_v3_messages = {
		{"destroy", "", _t_null4},
		{"enable", "", _t_null4},
		{"disable", "", _t_null4},
		{"set_surrounding_text", "sii", _t_null4},
		{"set_text_change_cause", "u", _t_null4},
		{"set_content_type", "uu", _t_null4},
		{"set_cursor_rectangle", "iiii", _t_null4},
		{"commit", "", _t_null4},
	}
	zwp_text_input_v3_events = {
		{"enter", "o", _t_ti_obj},
		{"leave", "o", _t_ti_obj},
		{"preedit_string", "sii", _t_null4},
		{"commit_string", "s", _t_null4},
		{"delete_surrounding_text", "uu", _t_null4},
		{"done", "u", _t_null4},
	}
	zwp_text_input_v3_interface_inst = {"zwp_text_input_v3", 1, 8, &zwp_text_input_v3_messages[0], 6, &zwp_text_input_v3_events[0]}

	// -- wp_cursor_shape_manager_v1 / wp_cursor_shape_device_v1 --
	wp_cursor_shape_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_pointer", "no", _t_cursor_get_pointer},
		{"get_tablet_tool_v2", "no", _t_cursor_get_tablet},
	}
	wp_cursor_shape_manager_v1_interface_inst = {"wp_cursor_shape_manager_v1", 2, 3, &wp_cursor_shape_manager_v1_messages[0], 0, nil}
	wp_cursor_shape_device_v1_messages = {
		{"destroy", "", _t_null4},
		{"set_shape", "uu", _t_null4},
	}
	wp_cursor_shape_device_v1_interface_inst = {"wp_cursor_shape_device_v1", 2, 2, &wp_cursor_shape_device_v1_messages[0], 0, nil}

	// -- xdg_toplevel_icon_manager_v1 / xdg_toplevel_icon_v1 --
	xdg_toplevel_icon_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"create_icon", "n", _t_icon_create},
		{"set_icon", "o?o", _t_icon_set},
	}
	xdg_toplevel_icon_manager_v1_events = {
		{"icon_size", "i", _t_null4},
		{"done", "", _t_null4},
	}
	xdg_toplevel_icon_manager_v1_interface_inst = {"xdg_toplevel_icon_manager_v1", 1, 3, &xdg_toplevel_icon_manager_v1_messages[0], 2, &xdg_toplevel_icon_manager_v1_events[0]}
	xdg_toplevel_icon_v1_messages = {
		{"destroy", "", _t_null4},
		{"set_name", "s", _t_null4},
		{"add_buffer", "oi", _t_icon_add_buffer},
	}
	xdg_toplevel_icon_v1_interface_inst = {"xdg_toplevel_icon_v1", 1, 3, &xdg_toplevel_icon_v1_messages[0], 0, nil}

	// -- xdg_activation_v1 / xdg_activation_token_v1 --
	xdg_activation_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_activation_token", "n", _t_act_token},
		{"activate", "so", _t_act_activate},
	}
	xdg_activation_v1_interface_inst = {"xdg_activation_v1", 1, 3, &xdg_activation_v1_messages[0], 0, nil}
	xdg_activation_token_v1_messages = {
		{"set_serial", "uo", _t_act_set_serial},
		{"set_app_id", "s", _t_null4},
		{"set_surface", "o", _t_surface},
		{"commit", "", _t_null4},
		{"destroy", "", _t_null4},
	}
	xdg_activation_token_v1_events = {
		{"done", "s", _t_null4},
	}
	xdg_activation_token_v1_interface_inst = {"xdg_activation_token_v1", 1, 5, &xdg_activation_token_v1_messages[0], 1, &xdg_activation_token_v1_events[0]}

	// -- zwp_pointer_constraints_v1 / zwp_locked_pointer_v1 --
	zwp_pointer_constraints_v1_messages = {
		{"destroy", "", _t_null4},
		{"lock_pointer", "noo?ou", _t_ptr_lock},
		{"confine_pointer", "noo?ou", _t_ptr_confine},
	}
	zwp_pointer_constraints_v1_interface_inst = {"zwp_pointer_constraints_v1", 1, 3, &zwp_pointer_constraints_v1_messages[0], 0, nil}
	zwp_locked_pointer_v1_messages = {
		{"destroy", "", _t_null4},
		{"set_cursor_position_hint", "ff", _t_null4},
		{"set_region", "?o", _t_bg_blur},
	}
	zwp_locked_pointer_v1_events = {
		{"locked", "", _t_null4},
		{"unlocked", "", _t_null4},
	}
	zwp_locked_pointer_v1_interface_inst = {"zwp_locked_pointer_v1", 1, 3, &zwp_locked_pointer_v1_messages[0], 2, &zwp_locked_pointer_v1_events[0]}

	// -- zwp_relative_pointer_manager_v1 / zwp_relative_pointer_v1 --
	zwp_relative_pointer_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_relative_pointer", "no", _t_rel_ptr_get},
	}
	zwp_relative_pointer_manager_v1_interface_inst = {"zwp_relative_pointer_manager_v1", 1, 2, &zwp_relative_pointer_manager_v1_messages[0], 0, nil}
	zwp_relative_pointer_v1_messages = {
		{"destroy", "", _t_null4},
	}
	zwp_relative_pointer_v1_events = {
		{"relative_motion", "uuffff", _t_null4},
	}
	zwp_relative_pointer_v1_interface_inst = {"zwp_relative_pointer_v1", 1, 1, &zwp_relative_pointer_v1_messages[0], 1, &zwp_relative_pointer_v1_events[0]}

	// -- zwp_tablet_manager_v2 / seat / tablet / tool / pad --
	zwp_tablet_manager_v2_messages = {
		{"get_tablet_seat", "no", _t_tab_seat_get},
		{"destroy", "", _t_null4},
	}
	zwp_tablet_manager_v2_interface_inst = {"zwp_tablet_manager_v2", 1, 2, &zwp_tablet_manager_v2_messages[0], 0, nil}
	zwp_tablet_seat_v2_messages = {
		{"destroy", "", _t_null4},
	}
	zwp_tablet_seat_v2_events = {
		{"tablet_added", "n", _t_tab_added},
		{"tool_added", "n", _t_tool_added},
		{"pad_added", "n", _t_pad_added},
	}
	zwp_tablet_seat_v2_interface_inst = {"zwp_tablet_seat_v2", 1, 1, &zwp_tablet_seat_v2_messages[0], 3, &zwp_tablet_seat_v2_events[0]}
	zwp_tablet_v2_messages = {
		{"destroy", "", _t_null4},
	}
	zwp_tablet_v2_events = {
		{"name", "s", _t_null4},
		{"id", "uu", _t_null4},
		{"path", "s", _t_null4},
		{"done", "", _t_null4},
		{"removed", "", _t_null4},
	}
	zwp_tablet_v2_interface_inst = {"zwp_tablet_v2", 1, 1, &zwp_tablet_v2_messages[0], 5, &zwp_tablet_v2_events[0]}
	zwp_tablet_tool_v2_messages = {
		{"set_cursor", "u?oii", _t_tool_cursor},
		{"destroy", "", _t_null4},
	}
	zwp_tablet_tool_v2_events = {
		{"type", "u", _t_null4},
		{"hardware_serial", "uu", _t_null4},
		{"hardware_id_wacom", "uu", _t_null4},
		{"capability", "u", _t_null4},
		{"done", "", _t_null4},
		{"removed", "", _t_null4},
		{"proximity_in", "uoo", _t_tool_prox_in},
		{"proximity_out", "", _t_null4},
		{"down", "u", _t_null4},
		{"up", "", _t_null4},
		{"motion", "ff", _t_null4},
		{"pressure", "u", _t_null4},
		{"distance", "u", _t_null4},
		{"tilt", "ff", _t_null4},
		{"rotation", "f", _t_null4},
		{"slider", "i", _t_null4},
		{"wheel", "fi", _t_null4},
		{"button", "uuu", _t_null4},
		{"frame", "u", _t_null4},
	}
	zwp_tablet_tool_v2_interface_inst = {"zwp_tablet_tool_v2", 1, 2, &zwp_tablet_tool_v2_messages[0], 19, &zwp_tablet_tool_v2_events[0]}
	zwp_tablet_pad_v2_messages = {
		{"set_feedback", "usu", _t_null4},
		{"destroy", "", _t_null4},
	}
	zwp_tablet_pad_v2_interface_inst = {"zwp_tablet_pad_v2", 1, 2, &zwp_tablet_pad_v2_messages[0], 0, nil}

	// -- wp_tearing_control_manager_v1 / wp_tearing_control_v1 --
	wp_tearing_control_manager_v1_messages = {
		{"destroy", "", _t_null4},
		{"get_tearing_control", "no", _t_tear_get},
	}
	wp_tearing_control_manager_v1_interface_inst = {"wp_tearing_control_manager_v1", 1, 2, &wp_tearing_control_manager_v1_messages[0], 0, nil}
	wp_tearing_control_v1_messages = {
		{"set_presentation_hint", "u", _t_null4},
		{"destroy", "", _t_null4},
	}
	wp_tearing_control_v1_interface_inst = {"wp_tearing_control_v1", 1, 2, &wp_tearing_control_v1_messages[0], 0, nil}
}

// backing slot arrays (never mutated after init except _t_* pointers above)
_null_slots: [8]^Interface
_t_surface_arr: [1]^Interface
_t_callback_arr: [1]^Interface
_t_shm_pool_arr: [1]^Interface
_t_buffer_arr: [1]^Interface
_t_output_arr: [1]^Interface
_t_seat_arr: [1]^Interface
_t_xdg_surface_arr: [1]^Interface
_t_xdg_toplevel_arr: [1]^Interface
_t_xdg_positioner_arr: [1]^Interface
_t_wp_viewport_arr: [1]^Interface
_t_xdg_surface_obj_slots: [2]^Interface
_t_xdg_surface_obj: [^]^Interface
_t_xdg_popup_slots: [3]^Interface
_t_xdg_popup_types: [^]^Interface
_t_wp_viewport_obj_slots: [2]^Interface
_t_wp_viewport_obj: [^]^Interface
_t_frac_scale_obj_slots: [2]^Interface
_t_frac_scale_obj: [^]^Interface
_t_show_menu_slots: [4]^Interface
_t_show_menu_types: [^]^Interface
_t_move_slots: [2]^Interface
_t_move_types: [^]^Interface
_t_resize_slots: [3]^Interface
_t_resize_types: [^]^Interface
_t_deco_mgr_get_slots: [2]^Interface
_t_deco_mgr_get: [^]^Interface
_t_bg_mgr_get_slots: [2]^Interface
_t_bg_mgr_get: [^]^Interface
_t_bg_blur_slots: [1]^Interface
_t_bg_blur: [^]^Interface
_t_psrc_slots: [1]^Interface
_t_psrc: [^]^Interface
_t_pdev_slots: [2]^Interface
_t_pdev: [^]^Interface
_t_pdev_sel_slots: [2]^Interface
_t_pdev_sel: [^]^Interface
_t_poffer_slots: [1]^Interface
_t_poffer: [^]^Interface
_t_ti_get_slots: [2]^Interface
_t_ti_get: [^]^Interface
_t_ti_obj_slots: [1]^Interface
_t_ti_obj: [^]^Interface
_t_cursor_get_pointer_slots: [2]^Interface
_t_cursor_get_pointer: [^]^Interface
_t_cursor_get_tablet_slots: [2]^Interface
_t_cursor_get_tablet: [^]^Interface
_t_icon_mgr_destroy_slots: [8]^Interface
_t_icon_mgr_destroy: [^]^Interface
_t_icon_create_slots: [1]^Interface
_t_icon_create: [^]^Interface
_t_icon_set_slots: [2]^Interface
_t_icon_set: [^]^Interface
_t_icon_add_buffer_slots: [2]^Interface
_t_icon_add_buffer: [^]^Interface
_t_act_token_slots: [1]^Interface
_t_act_token: [^]^Interface
_t_act_activate_slots: [2]^Interface
_t_act_activate: [^]^Interface
_t_act_set_serial_slots: [2]^Interface
_t_act_set_serial: [^]^Interface
_t_ptr_lock_slots: [5]^Interface
_t_ptr_lock: [^]^Interface
_t_ptr_confine_slots: [5]^Interface
_t_ptr_confine: [^]^Interface
_t_rel_ptr_get_slots: [2]^Interface
_t_rel_ptr_get: [^]^Interface
_t_tab_seat_get_slots: [2]^Interface
_t_tab_seat_get: [^]^Interface
_t_tab_added_slots: [1]^Interface
_t_tab_added: [^]^Interface
_t_tool_added_slots: [1]^Interface
_t_tool_added: [^]^Interface
_t_pad_added_slots: [1]^Interface
_t_pad_added: [^]^Interface
_t_tool_cursor_slots: [4]^Interface
_t_tool_cursor: [^]^Interface
_t_tool_prox_in_slots: [3]^Interface
_t_tool_prox_in: [^]^Interface
_t_tear_get_slots: [2]^Interface
_t_tear_get: [^]^Interface

// fill_types points the slot arrays at the (possibly libwayland-exported)
// descriptors. Call together with init_hand_built_interfaces (done by
// wl_display_get_registry flow in main via ensure_interfaces()).
ensure_interfaces :: proc() {
	init_hand_built_interfaces()
	_t_surface_arr[0] = &wl_surface_interface
	_t_callback_arr[0] = &wl_callback_interface
	_t_shm_pool_arr[0] = &wl_shm_pool_interface
	_t_buffer_arr[0] = &wl_buffer_interface
	_t_output_arr[0] = &wl_output_interface
	_t_seat_arr[0] = &wl_seat_interface
	_t_xdg_surface_arr[0] = &xdg_surface_interface_inst
	_t_xdg_toplevel_arr[0] = &xdg_toplevel_interface_inst
	_t_xdg_positioner_arr[0] = &xdg_positioner_interface_inst
	_t_wp_viewport_arr[0] = &wp_viewport_interface_inst
	_t_xdg_surface_obj_slots[0] = &xdg_surface_interface_inst
	_t_xdg_surface_obj_slots[1] = &wl_surface_interface
	_t_xdg_popup_slots[0] = nil // xdg_popup descriptor unused by spike
	_t_xdg_popup_slots[1] = &xdg_surface_interface_inst
	_t_xdg_popup_slots[2] = &xdg_positioner_interface_inst
	_t_wp_viewport_obj_slots[0] = &wp_viewport_interface_inst
	_t_wp_viewport_obj_slots[1] = &wl_surface_interface
	_t_frac_scale_obj_slots[0] = &wp_fractional_scale_v1_interface_inst
	_t_frac_scale_obj_slots[1] = &wl_surface_interface
	_t_show_menu_slots[0] = &wl_seat_interface
	_t_move_slots[0] = &wl_seat_interface
	_t_resize_slots[0] = &wl_seat_interface
	_t_deco_mgr_get_slots[0] = &zxdg_toplevel_decoration_v1_interface_inst
	_t_deco_mgr_get_slots[1] = &xdg_toplevel_interface_inst
	_t_bg_mgr_get_slots[0] = &ext_background_effect_surface_v1_interface_inst
	_t_bg_mgr_get_slots[1] = &wl_surface_interface
	_t_bg_blur_slots[0] = &wl_region_interface
	_t_psrc_slots[0] = &zwp_primary_selection_source_v1_interface_inst
	_t_pdev_slots[0] = &zwp_primary_selection_device_v1_interface_inst
	_t_pdev_slots[1] = &wl_seat_interface
	_t_pdev_sel_slots[0] = &zwp_primary_selection_source_v1_interface_inst
	_t_poffer_slots[0] = &zwp_primary_selection_offer_v1_interface_inst
	_t_ti_get_slots[0] = &zwp_text_input_v3_interface_inst
	_t_ti_get_slots[1] = &wl_seat_interface
	_t_ti_obj_slots[0] = &wl_surface_interface
	_t_cursor_get_pointer_slots[0] = &wp_cursor_shape_device_v1_interface_inst
	_t_cursor_get_pointer_slots[1] = &wl_pointer_interface
	_t_cursor_get_tablet_slots[0] = &wp_cursor_shape_device_v1_interface_inst
	_t_cursor_get_tablet_slots[1] = nil
	_t_icon_create_slots[0] = &xdg_toplevel_icon_v1_interface_inst
	_t_icon_set_slots[0] = &xdg_toplevel_interface_inst
	_t_icon_set_slots[1] = &xdg_toplevel_icon_v1_interface_inst
	_t_icon_add_buffer_slots[0] = &wl_buffer_interface
	_t_icon_add_buffer_slots[1] = nil
	_t_act_token_slots[0] = &xdg_activation_token_v1_interface_inst
	_t_act_activate_slots[0] = nil
	_t_act_activate_slots[1] = &wl_surface_interface
	_t_act_set_serial_slots[0] = nil
	_t_act_set_serial_slots[1] = &wl_seat_interface
	_t_ptr_lock_slots[0] = &zwp_locked_pointer_v1_interface_inst
	_t_ptr_lock_slots[1] = &wl_surface_interface
	_t_ptr_lock_slots[2] = &wl_pointer_interface
	_t_ptr_lock_slots[3] = &wl_region_interface
	_t_ptr_lock_slots[4] = nil
	_t_ptr_confine_slots[0] = nil
	_t_ptr_confine_slots[1] = &wl_surface_interface
	_t_ptr_confine_slots[2] = &wl_pointer_interface
	_t_ptr_confine_slots[3] = &wl_region_interface
	_t_ptr_confine_slots[4] = nil
	_t_rel_ptr_get_slots[0] = &zwp_relative_pointer_v1_interface_inst
	_t_rel_ptr_get_slots[1] = &wl_pointer_interface
	_t_tab_seat_get_slots[0] = &zwp_tablet_seat_v2_interface_inst
	_t_tab_seat_get_slots[1] = &wl_seat_interface
	_t_tab_added_slots[0] = &zwp_tablet_v2_interface_inst
	_t_tool_added_slots[0] = &zwp_tablet_tool_v2_interface_inst
	_t_pad_added_slots[0] = &zwp_tablet_pad_v2_interface_inst
	_t_tool_cursor_slots[0] = nil
	_t_tool_cursor_slots[1] = &wl_surface_interface
	_t_tool_cursor_slots[2] = nil
	_t_tool_cursor_slots[3] = nil
	_t_tool_prox_in_slots[0] = nil
	_t_tool_prox_in_slots[1] = &zwp_tablet_v2_interface_inst
	_t_tool_prox_in_slots[2] = &wl_surface_interface
	_t_tear_get_slots[0] = &wp_tearing_control_v1_interface_inst
	_t_tear_get_slots[1] = &wl_surface_interface
}

// ---------------------------------------------------------------------------
// Request helpers. Explicit wl_argument arrays match wayland-scanner's
// generated array calls (one slot per signature argument; constructor
// new_id slots are placeholders supplied by the interface parameter).
// ---------------------------------------------------------------------------
wl_fixed :: distinct i32
wl_fixed_from_double :: proc "contextless" (d: f64) -> wl_fixed {
	return wl_fixed(i32(d * 256.0))
}
wl_fixed_to_double :: proc "contextless" (f: wl_fixed) -> f64 {
	return f64(f32(f)) / 256.0
}

FLAG_DESTROYED :: uint(1)

proxy_version :: proc(proxy: rawptr) -> uint {
	return uint(wl_proxy_get_version(proxy))
}

marshal_noargs :: proc(proxy: rawptr, opcode: uint) -> rawptr {
	return wl_proxy_marshal_array_flags(proxy, opcode, nil, proxy_version(proxy), 0, nil)
}

marshal_destroy :: proc(proxy: rawptr, opcode: uint) {
	_ = wl_proxy_marshal_array_flags(proxy, opcode, nil, proxy_version(proxy), FLAG_DESTROYED, nil)
}

// marshal_ctor builds a constructor request with only a new_id slot.
marshal_ctor :: proc(proxy: rawptr, opcode: uint, iface: ^Interface) -> rawptr {
	args := [1]Wl_Argument{{n = 0}}
	return wl_proxy_marshal_array_flags(proxy, opcode, iface, proxy_version(proxy), 0, &args[0])
}

marshal_ctor_obj :: proc(proxy: rawptr, opcode: uint, iface: ^Interface, obj: rawptr) -> rawptr {
	args := [2]Wl_Argument{{n = 0}, {o = obj}}
	return wl_proxy_marshal_array_flags(proxy, opcode, iface, proxy_version(proxy), 0, &args[0])
}

marshal_void :: proc(proxy: rawptr, opcode: uint, args: ..Wl_Argument) {
	a := args
	_ = wl_proxy_marshal_array_flags(proxy, opcode, nil, proxy_version(proxy), 0, raw_data(a))
}

// -- wl_display -------------------------------------------------------------
wl_display_get_registry :: proc(display: ^wl_display) -> ^wl_registry {
	return cast(^wl_registry)marshal_ctor(display, 1, &wl_registry_interface)
}
wl_display_sync :: proc(display: ^wl_display) -> ^wl_callback {
	return cast(^wl_callback)marshal_ctor(display, 0, &wl_callback_interface)
}

// -- wl_registry ------------------------------------------------------------
wl_registry_bind :: proc(registry: ^wl_registry, name: u32, iface: ^Interface, version: u32) -> rawptr {
	args := [4]Wl_Argument{
		{u = name}, {s = iface.name}, {u = version}, {n = 0},
	}
	return wl_proxy_marshal_array_flags(registry, 0, iface, uint(version), 0, &args[0])
}

// -- wl_compositor ----------------------------------------------------------
wl_compositor_create_surface :: proc(comp: ^wl_compositor) -> ^wl_surface {
	return cast(^wl_surface)marshal_ctor(comp, 0, &wl_surface_interface)
}
wl_compositor_destroy :: proc(comp: ^wl_compositor) {
	wl_proxy_destroy(comp)
}

// -- wl_surface -------------------------------------------------------------
wl_surface_destroy :: proc(s: ^wl_surface) { marshal_destroy(s, 0) }
wl_surface_attach :: proc(s: ^wl_surface, buffer: ^wl_buffer, x: i32, y: i32) {
	marshal_void(s, 1, {o = rawptr(buffer)}, {i = x}, {i = y})
}
wl_surface_damage :: proc(s: ^wl_surface, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(s, 2, {i = x}, {i = y}, {i = w}, {i = h})
}
wl_surface_frame :: proc(s: ^wl_surface) -> ^wl_callback {
	return cast(^wl_callback)marshal_ctor(s, 3, &wl_callback_interface)
}
wl_surface_commit :: proc(s: ^wl_surface) { _ = marshal_noargs(s, 6) }
wl_surface_damage_buffer :: proc(s: ^wl_surface, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(s, 9, {i = x}, {i = y}, {i = w}, {i = h})
}
wl_surface_set_buffer_scale :: proc(s: ^wl_surface, scale: i32) {
	marshal_void(s, 8, {i = scale})
}
wl_surface_set_opaque_region :: proc(s: ^wl_surface, region: ^wl_region) {
	marshal_void(s, 4, {o = rawptr(region)})
}
wl_surface_set_input_region :: proc(s: ^wl_surface, region: ^wl_region) {
	marshal_void(s, 5, {o = rawptr(region)})
}
wl_surface_offset :: proc(s: ^wl_surface, x: i32, y: i32) {
	marshal_void(s, 10, {i = x}, {i = y})
}

// -- wl_callback / wl_buffer ------------------------------------------------
wl_callback_destroy :: proc(cb: ^wl_callback) { wl_proxy_destroy(cb) }
wl_buffer_destroy :: proc(b: ^wl_buffer) { marshal_destroy(b, 0) }

// -- wl_shm / wl_shm_pool ---------------------------------------------------
wl_shm_create_pool :: proc(shm: ^wl_shm, fd: i32, size: i32) -> ^wl_shm_pool {
	args := [3]Wl_Argument{{n = 0}, {h = fd}, {i = size}}
	return cast(^wl_shm_pool)wl_proxy_marshal_array_flags(shm, 0, &wl_shm_pool_interface, proxy_version(shm), 0, &args[0])
}
wl_shm_pool_create_buffer :: proc(pool: ^wl_shm_pool, offset: i32, w: i32, h: i32, stride: i32, format: u32) -> ^wl_buffer {
	args := [6]Wl_Argument{{n = 0}, {i = offset}, {i = w}, {i = h}, {i = stride}, {u = format}}
	return cast(^wl_buffer)wl_proxy_marshal_array_flags(pool, 0, &wl_buffer_interface, proxy_version(pool), 0, &args[0])
}
wl_shm_pool_destroy :: proc(pool: ^wl_shm_pool) { marshal_destroy(pool, 1) }

// -- wl_seat -----------------------------------------------------------------
wl_seat_get_pointer :: proc(seat: ^wl_seat) -> ^wl_pointer {
	return cast(^wl_pointer)marshal_ctor(seat, 0, &wl_pointer_interface)
}
wl_seat_get_keyboard :: proc(seat: ^wl_seat) -> ^wl_keyboard {
	return cast(^wl_keyboard)marshal_ctor(seat, 1, &wl_keyboard_interface)
}

// -- wl_output ---------------------------------------------------------------
wl_output_release :: proc(o: ^wl_output) {
	if proxy_version(o) >= 3 { marshal_destroy(o, 3) } else { wl_proxy_destroy(o) }
}

// -- wl_pointer --------------------------------------------------------------
wl_pointer_set_cursor :: proc(p: ^wl_pointer, serial: u32, surface: ^wl_surface, hotspot_x, hotspot_y: i32) {
	marshal_void(p, 0, {u = serial}, {o = rawptr(surface)}, {i = hotspot_x}, {i = hotspot_y})
}

// -- xdg_wm_base ------------------------------------------------------------
xdg_wm_base_destroy :: proc(b: ^xdg_wm_base) { marshal_destroy(b, 0) }
xdg_wm_base_get_xdg_surface :: proc(b: ^xdg_wm_base, surface: ^wl_surface) -> ^xdg_surface {
	return cast(^xdg_surface)marshal_ctor_obj(b, 2, &xdg_surface_interface_inst, rawptr(surface))
}
xdg_wm_base_pong :: proc(b: ^xdg_wm_base, serial: u32) {
	marshal_void(b, 3, {u = serial})
}
xdg_wm_base_create_positioner :: proc(b: ^xdg_wm_base) -> ^xdg_positioner {
	return cast(^xdg_positioner)marshal_ctor(b, 1, &xdg_positioner_interface_inst)
}

// -- xdg_surface ------------------------------------------------------------
xdg_surface_destroy :: proc(s: ^xdg_surface) { marshal_destroy(s, 0) }
xdg_surface_get_toplevel :: proc(s: ^xdg_surface) -> ^xdg_toplevel {
	return cast(^xdg_toplevel)marshal_ctor(s, 1, &xdg_toplevel_interface_inst)
}
xdg_surface_ack_configure :: proc(s: ^xdg_surface, serial: u32) {
	marshal_void(s, 4, {u = serial})
}
xdg_surface_set_window_geometry :: proc(s: ^xdg_surface, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(s, 3, {i = x}, {i = y}, {i = w}, {i = h})
}

// -- xdg_toplevel -----------------------------------------------------------
xdg_toplevel_destroy :: proc(t: ^xdg_toplevel) { marshal_destroy(t, 0) }
xdg_toplevel_set_parent :: proc(t: ^xdg_toplevel, parent: ^xdg_toplevel) {
	marshal_void(t, 1, {o = rawptr(parent)})
}
xdg_toplevel_show_window_menu :: proc(t: ^xdg_toplevel, seat: ^wl_seat, serial: u32, x: i32, y: i32) {
	marshal_void(t, 4, {o = rawptr(seat)}, {u = serial}, {i = x}, {i = y})
}
xdg_toplevel_move :: proc(t: ^xdg_toplevel, seat: ^wl_seat, serial: u32) {
	marshal_void(t, 5, {o = rawptr(seat)}, {u = serial})
}
xdg_toplevel_resize :: proc(t: ^xdg_toplevel, seat: ^wl_seat, serial: u32, edge: u32) {
	marshal_void(t, 6, {o = rawptr(seat)}, {u = serial}, {u = edge})
}
xdg_toplevel_set_title :: proc(t: ^xdg_toplevel, title: cstring) {
	marshal_void(t, 2, {s = title})
}
xdg_toplevel_set_app_id :: proc(t: ^xdg_toplevel, app_id: cstring) {
	marshal_void(t, 3, {s = app_id})
}
xdg_toplevel_set_max_size :: proc(t: ^xdg_toplevel, w: i32, h: i32) {
	marshal_void(t, 7, {i = w}, {i = h})
}
xdg_toplevel_set_min_size :: proc(t: ^xdg_toplevel, w: i32, h: i32) {
	marshal_void(t, 8, {i = w}, {i = h})
}
xdg_toplevel_set_maximized :: proc(t: ^xdg_toplevel) { _ = marshal_noargs(t, 9) }
xdg_toplevel_unset_maximized :: proc(t: ^xdg_toplevel) { _ = marshal_noargs(t, 10) }
xdg_toplevel_set_fullscreen :: proc(t: ^xdg_toplevel, output: ^wl_output = nil) {
	marshal_void(t, 11, {o = rawptr(output)})
}
xdg_toplevel_unset_fullscreen :: proc(t: ^xdg_toplevel) { _ = marshal_noargs(t, 12) }
xdg_toplevel_set_minimized :: proc(t: ^xdg_toplevel) { _ = marshal_noargs(t, 13) }

// -- wp_viewporter / wp_viewport --------------------------------------------
wp_viewporter_destroy :: proc(v: ^wp_viewporter) { marshal_destroy(v, 0) }
wp_viewporter_get_viewport :: proc(v: ^wp_viewporter, surface: ^wl_surface) -> ^wp_viewport {
	return cast(^wp_viewport)marshal_ctor_obj(v, 1, &wp_viewport_interface_inst, rawptr(surface))
}
wp_viewport_destroy :: proc(v: ^wp_viewport) { marshal_destroy(v, 0) }
wp_viewport_set_source :: proc(v: ^wp_viewport, x: wl_fixed, y: wl_fixed, w: wl_fixed, h: wl_fixed) {
	marshal_void(v, 1, {f = i32(x)}, {f = i32(y)}, {f = i32(w)}, {f = i32(h)})
}
wp_viewport_set_destination :: proc(v: ^wp_viewport, w: i32, h: i32) {
	marshal_void(v, 2, {i = w}, {i = h})
}
wp_viewport_geometry :: proc(v: ^wp_viewport, x: i32, y: i32, w: i32, h: i32) {
	wp_viewport_set_source(v, wl_fixed_from_double(f64(x)), wl_fixed_from_double(f64(y)), wl_fixed_from_double(f64(w)), wl_fixed_from_double(f64(h)))
}

// -- wp_fractional_scale_manager_v1 -----------------------------------------
wp_fractional_scale_manager_v1_destroy :: proc(m: ^wp_fractional_scale_manager_v1) { marshal_destroy(m, 0) }
wp_fractional_scale_manager_v1_get_fractional_scale :: proc(m: ^wp_fractional_scale_manager_v1, surface: ^wl_surface) -> ^wp_fractional_scale_v1 {
	return cast(^wp_fractional_scale_v1)marshal_ctor_obj(m, 1, &wp_fractional_scale_v1_interface_inst, rawptr(surface))
}
wp_fractional_scale_v1_destroy :: proc(v: ^wp_fractional_scale_v1) { marshal_destroy(v, 0) }

// -- wl_region / wl_compositor.create_region ---------------------------------
wl_compositor_create_region :: proc(comp: ^wl_compositor) -> ^wl_region {
	return cast(^wl_region)marshal_ctor(comp, 1, &wl_region_interface)
}
wl_region_add :: proc(region: ^wl_region, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(region, 1, {i = x}, {i = y}, {i = w}, {i = h})
}
wl_region_destroy :: proc(region: ^wl_region) { marshal_destroy(region, 0) }
wl_region_subtract :: proc(region: ^wl_region, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(region, 2, {i = x}, {i = y}, {i = w}, {i = h})
}

// -- wl_subcompositor / wl_subsurface (Wayland 1.0 core) --------------------
wl_subcompositor_destroy :: proc(sc: ^wl_subcompositor) { marshal_destroy(sc, 0) }
wl_subcompositor_get_subsurface :: proc(sc: ^wl_subcompositor, surface: ^wl_surface, parent: ^wl_surface) -> ^wl_subsurface {
	args := [3]Wl_Argument{{n = 0}, {o = rawptr(surface)}, {o = rawptr(parent)}}
	return cast(^wl_subsurface)wl_proxy_marshal_array_flags(sc, 1, &wl_subsurface_interface, proxy_version(sc), 0, &args[0])
}
wl_subsurface_destroy :: proc(s: ^wl_subsurface) { marshal_destroy(s, 0) }
wl_subsurface_set_position :: proc(s: ^wl_subsurface, x: i32, y: i32) {
	marshal_void(s, 1, {i = x}, {i = y})
}
wl_subsurface_place_above :: proc(s: ^wl_subsurface, sibling: ^wl_surface) {
	marshal_void(s, 2, {o = rawptr(sibling)})
}
wl_subsurface_place_below :: proc(s: ^wl_subsurface, sibling: ^wl_surface) {
	marshal_void(s, 3, {o = rawptr(sibling)})
}
wl_subsurface_set_sync :: proc(s: ^wl_subsurface) { _ = marshal_noargs(s, 4) }
wl_subsurface_set_desync :: proc(s: ^wl_subsurface) { _ = marshal_noargs(s, 5) }

// -- zxdg_decoration_manager_v1 / zxdg_toplevel_decoration_v1 ---------------
zxdg_decoration_manager_v1_destroy :: proc(m: ^zxdg_decoration_manager_v1) { marshal_destroy(m, 0) }
zxdg_decoration_manager_v1_get_toplevel_decoration :: proc(m: ^zxdg_decoration_manager_v1, toplevel: ^xdg_toplevel) -> ^zxdg_toplevel_decoration_v1 {
	return cast(^zxdg_toplevel_decoration_v1)marshal_ctor_obj(m, 1, &zxdg_toplevel_decoration_v1_interface_inst, rawptr(toplevel))
}
zxdg_toplevel_decoration_v1_destroy :: proc(d: ^zxdg_toplevel_decoration_v1) { marshal_destroy(d, 0) }
zxdg_toplevel_decoration_v1_set_mode :: proc(d: ^zxdg_toplevel_decoration_v1, mode: u32) {
	marshal_void(d, 1, {u = mode})
}
zxdg_toplevel_decoration_v1_unset_mode :: proc(d: ^zxdg_toplevel_decoration_v1) { _ = marshal_noargs(d, 2) }

// -- ext_background_effect_manager_v1 / ext_background_effect_surface_v1 ----
ext_background_effect_manager_v1_destroy :: proc(m: ^ext_background_effect_manager_v1) { marshal_destroy(m, 0) }
ext_background_effect_manager_v1_get_background_effect :: proc(m: ^ext_background_effect_manager_v1, surface: ^wl_surface) -> ^ext_background_effect_surface_v1 {
	return cast(^ext_background_effect_surface_v1)marshal_ctor_obj(m, 1, &ext_background_effect_surface_v1_interface_inst, rawptr(surface))
}
ext_background_effect_surface_v1_destroy :: proc(s: ^ext_background_effect_surface_v1) { marshal_destroy(s, 0) }
ext_background_effect_surface_v1_set_blur_region :: proc(s: ^ext_background_effect_surface_v1, region: ^wl_region) {
	marshal_void(s, 1, {o = rawptr(region)})
}

// -- wl_data_device_manager / wl_data_device / wl_data_source / wl_data_offer
wl_data_device_manager_create_data_source :: proc(m: ^wl_data_device_manager) -> ^wl_data_source {
	return cast(^wl_data_source)marshal_ctor(m, 0, &wl_data_source_interface)
}
wl_data_device_manager_get_data_device :: proc(m: ^wl_data_device_manager, seat: ^wl_seat) -> ^wl_data_device {
	return cast(^wl_data_device)marshal_ctor_obj(m, 1, &wl_data_device_interface, rawptr(seat))
}
wl_data_device_start_drag :: proc(d: ^wl_data_device, source: ^wl_data_source, origin: ^wl_surface, icon: ^wl_surface, serial: u32) {
	marshal_void(d, 0, {o = rawptr(source)}, {o = rawptr(origin)}, {o = rawptr(icon)}, {u = serial})
}
wl_data_device_set_selection :: proc(d: ^wl_data_device, source: ^wl_data_source, serial: u32) {
	marshal_void(d, 1, {o = rawptr(source)}, {u = serial})
}
wl_data_source_offer :: proc(s: ^wl_data_source, mime: cstring) {
	marshal_void(s, 0, {s = mime})
}
wl_data_source_destroy :: proc(s: ^wl_data_source) { marshal_destroy(s, 1) }
wl_data_source_set_actions :: proc(s: ^wl_data_source, actions: u32) {
	marshal_void(s, 2, {u = actions})
}
wl_data_offer_accept :: proc(o: ^wl_data_offer, serial: u32, mime: cstring) {
	marshal_void(o, 0, {u = serial}, {s = mime})
}
wl_data_offer_receive :: proc(o: ^wl_data_offer, mime: cstring, fd: i32) {
	marshal_void(o, 1, {s = mime}, {h = fd})
}
wl_data_offer_destroy :: proc(o: ^wl_data_offer) { marshal_destroy(o, 2) }
wl_data_offer_finish :: proc(o: ^wl_data_offer) { _ = marshal_noargs(o, 3) }
wl_data_offer_set_actions :: proc(o: ^wl_data_offer, actions, preferred: u32) {
	marshal_void(o, 4, {u = actions}, {u = preferred})
}

// -- primary selection -------------------------------------------------------
zwp_primary_selection_device_manager_v1_destroy :: proc(m: ^zwp_primary_selection_device_manager_v1) { marshal_destroy(m, 2) }
zwp_primary_selection_device_manager_v1_create_source :: proc(m: ^zwp_primary_selection_device_manager_v1) -> ^zwp_primary_selection_source_v1 {
	return cast(^zwp_primary_selection_source_v1)marshal_ctor(m, 0, &zwp_primary_selection_source_v1_interface_inst)
}
zwp_primary_selection_device_manager_v1_get_device :: proc(m: ^zwp_primary_selection_device_manager_v1, seat: ^wl_seat) -> ^zwp_primary_selection_device_v1 {
	return cast(^zwp_primary_selection_device_v1)marshal_ctor_obj(m, 1, &zwp_primary_selection_device_v1_interface_inst, rawptr(seat))
}
zwp_primary_selection_device_v1_set_selection :: proc(d: ^zwp_primary_selection_device_v1, source: ^zwp_primary_selection_source_v1, serial: u32) {
	marshal_void(d, 0, {o = rawptr(source)}, {u = serial})
}
zwp_primary_selection_device_v1_destroy :: proc(d: ^zwp_primary_selection_device_v1) { marshal_destroy(d, 1) }
zwp_primary_selection_source_v1_offer :: proc(s: ^zwp_primary_selection_source_v1, mime: cstring) {
	marshal_void(s, 0, {s = mime})
}
zwp_primary_selection_source_v1_destroy :: proc(s: ^zwp_primary_selection_source_v1) { marshal_destroy(s, 1) }
zwp_primary_selection_offer_v1_receive :: proc(o: ^zwp_primary_selection_offer_v1, mime: cstring, fd: i32) {
	marshal_void(o, 0, {s = mime}, {h = fd})
}
zwp_primary_selection_offer_v1_destroy :: proc(o: ^zwp_primary_selection_offer_v1) { marshal_destroy(o, 1) }

// -- zwp_text_input_manager_v3 / zwp_text_input_v3 ---------------------------
zwp_text_input_manager_v3_destroy :: proc(m: ^zwp_text_input_manager_v3) { marshal_destroy(m, 0) }
zwp_text_input_manager_v3_get_text_input :: proc(m: ^zwp_text_input_manager_v3, seat: ^wl_seat) -> ^zwp_text_input_v3 {
	return cast(^zwp_text_input_v3)marshal_ctor_obj(m, 1, &zwp_text_input_v3_interface_inst, rawptr(seat))
}
zwp_text_input_v3_destroy :: proc(t: ^zwp_text_input_v3) { marshal_destroy(t, 0) }
zwp_text_input_v3_enable :: proc(t: ^zwp_text_input_v3) { _ = marshal_noargs(t, 1) }
zwp_text_input_v3_disable :: proc(t: ^zwp_text_input_v3) { _ = marshal_noargs(t, 2) }
zwp_text_input_v3_set_content_type :: proc(t: ^zwp_text_input_v3, hint: u32, purpose: u32) {
	marshal_void(t, 5, {u = hint}, {u = purpose})
}
zwp_text_input_v3_set_cursor_rectangle :: proc(t: ^zwp_text_input_v3, x: i32, y: i32, w: i32, h: i32) {
	marshal_void(t, 6, {i = x}, {i = y}, {i = w}, {i = h})
}
zwp_text_input_v3_commit :: proc(t: ^zwp_text_input_v3) { _ = marshal_noargs(t, 7) }

// -- wp_cursor_shape_manager_v1 / wp_cursor_shape_device_v1 ------------------
wp_cursor_shape_manager_v1_destroy :: proc(m: ^wp_cursor_shape_manager_v1) { marshal_destroy(m, 0) }
wp_cursor_shape_manager_v1_get_pointer :: proc(m: ^wp_cursor_shape_manager_v1, pointer: ^wl_pointer) -> ^wp_cursor_shape_device_v1 {
	return cast(^wp_cursor_shape_device_v1)marshal_ctor_obj(m, 1, &wp_cursor_shape_device_v1_interface_inst, rawptr(pointer))
}
wp_cursor_shape_device_v1_destroy :: proc(d: ^wp_cursor_shape_device_v1) { marshal_destroy(d, 0) }
wp_cursor_shape_device_v1_set_shape :: proc(d: ^wp_cursor_shape_device_v1, serial: u32, shape: u32) {
	marshal_void(d, 1, {u = serial}, {u = shape})
}

// -- xdg_toplevel_icon_manager_v1 / xdg_toplevel_icon_v1 --------------------
xdg_toplevel_icon_manager_v1_destroy :: proc(m: ^xdg_toplevel_icon_manager_v1) { marshal_destroy(m, 0) }
xdg_toplevel_icon_manager_v1_create_icon :: proc(m: ^xdg_toplevel_icon_manager_v1) -> ^xdg_toplevel_icon_v1 {
	return cast(^xdg_toplevel_icon_v1)marshal_ctor(m, 1, &xdg_toplevel_icon_v1_interface_inst)
}
xdg_toplevel_icon_manager_v1_set_icon :: proc(m: ^xdg_toplevel_icon_manager_v1, toplevel: ^xdg_toplevel, icon: ^xdg_toplevel_icon_v1) {
	marshal_void(m, 2, {o = rawptr(toplevel)}, {o = rawptr(icon)})
}
xdg_toplevel_icon_v1_destroy :: proc(icon: ^xdg_toplevel_icon_v1) { marshal_destroy(icon, 0) }
xdg_toplevel_icon_v1_add_buffer :: proc(icon: ^xdg_toplevel_icon_v1, buffer: ^wl_buffer, scale: i32) {
	marshal_void(icon, 2, {o = rawptr(buffer)}, {i = scale})
}

// -- xdg_activation_v1 / xdg_activation_token_v1 ------------------------------
xdg_activation_v1_destroy :: proc(a: ^xdg_activation_v1) { marshal_destroy(a, 0) }
xdg_activation_v1_get_activation_token :: proc(a: ^xdg_activation_v1) -> ^xdg_activation_token_v1 {
	return cast(^xdg_activation_token_v1)marshal_ctor(a, 1, &xdg_activation_token_v1_interface_inst)
}
xdg_activation_v1_activate :: proc(a: ^xdg_activation_v1, token: cstring, surface: ^wl_surface) {
	marshal_void(a, 2, {s = token}, {o = rawptr(surface)})
}
xdg_activation_token_v1_set_serial :: proc(t: ^xdg_activation_token_v1, serial: u32, seat: ^wl_seat) {
	marshal_void(t, 0, {u = serial}, {o = rawptr(seat)})
}
xdg_activation_token_v1_set_app_id :: proc(t: ^xdg_activation_token_v1, app_id: cstring) {
	marshal_void(t, 1, {s = app_id})
}
xdg_activation_token_v1_set_surface :: proc(t: ^xdg_activation_token_v1, surface: ^wl_surface) {
	marshal_void(t, 2, {o = rawptr(surface)})
}
xdg_activation_token_v1_commit :: proc(t: ^xdg_activation_token_v1) { _ = marshal_noargs(t, 3) }
xdg_activation_token_v1_destroy :: proc(t: ^xdg_activation_token_v1) { marshal_destroy(t, 4) }

// -- zwp_pointer_constraints_v1 / zwp_locked_pointer_v1 ----------------------
ZWP_POINTER_CONSTRAINTS_LIFETIME_ONESHOT    :: u32(1)
ZWP_POINTER_CONSTRAINTS_LIFETIME_PERSISTENT :: u32(2)

zwp_pointer_constraints_v1_destroy :: proc(m: ^zwp_pointer_constraints_v1) { marshal_destroy(m, 0) }
zwp_pointer_constraints_v1_lock_pointer :: proc(
	m: ^zwp_pointer_constraints_v1,
	surface: ^wl_surface,
	pointer: ^wl_pointer,
	region: ^wl_region,
	lifetime: u32,
) -> ^zwp_locked_pointer_v1 {
	args := [5]Wl_Argument{
		{n = 0},
		{o = rawptr(surface)},
		{o = rawptr(pointer)},
		{o = rawptr(region)},
		{u = lifetime},
	}
	return cast(^zwp_locked_pointer_v1)wl_proxy_marshal_array_flags(
		m, 1, &zwp_locked_pointer_v1_interface_inst, proxy_version(m), 0, &args[0],
	)
}
zwp_locked_pointer_v1_destroy :: proc(lp: ^zwp_locked_pointer_v1) { marshal_destroy(lp, 0) }
zwp_locked_pointer_v1_set_cursor_position_hint :: proc(lp: ^zwp_locked_pointer_v1, sx, sy: wl_fixed) {
	marshal_void(lp, 1, {f = i32(sx)}, {f = i32(sy)})
}

// -- zwp_relative_pointer_manager_v1 / zwp_relative_pointer_v1 ---------------
zwp_relative_pointer_manager_v1_destroy :: proc(m: ^zwp_relative_pointer_manager_v1) { marshal_destroy(m, 0) }
zwp_relative_pointer_manager_v1_get_relative_pointer :: proc(
	m: ^zwp_relative_pointer_manager_v1,
	pointer: ^wl_pointer,
) -> ^zwp_relative_pointer_v1 {
	args := [2]Wl_Argument{{n = 0}, {o = rawptr(pointer)}}
	return cast(^zwp_relative_pointer_v1)wl_proxy_marshal_array_flags(
		m, 1, &zwp_relative_pointer_v1_interface_inst, proxy_version(m), 0, &args[0],
	)
}
zwp_relative_pointer_v1_destroy :: proc(rp: ^zwp_relative_pointer_v1) { marshal_destroy(rp, 0) }

// -- zwp_tablet_manager_v2 / seat / tablet / tool / pad ----------------------
zwp_tablet_manager_v2_get_tablet_seat :: proc(m: ^zwp_tablet_manager_v2, seat: ^wl_seat) -> ^zwp_tablet_seat_v2 {
	args := [2]Wl_Argument{{n = 0}, {o = rawptr(seat)}}
	return cast(^zwp_tablet_seat_v2)wl_proxy_marshal_array_flags(
		m, 0, &zwp_tablet_seat_v2_interface_inst, proxy_version(m), 0, &args[0],
	)
}
zwp_tablet_manager_v2_destroy :: proc(m: ^zwp_tablet_manager_v2) { marshal_destroy(m, 1) }
zwp_tablet_seat_v2_destroy :: proc(s: ^zwp_tablet_seat_v2) { marshal_destroy(s, 0) }
zwp_tablet_v2_destroy :: proc(t: ^zwp_tablet_v2) { marshal_destroy(t, 0) }
zwp_tablet_tool_v2_destroy :: proc(t: ^zwp_tablet_tool_v2) { marshal_destroy(t, 1) }
zwp_tablet_pad_v2_destroy :: proc(p: ^zwp_tablet_pad_v2) { marshal_destroy(p, 1) }

// -- wp_tearing_control_manager_v1 / wp_tearing_control_v1 -------------------
WP_TEARING_HINT_VSYNC :: u32(0)
WP_TEARING_HINT_ASYNC :: u32(1)

wp_tearing_control_manager_v1_destroy :: proc(m: ^wp_tearing_control_manager_v1) { marshal_destroy(m, 0) }
wp_tearing_control_manager_v1_get_tearing_control :: proc(m: ^wp_tearing_control_manager_v1, surface: ^wl_surface) -> ^wp_tearing_control_v1 {
	args := [2]Wl_Argument{{n = 0}, {o = rawptr(surface)}}
	return cast(^wp_tearing_control_v1)wl_proxy_marshal_array_flags(
		m, 1, &wp_tearing_control_v1_interface_inst, proxy_version(m), 0, &args[0],
	)
}
wp_tearing_control_v1_set_presentation_hint :: proc(tc: ^wp_tearing_control_v1, hint: u32) {
	marshal_void(tc, 0, {u = hint})
}
wp_tearing_control_v1_destroy :: proc(tc: ^wp_tearing_control_v1) { marshal_destroy(tc, 1) }
