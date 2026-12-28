#+build linux:default
package shell

import "core:log"
import "core:strings"
import "core:testing"
import "core:math"
import "core:sync"
import "core:thread"
import "core:sys/linux"
import "core:sys/posix"
import ui "chiib:ui"
import img "chiib:images"
import pl "chiib:platform/wayland"
import vk_backend "chiib:backends/vulkan"

// Regression: translate_events forwarded key
// releases as identical .Key events, so every named-key op fired
// twice (Delete removed two chars). ui.Key is press-only by contract.
@(test)
test_translate_forwards_presses_only :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	win: pl.Window
	win.scale = 1
	// Delete (evdev 111) press + release, Backspace (14) press + release
	append(&win.events, pl.Platform_Event{kind = .Key_Press, code = 111})
	append(&win.events, pl.Platform_Event{kind = .Key_Release, code = 111})
	append(&win.events, pl.Platform_Event{kind = .Key_Press, code = 14})
	append(&win.events, pl.Platform_Event{kind = .Key_Release, code = 14})
	defer delete(win.events)

	translate_events(&s, &win)
	keys := 0
	key_ups := 0
	for ev in s.ctx.events {
		if ev.kind == .Key { keys += 1 }
		if ev.kind == .Key_Up { key_ups += 1 }
	}
	testing.expect(t, keys == 2, "one ui Key press per physical press")
	testing.expect(t, key_ups == 2, "releases forward as Key_Up (no double-firing)")
}

@(test)
test_translate_text_base_and_chords :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	win: pl.Window
	win.scale = 1
	// Ctrl+C: letter c (evdev 46) with Ctrl held
	append(&win.events, pl.Platform_Event{kind = .Key_Press, code = 46, mods = ui.Mods_Ctrl})
	append(&win.events, pl.Platform_Event{kind = .Text_Input, text = "x"})
	defer delete(win.events)
	translate_events(&s, &win)
	consumed := false
	for ev in s.ctx.events {
		if ev.kind == .Key && ev.base == 'c' && ev.mods == ui.Mods_Ctrl {
			consumed = true
		}
	}
	testing.expect(t, consumed, "letter base populated for chords")
	testing.expect(t, s.ctx.events[len(s.ctx.events)-1].kind == .Text && s.ctx.events[len(s.ctx.events)-1].text == "x", "text after key")
}

@(test)
test_translate_pointer_mods_key_release_code_and_ime_delete :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	win: pl.Window
	win.scale = 1
	append(&win.events, pl.Platform_Event{kind = .Pointer_Button, button = 0x110, pressed = true, mods = ui.Mods_Ctrl})
	append(&win.events, pl.Platform_Event{kind = .Key_Release, code = 111, mods = ui.Mods_Shift, ui_code = .Delete})
	append(&win.events, pl.Platform_Event{kind = .Ime_Delete_Surrounding, before_bytes = 3, after_bytes = 2})
	append(&win.events, pl.Platform_Event{kind = .Ime_Preedit, text = ""})
	defer delete(win.events)
	translate_events(&s, &win)
	press_mods := false
	release_code := false
	ime_delete := false
	ime_preedit := 0
	for ev in s.ctx.events {
		switch ev.kind {
		case .Press:
			if ev.mods == ui.Mods_Ctrl { press_mods = true }
		case .Key_Up:
			if ev.code == .Delete && ev.mods == ui.Mods_Shift { release_code = true }
		case .Ime_Delete_Surrounding:
			if ev.before_bytes == 3 && ev.after_bytes == 2 { ime_delete = true }
		case .Ime_Preedit:
			ime_preedit += 1
		case .Release, .Move, .Relative_Move, .Key, .Text, .Wheel, .Focus_Gained, .Focus_Lost, .Pointer_Left,
		     .Pointer_Cancel, .Back_Progress, .Back_Commit, .Back_Cancel, .Ime_Action:
		}
	}
	testing.expect(t, press_mods, "pointer press carries keyboard modifiers")
	testing.expect(t, release_code, "Key_Up carries XKB ui_code")
	testing.expect(t, ime_delete, "IME delete_surrounding forwards byte lengths")
	testing.expect(t, ime_preedit == 0, "redundant empty preedit clear suppressed")

	// non-empty preedit shows, then an empty clear is forwarded
	append(&win.events, pl.Platform_Event{kind = .Ime_Preedit, text = "ka"})
	append(&win.events, pl.Platform_Event{kind = .Ime_Preedit, text = ""})
	translate_events(&s, &win)
	preedits := 0
	for ev in s.ctx.events {
		if ev.kind == .Ime_Preedit { preedits += 1 }
	}
	testing.expect(t, preedits == 2, "preedit show and matching clear are forwarded")
}

@(test)
test_clipboard_dirty_is_one_shot_and_republishes :: proc(t: ^testing.T) {
	s: Shell
	disp: pl.Display
	disp.allocator = context.allocator
	s.disp = &disp
	ctx: ui.Context
	defer ui.destroy_context(&ctx)
	ui.clipboard_set(&ctx, "same")
	testing.expect(t, ctx.clipboard_dirty, "clipboard_set marks dirty even for repeated text")
	clip: [dynamic]u8
	prim: [dynamic]u8
	sync_clipboard_out_ctx(&s, &ctx, &clip, &prim)
	testing.expect(t, !ctx.clipboard_dirty, "sync clears the one-shot flag")
	ui.clipboard_set(&ctx, "same")
	testing.expect(t, ctx.clipboard_dirty, "setting identical text again marks dirty again")
	sync_clipboard_out_ctx(&s, &ctx, &clip, &prim)
	testing.expect(t, !ctx.clipboard_dirty, "second sync clears again")
}

@(test)
test_diagnostics_throttle_rising_edge_and_every_60th :: proc(t: ^testing.T) {
	Count_Data :: struct {
		count:        int,
		saw_prefix:   bool,
	}
	cd: Count_Data
	context.logger = log.Logger{
		procedure = proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
			_, _, _ = level, options, location
			d := cast(^Count_Data)data
			d.count += 1
			if strings.has_prefix(text, "[chiib/shell]") { d.saw_prefix = true }
		},
		data = &cd,
		lowest_level = .Debug,
	}
	s: Shell
	ctx: ui.Context
	ctx.dup_count = 1
	for _ in 0..<59 { report_frame_diagnostics(&s, &ctx) }
	testing.expect(t, cd.count == 1, "consecutive diagnostics suppressed after rising edge")
	testing.expect(t, cd.saw_prefix, "shell diagnostics include [chiib/shell] prefix")
	report_frame_diagnostics(&s, &ctx) // 60th consecutive
	testing.expect(t, cd.count == 2, "60th consecutive frame logs again")
	for _ in 0..<59 { report_frame_diagnostics(&s, &ctx) }
	testing.expect(t, cd.count == 2, "frames 61..119 stay quiet")
	report_frame_diagnostics(&s, &ctx) // 120th
	testing.expect(t, cd.count == 3, "every 60th consecutive frame logs")
	ctx.dup_count = 0
	report_frame_diagnostics(&s, &ctx)
	ctx.dup_count = 1
	report_frame_diagnostics(&s, &ctx)
	testing.expect(t, cd.count == 4, "clean frame resets the streak for the next rising edge")
}

@(test)
test_idle_schedule_blocks :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	s.ctx.wake_at_ms = -1
	idle := Frame_Schedule{dirty = false, presented_once = true}
	testing.expect(t, schedule_poll_timeout_ms(idle, true, false, &s.ctx, 100) == -1, "idle poll blocks")
	testing.expect(t, !schedule_should_build(idle, true, false, false, &s.ctx, 100), "idle skips build")

	// pending wake deadline
	s.ctx.wake_at_ms = 500
	testing.expect(t, schedule_poll_timeout_ms(idle, true, false, &s.ctx, 100) == 400, "unclamped remaining wake")
	testing.expect(t, !schedule_should_build(idle, true, false, false, &s.ctx, 100), "not due yet")
	testing.expect(t, schedule_poll_timeout_ms(idle, true, false, &s.ctx, 500) == 0, "due polls immediately")
	testing.expect(t, schedule_should_build(idle, true, false, false, &s.ctx, 500), "due builds")

	s.ctx.wake_at_ms = -1
	dirty := Frame_Schedule{dirty = true, presented_once = true}
	testing.expect(t, schedule_poll_timeout_ms(dirty, true, false, &s.ctx, 100) == 0, "dirty polls immediately")
	testing.expect(t, schedule_should_build(dirty, true, false, false, &s.ctx, 100), "dirty builds")
	unpresented := Frame_Schedule{dirty = false, presented_once = false}
	testing.expect(t, schedule_poll_timeout_ms(unpresented, true, false, &s.ctx, 100) == 0, "first present pending")
	testing.expect(t, schedule_should_build(unpresented, true, false, false, &s.ctx, 100), "first frame builds")
	testing.expect(t, schedule_poll_timeout_ms(idle, true, true, &s.ctx, 100) == 0, "resize polls immediately")
	testing.expect(t, schedule_should_build(idle, true, true, false, &s.ctx, 100), "resize builds")
	testing.expect(t, schedule_should_build(idle, true, false, true, &s.ctx, 100), "had_events builds")
	testing.expect(t, schedule_poll_timeout_ms(dirty, true, false, &s.ctx, 100) == 0, "out-of-date retry dirty")
}

@(test)
test_event_preserved_across_skipped_builds :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	s.ctx.wake_at_ms = -1
	win: pl.Window
	win.scale = 1
	win.configured = false
	append(&win.events, pl.Platform_Event{kind = .Key_Press, code = 28})
	append(&win.events, pl.Platform_Event{kind = .Text_Input, text = "ab"})
	defer delete(win.events)

	had := translate_events(&s, &win)
	testing.expect(t, had, "platform events reported")
	testing.expect(t, len(win.events) == 0, "platform queue cleared immediately")
	testing.expect(t, len(s.ctx.events) == 2, "ui events retained")
	text_ok := false
	for ev in s.ctx.events {
		if ev.kind == .Text {
			testing.expect(t, ev.text_owned && ev.text == "ab", "owned text bytes retained")
			text_ok = true
		}
	}
	testing.expect(t, text_ok, "text event translated")

	// a subsequent loop turn without platform events does not duplicate
	testing.expect(t, !translate_events(&s, &win), "no new platform events")
	testing.expect(t, len(s.ctx.events) == 2, "discrete events not duplicated")

	sched := Frame_Schedule{dirty = false, presented_once = true}
	testing.expect(t, !schedule_should_build(sched, false, false, false, &s.ctx, 0), "unconfigured skips build")
	testing.expect(t, schedule_poll_timeout_ms(sched, false, false, &s.ctx, 0) == -1, "unconfigured blocks")
	testing.expect(t, schedule_should_build(sched, true, false, false, &s.ctx, 0), "pending ctx.events force build")
	testing.expect(t, schedule_poll_timeout_ms(sched, true, false, &s.ctx, 0) == 0, "pending ctx.events poll immediately")
}

@(test)
test_multi_poll_timeout_aggregation :: proc(t: ^testing.T) {
	s: Shell
	defer delete(s.windows)

	e_idle: Window_Entry
	w_idle: pl.Window
	w_idle.configured = true
	e_idle.win = &w_idle
	e_idle.alive = true
	e_idle.sched = Frame_Schedule{dirty = false, presented_once = true}
	e_idle.ctx.wake_at_ms = -1
	append(&s.windows, &e_idle)

	e_wake: Window_Entry
	w_wake: pl.Window
	w_wake.configured = true
	e_wake.win = &w_wake
	e_wake.alive = true
	e_wake.sched = Frame_Schedule{dirty = false, presented_once = true}
	e_wake.ctx.wake_at_ms = 300
	append(&s.windows, &e_wake)

	// idle (-1) + waking in 200 ms (now=100) => 200
	testing.expect(t, multi_poll_timeout_ms(&s, 100) == 200, "minimum non-negative timeout across windows")

	// one dirty window => 0
	e_wake.sched.dirty = true
	testing.expect(t, multi_poll_timeout_ms(&s, 100) == 0, "dirty window polls immediately")
	e_wake.sched.dirty = false

	// hidden window with pending wake ignored
	e_wake.hidden = true
	testing.expect(t, multi_poll_timeout_ms(&s, 100) == -1, "hidden window ignored in timeout aggregation")
	e_wake.hidden = false
	e_wake.ctx.wake_at_ms = -1
	testing.expect(t, multi_poll_timeout_ms(&s, 100) == -1, "all idle windows block")
}

@(test)
test_close_veto_state_transitions :: proc(t: ^testing.T) {
	win: pl.Window
	e: Window_Entry
	e.win = &win
	e.alive = true

	// Dismiss clears close_requested and dirties the window
	win.close_requested = true
	e.sched.dirty = false
	keep := close_request_respond(&e, .Dismiss)
	testing.expect(t, keep, "Dismiss keeps the window")
	testing.expect(t, !win.close_requested, "Dismiss clears close_requested")
	testing.expect(t, e.sched.dirty, "Dismiss dirties the window for the confirm dialog")
	testing.expect(t, e.alive, "Dismiss keeps the window alive")

	// Close marks the window closed
	win.close_requested = true
	e.sched.dirty = false
	keep = close_request_respond(&e, .Close)
	testing.expect(t, !keep, "Close tears down")
	testing.expect(t, !e.alive, "Close marks closed")
}

@(test)
test_handle_request_frame_thread_wake :: proc(t: ^testing.T) {
	fd, ferr := linux.eventfd(0, {.NONBLOCK, .CLOEXEC})
	testing.expect(t, ferr == .NONE, "eventfd created")
	if ferr != .NONE { return }
	defer linux.close(fd)

	disp: pl.Display
	disp.wake_fd = i32(fd)
	flag: u32 = 0
	h := Shell_Handle{disp = &disp, wake_flag = &flag}

	th := thread.create_and_start_with_poly_data(h, proc(h: Shell_Handle) {
		handle_request_frame(h)
	})
	testing.expect(t, th != nil, "worker thread spawned")
	if th == nil { return }
	thread.join(th)
	thread.destroy(th)

	testing.expect(t, sync.atomic_load(&flag) == 1, "atomic wake flag set")
	pfd := pl.Poll_Fd{fd = posix.FD(fd), events = {.IN}}
	n := pl.poll(&pfd, 1, 100)
	testing.expect(t, n > 0 && .IN in pfd.revents, "eventfd readable after wake")
	counter: u64
	got, rerr := linux.read(fd, (cast([^]u8)&counter)[:size_of(u64)])
	testing.expect(t, got == size_of(u64) && rerr == .NONE && counter >= 1, "eventfd drained nonzero")
}

Capture :: struct {
	count:       int,
	kinds:       [6]App_Event_Kind,
	keys:        [6]Window_Key,
	item_id:     i32,
	shortcut_ok: bool,
	text_ok:     bool,
	x, y:        f32,
	scheme:      pl.Color_Scheme,
}

capture_app_event :: proc(s: ^Shell, key: Window_Key, ev: App_Event, state: rawptr) -> Drag_Answer {
	_ = s
	c := cast(^Capture)state
	if c == nil { return {} }
	if c.count < len(c.kinds) {
		c.kinds[c.count] = ev.kind
		c.keys[c.count] = key
	}
	c.count += 1
	switch ev.kind {
	case .Tray_Menu_Item: c.item_id = ev.item_id
	case .Shortcut_Activated: c.shortcut_ok = ev.shortcut_id == "ctrl+k"
	case .Drag_Enter:
		c.x = ev.x
		c.y = ev.y
	case .Drag_Drop: c.text_ok = ev.text == "hello"
	case .Color_Scheme_Changed: c.scheme = ev.color_scheme
	case .Tray_Activate, .Tray_Menu_Requested, .Drag_Motion, .Drag_Leave, .Drag_Drop_Failed, .Drag_Out_Ended:
	}
	return {}
}

@(test)
test_deliver_global_app_events_routing :: proc(t: ^testing.T) {
	s: Shell
	disp: pl.Display
	disp.allocator = context.allocator
	s.disp = &disp
	defer delete(disp.tray_events)
	defer delete(disp.shortcut_events)
	defer delete(disp.atspi_actions)

	append(&disp.tray_events, pl.Tray_Event{kind = .Activate, item_id = 1})
	append(&disp.tray_events, pl.Tray_Event{kind = .Menu_Item, item_id = 7})
	id := "ctrl+k"
	buf := make([]u8, len(id), context.allocator)
	copy(buf, transmute([]u8)id)
	append(&disp.shortcut_events, pl.Shortcut_Event{id = string(buf)})
	disp.color_scheme = .Dark
	disp.color_scheme_dirty = true

	cap: Capture
	delivered := deliver_global_app_events(&s, &cap, capture_app_event)
	testing.expect(t, delivered, "events delivered")
	testing.expect(t, cap.count == 4, "two tray, one shortcut, one color scheme")
	if cap.count == 4 {
		testing.expect(t, cap.kinds[0] == .Tray_Activate && cap.kinds[1] == .Tray_Menu_Item, "tray kinds in order")
		testing.expect(t, cap.item_id == 7, "menu item id routed")
		testing.expect(t, cap.kinds[2] == .Shortcut_Activated && cap.shortcut_ok, "shortcut id routed")
		testing.expect(t, cap.kinds[3] == .Color_Scheme_Changed && cap.scheme == .Dark, "color scheme change routed")
	}
	testing.expect(t, len(disp.tray_events) == 0 && len(disp.shortcut_events) == 0, "queues drained")
	testing.expect(t, !disp.color_scheme_dirty, "dirty flag consumed")

	// No handler still drains queues without leaking.
	append(&disp.tray_events, pl.Tray_Event{kind = .Activate})
	delivered = deliver_global_app_events(&s, nil, nil)
	testing.expect(t, !delivered && len(disp.tray_events) == 0, "events swallowed without handler")
}

@(test)
test_translate_entry_drag_events :: proc(t: ^testing.T) {
	s: Shell
	entry: Window_Entry
	win: pl.Window
	win.scale = 1
	entry.win = &win
	entry.key = Window_Key(9)
	entry.alive = true
	append(&win.events, pl.Platform_Event{kind = .Drag_Enter, x = 10, y = 20})
	append(&win.events, pl.Platform_Event{kind = .Drag_Drop, text = "hello"})
	defer delete(win.events)

	cap: Capture
	had := translate_entry_events(&s, &entry, capture_app_event, &cap)
	testing.expect(t, had, "drag events count as events")
	testing.expect(t, cap.count == 2 && len(win.events) == 0, "two drag events consumed")
	if cap.count == 2 {
		testing.expect(t, cap.kinds[0] == .Drag_Enter && cap.kinds[1] == .Drag_Drop, "drag kinds routed")
		testing.expect(t, cap.keys[0] == Window_Key(9), "target window key routed")
		testing.expect(t, cap.x == 10 && cap.y == 20, "surface-local coordinates scaled to physical px")
		testing.expect(t, cap.text_ok, "drop payload routed")
	}
}

@(test)
test_forward_atspi_actions_to_window_ctx :: proc(t: ^testing.T) {
	s: Shell
	disp: pl.Display
	s.disp = &disp
	defer delete(disp.atspi_actions)
	defer delete(s.windows)

	entry: Window_Entry
	entry.key = Window_Key(3)
	entry.alive = true
	entry.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&entry.ctx)
	append(&s.windows, &entry)

	append(&disp.atspi_actions, pl.Atspi_Action{win_key = 3, key = 42, kind = .Press})
	append(&disp.atspi_actions, pl.Atspi_Action{win_key = 99, key = 43, kind = .Focus})
	forward_atspi_actions(&s)
	testing.expect(t, len(disp.atspi_actions) == 0, "actions consumed")
	testing.expect(t, len(entry.ctx.sem_actions) == 1, "action for live window forwarded")
	if len(entry.ctx.sem_actions) == 1 {
		testing.expect(t, entry.ctx.sem_actions[0].key == 42 && entry.ctx.sem_actions[0].kind == .Press, "action payload preserved")
	}
	testing.expect(t, entry.sched.dirty, "target window dirtied")
}

@(test)
test_shell_window_ctx_lookup :: proc(t: ^testing.T) {
	s: Shell
	defer delete(s.windows)

	live: Window_Entry
	live.key = Window_Key(7)
	live.alive = true
	dead: Window_Entry
	dead.key = Window_Key(8)
	dead.alive = false
	append(&s.windows, &live)
	append(&s.windows, &dead)

	testing.expect(t, shell_window_ctx(&s, Window_Key(7)) == &live.ctx, "live window returns its ui.Context")
	testing.expect(t, shell_window_ctx(&s, Window_Key(8)) == nil, "dead window returns nil")
	testing.expect(t, shell_window_ctx(&s, Window_Key(999)) == nil, "unknown key returns nil")
	testing.expect(t, shell_window_ctx(nil, Window_Key(7)) == nil, "nil shell returns nil")
}

@(test)
test_set_window_backdrop_defers_recreate_until_swapchain_ready :: proc(t: ^testing.T) {
	s: Shell
	defer delete(s.windows)
	defer delete(s.backend.targets)
	// Live target with no swapchain yet (deferred until first configure).
	append(&s.backend.targets, vk_backend.Swapchain_Target{alive = true, transparent = false})

	backdrop_err_count := 0
	context.logger = log.Logger{
		procedure = proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
			_, _, _, _ = level, text, options, location
			(cast(^int)data)^ += 1
		},
		data = &backdrop_err_count,
		lowest_level = .Debug,
	}

	win: pl.Window
	win.w, win.h = 640, 480
	win.scale = 1
	entry: Window_Entry
	entry.key = Window_Key(1)
	entry.win = &win
	entry.target = vk_backend.Target_Handle(0)
	entry.alive = true
	entry.backdrop = .Opaque
	entry.sched.dirty = false
	append(&s.windows, &entry)

	testing.expect(t, !vk_backend.target_ready(&s.backend, entry.target), "target not ready before first configure")
	eff := shell_set_window_backdrop(&s, Window_Key(1), pl.Window_Backdrop_Desc{kind = .Transparent})
	testing.expect(t, eff == .Transparent, "backdrop mode updated")
	testing.expect(t, entry.backdrop == .Transparent, "entry backdrop stored for deferred swapchain")
	testing.expect(t, entry.sched.dirty, "entry marked dirty")
	testing.expect(t, backdrop_err_count == 0, "no eager swapchain recreate on unready target")
}

@(test)
test_render_result_skipped_and_suboptimal_classification :: proc(t: ^testing.T) {
	sched := Frame_Schedule{}
	action := classify_render_result(.Skipped, &sched)
	testing.expect(t, action == .Skipped, "skipped acquire is not a device failure")
	testing.expect(t, !sched.dirty && !sched.presented_once, "skipped leaves schedule untouched")
	action = classify_render_result(vk_backend.present_frame_result(.SUBOPTIMAL_KHR), &sched)
	testing.expect(t, action == .Continue, "SUBOPTIMAL present is Ok")
	testing.expect(t, !sched.dirty, "SUBOPTIMAL present does not dirty")
	testing.expect(t, sched.presented_once, "SUBOPTIMAL present marks presented")
	action = classify_render_result(vk_backend.acquire_frame_result(.TIMEOUT), &sched)
	testing.expect(t, action == .Skipped, "bounded acquire timeout is skipped")
}

@(test)
test_hidden_window_gets_one_build_before_parking :: proc(t: ^testing.T) {
	s: Shell
	entry: Window_Entry
	win: pl.Window
	win.scale = 1
	entry.win = &win
	entry.key = Window_Key(11)
	entry.alive = true
	entry.sched = Frame_Schedule{dirty = false, presented_once = true}
	append(&win.events, pl.Platform_Event{kind = .Visibility_Changed, pressed = false})
	defer delete(win.events)
	had := translate_entry_events(&s, &entry)
	testing.expect(t, had, "visibility event consumed")
	testing.expect(t, entry.hidden && !entry.hidden_built && entry.sched.dirty, "hidden event requests one build")
	testing.expect(t, !hidden_window_should_park(entry.hidden, entry.hidden_built, &win), "first build runs before parking")
	entry.hidden_built = true
	testing.expect(t, hidden_window_should_park(entry.hidden, entry.hidden_built, &win), "then parks")
	win.resized = true
	win.w = 800
	win.h = 600
	testing.expect(t, !hidden_window_should_park(entry.hidden, entry.hidden_built, &win), "non-zero resize while hidden unparks")
	win.w = 0
	win.h = 0
	testing.expect(t, hidden_window_should_park(entry.hidden, entry.hidden_built, &win), "degenerate resize stays parked")
}

@(test)
test_translate_repeat_named_code_and_wheel_frames :: proc(t: ^testing.T) {
	s: Shell
	s.ctx = ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {0, 0} }, measure_font_size = 16}
	defer ui.destroy_context(&s.ctx)
	win: pl.Window
	win.scale = 2
	append(&win.events, pl.Platform_Event{kind = .Key_Press, code = 63, repeat = true, ui_code = .F5})
	append(&win.events, pl.Platform_Event{kind = .Pointer_Axis, button = 0, delta = 1, discrete = true, frame = 1})
	append(&win.events, pl.Platform_Event{kind = .Pointer_Axis, button = 0, delta = 40, discrete = false, frame = 1})
	append(&win.events, pl.Platform_Event{kind = .Pointer_Axis, button = 0, delta = 120, discrete = false, frame = 2})
	defer delete(win.events)
	translate_events(&s, &win)
	key_repeat_ok := false
	for ev in s.ctx.events {
		if ev.kind == .Key && ev.code == .F5 && ev.repeat { key_repeat_ok = true }
	}
	testing.expect(t, key_repeat_ok, "XKB named code and repeat flags survive translation")
	wheels: [dynamic]ui.Event
	defer delete(wheels)
	for ev in s.ctx.events {
		if ev.kind == .Wheel { append(&wheels, ev) }
	}
	testing.expect(t, len(wheels) == 2, "same-frame continuous companion suppressed; next frame kept")
	if len(wheels) == 2 {
		testing.expect(t, !wheels[0].wheel_pixels && wheels[0].delta.y == 1, "discrete detent in lines")
		testing.expect(t, wheels[1].wheel_pixels && wheels[1].delta.y == ui.Px(240), "trackpad pixels scaled by scale")
	}
}


@(private = "file")
take_drag_answer :: proc(s: ^Shell, key: Window_Key, ev: App_Event, state: rawptr) -> Drag_Answer {
	_ = s
	_ = key
	_ = ev
	_ = state
	return Drag_Answer{kind = .Take}
}

@(test)
test_translate_entry_sets_declarative_drop_hover :: proc(t: ^testing.T) {
	s: Shell
	entry: Window_Entry
	defer ui.destroy_context(&entry.ctx)
	ui.init(&entry.ctx, context.allocator)
	K_TARGET :: u64(0xD90C0001)
	ui.begin_frame(&entry.ctx, {200, 200}, 1, 0)
	ui.column(&entry.ctx, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(200)})
	ui.box(&entry.ctx, ui.Options{
		key = K_TARGET, width = ui.sizing_fixed(100), height = ui.sizing_fixed(100),
		drop_target = true,
	})
	ui.end(&entry.ctx)
	_ = ui.end_frame(&entry.ctx)

	win: pl.Window
	win.scale = 1
	entry.win = &win
	entry.key = Window_Key(11)
	entry.alive = true
	append(&win.events, pl.Platform_Event{kind = .Drag_Enter, x = 10, y = 10})
	defer delete(win.events)
	had := translate_entry_events(&s, &entry, take_drag_answer, nil)
	testing.expect(t, had, "drag enter routed")
	testing.expect(t, entry.ctx.drop_hover == K_TARGET, "accepted drag sets the declared drop target")

	append(&win.events, pl.Platform_Event{kind = .Drag_Leave})
	_ = translate_entry_events(&s, &entry, take_drag_answer, nil)
	testing.expect(t, entry.ctx.drop_hover == 0, "drag leave clears drop_hover")
}

@(test)
test_backend_from_args :: proc(t: ^testing.T) {
	p0, ok0 := backend_from_args({"app"})
	testing.expect(t, ok0 && p0 == .Auto, "absent flag defaults to .Auto")

	p1, ok1 := backend_from_args({"app", "--backend=software"})
	testing.expect(t, ok1 && p1 == .Software, "--backend=software parses .Software")

	p2, ok2 := backend_from_args({"app", "--backend", "vulkan"})
	testing.expect(t, ok2 && p2 == .Vulkan, "--backend vulkan parses .Vulkan")

	p3, ok3 := backend_from_args({"app", "--backend=AUTO"})
	testing.expect(t, ok3 && p3 == .Auto, "case-insensitive auto")

	_, ok4 := backend_from_args({"app", "--backend=bogus"})
	testing.expect(t, !ok4, "unknown value rejected")

	_, ok5 := backend_from_args({"app", "--backend"})
	testing.expect(t, !ok5, "missing value rejected")

	cfg: Shell_Config
	testing.expect_value(t, cfg.backend, Backend_Preference.Auto)
	testing.expect(t, cfg.motion_scale == nil, "zero-value motion scale is Auto (nil)")
	testing.expect_value(t, cfg.vk_config.present_mode, vk_backend.Present_Mode_Preference.Fifo)
	testing.expect_value(t, cfg.vk_config.scene_format, vk_backend.Scene_Format.Auto)
	testing.expect_value(t, cfg.ui_scale, f32(0))
}

@(test)
test_shell_resolve_motion_scale :: proc(t: ^testing.T) {
	auto: Maybe(f32) = nil
	testing.expect_value(t, shell_resolve_motion_scale(.Software, auto, 1.0), f32(0.0))
	testing.expect_value(t, shell_resolve_motion_scale(.Vulkan, auto, 1.0), f32(1.0))
	testing.expect_value(t, shell_resolve_motion_scale(.Vulkan, auto, 0.0), f32(0.0))
	testing.expect_value(t, shell_resolve_motion_scale(.Vulkan, auto, 0.5), f32(0.5))
	testing.expect_value(t, shell_resolve_motion_scale(.Software, Maybe(f32)(1.0), 0.0), f32(1.0))
	testing.expect_value(t, shell_resolve_motion_scale(.Vulkan, Maybe(f32)(0.0), 1.0), f32(0.0))
	testing.expect_value(t, shell_resolve_motion_scale(.Vulkan, Maybe(f32)(2.0), 0.0), f32(2.0))
}

@(test)
test_shell_set_motion_scale_propagates :: proc(t: ^testing.T) {
	s: Shell
	s.active_backend = .Vulkan
	s.os_motion_scale = 1.0
	ui.init(&s.ctx, context.allocator)
	defer ui.destroy_context(&s.ctx)
	live: Window_Entry
	live.alive = true
	ui.init(&live.ctx, context.allocator)
	defer ui.destroy_context(&live.ctx)
	append(&s.windows, &live)
	defer delete(s.windows)

	testing.expect_value(t, shell_effective_motion_scale(&s), f32(1.0))
	shell_set_motion_scale(&s, Maybe(f32)(0.5))
	testing.expect_value(t, shell_effective_motion_scale(&s), f32(0.5))
	testing.expect_value(t, s.ctx.motion_scale, f32(0.5))
	testing.expect_value(t, live.ctx.motion_scale, f32(0.5))

	shell_set_motion_scale(&s, nil)
	testing.expect_value(t, shell_effective_motion_scale(&s), f32(1.0))
	testing.expect_value(t, s.ctx.motion_scale, f32(1.0))
	testing.expect_value(t, live.ctx.motion_scale, f32(1.0))

	shell_set_motion_scale(&s, Maybe(f32)(0.0))
	testing.expect_value(t, shell_effective_motion_scale(&s), f32(0.0))
	testing.expect_value(t, s.ctx.motion_scale, f32(0.0))
	testing.expect_value(t, live.ctx.motion_scale, f32(0.0))
}

@(test)
test_software_texture_registry_and_epochs :: proc(t: ^testing.T) {
	s: Shell
	s.allocator = context.allocator
	s.active_backend = .Software
	defer sw_textures_deinit(&s)

	// Register a 2x2 streaming texture and verify resolve + epoch bump.
	h, err := shell_texture_create_streaming(&s, 2, 2)
	testing.expect_value(t, err, img.Tex_Error.None)
	testing.expect(t, sw_texture_resolve(h.idx, h.gen, &s) != nil, "streaming tex resolves")
	ep1 := sw_texture_epoch(h.idx, h.gen, &s)
	testing.expect(t, ep1 > 0, "initial epoch non-zero")

	rgba := make([]byte, 2 * 2 * 8)
	defer delete(rgba)
	uerr := shell_texture_update_linear(&s, h, rgba)
	testing.expect_value(t, uerr, img.Tex_Error.None)
	ep2 := sw_texture_epoch(h.idx, h.gen, &s)
	testing.expect(t, ep2 > ep1, "update bumps content_epoch")

	shell_texture_unregister(&s, h)
	testing.expect(t, sw_texture_resolve(h.idx, h.gen, &s) == nil, "unregistered handle returns nil")
	testing.expect_value(t, sw_texture_epoch(h.idx, h.gen, &s), u64(0))
}

@(test)
test_effective_frame_rate_vote :: proc(t: ^testing.T) {
	// Auto (hz == 0): continuous frames -> active display rate (-1); idle / slow timer -> 0 Hz (LTPO drop).
	hz0, fx0 := effective_frame_rate_vote({}, 0)
	testing.expect(t, hz0 < 0 && !fx0, "auto + timeout 0 votes active display rate")

	hz1, fx1 := effective_frame_rate_vote({}, -1)
	testing.expect(t, hz1 == 0 && !fx1, "auto + idle votes 0 Hz")

	hz2, fx2 := effective_frame_rate_vote({}, 500)
	testing.expect(t, hz2 == 0 && !fx2, "auto + 500ms caret blink votes 0 Hz")

	// Explicit video cadence overrides timeout_ms.
	hz3, fx3 := effective_frame_rate_vote({hz = 24.0, fixed_source = true}, -1)
	testing.expect(t, hz3 == 24.0 && fx3, "explicit video cadence preserved")
}

@(test)
test_shell_set_frame_rate_hint :: proc(t: ^testing.T) {
	s: Shell
	entry := new(Window_Entry)
	defer free(entry)
	entry.key = Window_Key(7)
	entry.alive = true
	append(&s.windows, entry)
	defer delete(s.windows)

	calls := 0
	s.on_frame_rate_hint = proc(s: ^Shell, e: ^Window_Entry) {
		_ = s
		// Use entry.surface_w as a scratch counter in this pure test.
		e.surface_w += 1
	}

	shell_set_frame_rate_hint(&s, Window_Key(7), {hz = 30.0, fixed_source = true})
	testing.expect(t, entry.frame_rate_hint.hz == 30.0 && entry.frame_rate_hint.fixed_source, "valid hint stored")
	testing.expect_value(t, entry.surface_w, i32(1))

	// Duplicate hint does not re-fire hook.
	shell_set_frame_rate_hint(&s, Window_Key(7), {hz = 30.0, fixed_source = true})
	testing.expect_value(t, entry.surface_w, i32(1))

	// Negative hz normalizes to 0 / fixed_source=false.
	shell_set_frame_rate_hint(&s, Window_Key(7), {hz = -10.0, fixed_source = true})
	testing.expect(t, entry.frame_rate_hint.hz == 0 && !entry.frame_rate_hint.fixed_source, "negative hz normalized to auto")
	testing.expect_value(t, entry.surface_w, i32(2))
	_ = calls
}


@(test)
test_shell_ui_scale_sanitize_and_compose :: proc(t: ^testing.T) {
	testing.expect_value(t, sanitize_ui_scale(0), f32(1.0))
	testing.expect_value(t, sanitize_ui_scale(-2.0), f32(1.0))
	testing.expect_value(t, sanitize_ui_scale(math.nan_f32()), f32(1.0))
	testing.expect_value(t, sanitize_ui_scale(math.inf_f32(1)), f32(1.0))
	testing.expect_value(t, sanitize_ui_scale(0.1), UI_SCALE_MIN)
	testing.expect_value(t, sanitize_ui_scale(9.0), UI_SCALE_MAX)
	testing.expect_value(t, sanitize_ui_scale(1.25), f32(1.25))

	testing.expect_value(t, shell_compose_scale(1.5, 0), f32(1.5))
	testing.expect_value(t, shell_compose_scale(1.5, 1.25), f32(1.875))
	testing.expect_value(t, shell_compose_scale(2.0, 0.5), f32(1.0))
	testing.expect_value(t, shell_compose_scale(0, 1.5), f32(1.5))
}

@(test)
test_shell_set_ui_scale_marks_dirty_and_steps :: proc(t: ^testing.T) {
	s: Shell
	s.active_backend = .Software
	s.ui_scale = 1.0
	ui.init(&s.ctx, context.allocator)
	defer ui.destroy_context(&s.ctx)

	entry := new(Window_Entry)
	defer free(entry)
	entry.key = Window_Key(11)
	entry.alive = true
	entry.surface_attached = true
	entry.surface_configured = true
	entry.surface_w = 400
	entry.surface_h = 300
	entry.surface_scale = 2.0
	entry.target = vk_backend.INVALID_TARGET
	ui.init(&entry.ctx, context.allocator)
	defer ui.destroy_context(&entry.ctx)
	append(&s.windows, entry)
	defer delete(s.windows)

	seen_scale: f32 = 0
	build := proc(sh: ^Shell, key: Window_Key, ctx: ^ui.Context, state: rawptr) {
		_ = sh; _ = key
		(cast(^f32)state)^ = ctx.scale
	}

	// Step at default ui_scale=1.0, os_scale=2.0 -> ctx.scale == 2.0.
	entry.sched.dirty = true
	st1 := shell_step_window(&s, entry, build, &seen_scale, 100)
	testing.expect_value(t, st1, Step_Status.Rendered)
	testing.expect_value(t, seen_scale, f32(2.0))
	testing.expect(t, !entry.sched.dirty, "dirty cleared after step")

	// Updating ui_scale to 1.5 marks single + live windows dirty and composes to 3.0.
	s.single_sched.dirty = false
	shell_set_ui_scale(&s, 1.5)
	testing.expect_value(t, shell_ui_scale(&s), f32(1.5))
	testing.expect(t, s.single_sched.dirty, "single window marked dirty")
	testing.expect(t, entry.sched.dirty, "live window marked dirty")

	st2 := shell_step_window(&s, entry, build, &seen_scale, 116)
	testing.expect_value(t, st2, Step_Status.Rendered)
	testing.expect_value(t, seen_scale, f32(3.0))

	// Setting identical scale is a no-op (does not re-dirty).
	entry.sched.dirty = false
	shell_set_ui_scale(&s, 1.5)
	testing.expect(t, !entry.sched.dirty, "unchanged ui_scale does not re-dirty")
}


@(test)
test_csd_resize_edge_at_and_cursor :: proc(t: ^testing.T) {
	// 8 edges + corners on a 400x300 viewport with 6 px border.
	testing.expect_value(t, csd_resize_edge_at(2, 2, 400, 300, 6), pl.Window_Resize_Edge.Top_Left)
	testing.expect_value(t, csd_resize_edge_at(398, 2, 400, 300, 6), pl.Window_Resize_Edge.Top_Right)
	testing.expect_value(t, csd_resize_edge_at(2, 298, 400, 300, 6), pl.Window_Resize_Edge.Bottom_Left)
	testing.expect_value(t, csd_resize_edge_at(398, 298, 400, 300, 6), pl.Window_Resize_Edge.Bottom_Right)
	testing.expect_value(t, csd_resize_edge_at(200, 2, 400, 300, 6), pl.Window_Resize_Edge.Top)
	testing.expect_value(t, csd_resize_edge_at(200, 298, 400, 300, 6), pl.Window_Resize_Edge.Bottom)
	testing.expect_value(t, csd_resize_edge_at(2, 150, 400, 300, 6), pl.Window_Resize_Edge.Left)
	testing.expect_value(t, csd_resize_edge_at(398, 150, 400, 300, 6), pl.Window_Resize_Edge.Right)
	// Interior and out-of-bounds return .None.
	testing.expect_value(t, csd_resize_edge_at(200, 150, 400, 300, 6), pl.Window_Resize_Edge.None)
	testing.expect_value(t, csd_resize_edge_at(-1, 150, 400, 300, 6), pl.Window_Resize_Edge.None)
	testing.expect_value(t, csd_resize_edge_at(400, 150, 400, 300, 6), pl.Window_Resize_Edge.None)

	testing.expect_value(t, csd_resize_cursor(.Left), ui.Cursor_Shape.Resize_EW)
	testing.expect_value(t, csd_resize_cursor(.Top), ui.Cursor_Shape.Resize_NS)
	testing.expect_value(t, csd_resize_cursor(.Top_Left), ui.Cursor_Shape.Resize_NWSE)
	testing.expect_value(t, csd_resize_cursor(.Top_Right), ui.Cursor_Shape.Resize_NESW)
}

@(test)
test_shell_window_state_and_csd_resize_border :: proc(t: ^testing.T) {
	s: Shell
	win := new(pl.Window)
	defer free(win)
	win.activated = true
	win.deco_mode = .Client
	win.tiled = {.Left, .Top}
	win.wm_capabilities = {.Maximize, .Minimize}

	entry := new(Window_Entry)
	defer free(entry)
	entry.key = Window_Key(42)
	entry.alive = true
	entry.win = win
	ui.init(&entry.ctx, context.allocator)
	defer ui.destroy_context(&entry.ctx)
	append(&s.windows, entry)
	defer delete(s.windows)

	st, ok := shell_window_state(&s, Window_Key(42))
	testing.expect(t, ok, "live window state returned")
	testing.expect(t, st.active && st.decorations == .Client, "active + client deco")
	testing.expect(t, st.tiled == {.Left, .Top}, "tiled edges forwarded")
	testing.expect(t, st.wm_capabilities == {.Maximize, .Minimize}, "wm_capabilities forwarded")

	// CSD client window: corner hit requests Resize_NWSE cursor.
	entry.ctx.avail = {400, 300}
	entry.ctx.scale = 1
	entry.ctx.mouse = {2, 2}
	edge := shell_window_csd_resize_border(&s, Window_Key(42), &entry.ctx, 6)
	testing.expect_value(t, edge, pl.Window_Resize_Edge.Top_Left)
	testing.expect(t, entry.ctx.cursor_requested && entry.ctx.cursor_shape == .Resize_NWSE, "corner sets NWSE cursor")

	// Maximized window suppresses CSD resize border.
	win.maximized = true
	entry.ctx.cursor_requested = false
	testing.expect_value(t, shell_window_csd_resize_border(&s, Window_Key(42), &entry.ctx, 6), pl.Window_Resize_Edge.None)
	testing.expect(t, !entry.ctx.cursor_requested, "maximized window does not request resize cursor")

	// Server-decorated window suppresses CSD resize border.
	win.maximized = false
	win.deco_mode = .Server
	testing.expect_value(t, shell_window_csd_resize_border(&s, Window_Key(42), &entry.ctx, 6), pl.Window_Resize_Edge.None)
}


@(test)
test_shell_handle_quit_and_queries :: proc(t: ^testing.T) {
	s: Shell
	h := shell_handle(&s)

	testing.expect(t, !handle_tray_active(h), "tray initially inactive")
	testing.expect_value(t, handle_window_count(h), u32(0))
	testing.expect_value(t, sync.atomic_load(&s.quit_flag), u32(0))

	// Atomic window count & tray active mirror.
	e := new(Window_Entry)
	defer free(e)
	e.alive = true
	append(&s.windows, e)
	defer delete(s.windows)
	_ = shell_sync_window_count(&s)
	testing.expect_value(t, handle_window_count(h), u32(1))

	sync.atomic_store(&s.tray_active_flag, u32(1))
	testing.expect(t, handle_tray_active(h), "handle_tray_active reflects atomic flag")

	// handle_quit sets quit_flag cleanly.
	handle_quit(h)
	testing.expect(t, sync.atomic_load(&s.quit_flag) != 0, "handle_quit sets quit_flag")

	// Keep-alive toggle.
	testing.expect(t, !s.keep_alive_without_windows, "default exits on last window close")
	shell_set_keep_alive_without_windows(&s, true)
	testing.expect(t, s.keep_alive_without_windows, "keep_alive_without_windows enabled")
}

@(test)
test_deliver_tray_menu_requested :: proc(t: ^testing.T) {
	s: Shell
	disp := new(pl.Display)
	defer free(disp)
	disp.tray_events.allocator = context.allocator
	defer delete(disp.tray_events)
	s.disp = disp

	append(&disp.tray_events, pl.Tray_Event{kind = .Menu_Requested})

	got_menu_req := false
	on_ev := proc(sh: ^Shell, key: Window_Key, ev: App_Event, state: rawptr) -> Drag_Answer {
		_ = sh; _ = key
		if ev.kind == .Tray_Menu_Requested {
			(cast(^bool)state)^ = true
		}
		return {}
	}
	delivered := deliver_global_app_events(&s, &got_menu_req, on_ev)
	testing.expect(t, delivered && got_menu_req, "Tray_Menu_Requested delivered to app hook")
}


@(test)
test_drag_mime_and_drop_failed_event :: proc(t: ^testing.T) {
	s: Shell
	disp := new(pl.Display)
	defer free(disp)
	s.disp = disp

	win := new(pl.Window)
	defer free(win)
	win.scale = 1
	win.events.allocator = context.allocator
	defer delete(win.events)

	entry := new(Window_Entry)
	defer free(entry)
	entry.key = Window_Key(9)
	entry.alive = true
	entry.win = win
	ui.init(&entry.ctx, context.allocator)
	defer ui.destroy_context(&entry.ctx)

	append(&win.events, pl.Platform_Event{kind = .Drag_Drop, x = 10, y = 20, text = "file:///tmp/a", mime = "text/uri-list"})
	append(&win.events, pl.Platform_Event{kind = .Drag_Drop_Failed, x = 10, y = 20, mime = "text/plain"})

	Cap :: struct {
		drop_text:   string,
		drop_mime:   string,
		saw_failed:  bool,
		failed_mime: string,
	}
	cap: Cap
	on_ev := proc(sh: ^Shell, key: Window_Key, ev: App_Event, state: rawptr) -> Drag_Answer {
		_ = sh; _ = key
		c := cast(^Cap)state
		#partial switch ev.kind {
		case .Drag_Drop:
			c.drop_text = ev.text
			c.drop_mime = ev.mime
		case .Drag_Drop_Failed:
			c.saw_failed = true
			c.failed_mime = ev.mime
		}
		return {}
	}

	_ = translate_entry_events(&s, entry, on_ev, &cap)
	testing.expect(t, cap.drop_text == "file:///tmp/a" && cap.drop_mime == "text/uri-list", "Drag_Drop forwards payload and negotiated MIME")
	testing.expect(t, cap.saw_failed && cap.failed_mime == "text/plain", "Drag_Drop_Failed delivered with negotiated MIME")
	testing.expect_value(t, entry.ctx.drop_hover, u64(0))
}

@(test)
test_translate_extra_buttons_and_lock_keys :: proc(t: ^testing.T) {
	b_back, ok_back := translate_button(0x113)
	testing.expect(t, ok_back && b_back == .Back, "BTN_SIDE maps to .Back")
	b_fwd, ok_fwd := translate_button(0x114)
	testing.expect(t, ok_fwd && b_fwd == .Forward, "BTN_EXTRA maps to .Forward")

	testing.expect_value(t, evdev_to_ui(99), ui.Key_Code.Print_Screen)
	testing.expect_value(t, evdev_to_ui(119), ui.Key_Code.Pause)
	testing.expect_value(t, evdev_to_ui(70), ui.Key_Code.Scroll_Lock)
	testing.expect_value(t, evdev_to_ui(69), ui.Key_Code.Num_Lock)
	testing.expect_value(t, evdev_to_ui(58), ui.Key_Code.Caps_Lock)
	testing.expect_value(t, evdev_to_ui(110), ui.Key_Code.Insert)
	testing.expect_value(t, evdev_to_ui(127), ui.Key_Code.Menu)
}

@(test)
test_raw_pointer_hook_and_tablet_translation :: proc(t: ^testing.T) {
	s: Shell
	defer ui.destroy_context(&s.ctx)
	win: pl.Window
	win.scale = 2
	win.w, win.h = 400, 300
	entry: Window_Entry
	entry.key = Window_Key(42)
	entry.win = &win
	entry.alive = true
	append(&s.windows, &entry)
	defer delete(s.windows)

	// 1. Raw pointer hook receives scaled coords + pen pressure/tilt and can consume.
	Hook_Log :: struct {
		count:    int,
		last:     Raw_Pointer_Event,
		consume:  bool,
	}
	hlog := Hook_Log{consume = true}
	shell_set_raw_pointer_hook(&s, proc(sh: ^Shell, ev: Raw_Pointer_Event, user: rawptr) -> bool {
		_ = sh
		l := cast(^Hook_Log)user
		l.count += 1
		l.last = ev
		return l.consume
	}, &hlog)

	pe := pl.Platform_Event{
		kind         = .Pointer_Move,
		pointer_kind = .Pen,
		x            = 10,
		y            = 20,
		pressure     = 0.75,
		tilt_x       = 15,
		tilt_y       = -10,
		time_ms      = 123,
	}
	testing.expect(t, wayland_raw_pointer_trampoline(&win, pe, &s), "raw pointer hook consumed event")
	testing.expect(t, hlog.count == 1, "raw pointer hook called once")
	testing.expect_value(t, hlog.last.window, Window_Key(42))
	testing.expect(t, hlog.last.pointer_kind == .Pen, "raw pointer reports Pen kind")
	testing.expect(t, hlog.last.pos.x == 20 && hlog.last.pos.y == 40, "raw pointer scales coords to physical Px")
	testing.expect(t, hlog.last.pressure == 0.75 && hlog.last.tilt_x == 15 && hlog.last.tilt_y == -10, "raw pointer preserves pen metadata")

	// 2. Tablet Platform_Event translates into ui.Event with Pen pressure/tilt.
	append(&win.events, pe)
	defer delete(win.events)
	testing.expect(t, translate_events(&s, &win), "translate_events queued tablet move")
	testing.expect(t, len(s.ctx.events) == 1, "one event queued")
	ev := s.ctx.events[0]
	testing.expect_value(t, ev.pointer_kind, ui.Pointer_Kind.Pen)
	testing.expect(t, ev.pressure == 0.75 && ev.tilt_x == 15 && ev.tilt_y == -10, "ui.Event preserves pen pressure and tilt")

	// 3. shell_set_present_mode updates preference and marks live windows resized/dirty.
	entry.surface_resized = false
	entry.sched.dirty = false
	shell_set_present_mode(&s, .Immediate)
	testing.expect_value(t, s.backend.present_mode, vk_backend.Present_Mode_Preference.Immediate)
	testing.expect(t, entry.surface_resized && entry.sched.dirty, "present mode change marks live windows for swapchain recreate")
}

@(test)
test_overlay_pointer_position_persists_across_event_batches :: proc(t: ^testing.T) {
	s: Shell
	ui.init(&s.ctx)
	defer ui.destroy_context(&s.ctx)

	overlay: ui.Context
	ui.init(&overlay)
	defer ui.destroy_context(&overlay)

	// Clickable overlay box covering (0,0)-(200,200).
	ui.begin_frame(&overlay, {400, 300}, 1, 0)
	ui.column(&overlay, ui.Options{key = 0x7101, width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
	ui.box(&overlay, ui.Options{key = 0x7102, width = ui.sizing_fixed(200), height = ui.sizing_fixed(200), clickable = true})
	ui.end(&overlay)
	_ = ui.end_frame(&overlay)

	get_ctx :: proc(s: ^Shell, key: Window_Key, user: rawptr) -> ^ui.Context {
		_ = s; _ = key
		return cast(^ui.Context)user
	}
	shell_set_frame_hook(&s, Frame_Hook{
		overlay = Overlay_Hook{get_ctx = get_ctx},
		user    = &overlay,
	})
	defer shell_set_frame_hook(&s, {})

	win: pl.Window
	win.scale = 1

	// Batch 1: pointer move over the overlay routes to overlay_ctx and sends
	// the app a compositor-style pointer-leave notification only.
	append(&win.events, pl.Platform_Event{kind = .Pointer_Move, x = 100, y = 100})
	_ = translate_events(&s, &win)
	testing.expect_value(t, len(s.ctx.events), 1)
	testing.expect_value(t, s.ctx.events[0].kind, ui.Event_Kind.Pointer_Left)
	clear(&s.ctx.events)
	testing.expect_value(t, len(overlay.events), 1)
	testing.expect_value(t, overlay.events[0].kind, ui.Event_Kind.Move)
	testing.expect(t, overlay.events[0].pos.x == 100 && overlay.events[0].pos.y == 100, "move pos scaled")

	// Batch 2: press/release arrive in a later batch with no motion event in
	// the same batch. They must use the shell-tracked pointer position, not
	// the stale app Context.mouse (which was never updated while over overlay).
	append(&win.events, pl.Platform_Event{kind = .Pointer_Button, button = 0x110, pressed = true})
	append(&win.events, pl.Platform_Event{kind = .Pointer_Button, button = 0x110, pressed = false})
	_ = translate_events(&s, &win)
	defer delete(win.events)

	testing.expect_value(t, len(s.ctx.events), 0)
	testing.expect_value(t, len(overlay.events), 3)
	press := overlay.events[1]
	release := overlay.events[2]
	testing.expect_value(t, press.kind, ui.Event_Kind.Press)
	testing.expect_value(t, release.kind, ui.Event_Kind.Release)
	testing.expect(t, press.pos.x == 100 && press.pos.y == 100, "press uses persisted pointer position")
	testing.expect(t, release.pos.x == 100 && release.pos.y == 100, "release uses persisted pointer position")
}

@(test)
test_take_cross_thread_wake_drains_flag_and_display :: proc(t: ^testing.T) {
	s: Shell
	disp: pl.Display
	s.disp = &disp
	s.wake_flag = 0
	testing.expect(t, !take_cross_thread_wake(&s), "no pending wake")

	sync.atomic_store(&s.wake_flag, u32(1))
	testing.expect(t, take_cross_thread_wake(&s), "atomic wake reported")
	testing.expect_value(t, sync.atomic_load(&s.wake_flag), u32(0))
	testing.expect(t, !take_cross_thread_wake(&s), "atomic wake drained once")

	disp.woken = true
	testing.expect(t, take_cross_thread_wake(&s), "display wake reported")
	testing.expect(t, !disp.woken, "display wake consumed")
}
