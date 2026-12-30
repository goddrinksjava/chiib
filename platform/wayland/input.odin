package wayland

// Pointer and keyboard Wayland listeners, key repeat timerfd, and evdev fallback.

import "base:runtime"
import "core:sys/linux"
import ui "chiib:ui"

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

@(private = "package")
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

