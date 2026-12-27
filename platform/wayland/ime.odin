package wayland

// IME via zwp_text_input_v3 (plan §7): preedit/commit/delete events
// are double-buffered and applied at `done`. Enable/disable and cursor
// rectangle requests are sent only on change, batched behind commit.
// Preedit clears on leave (window unfocus) and on owner change (ui).

import "base:runtime"

EVDEV_BACKSPACE :: u32(14)
EVDEV_DELETE :: u32(111)

@(private = "file")
ime_cstr_len :: proc(s: cstring) -> int {
	if s == nil { return 0 }
	p := transmute([^]u8)s
	n := 0
	for p[n] != 0 { n += 1 }
	return n
}

@(private = "file")
ime_batch_set :: proc(disp: ^Display, dst: ^string, text: cstring) {
	if dst^ != "" {
		delete(transmute([]u8)dst^, disp.allocator)
		dst^ = ""
	}
	n := ime_cstr_len(text)
	if n <= 0 { return }
	buf := make([]u8, n, disp.allocator)
	src := transmute([^]u8)text
	for i in 0..<n { buf[i] = src[i] }
	dst^ = string(buf)
}

@(private = "file")
ime_batch_clear :: proc(disp: ^Display) {
	if disp.ime_batch_preedit != "" {
		delete(transmute([]u8)disp.ime_batch_preedit, disp.allocator)
		disp.ime_batch_preedit = ""
	}
	if disp.ime_batch_commit != "" {
		delete(transmute([]u8)disp.ime_batch_commit, disp.allocator)
		disp.ime_batch_commit = ""
	}
	disp.ime_batch_preedit_begin = 0
	disp.ime_batch_preedit_end = 0
	disp.ime_batch_delete_before = 0
	disp.ime_batch_delete_after = 0
}

ime_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	ime_batch_clear(disp)
	disp.ime_focused = nil
}

// ime_setup creates the per-seat zwp_text_input_v3 once the manager
// and seat are known. Idempotent.
ime_setup :: proc(disp: ^Display) {
	if disp == nil { return }
	if disp.text_input == nil && disp.text_input_mgr != nil && disp.seat != nil {
		disp.text_input = zwp_text_input_manager_v3_get_text_input(disp.text_input_mgr, disp.seat)
		if disp.text_input != nil {
			wl_proxy_set_user_data(disp.text_input, disp)
			wl_proxy_add_listener(disp.text_input, &text_input_listener, disp)
		}
	}
}

// ime_available reports whether zwp_text_input_v3 is bound for this
// display.
ime_available :: proc(disp: ^Display) -> bool {
	return disp != nil && disp.text_input != nil
}

// --- listener callbacks -----------------------------------------------------

on_ti_enter :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, surface: ^wl_surface) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	win: ^Window = nil
	if surface != nil {
		win = surface_window(disp, surface)
		if win == nil { return }
	}
	disp.ime_focused = win
	// enter invalidates all compositor-side state; resend on next update
	disp.ime_sent_once = false
	disp.ime_cursor_last_valid = false
	ime_batch_clear(disp)
}

on_ti_leave :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, surface: ^wl_surface) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	win: ^Window = nil
	if surface != nil {
		win = surface_window(disp, surface)
		if win == nil { return }
	}
	if win == nil { win = disp.ime_focused }
	if win != nil {
		// clear any displayed preedit on window unfocus
		append(&win.events, Platform_Event{kind = .Ime_Preedit, text = "", ime_cursor = 0, ime_cursor_end = 0})
	}
	if disp.ime_focused == win { disp.ime_focused = nil }
	disp.ime_sent_once = false
	disp.ime_cursor_last_valid = false
	ime_batch_clear(disp)
}

on_ti_preedit_string :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, text: cstring, cursor_begin: i32, cursor_end: i32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	// preserve negative cursor values (hidden caret)
	_ = cursor_end
	ime_batch_set(disp, &disp.ime_batch_preedit, text)
	disp.ime_batch_preedit_begin = cursor_begin
	disp.ime_batch_preedit_end = cursor_end
}

on_ti_commit_string :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, text: cstring) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	if text == nil {
		// null commit cancels the pending composition
		if disp.ime_batch_preedit != "" {
			delete(transmute([]u8)disp.ime_batch_preedit, disp.allocator)
			disp.ime_batch_preedit = ""
		}
		disp.ime_batch_preedit_begin = 0
		disp.ime_batch_preedit_end = 0
		return
	}
	ime_batch_set(disp, &disp.ime_batch_commit, text)
}

on_ti_delete_surrounding :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, before_length: u32, after_length: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	disp.ime_batch_delete_before = before_length
	disp.ime_batch_delete_after = after_length
}

on_ti_done :: proc "c" (data: rawptr, obj: ^zwp_text_input_v3, serial: u32) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil { return }
	_ = serial
	win := disp.ime_focused
	if win == nil { win = disp.keyboard_focus }
	if win != nil {
		// apply order (text-input-v3): replace preedit, delete surrounding
		// text, insert commit, insert new preedit. Delete lengths ride as
		// byte counts in Ime_Delete_Surrounding (widgets clamp to rune
		// boundaries); commit rides Text_Input; preedit rides Ime_Preedit
		// (empty = clear).
		if disp.ime_batch_delete_before > 0 || disp.ime_batch_delete_after > 0 {
			append(&win.events, Platform_Event{
				kind = .Ime_Delete_Surrounding,
				before_bytes = disp.ime_batch_delete_before,
				after_bytes = disp.ime_batch_delete_after,
			})
		}
		if disp.ime_batch_commit != "" {
			append(&win.events, Platform_Event{kind = .Text_Input, text = disp.ime_batch_commit})
			disp.ime_batch_commit = ""
		}
		preedit := disp.ime_batch_preedit
		disp.ime_batch_preedit = ""
		append(&win.events, Platform_Event{kind = .Ime_Preedit, text = preedit, ime_cursor = disp.ime_batch_preedit_begin, ime_cursor_end = disp.ime_batch_preedit_end})
		disp.ime_batch_preedit_begin = 0
		disp.ime_batch_preedit_end = 0
		disp.ime_batch_delete_before = 0
		disp.ime_batch_delete_after = 0
	} else {
		ime_batch_clear(disp)
	}
}

text_input_listener := Text_Input_Listener{
	on_ti_enter, on_ti_leave, on_ti_preedit_string,
	on_ti_commit_string, on_ti_delete_surrounding, on_ti_done,
}

// ime_update sends enable/disable and the cursor rectangle (surface-
// local logical px) on change only, batched behind a single commit.
// Call once per built frame with the focused window's IME state.
ime_update :: proc(disp: ^Display, enabled: bool, cursor_rect: [4]i32) {
	if disp == nil || disp.text_input == nil { return }
	changed := false
	if !disp.ime_sent_once || enabled != disp.ime_enabled_last {
		if enabled {
			zwp_text_input_v3_enable(disp.text_input)
			zwp_text_input_v3_set_content_type(disp.text_input, 0, 0)
		} else {
			zwp_text_input_v3_disable(disp.text_input)
		}
		disp.ime_enabled_last = enabled
		changed = true
		if !enabled { disp.ime_cursor_last_valid = false }
	}
	if enabled && (!disp.ime_cursor_last_valid || cursor_rect != disp.ime_cursor_last) {
		zwp_text_input_v3_set_cursor_rectangle(disp.text_input, cursor_rect[0], cursor_rect[1], cursor_rect[2], cursor_rect[3])
		disp.ime_cursor_last = cursor_rect
		disp.ime_cursor_last_valid = true
		changed = true
	}
	if changed { zwp_text_input_v3_commit(disp.text_input) }
	disp.ime_sent_once = true
}
