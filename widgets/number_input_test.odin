package widgets

import "core:mem"
import "core:testing"
import ui "chiib:ui"

@(test)
test_fixed_format_and_parse :: proc(t: ^testing.T) {
	buf: [64]u8
	testing.expect_value(t, fixed_format(buf[:], 0, 0), "0")
	testing.expect_value(t, fixed_format(buf[:], 42, 0), "42")
	testing.expect_value(t, fixed_format(buf[:], -42, 0), "-42")
	testing.expect_value(t, fixed_format(buf[:], 5, 2), "0.05")
	testing.expect_value(t, fixed_format(buf[:], -5, 2), "-0.05")
	testing.expect_value(t, fixed_format(buf[:], 1250, 2), "12.50")
	testing.expect_value(t, fixed_format(buf[:], -100, 2), "-1.00")

	v, ok := fixed_parse("12.5", 2)
	testing.expect(t, ok && v == 1250, "parse 12.5 -> 1250")
	v, ok = fixed_parse("  -0.05  ", 2)
	testing.expect(t, ok && v == -5, "parse -0.05 -> -5")
	v, ok = fixed_parse("1.236", 2)
	testing.expect(t, ok && v == 124, "parse rounds half-up at extra decimal")
	v, ok = fixed_parse("42", 0)
	testing.expect(t, ok && v == 42, "parse integer")
	_, ok = fixed_parse("", 2)
	testing.expect(t, !ok, "reject empty string")
	_, ok = fixed_parse("12.3.4", 2)
	testing.expect(t, !ok, "reject malformed decimal")
	_, ok = fixed_parse("abc", 2)
	testing.expect(t, !ok, "reject non-numeric")
}

@(test)
test_number_input_magnetic_latch_and_bypass :: proc(t: ^testing.T) {
	opts := Number_Input_Opts{
		decimals            = 2,
		speed               = 1.0,
		latch_step          = 100,
		latch_origin        = 0,
		latch_resistance_dp = 12.0,
	}
	st: Number_Input_State

	v := number_input_apply_delta(50, &st, 30, opts)
	testing.expect_value(t, v, i64(80))
	testing.expect(t, !st.latched, "linear before latch point")

	v = number_input_apply_delta(v, &st, 25, opts)
	testing.expect_value(t, v, i64(100))
	testing.expect(t, st.latched, "caught at 1.00")

	v = number_input_apply_delta(v, &st, 6, opts)
	testing.expect_value(t, v, i64(100))
	testing.expect(t, st.latched, "held while below resistance")

	v = number_input_apply_delta(v, &st, 4, opts)
	testing.expect_value(t, v, i64(103))
	testing.expect(t, !st.latched, "unlatched cleanly after exceeding resistance")

	v = number_input_apply_delta(v, &st, -2, opts)
	testing.expect_value(t, v, i64(101))
	testing.expect(t, !st.latched, "smooth returning toward latch")

	v = number_input_apply_delta(v, &st, -5, opts)
	testing.expect_value(t, v, i64(100))
	testing.expect(t, st.latched, "re-caught at 1.00 moving left")

	v = number_input_apply_delta(v, &st, -10, opts)
	testing.expect_value(t, v, i64(98))
	testing.expect(t, !st.latched, "unlatched left cleanly")

	v = number_input_apply_delta(v, &st, 10, opts, bypass_latch = true)
	testing.expect_value(t, v, i64(108))
	testing.expect(t, !st.latched, "bypass disables latch")
}

@(test)
test_number_input_pointer_lock_opt_in_and_edit :: proc(t: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	KEY :: u64(0xD8A60001)
	opts := Number_Input_Opts{
		decimals            = 2,
		has_min             = true,
		min_val             = 0,
		has_max             = true,
		max_val             = 500,
		speed               = 1.0,
		pointer_lock        = true,
		latch_step          = 100,
		latch_resistance_dp = 10.0,
		show_fill           = true,
	}
	val: i64 = 95
	st: Number_Input_State
	defer number_input_state_destroy(&st)

	// Frame 1: lay out widget.
	ui.begin_frame(&ctx, {240, 60}, 1, 0)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	_ = ui.end_frame(&ctx)

	// Frame 2: press and drag past slop -> requests pointer lock when opted in.
	ui.push_event(&ctx, ui.Event{kind = .Press, button = .Left, pos = {50, 14}})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {70, 14}})
	ui.begin_frame(&ctx, {240, 60}, 1, 16)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, ctx.pointer_lock_requested, "opt-in pointer_lock requests lock on drag")
	_ = ui.end_frame(&ctx)

	// Frame 3: locked relative delta (+8 dp crosses 1.00 and latches).
	ctx.pointer_locked = true
	ui.push_event(&ctx, ui.Event{kind = .Relative_Move, delta = {8, 0}})
	ui.begin_frame(&ctx, {240, 60}, 1, 32)
	changed := number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, changed, "relative delta updated value")
	testing.expect_value(t, val, i64(100))
	testing.expect(t, st.latched, "latched at 1.00 during locked drag")
	_ = ui.end_frame(&ctx)

	// Frame 4: release drag -> pointer lock no longer requested.
	ctx.pointer_locked = false
	ui.push_event(&ctx, ui.Event{kind = .Release, button = .Left, pos = {70, 14}})
	ui.begin_frame(&ctx, {240, 60}, 1, 48)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, !ctx.pointer_lock_requested, "release stops requesting pointer lock")
	_ = ui.end_frame(&ctx)

	// Frame 5: plain click enters inline edit mode.
	ui.push_event(&ctx, ui.Event{kind = .Press, button = .Left, pos = {50, 14}})
	ui.push_event(&ctx, ui.Event{kind = .Release, button = .Left, pos = {50, 14}})
	ui.begin_frame(&ctx, {240, 60}, 1, 64)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, st.editing, "plain click opens inline text edit")
	_ = ui.end_frame(&ctx)

	// Frame 6: type "2.5" and press Enter -> parses & commits 250.
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "2.5"})
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	ui.begin_frame(&ctx, {240, 60}, 1, 80)
	changed = number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, changed && val == 250, "inline text submit updates fixed-point value")
	testing.expect(t, !st.editing, "submit exits inline edit mode")
	_ = ui.end_frame(&ctx)
}

@(test)
test_number_input_pointer_lock_default_off_and_custom_slots :: proc(t: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	Slot_Log :: struct {
		left_called:  int,
		right_called: int,
	}
	slog: Slot_Log
	KEY :: u64(0xD8A60003)
	opts := Number_Input_Opts{
		decimals = 1,
		left_slot = proc(ctx: ^ui.Context, user: rawptr) {
			(cast(^Slot_Log)user).left_called += 1
			ui.label(ctx, "L")
		},
		right_slot = proc(ctx: ^ui.Context, user: rawptr) {
			(cast(^Slot_Log)user).right_called += 1
			ui.label(ctx, "R")
		},
		user = &slog,
	}
	val: i64 = 10
	st: Number_Input_State
	defer number_input_state_destroy(&st)

	ui.begin_frame(&ctx, {240, 60}, 1, 0)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	_ = ui.end_frame(&ctx)
	testing.expect(t, slog.left_called == 1 && slog.right_called == 1, "custom left/right slots invoked")

	// Drag with default pointer_lock == false -> does NOT request pointer lock.
	ui.push_event(&ctx, ui.Event{kind = .Press, button = .Left, pos = {50, 14}})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {70, 14}})
	ui.begin_frame(&ctx, {240, 60}, 1, 16)
	_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
	testing.expect(t, !ctx.pointer_lock_requested, "pointer_lock is opt-in (off by default)")
	_ = ui.end_frame(&ctx)
}

@(test)
test_number_input_zero_alloc_steady_state :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	ctx: ui.Context
	ui.init(&ctx, alloc)
	ctx.measure_proc = mock_measure
	defer ui.destroy_context(&ctx)

	KEY :: u64(0xD8A60002)
	opts := Number_Input_Opts{decimals = 2, has_min = true, min_val = 0, has_max = true, max_val = 1000, show_fill = true}
	val: i64 = 250
	st: Number_Input_State
	defer number_input_state_destroy(&st)

	for f in 0..<2 {
		ui.begin_frame(&ctx, {240, 60}, 1, i64(f * 16))
		_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
		_ = ui.end_frame(&ctx)
	}
	before := track.total_allocation_count
	for f in 2..<6 {
		ui.begin_frame(&ctx, {240, 60}, 1, i64(f * 16))
		_ = number_input_fixed(&ctx, KEY, &val, &st, opts)
		_ = ui.end_frame(&ctx)
	}
	testing.expect(t, track.total_allocation_count == before, "number_input steady state allocates 0 times")
}

@(test)
test_number_input_custom_style_with_zero_height_preserved :: proc(t: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.init(&ctx)
	ctx.measure_proc = mock_measure
	defer ui.destroy_context(&ctx)

	KEY :: u64(0xD8A60003)
	custom_bg := ui.pack_srgb8(77, 88, 99, 255)
	val: i64 = 100
	st: Number_Input_State
	defer number_input_state_destroy(&st)

	ui.begin_frame(&ctx, {240, 60}, 1, 0)
	sty := number_input_style_default(&ctx)
	sty.bg = custom_bg
	sty.height = 0
	_ = number_input_fixed(&ctx, KEY, &val, &st, {}, sty)
	_ = ui.end_frame(&ctx)

	idx := -1
	tt := ui.cur_tree(&ctx)
	for i in 0..<len(tt.nodes) {
		if tt.nodes[i].key == KEY { idx = i; break }
	}
	testing.expect(t, idx >= 0, "number_input node declared")
	if idx >= 0 {
		testing.expect(t, tt.bgs[idx] == custom_bg, "custom style preserved even when height == 0")
	}
}

@(test)
test_number_input_step_and_clamp :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	NI :: u64(0x110B01)
	val: f64 = 9.0
	st: Number_Input_State
	defer number_input_state_destroy(&st)
	opts := Number_Input_Opts{
		has_min  = true,
		min_val  = 0,
		has_max  = true,
		max_val  = 100, // 10.0
		step     = 20,  // 2.0
		decimals = 1,
	}

	frame :: proc(ctx: ^ui.Context, val: ^f64, st: ^Number_Input_State, opts: Number_Input_Opts, now: i64) -> bool {
		ui.begin_frame(ctx, {240, 80}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(240), height = ui.sizing_fixed(80)})
		ch := number_input(ctx, NI, val, st, opts)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return ch
	}

	_ = frame(&ctx, &val, &st, opts, 0)
	ctx.focus_id_prev = NI
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Up})
	testing.expect(t, frame(&ctx, &val, &st, opts, 16), "Up arrow changed value")
	testing.expect_value(t, val, f64(10.0))

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	testing.expect(t, frame(&ctx, &val, &st, opts, 32), "Down arrow changed value")
	testing.expect_value(t, val, f64(8.0))
}
