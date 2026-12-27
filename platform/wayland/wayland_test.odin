package wayland

// Headless unit tests for cursor-shape mapping, HiDPI cursor scaling,
// OS key-repeat timerspec math, high-resolution wheel scaling, and
// libdecor window-state bits.

import "core:testing"
import "core:time"
import "core:sys/linux"
import "core:sys/posix"
import ui "chiib:ui"

@(test)
test_cursor_shape_and_name_mapping :: proc(t: ^testing.T) {
	Case :: struct {
		shape: ui.Cursor_Shape,
		v1:    u32,
		name:  string,
	}
	cases := [?]Case{
		{.Arrow, 1, "default"},
		{.Text, 9, "text"},
		{.Hand, 4, "pointer"},
		{.Grab, 16, "grab"},
		{.Grabbing, 17, "grabbing"},
		{.Resize_EW, 26, "ew-resize"},
		{.Resize_NS, 27, "ns-resize"},
		{.Resize_NESW, 28, "nesw-resize"},
		{.Resize_NWSE, 29, "nwse-resize"},
		{.None, 1, "default"},
	}
	for c in cases {
		testing.expect(t, cursor_shape_v1_for(u8(c.shape)) == c.v1, "wp_cursor_shape value")
		testing.expect(t, cstr_eq(cursor_name_for(u8(c.shape)), c.name), "cursor theme name")
	}

	Fallback_Case :: struct {
		shape:   ui.Cursor_Shape,
		primary: string,
		alias:   string,
	}
	fallbacks := [?]Fallback_Case{
		{.Arrow, "default", "left_ptr"},
		{.Text, "text", "xterm"},
		{.Hand, "pointer", "hand2"},
		{.Grab, "grab", "openhand"},
		{.Grabbing, "grabbing", "closedhand"},
		{.Resize_EW, "ew-resize", "sb_h_double_arrow"},
		{.Resize_NS, "ns-resize", "sb_v_double_arrow"},
		{.Resize_NESW, "nesw-resize", "fd_double_arrow"},
		{.Resize_NWSE, "nwse-resize", "bd_double_arrow"},
		{.None, "default", "left_ptr"},
	}
	for c in fallbacks {
		names, count := cursor_names_for(u8(c.shape))
		testing.expect(t, count >= 2, "fallback count")
		testing.expect(t, cstr_eq(names[0], c.primary), "primary freedesktop name")
		testing.expect(t, cstr_eq(names[1], c.alias), "legacy alias fallback")
	}
	text_names, text_count := cursor_names_for(u8(ui.Cursor_Shape.Text))
	testing.expect(t, text_count == 3 && cstr_eq(text_names[2], "ibeam"), "text keeps ibeam as last resort")
	hand_names, hand_count := cursor_names_for(u8(ui.Cursor_Shape.Hand))
	testing.expect(t, hand_count == 3 && cstr_eq(hand_names[2], "hand1"), "hand falls back to hand1")
}

@(test)
test_hidpi_cursor_scale_and_hotspot :: proc(t: ^testing.T) {
	testing.expect(t, cursor_buffer_scale(1.0, 1) == 1, "scale 1.0 -> 1")
	testing.expect(t, cursor_buffer_scale(1.5, 1) == 2, "fractional 1.5 rounds up")
	testing.expect(t, cursor_buffer_scale(1.25, 1) == 2, "fractional 1.25 rounds up")
	testing.expect(t, cursor_buffer_scale(1.0, 2) == 2, "output scale floor")
	testing.expect(t, cursor_buffer_scale(0, 3) == 3, "unknown pointer scale uses output")
	testing.expect(t, cursor_hotspot_scaled(24, 2) == 12, "hotspot divided by scale")
	testing.expect(t, cursor_hotspot_scaled(11, 2) == 5, "integer hotspot division")
	testing.expect(t, cursor_hotspot_scaled(0, 2) == 0, "zero hotspot")
	testing.expect(t, cursor_hotspot_scaled(24, 0) == 24, "invalid scale fallback")
}

@(test)
test_repeat_timerspec :: proc(t: ^testing.T) {
	spec, armed := repeat_timerspec(400, 25)
	testing.expect(t, armed, "rate > 0 arms")
	testing.expect(t, spec.value.time_sec == 0 && spec.value.time_nsec == 400_000_000, "initial delay 400 ms")
	testing.expect(t, spec.interval.time_sec == 0 && spec.interval.time_nsec == 40_000_000, "interval 1/25 s = 40 ms")

	spec2, armed2 := repeat_timerspec(500, 2)
	testing.expect(t, armed2, "2 Hz arms")
	testing.expect(t, spec2.value.time_sec == 0 && spec2.value.time_nsec == 500_000_000, "500 ms delay")
	testing.expect(t, spec2.interval.time_sec == 0 && spec2.interval.time_nsec == 500_000_000, "2 Hz interval")

	spec3, armed3 := repeat_timerspec(0, 25)
	testing.expect(t, armed3, "zero delay still arms")
	testing.expect(t, spec3.value.time_sec == 0 && spec3.value.time_nsec == 0, "zero initial delay")

	_, armed0 := repeat_timerspec(400, 0)
	testing.expect(t, !armed0, "rate 0 disables repeat")
	_, armed_neg := repeat_timerspec(400, -1)
	testing.expect(t, !armed_neg, "negative rate disables repeat")
}

@(test)
test_axis_value120_scale :: proc(t: ^testing.T) {
	testing.expect(t, axis_value120_to_lines(120) == 1.0, "120 = one detent")
	testing.expect(t, axis_value120_to_lines(60) == 0.5, "60 = half detent")
	testing.expect(t, axis_value120_to_lines(-120) == -1.0, "negative detent")
	testing.expect(t, axis_value120_to_lines(240) == 2.0, "two detents")
	testing.expect(t, axis_value120_to_lines(0) == 0.0, "zero")
}

@(test)
test_libdecor_window_state_bits :: proc(t: ^testing.T) {
	f_active := libdecor_window_state_flags(LIBDECOR_WINDOW_STATE_ACTIVE)
	testing.expect(t, .Active in f_active && !(.Maximized in f_active), "ACTIVE bit")
	f_max := libdecor_window_state_flags(LIBDECOR_WINDOW_STATE_MAXIMIZED)
	testing.expect(t, .Maximized in f_max && !(.Active in f_max), "MAXIMIZED bit")
	f_full := libdecor_window_state_flags(LIBDECOR_WINDOW_STATE_FULLSCREEN)
	testing.expect(t, .Fullscreen in f_full && !(.Suspended in f_full), "FULLSCREEN bit")
	f_susp := libdecor_window_state_flags(LIBDECOR_WINDOW_STATE_SUSPENDED)
	testing.expect(t, .Suspended in f_susp && !(.Fullscreen in f_susp), "SUSPENDED bit")
	all := libdecor_window_state_flags(LIBDECOR_WINDOW_STATE_ACTIVE | LIBDECOR_WINDOW_STATE_MAXIMIZED | LIBDECOR_WINDOW_STATE_FULLSCREEN | LIBDECOR_WINDOW_STATE_SUSPENDED)
	testing.expect(t, .Active in all && .Maximized in all && .Fullscreen in all && .Suspended in all, "combined bits")
	none := libdecor_window_state_flags(0x40)
	testing.expect(t, card(none) == 0, "unmapped bits ignored")
}

@(test)
test_surface_window_table_lookup :: proc(t: ^testing.T) {
	disp: Display
	defer delete(disp.windows)
	a, b, unknown: [1]u8
	w1, w2: Window
	w1.surface = cast(^wl_surface)&a[0]
	w2.surface = cast(^wl_surface)&b[0]
	append(&disp.windows, &w1)
	testing.expect(t, surface_window(&disp, w1.surface) == &w1, "registered window matches")
	testing.expect(t, surface_window(&disp, cast(^wl_surface)&unknown[0]) == nil, "unknown surface (libdecor chrome) is nil")
	testing.expect(t, surface_window(&disp, nil) == nil, "nil surface is nil")
	append(&disp.windows, &w2)
	testing.expect(t, surface_window(&disp, w2.surface) == &w2, "second registered window matches")
	testing.expect(t, surface_window(&disp, w1.surface) == &w1, "first still matches")
	display_remove_window(&disp, &w1)
	testing.expect(t, surface_window(&disp, w1.surface) == nil, "removed window stops matching")
	testing.expect(t, surface_window(&disp, w2.surface) == &w2, "other window still matches")
}

@(test)
test_resize_edge_mapping :: proc(t: ^testing.T) {
	testing.expect(t, xdg_resize_edge_for(.Top_Left) == 5, "xdg top_left")
	testing.expect(t, xdg_resize_edge_for(.Bottom_Right) == 10, "xdg bottom_right")
	testing.expect(t, xdg_resize_edge_for(.Right) == 8, "xdg right")
	testing.expect(t, libdecor_resize_edge_for(.Top_Left) == 4, "libdecor top_left")
	testing.expect(t, libdecor_resize_edge_for(.Bottom_Right) == 8, "libdecor bottom_right")
	testing.expect(t, libdecor_resize_edge_for(.Right) == 6, "libdecor right")
	testing.expect(t, libdecor_resize_edge_for(.None) == 0, "libdecor none")
}

@(test)
test_atspi_role_state_mapping :: proc(t: ^testing.T) {
	Role_Case :: struct {
		role: ui.Sem_Role,
		id:   u32,
	}
	roles := [?]Role_Case{
		{.None, 0},
		{.Window, 69},
		{.Panel, 39},
		{.Button, 43},
		{.Check_Box, 7},
		{.Radio, 44},
		{.Text_Input, 79},
		{.Text_Area, 61},
		{.Label, 29},
		{.List, 31},
		{.List_Item, 32},
		{.Menu, 33},
		{.Menu_Item, 35},
		{.Dialog, 16},
		{.Slider, 51},
		{.Progress_Bar, 42},
		{.Tab, 37},
		{.Tab_List, 38},
		{.Table, 55},
		{.Tree, 64},
		{.Scroll_Area, 49},
		{.Link, 88},
	}
	for c in roles {
		testing.expect(t, atspi_role_for(c.role) == c.id, "semantic role -> AT-SPI2 role id")
	}
	testing.expect(t, atspi_role_name(44) == "radio button", "radio role name")
	testing.expect(t, atspi_role_name(42) == "progress bar", "progress bar role name")
	testing.expect(t, atspi_role_name(55) == "table", "table role name")
	testing.expect(t, atspi_role_name(64) == "tree", "tree role name")

	base := atspi_state_bits({})
	bit :: proc(bits: [2]u32, index: u32) -> bool {
		return (bits[index / 32] & (u32(1) << (index % 32))) != 0
	}
	testing.expect(t, bit(base, 25) && bit(base, 30), "Showing/Visible always set")
	testing.expect(t, bit(base, 8) && bit(base, 24), "Enabled/Sensitive unless disabled")
	testing.expect(t, !bit(base, 12), "not Focused by default")
	disabled := atspi_state_bits({.Disabled, .Focused})
	testing.expect(t, !bit(disabled, 8) && !bit(disabled, 24), "Disabled clears Enabled/Sensitive")
	testing.expect(t, bit(disabled, 12), "Focused still recorded")
	states := atspi_state_bits({.Checked, .Expanded, .Selected, .Modal, .Read_Only})
	testing.expect(t, bit(states, 4) && bit(states, 10) && bit(states, 23) && bit(states, 16) && bit(states, 43), "explicit state bits")
	text_input := atspi_state_bits_for(.Text_Input, {})
	testing.expect(t, bit(text_input, 7) && bit(text_input, 26) && bit(text_input, 11), "entry editable/single-line/focusable")
	read_only := atspi_state_bits_for(.Text_Area, {.Read_Only})
	testing.expect(t, bit(read_only, 17) && bit(read_only, 43) && !bit(read_only, 7), "read-only multi-line text")
	button := atspi_state_bits_for(.Button, {})
	testing.expect(t, bit(button, 11), "button focusable")
	button_off := atspi_state_bits_for(.Button, {.Disabled})
	testing.expect(t, !bit(button_off, 11), "disabled button not focusable")
}

@(test)
test_tray_shortcuts_appearance_degrade_headless :: proc(t: ^testing.T) {
	testing.expect(t, color_scheme_from_portal(0) == .Unknown, "portal 0 -> Unknown")
	testing.expect(t, color_scheme_from_portal(1) == .Dark, "portal 1 -> Dark")
	testing.expect(t, color_scheme_from_portal(2) == .Light, "portal 2 -> Light")
	testing.expect(t, color_scheme_from_portal(99) == .Unknown, "unknown portal value")

	testing.expect(t, reduced_motion_from_portal(0) == .No_Preference, "reduced-motion 0 -> No_Preference")
	testing.expect(t, reduced_motion_from_portal(1) == .Reduced, "reduced-motion 1 -> Reduced")
	testing.expect(t, reduced_motion_from_portal(2) == .Unknown, "reduced-motion 2 -> Unknown")
	testing.expect(t, reduced_motion_from_portal(99) == .Unknown, "unknown reduced-motion value")

	testing.expect(t, tray_set(nil, Tray_Wish{}) == .Unavailable, "tray without display unavailable")
	testing.expect(t, tray_status(nil) == .Unavailable, "tray status without display unavailable")
	testing.expect(t, shortcuts_set(nil, nil) == nil, "shortcuts without display nil")
	testing.expect(t, appearance_color_scheme(nil) == .Unknown, "appearance without display Unknown")
	_, changed := appearance_take_change(nil)
	testing.expect(t, !changed, "no change without display")
	testing.expect(t, appearance_reduced_motion(nil) == .Unknown, "reduced motion without display Unknown")
	_, motion_changed := appearance_take_reduced_motion_change(nil)
	testing.expect(t, !motion_changed, "no reduced motion change without display")
	testing.expect(t, !window_start_drag(nil, nil), "drag without window rejected")
	testing.expect(t, !window_request_activation(nil), "activation without window rejected")
}

@(test)
test_pump_flush_and_poll_classification :: proc(t: ^testing.T) {
	testing.expect(t, classify_flush(0, .NONE) == .Ok, "0 bytes flushed is Ok")
	testing.expect(t, classify_flush(64, .EAGAIN) == .Ok, "positive flush ignores stale errno")
	testing.expect(t, classify_flush(-1, .EAGAIN) == .Would_Block, "EAGAIN flush requests POLLOUT")
	testing.expect(t, classify_flush(-1, .EWOULDBLOCK) == .Would_Block, "EWOULDBLOCK flush requests POLLOUT")
	testing.expect(t, classify_flush(-1, .EPIPE) == .Error, "EPIPE flush is fatal")
	testing.expect(t, classify_flush(-1, .ECONNRESET) == .Error, "ECONNRESET flush is fatal")

	testing.expect(t, display_poll_events(false) == POLLIN, "normal poll watches POLLIN only")
	testing.expect(t, display_poll_events(true) == (POLLIN | POLLOUT), "would-block flush adds POLLOUT")

	testing.expect(t, classify_poll(1, .EINTR) == .Ready, "positive poll ignores stale errno")
	testing.expect(t, classify_poll(0, .NONE) == .Timeout, "0 poll is Timeout")
	testing.expect(t, classify_poll(-1, .EINTR) == .Interrupted, "EINTR poll is non-fatal retry")
	testing.expect(t, classify_poll(-1, .EBADF) == .Error, "EBADF poll is fatal")
}

@(test)
test_pending_write_partial_epipe_and_timeout :: proc(t: ^testing.T) {
	ignore_sigpipe()
	disp: Display
	disp.allocator = context.allocator
	disp.pending_writes.allocator = context.allocator
	disp.repeat_fd = -1
	defer {
		for pw in disp.pending_writes {
			if pw.fd >= 0 { _ = close(pw.fd) }
			if pw.data != nil { delete(pw.data, disp.allocator) }
		}
		delete(disp.pending_writes)
	}
	payload := make([]u8, 200_000)
	defer delete(payload)
	for i in 0..<len(payload) { payload[i] = u8(i % 251) }

	// partial chunking: payload exceeds the pipe capacity; the remainder queues
	raw: [2]linux.Fd
	if linux.pipe2(&raw, {.CLOEXEC}) != .NONE { return }
	start_pipe_write(&disp, i32(raw[1]), payload)
	testing.expect(t, len(disp.pending_writes) == 1, "partial write queued")
	if len(disp.pending_writes) == 1 {
		testing.expect(t, disp.pending_writes[0].off > 0, "first chunk written immediately")
	}
	if fl, ferr := linux.fcntl_getfl(raw[0], linux.F_GETFL); ferr == .NONE {
		_ = linux.fcntl_setfl(raw[0], linux.F_SETFL, fl | {.NONBLOCK})
	}
	got := make([dynamic]u8)
	defer delete(got)
	tmp: [4096]u8
	for _ in 0..<10000 {
		n, _ := linux.read(raw[0], tmp[:])
		if n > 0 { append(&got, ..tmp[:n]) }
		service_pending_writes(&disp)
		if len(disp.pending_writes) == 0 && n <= 0 { break }
	}
	_ = close(i32(raw[0]))
	testing.expect(t, len(disp.pending_writes) == 0, "pending write completes")
	testing.expect(t, len(got) == len(payload), "all payload bytes delivered")
	if len(got) == len(payload) {
		same := true
		for i in 0..<len(payload) {
			if got[i] != payload[i] { same = false; break }
		}
		testing.expect(t, same, "payload bytes match")
	}

	// EPIPE: reader closed -> cleanup, no SIGPIPE termination
	raw2: [2]linux.Fd
	if linux.pipe2(&raw2, {.CLOEXEC}) != .NONE { return }
	_ = close(i32(raw2[0]))
	start_pipe_write(&disp, i32(raw2[1]), payload[:64])
	testing.expect(t, len(disp.pending_writes) == 0, "EPIPE closes immediately")

	// deadline expiry: a stalled reader is dropped at the 5 s deadline
	raw3: [2]linux.Fd
	if linux.pipe2(&raw3, {.CLOEXEC}) != .NONE { return }
	start_pipe_write(&disp, i32(raw3[1]), payload)
	testing.expect(t, len(disp.pending_writes) == 1, "large write queued for timeout test")
	if len(disp.pending_writes) == 1 {
		disp.pending_writes[0].deadline = time.tick_add(time.tick_now(), -time.Second)
		service_pending_writes(&disp)
		testing.expect(t, len(disp.pending_writes) == 0, "expired write dropped on deadline")
	}
	_ = close(i32(raw3[0]))
}

@(test)
test_clipboard_self_owned_short_circuit :: proc(t: ^testing.T) {
	disp: Display
	clip_data := make([]u8, 5)
	defer delete(clip_data)
	copy(clip_data, transmute([]u8)string("hello"))
	clip_src := Clip_Source{disp = &disp, data = clip_data, primary = false}
	disp.clip_source = &clip_src
	got, err := clipboard_read(&disp, false, context.allocator)
	testing.expect(t, err == .None && got == "hello", "clipboard short-circuits self-owned source")
	if len(got) > 0 { delete(transmute([]u8)got, context.allocator) }

	prim_data := make([]u8, 3)
	defer delete(prim_data)
	copy(prim_data, transmute([]u8)string("pri"))
	prim_src := Clip_Source{disp = &disp, data = prim_data, primary = true}
	disp.primary_source = &prim_src
	pgot, perr := clipboard_read(&disp, true, context.allocator)
	testing.expect(t, perr == .None && pgot == "pri", "primary short-circuits self-owned source")
	if len(pgot) > 0 { delete(transmute([]u8)pgot, context.allocator) }
}

@(test)
test_window_destroy_clears_display_references :: proc(t: ^testing.T) {
	disp: Display
	disp.allocator = context.allocator
	disp.windows.allocator = context.allocator
	disp.repeat_fd = -1
	defer delete(disp.windows)
	win := new(Window, context.allocator)
	win.disp = &disp
	win.events.allocator = context.allocator
	append(&disp.windows, win)
	disp.ime_focused = win
	disp.drag_window = win
	disp.pointer_focus = win
	disp.keyboard_focus = win
	window_destroy(win)
	testing.expect(t, disp.ime_focused == nil, "ime_focused cleared")
	testing.expect(t, disp.drag_window == nil, "drag_window cleared")
	testing.expect(t, disp.pointer_focus == nil, "pointer_focus cleared")
	testing.expect(t, disp.keyboard_focus == nil, "keyboard_focus cleared")
	testing.expect(t, len(disp.windows) == 0, "window removed")
}

@(test)
test_repeat_tick_caps_catchup_and_marks_repeat :: proc(t: ^testing.T) {
	disp: Display
	disp.allocator = context.allocator
	disp.repeat_fd = -1
	win: Window
	win.disp = &disp
	win.events.allocator = context.allocator
	defer delete(win.events)
	win.mods = ui.Mods_Ctrl
	disp.keyboard_focus = &win
	disp.repeat_code = 16 // evdev KEY_Q
	repeat_tick(&disp, 0)
	testing.expect(t, len(win.events) == 0, "zero expirations emits nothing")
	repeat_tick(&disp, 10)
	testing.expect(t, len(win.events) == 1, "catch-up capped at one repeat per poll")
	if len(win.events) == 1 {
		ev := win.events[0]
		testing.expect(t, ev.kind == .Key_Press && ev.repeat, "repeated key marked repeat")
	}
}

@(test)
test_xkb_base_rune_rejects_controls :: proc(t: ^testing.T) {
	for cp in ([?]u32{0, 0x08, 0x09, 0x0d, 0x1b, 0x20 - 1, 0x7f, 0x80, 0x85, 0x9f}) {
		testing.expect(t, xkb_base_rune(cp) == 0, "control/non-printable codepoint rejected")
	}
	testing.expect(t, xkb_base_rune(u32('a')) == 'a', "ASCII letter survives")
	testing.expect(t, xkb_base_rune(0x00e9) == 'é', "Unicode letter survives")
}

@(test)
test_ime_done_emits_byte_length_delete_event :: proc(t: ^testing.T) {
	disp: Display
	disp.allocator = context.allocator
	win: Window
	win.events.allocator = context.allocator
	defer delete(win.events)
	disp.ime_focused = &win
	disp.ime_batch_delete_before = 3
	disp.ime_batch_delete_after = 1
	on_ti_done(&disp, nil, 1)
	found := false
	for ev in win.events {
		testing.expect(t, ev.kind != .Key_Press, "delete_surrounding no longer synthesizes key presses")
		if ev.kind == .Ime_Delete_Surrounding {
			found = true
			testing.expect(t, ev.before_bytes == 3 && ev.after_bytes == 1, "UTF-8 byte lengths preserved")
		}
	}
	testing.expect(t, found, "Ime_Delete_Surrounding event emitted")
}

@(test)
test_integer_scale_fallback_tracks_entered_outputs :: proc(t: ^testing.T) {
	disp: Display
	disp.allocator = context.allocator
	disp.outputs.allocator = context.allocator
	disp.output_scales.allocator = context.allocator
	disp.repeat_fd = -1
	disp.output_scale = 1
	defer {
		delete(disp.outputs)
		delete(disp.output_scales)
	}
	out1 := cast(^wl_output)uintptr(1)
	out2 := cast(^wl_output)uintptr(2)
	on_output_scale(&disp, out1, 2)
	on_output_scale(&disp, out2, 1)
	win: Window
	win.disp = &disp
	win.scale = 1
	win.scale_frac = 120
	win.entered_outputs.allocator = context.allocator
	defer delete(win.entered_outputs)
	on_surface_enter(&win, nil, out1)
	testing.expect(t, win.scale == 2 && win.scale_frac == 240, "entering a 2x output scales the window")
	on_surface_enter(&win, nil, out2)
	testing.expect(t, win.scale == 2, "max entered-output scale wins")
	on_surface_leave(&win, nil, out1)
	testing.expect(t, win.scale == 1 && win.scale_frac == 120, "leaving the 2x output falls back to the remaining 1x output")
	on_surface_pref_scale(&win, nil, 3)
	testing.expect(t, win.scale == 3 && win.scale_frac == 360, "preferred_buffer_scale overrides output fallback")
	on_surface_leave(&win, nil, out2)
	testing.expect(t, win.scale == 3, "preferred_buffer_scale sticks after leaving outputs")
}

@(test)
test_dnd_mime_choice_finish_and_source_action :: proc(t: ^testing.T) {
	info := Offer_Info{utf8 = true, uri_list = true}
	testing.expect(t, dnd_choose_mime(&info, "text/uri-list") == "text/uri-list", "app-preferred offered mime wins")
	testing.expect(t, dnd_choose_mime(&info, "application/x") == "text/uri-list", "unoffered mime falls back to platform preference")
	testing.expect(t, dnd_choose_mime(&info, "") == "text/uri-list", "empty preference uses platform preference")
	info_text := Offer_Info{utf8 = true}
	testing.expect(t, dnd_choose_mime(&info_text, "") == "text/plain;charset=utf-8", "text preference when no uri-list offered")

	info2 := Offer_Info{plain = true}
	testing.expect(t, dnd_choose_mime(&info2, "text/uri-list") == "text/plain", "fallback to offered text/plain")

	// rejected drop: no Drag_Drop event, offer cleaned up
	disp: Display
	disp.allocator = context.allocator
	disp.repeat_fd = -1
	win: Window
	win.events.allocator = context.allocator
	defer delete(win.events)
	disp.drag_window = &win
	disp.pending_drop = true
	disp.drag_accepted = false
	service_pending_drop(&disp)
	testing.expect(t, len(win.events) == 0, "rejected drop emits no Drag_Drop")
	testing.expect(t, disp.drag_window == nil && !disp.pending_drop, "rejected drop ends the drag session")

	ds: Drag_Source
	on_drag_source_action(&ds, nil, DRAG_ACTION_COPY)
	testing.expect(t, ds.accepted_action == DRAG_ACTION_COPY, "drag source records accepted action")
}

@(test)
test_pointer_press_serial_and_drag_guard :: proc(t: ^testing.T) {
	disp: Display
	disp.allocator = context.allocator
	disp.repeat_fd = -1
	win: Window
	win.disp = &disp
	win.events.allocator = context.allocator
	defer delete(win.events)
	disp.pointer_focus = &win

	// Press records press serial and increments button count
	on_ptr_button(&disp, nil, 42, 0, 0x110, 1)
	testing.expect(t, disp.last_pointer_press_serial == 42, "press serial recorded")
	testing.expect(t, disp.pointer_buttons_down == 1, "button down count incremented")

	// Release updates last_input_serial but preserves press serial and decrements count
	on_ptr_button(&disp, nil, 43, 0, 0x110, 0)
	testing.expect(t, disp.last_input_serial == 43, "release updates last_input_serial")
	testing.expect(t, disp.last_pointer_press_serial == 42, "release does not overwrite press serial")
	testing.expect(t, disp.pointer_buttons_down == 0, "button down count decremented")

	// window_start_drag rejects when no pointer button is held (even with serials set)
	fake_mgr := cast(^wl_data_device_manager)uintptr(1)
	fake_dev := cast(^wl_data_device)uintptr(1)
	fake_surf := cast(^wl_surface)uintptr(1)
	disp.data_device_mgr = fake_mgr
	disp.data_device = fake_dev
	win.surface = fake_surf
	payload_text := "abc"
	payloads := [?]Drag_Payload{{mime = "text/plain;charset=utf-8", data = transmute([]u8)payload_text}}
	testing.expect(t, !window_start_drag(&win, payloads[:]), "drag start rejected when no button held")
}

@(test)
test_opaque_hole_logical_conversion_and_dirty_dedupe :: proc(t: ^testing.T) {
	testing.expect(t, opaque_hole_to_logical({10, 20, 30, 40}, 1) == [4]i32{10, 20, 30, 40}, "1x exact")
	testing.expect(t, opaque_hole_to_logical({10, 20, 30, 40}, 1.25) == [4]i32{8, 16, 24, 32}, "1.25x exact multiples")
	testing.expect(t, opaque_hole_to_logical({10, 10, 11, 11}, 2) == [4]i32{5, 5, 6, 6}, "2x outward ceil")
	for s in ([]f32{1.0, 1.25, 1.5, 2.0}) {
		r := [4]f32{3, 7, 41, 29}
		l := opaque_hole_to_logical(r, s)
		testing.expect(t, l[2] > 0 && l[3] > 0, "non-empty logical hole")
		testing.expect(t, f32(l[0]) * s <= r[0] + 0.0001, "origin floors outward")
		testing.expect(t, f32(l[1]) * s <= r[1] + 0.0001, "origin floors outward y")
		testing.expect(t, f32(l[0] + l[2]) * s >= r[0] + r[2] - 0.0001, "far edge ceils outward")
		testing.expect(t, f32(l[1] + l[3]) * s >= r[1] + r[3] - 0.0001, "far edge ceils outward y")
	}
	win: Window
	defer delete(win.opaque_holes)
	win.opaque_dirty = false
	h1 := [][4]i32{{1, 2, 3, 4}}
	window_set_opaque_holes(&win, h1)
	testing.expect(t, win.opaque_dirty && len(win.opaque_holes) == 1 && win.opaque_holes[0] == [4]i32{1, 2, 3, 4}, "first set marks dirty and caches")
	win.opaque_dirty = false
	h2 := [][4]i32{{1, 2, 3, 4}}
	window_set_opaque_holes(&win, h2)
	testing.expect(t, !win.opaque_dirty, "identical holes do not mark dirty")
	h3 := [][4]i32{{1, 2, 3, 5}}
	window_set_opaque_holes(&win, h3)
	testing.expect(t, win.opaque_dirty && win.opaque_holes[0] == [4]i32{1, 2, 3, 5}, "changed hole marks dirty")
	win.opaque_dirty = false
	window_set_opaque_holes(&win, nil)
	testing.expect(t, win.opaque_dirty && len(win.opaque_holes) == 0, "cleared holes mark dirty")
}

@(test)
test_subsurface_viewport_math :: proc(t: ^testing.T) {
	// 1.0x uncropped: source unset sentinel
	vp := subsurface_compute_viewport({10, 20, 100, 80}, {10, 20, 100, 80}, 1, 100, 80, true)
	testing.expect(t, vp.visible && vp.pos_x == 10 && vp.pos_y == 20 && vp.dst_w == 100 && vp.dst_h == 80, "1x dest")
	testing.expect(t, !vp.src_active, "uncropped source unset")
	// partial scroll crop at 1.0x
	vp = subsurface_compute_viewport({10, 20, 100, 80}, {30, 30, 40, 30}, 1, 100, 80, true)
	testing.expect(t, vp.visible && vp.pos_x == 30 && vp.pos_y == 30 && vp.dst_w == 40 && vp.dst_h == 30, "crop dest")
	testing.expect(t, vp.src_active && vp.src_x == 20 && vp.src_y == 10 && vp.src_w == 40 && vp.src_h == 30, "crop source")
	// 2.0x scale
	vp = subsurface_compute_viewport({20, 40, 200, 160}, {20, 40, 200, 160}, 2, 200, 160, true)
	testing.expect(t, vp.pos_x == 10 && vp.pos_y == 20 && vp.dst_w == 100 && vp.dst_h == 80, "2x logical dest")
	testing.expect(t, !vp.src_active, "2x uncropped source unset")
	// 1.25x partial crop
	vp = subsurface_compute_viewport({0, 0, 100, 100}, {25, 0, 50, 100}, 1.25, 100, 100, true)
	testing.expect(t, vp.pos_x == 20 && vp.pos_y == 0 && vp.dst_w == 40 && vp.dst_h == 80, "1.25x crop dest")
	testing.expect(t, vp.src_active && vp.src_x == 25 && vp.src_w == 50 && vp.src_y == 0 && vp.src_h == 100, "1.25x crop source")
	// 1.5x underlay expands outward and keeps source aligned/clamped
	vp = subsurface_compute_viewport({0, 0, 100, 100}, {3, 0, 50, 100}, 1.5, 100, 100, true)
	testing.expect(t, vp.visible && vp.pos_x == 2 && vp.dst_w == 34, "1.5x underlay expands outward")
	testing.expect(t, vp.src_active && vp.src_x <= 3 && vp.src_x + vp.src_w >= 53, "source covers expanded physical clip")
	testing.expect(t, vp.src_x >= 0 && vp.src_y >= 0 && vp.src_x + vp.src_w <= 100.001 && vp.src_y + vp.src_h <= 100.001, "source clamped to buffer")
	testing.expect(t, wl_fixed_from_double(-1.0) == wl_fixed(-256), "viewporter unset sentinel is fixed -1.0")
	// empty clip is invisible
	vp = subsurface_compute_viewport({10, 10, 50, 50}, {100, 100, 20, 20}, 1, 50, 50, true)
	testing.expect(t, !vp.visible, "disjoint clip invisible")
	// before first buffer destination still known, source inactive
	vp = subsurface_compute_viewport({0, 0, 50, 50}, {0, 0, 50, 50}, 1, 0, 0, true)
	testing.expect(t, vp.visible && vp.dst_w == 50 && !vp.src_active, "zero buffer leaves source inactive")
	// source clamp under fractional expansion near box edge with smaller buffer
	vp = subsurface_compute_viewport({10, 10, 100, 100}, {10, 10, 10, 10}, 1.5, 40, 40, true)
	testing.expect(t, vp.src_x >= 0 && vp.src_y >= 0 && vp.src_x + vp.src_w <= 40.001 && vp.src_y + vp.src_h <= 40.001, "clamped source bounds")
}


@(test)
test_tray_wish_validate_and_visibility :: proc(t: ^testing.T) {
	// Valid wish with unique positive IDs and multiple id=0 separators.
	good := Tray_Wish{
		id = "org.example.app",
		title = "Example",
		tooltip = "Running",
		items = {
			{id = 1, label = "Show", enabled = true},
			{separator = true},
			{separator = true},
			{id = 2, label = "Quit", enabled = true},
		},
	}
	testing.expect(t, tray_wish_validate(good), "valid tray wish accepted")

	// Duplicate item ID rejected.
	dup := Tray_Wish{
		items = {
			{id = 1, label = "A", enabled = true},
			{id = 1, label = "B", enabled = true},
		},
	}
	testing.expect(t, !tray_wish_validate(dup), "duplicate item ID rejected")

	// Non-separator with id <= 0 rejected.
	bad_id := Tray_Wish{
		items = {{id = 0, label = "Root collision", enabled = true}},
	}
	testing.expect(t, !tray_wish_validate(bad_id), "non-separator id=0 rejected")

	// Visibility strings match SNI spec.
	testing.expect_value(t, tray_visibility_string(.Active), "Active")
	testing.expect_value(t, tray_visibility_string(.Passive), "Passive")
	testing.expect_value(t, tray_visibility_string(.Attention), "NeedsAttention")
}


@(test)
test_dnd_offered_mimes_order :: proc(t: ^testing.T) {
	disp: Display
	info := Offer_Info{uri_list = true, plain = true, utf8 = true}
	disp.drag_offer_info = &info

	buf: [5]string
	got := dnd_offered_mimes(&disp, buf[:])
	testing.expect_value(t, len(got), 3)
	testing.expect_value(t, got[0], "text/uri-list")
	testing.expect_value(t, got[1], "text/plain;charset=utf-8")
	testing.expect_value(t, got[2], "text/plain")
}
