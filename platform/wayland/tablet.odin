package wayland

// Graphics tablet / stylus input via zwp_tablet_manager_v2.
//
// Translates stylus proximity, down/up, motion, pressure (0..65535 -> 0..1),
// tilt (degrees), and barrel buttons into standard Platform_Events tagged
// with pointer_kind = .Pen, flushed atomically on each zwp_tablet_tool_v2.frame.

import "base:runtime"
import plat "chiib:platform"

// BTN_LEFT evdev code used when synthesizing primary stylus tip press/release.
@(private = "file")
TABLET_BTN_LEFT :: i32(0x110)

Tablet_Tool_State :: struct {
	disp:           ^Display,
	tool:           ^zwp_tablet_tool_v2,
	focus:          ^Window,
	tool_type:      u32,
	x, y:           f32,
	pressure:       f32,
	tilt_x, tilt_y: f32,
	is_down:        bool,
	pending_down:   bool,
	pending_up:     bool,
	pending_motion: bool,
	pending_leave:  bool,
}

@(private)
tablet_setup :: proc(disp: ^Display) {
	if disp == nil || disp.tablet_seat != nil { return }
	if disp.tablet_mgr == nil || disp.seat == nil { return }
	disp.tablet_seat = zwp_tablet_manager_v2_get_tablet_seat(disp.tablet_mgr, disp.seat)
	if disp.tablet_seat != nil {
		wl_proxy_add_listener(disp.tablet_seat, &tablet_seat_listener, disp)
	}
}

// tablet_supported reports whether the compositor advertised zwp_tablet_manager_v2.
tablet_supported :: proc(disp: ^Display) -> bool {
	return disp != nil && disp.tablet_seat != nil
}

@(private)
tablet_forget_window :: proc(disp: ^Display, win: ^Window) {
	if disp == nil || win == nil { return }
	for tool in disp.tablet_tools {
		if tool != nil && tool.focus == win {
			tool.focus = nil
			tool.is_down = false
		}
	}
}

@(private)
tablet_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	for tool in disp.tablet_tools {
		if tool != nil {
			if tool.tool != nil { zwp_tablet_tool_v2_destroy(tool.tool) }
			free(tool, disp.allocator)
		}
	}
	delete(disp.tablet_tools)
	for tab in disp.tablets {
		if tab != nil { zwp_tablet_v2_destroy(tab) }
	}
	delete(disp.tablets)
	if disp.tablet_seat != nil {
		zwp_tablet_seat_v2_destroy(disp.tablet_seat)
		disp.tablet_seat = nil
	}
	if disp.tablet_mgr != nil {
		zwp_tablet_manager_v2_destroy(disp.tablet_mgr)
		disp.tablet_mgr = nil
	}
}

@(private = "file")
on_tablet_added :: proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_v2) {
	context = runtime.default_context()
	_ = seat
	disp := cast(^Display)data
	if disp == nil || id == nil { return }
	wl_proxy_add_listener(id, &tablet_listener, disp)
	append(&disp.tablets, id)
}

@(private = "file")
on_tool_added :: proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_tool_v2) {
	context = runtime.default_context()
	_ = seat
	disp := cast(^Display)data
	if disp == nil || id == nil { return }
	st := new(Tablet_Tool_State, disp.allocator)
	st.disp = disp
	st.tool = id
	wl_proxy_add_listener(id, &tablet_tool_listener, st)
	append(&disp.tablet_tools, st)
}

@(private = "file")
on_pad_added :: proc "c" (data: rawptr, seat: ^zwp_tablet_seat_v2, id: ^zwp_tablet_pad_v2) {
	context = runtime.default_context()
	_, _ = data, seat
	if id != nil {
		zwp_tablet_pad_v2_destroy(id)
	}
}

@(private = "file")
tablet_seat_listener := Tablet_Seat_Listener{
	tablet_added = on_tablet_added,
	tool_added   = on_tool_added,
	pad_added    = on_pad_added,
}

@(private = "file")
on_tablet_name :: proc "c" (data: rawptr, tab: ^zwp_tablet_v2, name: cstring) { _, _, _ = data, tab, name }
@(private = "file")
on_tablet_id :: proc "c" (data: rawptr, tab: ^zwp_tablet_v2, vid, pid: u32) { _, _, _, _ = data, tab, vid, pid }
@(private = "file")
on_tablet_path :: proc "c" (data: rawptr, tab: ^zwp_tablet_v2, path: cstring) { _, _, _ = data, tab, path }
@(private = "file")
on_tablet_done :: proc "c" (data: rawptr, tab: ^zwp_tablet_v2) { _, _ = data, tab }
@(private = "file")
on_tablet_removed :: proc "c" (data: rawptr, tab: ^zwp_tablet_v2) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || tab == nil { return }
	for i in 0..<len(disp.tablets) {
		if disp.tablets[i] == tab {
			ordered_remove(&disp.tablets, i)
			break
		}
	}
	zwp_tablet_v2_destroy(tab)
}

@(private = "file")
tablet_listener := Tablet_Listener{
	name    = on_tablet_name,
	id      = on_tablet_id,
	path    = on_tablet_path,
	done    = on_tablet_done,
	removed = on_tablet_removed,
}

@(private = "file")
on_tool_type :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, tool_type: u32) {
	_ = tool
	if data != nil { (cast(^Tablet_Tool_State)data).tool_type = tool_type }
}
@(private = "file")
on_tool_hw_serial :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, hi, lo: u32) { _, _, _, _ = data, tool, hi, lo }
@(private = "file")
on_tool_hw_wacom :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, hi, lo: u32) { _, _, _, _ = data, tool, hi, lo }
@(private = "file")
on_tool_capability :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, cap: u32) { _, _, _ = data, tool, cap }
@(private = "file")
on_tool_done :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2) { _, _ = data, tool }

@(private = "file")
on_tool_removed :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2) {
	context = runtime.default_context()
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	disp := st.disp
	if disp != nil {
		for i in 0..<len(disp.tablet_tools) {
			if disp.tablet_tools[i] == st {
				ordered_remove(&disp.tablet_tools, i)
				break
			}
		}
	}
	if tool != nil { zwp_tablet_tool_v2_destroy(tool) }
	if disp != nil { free(st, disp.allocator) }
}

@(private = "file")
on_tool_proximity_in :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial: u32, tablet: ^zwp_tablet_v2, surface: ^wl_surface) {
	context = runtime.default_context()
	_, _ = tool, tablet
	st := cast(^Tablet_Tool_State)data
	if st == nil || st.disp == nil { return }
	st.disp.last_input_serial = serial
	st.focus = surface_window(st.disp, surface)
	st.pending_leave = false
}

@(private = "file")
on_tool_proximity_out :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	st.pending_leave = true
}

@(private = "file")
on_tool_down :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial: u32) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil || st.disp == nil { return }
	st.disp.last_input_serial = serial
	st.disp.last_pointer_press_serial = serial
	st.is_down = true
	st.pending_down = true
}

@(private = "file")
on_tool_up :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	st.is_down = false
	st.pending_up = true
}

@(private = "file")
on_tool_motion :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, x, y: wl_fixed) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	st.x = f32(x) / 256.0
	st.y = f32(y) / 256.0
	st.pending_motion = true
}

@(private = "file")
on_tool_pressure :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, pressure: u32) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	st.pressure = clamp(f32(pressure) / 65535.0, 0.0, 1.0)
	st.pending_motion = true
}

@(private = "file")
on_tool_distance :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, distance: u32) { _, _, _ = data, tool, distance }

@(private = "file")
on_tool_tilt :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, tilt_x, tilt_y: wl_fixed) {
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil { return }
	st.tilt_x = f32(tilt_x) / 256.0
	st.tilt_y = f32(tilt_y) / 256.0
}

@(private = "file")
on_tool_rotation :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, degrees: wl_fixed) { _, _, _ = data, tool, degrees }
@(private = "file")
on_tool_slider :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, position: i32) { _, _, _ = data, tool, position }
@(private = "file")
on_tool_wheel :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, degrees: wl_fixed, clicks: i32) { _, _, _, _ = data, tool, degrees, clicks }

@(private = "file")
on_tool_button :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, serial, button, state: u32) {
	context = runtime.default_context()
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil || st.disp == nil || st.focus == nil { return }
	st.disp.last_input_serial = serial
	ev := Platform_Event{
		kind         = .Pointer_Button,
		pointer_kind = .Pen,
		x            = st.x,
		y            = st.y,
		button       = i32(button),
		pressed      = state == 1,
		pressure     = st.pressure,
		tilt_x       = st.tilt_x,
		tilt_y       = st.tilt_y,
		mods         = st.disp.mods,
		frame        = st.disp.ptr_frame_no,
	}
	dispatch_raw_or_queue(st.disp, st.focus, ev)
}

@(private = "file")
on_tool_frame :: proc "c" (data: rawptr, tool: ^zwp_tablet_tool_v2, time_ms: u32) {
	context = runtime.default_context()
	_ = tool
	st := cast(^Tablet_Tool_State)data
	if st == nil || st.disp == nil { return }
	win := st.focus
	if win != nil {
		if st.pending_motion {
			win.last_px = st.x
			win.last_py = st.y
			ev := Platform_Event{
				kind         = .Pointer_Move,
				pointer_kind = .Pen,
				x            = st.x,
				y            = st.y,
				pressure     = st.pressure,
				tilt_x       = st.tilt_x,
				tilt_y       = st.tilt_y,
				mods         = st.disp.mods,
				time_ms      = time_ms,
				frame        = st.disp.ptr_frame_no,
			}
			dispatch_raw_or_queue(st.disp, win, ev)
		}
		if st.pending_down {
			ev := Platform_Event{
				kind         = .Pointer_Button,
				pointer_kind = .Pen,
				x            = st.x,
				y            = st.y,
				button       = TABLET_BTN_LEFT,
				pressed      = true,
				pressure     = st.pressure,
				tilt_x       = st.tilt_x,
				tilt_y       = st.tilt_y,
				mods         = st.disp.mods,
				time_ms      = time_ms,
				frame        = st.disp.ptr_frame_no,
			}
			dispatch_raw_or_queue(st.disp, win, ev)
		}
		if st.pending_up {
			ev := Platform_Event{
				kind         = .Pointer_Button,
				pointer_kind = .Pen,
				x            = st.x,
				y            = st.y,
				button       = TABLET_BTN_LEFT,
				pressed      = false,
				pressure     = 0,
				tilt_x       = st.tilt_x,
				tilt_y       = st.tilt_y,
				mods         = st.disp.mods,
				time_ms      = time_ms,
				frame        = st.disp.ptr_frame_no,
			}
			dispatch_raw_or_queue(st.disp, win, ev)
		}
		if st.pending_leave {
			append(&win.events, Platform_Event{kind = .Pointer_Leave, pointer_kind = .Pen, time_ms = time_ms})
			st.focus = nil
			st.is_down = false
		}
	}
	st.pending_motion = false
	st.pending_down = false
	st.pending_up = false
	st.pending_leave = false
}

@(private = "file")
tablet_tool_listener := Tablet_Tool_Listener{
	type              = on_tool_type,
	hardware_serial   = on_tool_hw_serial,
	hardware_id_wacom = on_tool_hw_wacom,
	capability        = on_tool_capability,
	done              = on_tool_done,
	removed           = on_tool_removed,
	proximity_in      = on_tool_proximity_in,
	proximity_out     = on_tool_proximity_out,
	down              = on_tool_down,
	up                = on_tool_up,
	motion            = on_tool_motion,
	pressure          = on_tool_pressure,
	distance          = on_tool_distance,
	tilt              = on_tool_tilt,
	rotation          = on_tool_rotation,
	slider            = on_tool_slider,
	wheel             = on_tool_wheel,
	button            = on_tool_button,
	frame             = on_tool_frame,
}
