package ui

import "core:testing"

@(private = "file")
scr_abs :: proc(v: f32) -> f32 {
	return v < 0 ? -v : v
}

@(private = "file")
scr_extent_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
	begin_frame(ctx, {300, 300}, 1, 0)
	panel := scroll_begin(ctx, opts, st)
	column(ctx, Options{width = sizing_fixed(120), height = sizing_fit()})
	box(ctx, Options{width = sizing_fixed(120), height = sizing_fixed(1000)})
	end(ctx)
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_scroll_measured_extent_stays_constant :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5C001, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	scr_extent_frame(&ctx, &st, opts)
	for _ in 0..<5 {
		push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 2}})
		scr_extent_frame(&ctx, &st, opts)
	}
	testing.expect(t, st.scroll_y > 0, "wheel scrolled the panel")
	testing.expect(t, scr_abs(f32(st.last_content_h) - 1000) < 0.01, "measured content height stays constant (no runaway)")
}

@(private = "file")
scr_memory_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts, model_h: Px) {
	st.content_h = model_h
	begin_frame(ctx, {300, 300}, 1, 0)
	panel := scroll_begin(ctx, opts, st)
	box(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(model_h)})
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_scroll_want_preserved_across_shrink_and_regrow :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5C002, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	scr_memory_frame(&ctx, &st, opts, 1000)
	st.scroll_y = 300
	scr_memory_frame(&ctx, &st, opts, 1000)
	testing.expect(t, st.scroll_y == 300, "offset shown within the range")
	scr_memory_frame(&ctx, &st, opts, 250)
	testing.expect(t, st.scroll_y == 50, "shown offset clamps to the shrunk range")
	testing.expect(t, st.want_y == 300, "chosen offset survives a temporary shrink")
	scr_memory_frame(&ctx, &st, opts, 1000)
	testing.expect(t, st.scroll_y == 300, "chosen offset returns when the room returns")
}

@(private = "file")
scr_axis_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
	begin_frame(ctx, {300, 300}, 1, 0)
	panel := scroll_begin(ctx, opts, st)
	box(ctx, Options{width = sizing_fixed(1000), height = sizing_fixed(1000)})
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_scroll_shift_wheel_rotates_on_two_axis_scroller :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 1000
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C003, width = sizing_fixed(200), height = sizing_fixed(200), axes = {.X, .Y}}
	scr_axis_frame(&ctx, &st, opts)
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 2}, mods = Mods_Shift})
	scr_axis_frame(&ctx, &st, opts)
	testing.expect(t, st.scroll_x == 96, "Shift+wheel scrolls horizontally")
	testing.expect(t, st.scroll_y == 0, "vertical axis untouched by rotated wheel")
}

@(private = "file")
scr_contain_frame :: proc(ctx: ^Context, inner_st, outer_st: ^Scroll_State, inner_o, outer_o: Scroll_Opts) {
	begin_frame(ctx, {300, 300}, 1, 0)
	op := scroll_begin(ctx, outer_o, outer_st)
	ip := scroll_begin(ctx, inner_o, inner_st)
	box(ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50)})
	scroll_end(ctx, inner_o, inner_st, ip)
	scroll_end(ctx, outer_o, outer_st, op)
	_ = end_frame(ctx)
}

@(test)
test_scroll_per_axis_contain_blocks_only_its_axis :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	inner_st: Scroll_State
	inner_st.content_w = 1000
	inner_st.content_h = 1000
	outer_st: Scroll_State
	outer_st.content_w = 1000
	outer_st.content_h = 1000
	inner_o := Scroll_Opts{key = 0x5C004, width = sizing_fixed(100), height = sizing_fixed(100), axes = {.X, .Y}}
	outer_o := Scroll_Opts{key = 0x5C005, width = sizing_fixed(300), height = sizing_fixed(300), axes = {.X, .Y}}
	scr_contain_frame(&ctx, &inner_st, &outer_st, inner_o, outer_o)
	scr_contain_frame(&ctx, &inner_st, &outer_st, inner_o, outer_o)
	inner_st.scroll_x = 900
	inner_st.scroll_y = 900
	inner_st.contain_x = true
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {1, 1}})
	scr_contain_frame(&ctx, &inner_st, &outer_st, inner_o, outer_o)
	testing.expect(t, inner_st.scroll_x == 900 && inner_st.scroll_y == 900, "inner at both limits unchanged")
	testing.expect(t, outer_st.scroll_x == 0, "contained X axis does not chain")
	testing.expect(t, outer_st.scroll_y == 48, "uncontained Y axis chains outward")
}

@(private = "file")
scr_thumb_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
	begin_frame(ctx, {300, 300}, 1, 0)
	panel := scroll_begin(ctx, opts, st)
	box(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(1000)})
	scrollbar_thumb(ctx, opts, st, true)
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_scrollbar_thumb_drag_and_wheel_alignment :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C006, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	thumb_key := key_from(opts.key, "scroll_thumb_v")
	scr_thumb_frame(&ctx, &st, opts)
	scr_thumb_frame(&ctx, &st, opts)
	// press inside the widened grab pad (outside the 6px thumb rect) claims it
	push_event(&ctx, Event{kind = .Press, pos = {287, 8}, button = .Left})
	scr_thumb_frame(&ctx, &st, opts)
	testing.expect(t, ctx.claimant_key == thumb_key, "widened grab pad claims the thumb")
	// move past slop: rebase (no jump), then move again to drag
	push_event(&ctx, Event{kind = .Move, pos = {287, 20}})
	scr_thumb_frame(&ctx, &st, opts)
	testing.expect(t, st.scroll_y == 0, "first drag frame rebases without jumping")
	push_event(&ctx, Event{kind = .Move, pos = {287, 40}})
	scr_thumb_frame(&ctx, &st, opts)
	testing.expect(t, scr_abs(f32(st.scroll_y) - 104.1667) < 0.5, "thumb drag maps travel through the track rate")
	// release then wheel: thumb placement follows the new scroll same-frame
	push_event(&ctx, Event{kind = .Release, pos = {287, 40}, button = .Left})
	scr_thumb_frame(&ctx, &st, opts)
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 1}})
	scr_thumb_frame(&ctx, &st, opts)
	geom, gok := thumb_geom(300, 200, 300, 200, 100, 1000, st.scroll_x, st.scroll_y, 1, true, true, false, 0)
	ti := find_node_index(&ctx, thumb_key)
	testing.expect(t, gok && ti >= 0, "thumb geometry/node present")
	if gok && ti >= 0 {
		r := cur_tree(&ctx).rects[ti]
		testing.expect(t, scr_abs(f32(r.x - geom.off.x)) < 0.01 && scr_abs(f32(r.y - geom.off.y)) < 0.01, "thumb stays aligned on wheel frames")
	}
}

@(private = "file")
Scroll_Touch_State :: struct {
	clicks: int,
}

@(private = "file")
scroll_touch_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts, ts: ^Scroll_Touch_State, now: i64) {
	begin_frame(ctx, {300, 300}, 1, now)
	panel := scroll_begin(ctx, opts, st)
	child_key := key_from(opts.key, "touch_child")
	if signal(ctx, child_key).left_clicked { ts.clicks += 1 }
	box(ctx, Options{
		key = child_key, width = sizing_fixed(200), height = sizing_fixed(60),
		bg = pack_srgb8(80, 120, 200, 255), clickable = true,
	})
	box(ctx, Options{width = sizing_fixed(200), height = sizing_fixed(940)})
	scroll_end(ctx, opts, st, panel)
	_ = end_frame(ctx)
}

@(test)
test_scroll_touch_drag_1to1_steals_child_click :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C007, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ts: Scroll_Touch_State
	scroll_touch_frame(&ctx, &st, opts, &ts, 0)
	scroll_touch_frame(&ctx, &st, opts, &ts, 16)

	// Touch press on the child, then drag up past the 8 px touch slop.
	push_event(&ctx, Event{kind = .Press, pos = {50, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 32)
	testing.expect(t, st.touch_scroll_active && !st.touch_scroll_dragging, "touch press arms scroll anchor")
	push_event(&ctx, Event{kind = .Move, pos = {50, 20}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 48)
	testing.expect(t, st.touch_scroll_dragging, "drag past slop starts scrolling")
	testing.expect(t, scr_abs(f32(st.scroll_y) - 20) < 0.01, "1:1 natural touch scroll (finger up scrolls down)")
	push_event(&ctx, Event{kind = .Release, pos = {50, 20}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 64)
	testing.expect(t, !st.touch_scroll_active && !st.touch_scroll_dragging, "release clears touch scroll")
	testing.expect(t, ts.clicks == 0, "stolen drag suppresses child click")
}

@(test)
test_scroll_touch_tap_under_slop_clicks_child :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C008, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ts: Scroll_Touch_State
	scroll_touch_frame(&ctx, &st, opts, &ts, 0)
	scroll_touch_frame(&ctx, &st, opts, &ts, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 32)
	push_event(&ctx, Event{kind = .Move, pos = {53, 43}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 40)
	testing.expect(t, !st.touch_scroll_dragging && st.scroll_y == 0, "sub-slop move does not scroll")
	push_event(&ctx, Event{kind = .Release, pos = {53, 43}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 48)
	testing.expect(t, ts.clicks == 1, "touch tap still clicks child")
	testing.expect(t, !st.touch_scroll_active, "tap clears touch anchor")
}

@(test)
test_scroll_touch_cancel_aborts_cleanly :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C009, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ts: Scroll_Touch_State
	scroll_touch_frame(&ctx, &st, opts, &ts, 0)
	scroll_touch_frame(&ctx, &st, opts, &ts, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 32)
	push_event(&ctx, Event{kind = .Move, pos = {50, 20}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 48)
	before := st.scroll_y
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	scroll_touch_frame(&ctx, &st, opts, &ts, 64)
	testing.expect(t, !st.touch_scroll_active && !st.touch_scroll_dragging, "cancel clears touch scroll")
	testing.expect(t, st.scroll_y == before, "cancel does not move scroll position")
	testing.expect(t, ts.clicks == 0, "cancel never clicks child")
}

@(test)
test_scroll_mouse_drag_does_not_touch_scroll :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C00A, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ts: Scroll_Touch_State
	scroll_touch_frame(&ctx, &st, opts, &ts, 0)
	scroll_touch_frame(&ctx, &st, opts, &ts, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 40}, button = .Left})
	scroll_touch_frame(&ctx, &st, opts, &ts, 32)
	push_event(&ctx, Event{kind = .Move, pos = {50, 20}})
	scroll_touch_frame(&ctx, &st, opts, &ts, 48)
	testing.expect(t, !st.touch_scroll_active && st.scroll_y == 0, "mouse drag is unaffected by touch scroll")
	push_event(&ctx, Event{kind = .Release, pos = {50, 20}, button = .Left})
	scroll_touch_frame(&ctx, &st, opts, &ts, 64)
	testing.expect(t, st.scroll_y == 0, "mouse release keeps scroll at zero")
}

@(private = "file")
scroll_touch_nested_frame :: proc(ctx: ^Context, inner_st, outer_st: ^Scroll_State, now: i64) {
	begin_frame(ctx, {400, 400}, 1, now)
	outer_opts := Scroll_Opts{key = 0x5C00B, width = sizing_fixed(300), height = sizing_fixed(300), axes = {.Y}}
	inner_opts := Scroll_Opts{key = 0x5C00C, width = sizing_fixed(200), height = sizing_fixed(100), axes = {.Y}}
	op := scroll_begin(ctx, outer_opts, outer_st)
	ip := scroll_begin(ctx, inner_opts, inner_st)
	box(ctx, Options{width = sizing_fixed(200), height = sizing_fixed(1000)})
	scroll_end(ctx, inner_opts, inner_st, ip)
	scroll_end(ctx, outer_opts, outer_st, op)
	_ = end_frame(ctx)
}

@(test)
test_scroll_touch_nested_contain_chains_outward :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	inner_st, outer_st: Scroll_State
	inner_st.content_h = 1000
	outer_st.content_h = 1000
	scroll_touch_nested_frame(&ctx, &inner_st, &outer_st, 0)
	scroll_touch_nested_frame(&ctx, &inner_st, &outer_st, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_nested_frame(&ctx, &inner_st, &outer_st, 32)
	push_event(&ctx, Event{kind = .Move, pos = {50, -950}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_nested_frame(&ctx, &inner_st, &outer_st, 48)
	testing.expect(t, inner_st.scroll_y == 900, "inner scrolls to its limit")
	testing.expect(t, outer_st.scroll_y == 100, "leftover touch delta chains to outer")
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	scroll_touch_nested_frame(&ctx, &inner_st, &outer_st, 64)

	// contain_y on the inner panel blocks outward chaining.
	inner2, outer2: Scroll_State
	inner2.content_h = 1000
	inner2.contain_y = true
	outer2.content_h = 1000
	scroll_touch_nested_frame(&ctx, &inner2, &outer2, 80)
	scroll_touch_nested_frame(&ctx, &inner2, &outer2, 96)
	push_event(&ctx, Event{kind = .Press, pos = {50, 50}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_nested_frame(&ctx, &inner2, &outer2, 112)
	push_event(&ctx, Event{kind = .Move, pos = {50, -950}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_nested_frame(&ctx, &inner2, &outer2, 128)
	testing.expect(t, inner2.scroll_y == 900, "inner still scrolls to limit")
	testing.expect(t, outer2.scroll_y == 0, "contain_y blocks chaining to outer")
	push_event(&ctx, Event{kind = .Pointer_Cancel})
	scroll_touch_nested_frame(&ctx, &inner2, &outer2, 144)
}

@(test)
test_scroll_touch_held_pointer_does_not_spin_frames :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C00D, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ts: Scroll_Touch_State
	scroll_touch_frame(&ctx, &st, opts, &ts, 0)
	scroll_touch_frame(&ctx, &st, opts, &ts, 16)
	push_event(&ctx, Event{kind = .Press, pos = {50, 40}, button = .Left, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 32)
	push_event(&ctx, Event{kind = .Move, pos = {50, 20}, pointer_kind = .Touch, pointer_id = 1})
	scroll_touch_frame(&ctx, &st, opts, &ts, 48)
	testing.expect(t, st.scroll_y == 20 && ctx.wake_at_ms == 48, "scroll change wakes one settle frame")
	// Finger held still: the settle frame must not re-wake forever.
	scroll_touch_frame(&ctx, &st, opts, &ts, 64)
	testing.expect(t, st.scroll_y == 20, "held pointer keeps scroll offset")
	testing.expect(t, ctx.wake_at_ms == -1, "settle frame returns to idle while pointer held")
}

@(private = "file")
scroll_resize_frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts, w, h: Px) {
	begin_frame(ctx, {w, h}, 1, 0)
	column(ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	panel := scroll_begin(ctx, opts, st)
	box(ctx, Options{width = sizing_fixed(100), height = sizing_fixed(1000)})
	scrollbar_thumb(ctx, opts, st, true)
	scroll_end(ctx, opts, st, panel)
	end(ctx)
	_ = end_frame(ctx)
}

@(test)
test_scroll_thumb_follows_resize_same_frame :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C00E, width = sizing_fill(1), height = sizing_fill(1), axes = {.Y}}
	thumb_key := key_from(opts.key, "scroll_thumb_v")
	scroll_resize_frame(&ctx, &st, opts, 300, 500)
	scroll_resize_frame(&ctx, &st, opts, 700, 300)
	geom, gok := thumb_geom(700, 300, 700, 300, 100, 1000, 0, 0, 1, true, true, false, 0)
	ti := find_node_index(&ctx, thumb_key)
	testing.expect(t, gok && ti >= 0, "thumb geometry/node present after resize")
	if gok && ti >= 0 {
		r := cur_tree(&ctx).rects[ti]
		testing.expect(t, scr_abs(f32(r.x - geom.off.x)) < 0.01 && scr_abs(f32(r.y - geom.off.y)) < 0.01,
			"thumb placed from solved panel extent on first resized frame")
		testing.expect(t, scr_abs(f32(r.w - geom.thick)) < 0.01 && scr_abs(f32(r.h - geom.len)) < 0.01,
			"thumb size follows solved viewport on first resized frame")
		testing.expect(t, scr_abs(f32((r.x + r.w) - (geom.off.x + geom.thick))) < 0.01, "thumb flush with new right edge")
	}
}

@(test)
test_scroll_offset_reclamps_to_solved_viewport_same_frame :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 100
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5C00F, width = sizing_fill(1), height = sizing_fill(1), axes = {.Y}}
	scroll_resize_frame(&ctx, &st, opts, 300, 500)
	st.scroll_y = 500
	st.want_y = 500
	st.held_y = 500
	scroll_resize_frame(&ctx, &st, opts, 300, 500)
	testing.expect(t, st.scroll_y == 500, "offset at old max")
	// Growing the viewport shrinks max scroll to 1000 - 700 = 300; the
	// first resized frame must clamp and shift the wrapper same-frame.
	scroll_resize_frame(&ctx, &st, opts, 300, 700)
	testing.expect(t, st.scroll_y == 300, "shown offset clamps to solved viewport")
	testing.expect(t, st.want_y == 500, "chosen offset survives temporary viewport growth")
	ti := find_node_index(&ctx, opts.key)
	if testing.expect(t, ti >= 0, "panel present") {
		wrap := cur_tree(&ctx).nodes[ti].first
		if testing.expect(t, wrap >= 0, "wrapper present") {
			r := cur_tree(&ctx).rects[wrap]
			pr := cur_tree(&ctx).rects[ti]
			testing.expect(t, scr_abs(f32(r.y - (pr.y - 300))) < 0.01, "wrapper shifted to clamped offset same-frame")
		}
	}
}

@(test)
test_scroll_y_gutter0_fill_child_not_collapsed :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5A3001, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}, gutter = 0}
	CHILD :: u64(0x5A3002)

	begin_frame(&ctx, {400, 300}, 1, 0)
	p := scroll_begin(&ctx, opts, &st)
	box(&ctx, {key = CHILD, width = sizing_fill(1), height = sizing_fixed(40)})
	scroll_end(&ctx, opts, &st, p)
	_ = end_frame(&ctx)

	ci := find_node_index(&ctx, CHILD)
	testing.expectf(tst, cur_tree(&ctx).sizes[ci].x == 300, "expected fill child width 300, got %v", cur_tree(&ctx).sizes[ci].x)
}

@(test)
test_scroll_y_gutter_frame1_inner_width :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5A3011, width = sizing_fill(1), height = sizing_fixed(200), axes = {.Y}, gutter = 12}
	CHILD :: u64(0x5A3012)

	begin_frame(&ctx, {300, 200}, 1, 0)
	row(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	p := scroll_begin(&ctx, opts, &st)
	box(&ctx, {key = CHILD, width = sizing_fill(1), height = sizing_fixed(40)})
	scroll_end(&ctx, opts, &st, p)
	end(&ctx)
	_ = end_frame(&ctx)

	ci := find_node_index(&ctx, CHILD)
	testing.expectf(tst, cur_tree(&ctx).sizes[ci].x == 288, "expected guttered fill child width 288 on frame 1, got %v", cur_tree(&ctx).sizes[ci].x)
}

@(test)
test_scroll_shift_wheel_preserves_ev_delta_on_decline :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 500
	st.scroll_x = 300 // at max (500 - 200)
	st.want_x = 300
	st.held_x = 300
	opts := Scroll_Opts{key = 0x5A3021, width = sizing_fixed(200), height = sizing_fixed(200), axes = {.X, .Y}}

	frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
		begin_frame(ctx, {300, 300}, 1, 0)
		p := scroll_begin(ctx, opts, st)
		box(ctx, {width = sizing_fixed(500), height = sizing_fixed(500)})
		scroll_end(ctx, opts, st, p)
		_ = end_frame(ctx)
	}
	frame(&ctx, &st, opts)
	// leave 100 px room to scroll X so it partially consumes (100/48 = 2.083 lines) out of 5 lines
	st.scroll_x = 200
	st.want_x = 200
	st.held_x = 200
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 5}, mods = Mods_Shift})
	frame(&ctx, &st, opts)
	// Look at the event remaining delta: it must not have been overwritten with rotated dx!
	testing.expect(tst, len(ctx.events) == 1)
	if len(ctx.events) == 1 {
		ev := ctx.events[0]
		testing.expectf(tst, ev.delta.x == 0 && ev.delta.y > 0, "expected unrotated remainder in delta.y (dx=0, dy>0), got (%v, %v)", ev.delta.x, ev.delta.y)
	}
}
