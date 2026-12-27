package widgets

import "core:log"
import "core:mem"
import "core:testing"
import ui "chiib:ui"

@(test)
test_structured_log_filtering_and_detail :: proc(tst: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.init(&ctx)
	ctx.measure_proc = mock_measure
	defer ui.destroy_context(&ctx)

	lv_st: Log_View_State
	log_view_state_init(&lv_st)
	defer log_view_state_destroy(&lv_st)

	flt: Log_Filter_State
	log_filter_state_init(&flt)
	defer log_filter_state_destroy(&flt)

	lines: [dynamic]Log_Line
	defer delete(lines)
	append(&lines,
		Log_Line{text = "legacy plain line"}, // has_level = false -> always passes severity filter
		Log_Line{text = "boot ok", has_level = true, level = .Info, tag = "shell"},
		Log_Line{text = "slow frame", has_level = true, level = .Warning, tag = "vulkan", detail = "frame_ms=22.4\npass=render"},
		Log_Line{text = "http 500", has_level = true, level = .Error, tag = "http", detail = "GET /api/orders -> 500"},
		Log_Line{text = "fatal crash", has_level = true, level = .Fatal, tag = "http"},
	)

	// Hide Warning and Debug: legacy line, Info, Error, Fatal remain.
	flt.hidden_levels = {.Warning, .Debug}
	flt.filter_gen += 1
	log_filter_sync(&flt, lines[:])
	testing.expect_value(tst, len(flt.visible), 4)
	testing.expect_value(tst, flt.visible[0], i32(0)) // legacy passed
	testing.expect_value(tst, flt.visible[1], i32(1))
	testing.expect_value(tst, flt.visible[2], i32(3))
	testing.expect_value(tst, flt.visible[3], i32(4))

	// Incremental append: only scans new lines without clearing.
	append(&lines, Log_Line{text = "http 200", has_level = true, level = .Info, tag = "http"})
	log_filter_sync(&flt, lines[:])
	testing.expect_value(tst, len(flt.visible), 5)
	testing.expect_value(tst, flt.visible[4], i32(5))

	// Tag filter AND search filter.
	flt.tag_filter = "http"
	clear(&flt.search.text)
	append(&flt.search.text, "500")
	flt.filter_gen += 1
	log_filter_sync(&flt, lines[:])
	testing.expect_value(tst, len(flt.visible), 1)
	testing.expect_value(tst, flt.visible[0], i32(3))

	// Detail visibility & rendering.
	lv_st.selected = 3
	flt.detail_open = true
	testing.expect(tst, log_detail_visible(&lv_st, &flt, lines[:]), "detail visible for line with detail")

	tags := [?]string{"shell", "vulkan", "http"}
	for f in 0 ..< 4 {
		ui.begin_frame(&ctx, {480, 400}, 1, i64(f * 16))
		ui.column(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(400)})
		_ = log_filter_bar(&ctx, 0x106F001, &flt, Log_Filter_Opts{tags = tags[:], show_search = true})
		_ = log_view(&ctx, 0x106F002, &lv_st, lines[:], true, {}, {}, &flt)
		_ = log_detail_pane(&ctx, 0x106F003, &lv_st, &flt, lines[:])
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
	}

	// Steady-state zero allocs.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	ui.begin_frame(&ctx, {480, 400}, 1, 80)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(400)})
	_ = log_filter_bar(&ctx, 0x106F001, &flt, Log_Filter_Opts{tags = tags[:], show_search = true})
	_ = log_view(&ctx, 0x106F002, &lv_st, lines[:], true, {}, {}, &flt)
	_ = log_detail_pane(&ctx, 0x106F003, &lv_st, &flt, lines[:])
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "log filter+view+detail steady allocs %d", track.total_allocation_count)
}

@(test)
test_flame_graph_interaction_and_zero_alloc :: proc(tst: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.init(&ctx)
	ctx.measure_proc = mock_measure
	defer ui.destroy_context(&ctx)

	// Build a synthetic Frame_Tree with profile spans directly (works in both CHIIB_INSPECT modes).
	prof_tree: ui.Frame_Tree
	defer {
		delete(prof_tree.text_bytes)
		delete(prof_tree.profile_spans)
	}
	append(&prof_tree.text_bytes, "build")
	append(&prof_tree.text_bytes, "parse")
	append(&prof_tree.profile_spans,
		ui.Profile_Span{parent = -1, depth = 0, pass = .Build, name_off = 0, name_len = 5, start_us = 0, dur_us = 1000},
		ui.Profile_Span{parent = 0, depth = 1, pass = .User, name_off = 5, name_len = 5, start_us = 200, dur_us = 400},
	)

	st: Flame_Graph_State
	sel: i32 = -1
	FG_KEY :: u64(0xF1A30001)

	for f in 0 ..< 3 {
		ui.begin_frame(&ctx, {400, 120}, 1, i64(f * 16))
		_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
		_ = ui.end_frame(&ctx)
	}

	// Click on child span ("parse" at depth 1, x around 20..60% of 400 -> x=160, y=18+6+25+10=59).
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {160, 59}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {160, 59}, button = .Left})
	ui.begin_frame(&ctx, {400, 120}, 1, 64)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {160, 59}, button = .Left})
	ui.begin_frame(&ctx, {400, 120}, 1, 80)
	out := flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	testing.expect_value(tst, out.hover_span, i32(1))
	testing.expect_value(tst, sel, i32(1))
	testing.expect_value(tst, out.zoom_span, i32(1))
	testing.expect(tst, out.zoom_lo_us == 200 && out.zoom_hi_us == 600, "zoomed to clicked child span")

	// Esc resets zoom first while keeping selection.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	ui.begin_frame(&ctx, {400, 120}, 1, 96)
	out2 := flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	testing.expect_value(tst, out2.zoom_span, i32(-1))
	testing.expect_value(tst, sel, i32(1))

	// Steady-state zero heap allocations.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	ui.begin_frame(&ctx, {400, 120}, 1, 112)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "flame_graph steady allocs %d", track.total_allocation_count)
}

@(test)
test_flame_graph_smooth_pan_minimap_and_wheel :: proc(tst: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	ui.init(&ctx)
	ctx.measure_proc = mock_measure
	defer ui.destroy_context(&ctx)

	prof_tree: ui.Frame_Tree
	defer {
		delete(prof_tree.text_bytes)
		delete(prof_tree.profile_spans)
	}
	append(&prof_tree.text_bytes, "frame")
	append(&prof_tree.text_bytes, "work")
	append(&prof_tree.profile_spans,
		ui.Profile_Span{parent = -1, depth = 0, pass = .Build, name_off = 0, name_len = 5, start_us = 0, dur_us = 10000},
		ui.Profile_Span{parent = 0, depth = 1, pass = .User, name_off = 5, name_len = 4, start_us = 2000, dur_us = 3000},
	)

	st: Flame_Graph_State
	sel: i32 = -1
	FG_KEY :: u64(0xF1A30002)

	// Ideal height for 2 rows is compact (no 400px empty rectangle).
	ideal_h := flame_graph_ideal_height(&ctx, &prof_tree, &st)
	testing.expectf(tst, ideal_h >= 70 && ideal_h <= 110, "compact ideal height for 2 rows: %.1f", f32(ideal_h))

	for f in 0 ..< 3 {
		ui.begin_frame(&ctx, {400, 140}, 1, i64(f * 16))
		_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
		_ = ui.end_frame(&ctx)
	}

	// Trackpad pixel wheel zoom in at center (x=200): small pixel delta produces proportional zoom, not huge jump.
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {200, 60}})
	ui.push_event(&ctx, ui.Event{kind = .Wheel, pos = {200, 60}, delta = {0, -96}, wheel_pixels = true})
	ui.begin_frame(&ctx, {400, 140}, 1, 64)
	out_z := flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	span_after_z := out_z.zoom_hi_us - out_z.zoom_lo_us
	testing.expect(tst, out_z.zoom_changed && span_after_z > 5000 && span_after_z < 8500, "proportional pixel-wheel zoom")

	// Settle one frame so minimap appears, then drag-pan on canvas: cursor stays .Grabbing and hover is suppressed.
	ui.begin_frame(&ctx, {400, 140}, 1, 80)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	lo_before := st.zoom_lo_us
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {200, 80}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {200, 80}, button = .Left})
	ui.begin_frame(&ctx, {400, 140}, 1, 96)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	// Cross drag slop (x=200 -> 206) then pan right to x=246 (moves viewport left -> dom_lo decreases).
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {206, 80}})
	ui.begin_frame(&ctx, {400, 140}, 1, 112)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {246, 80}})
	ui.begin_frame(&ctx, {400, 140}, 1, 128)
	out_pan := flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	testing.expect(tst, out_pan.zoom_lo_us < lo_before - 100, "drag-panning shifts domain smoothly")
	testing.expect_value(tst, out_pan.hover_span, i32(-1))
	testing.expect_value(tst, ctx.cursor_shape, ui.Cursor_Shape.Grabbing)

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {246, 80}, button = .Left})
	ui.begin_frame(&ctx, {400, 140}, 1, 144)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	// Minimap direct click-to-jump at far right (x=360, y=10) immediately moves viewport right (0px deadzone).
	lo_pre_mm := st.zoom_lo_us
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {360, 10}})
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {360, 10}, button = .Left})
	ui.begin_frame(&ctx, {400, 140}, 1, 160)
	out_mm := flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	testing.expect(tst, out_mm.zoom_lo_us > lo_pre_mm + 500, "minimap click jumps viewport immediately")

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {360, 10}, button = .Left})
	ui.begin_frame(&ctx, {400, 140}, 1, 176)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)

	// Steady-state zero heap allocations while zoomed (minimap active).
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	ui.begin_frame(&ctx, {400, 140}, 1, 192)
	_ = flame_graph(&ctx, FG_KEY, &st, &prof_tree, &sel)
	_ = ui.end_frame(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "zoomed flame_graph steady allocs %d", track.total_allocation_count)
}
