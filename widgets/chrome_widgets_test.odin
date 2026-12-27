package widgets

import "core:testing"
import ui "chiib:ui"
import r "chiib:render"

@(private = "file")
dummy_icon_draw :: proc(dl: ^ui.Draw_List, box: ui.Rect, col: r.Color, user: rawptr) {
	_ = user
	ui.dl_rect(dl, box, col, {})
}

@(test)
test_icon_button_segmented_control_and_kv_row :: proc(tst: ^testing.T) {
	ctx := ui.new_test_context()
	defer ui.destroy_context(&ctx)

	sel: i32 = 0
	items := [3]Segmented_Item{
		{label = "All", count = 5},
		{label = "2xx", dot_color = ui.pack_srgb8(52, 211, 153, 255), count = 3},
		{label = "Err", dot_color = ui.pack_srgb8(248, 113, 113, 255), count = 2},
	}

	// Frame 1: lay out icon_button, segmented_control, kv_row, settings_row_label.
	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	if ui.column_scope(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = 6}) {
		_ = icon_button(&ctx, 0x9001, dummy_icon_draw, nil, "Settings", {active = true})
		_ = segmented_control(&ctx, 0x9002, items[:], &sel)
		if ui.selection_area_scope(&ctx, ui.Options{key = 0x9003, width = ui.sizing_fill(1), height = ui.sizing_fit()}) {
			if ui.column_scope(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit()}) {
				kv_row(&ctx, 0x9004, "Content-Type", "application/json")
			}
		}
		settings_row_label(&ctx, "Retain details", "Store request headers and bodies")
	}
	_ = ui.end_frame(&ctx)

	// Frame 2: swap cur->prev so last_rect has Frame 1's rects.
	ui.begin_frame(&ctx, {480, 320}, 1, 16)
	seg1_rc, ok := ui.last_rect(&ctx, ui.key_from_i(0x9002, "seg", 1))
	testing.expect(tst, ok, "segmented item rect recorded")
	cx := seg1_rc.x + seg1_rc.w * 0.5
	cy := seg1_rc.y + seg1_rc.h * 0.5
	if ui.column_scope(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = 6}) {
		_ = icon_button(&ctx, 0x9001, dummy_icon_draw, nil, "Settings", {active = true})
		_ = segmented_control(&ctx, 0x9002, items[:], &sel)
	}
	_ = ui.end_frame(&ctx)

	// Frame 3: push click on second segmented item ("2xx") before begin_frame.
	ui.push_event(&ctx, {kind = .Move, pos = {cx, cy}})
	ui.push_event(&ctx, {kind = .Press, pos = {cx, cy}, button = .Left})
	ui.push_event(&ctx, {kind = .Release, pos = {cx, cy}, button = .Left})
	ui.begin_frame(&ctx, {480, 320}, 1, 32)
	changed := false
	if ui.column_scope(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = 6}) {
		_ = icon_button(&ctx, 0x9001, dummy_icon_draw, nil, "Settings", {active = true})
		changed = segmented_control(&ctx, 0x9002, items[:], &sel)
	}
	_ = ui.end_frame(&ctx)

	testing.expect(tst, changed, "segmented_control reported change")
	testing.expect_value(tst, sel, i32(1))
}

@(test)
test_tree_rich_draw_content :: proc(tst: ^testing.T) {
	ctx := ui.new_test_context()
	defer ui.destroy_context(&ctx)

	called := 0
	custom_content :: proc(ctx: ^ui.Context, selected: bool, hovered: bool, user: rawptr) {
		_ = selected; _ = hovered
		c := cast(^int)user
		c^ += 1
		_ = ui.label(ctx, "custom_row", ui.Options{width = ui.sizing_fill(1), wrap = .None, no_select = true, hit = .Ignore})
	}

	st: Tree_State
	defer tree_state_destroy(&st)
	views := [1]Tree_Node_View{
		{id = 1, depth = 0, label = "root", selected = true, draw_content = custom_content, content_user = &called},
	}

	ui.begin_frame(&ctx, {400, 240}, 1, 0)
	_ = tree(&ctx, 0x9100, &st, views[:])
	_ = ui.end_frame(&ctx)

	testing.expect(tst, called > 0, "custom draw_content proc invoked for visible tree row")
}

@(test)
test_multi_select_picker_and_multi_tag_log_filtering :: proc(tst: ^testing.T) {
	ctx := ui.new_test_context()
	defer ui.destroy_context(&ctx)

	st: Multi_Select_State
	defer multi_select_state_destroy(&st)
	sel := make([dynamic]string)
	defer delete(sel)

	opts := [3]Multi_Select_Option{
		{label = "http", color = ui.pack_srgb8(90, 165, 255, 255)},
		{label = "ws",   color = ui.pack_srgb8(52, 211, 153, 255)},
		{label = "hot",  color = ui.pack_srgb8(251, 191, 36, 255)},
	}
	MS_KEY :: u64(0x9200)

	// Open popover programmatically and verify multi-select toggle + quick-clear.
	st.open = true
	for f in 0 ..< 2 {
		ui.begin_frame(&ctx, {480, 320}, 1, i64(f * 16))
		_ = multi_select(&ctx, MS_KEY, &st, opts[:], &sel, {all_label = "All sources"})
		_ = ui.end_frame(&ctx)
	}

	// Click option 0 ("http").
	pop_k := ui.key_from(MS_KEY, "pop")
	opt0_rc, ok0 := ui.last_rect(&ctx, ui.key_from_i(pop_k, "opt", 0))
	testing.expect(tst, ok0, "option 0 rect exists in open popover")
	ui.push_event(&ctx, {kind = .Move, pos = {opt0_rc.x + 10, opt0_rc.y + 10}})
	ui.push_event(&ctx, {kind = .Press, pos = {opt0_rc.x + 10, opt0_rc.y + 10}, button = .Left})
	ui.push_event(&ctx, {kind = .Release, pos = {opt0_rc.x + 10, opt0_rc.y + 10}, button = .Left})
	ui.begin_frame(&ctx, {480, 320}, 1, 32)
	c1 := multi_select(&ctx, MS_KEY, &st, opts[:], &sel, {all_label = "All sources"})
	_ = ui.end_frame(&ctx)
	testing.expect(tst, c1, "clicking option 0 changed selection")
	testing.expect_value(tst, len(sel), 1)
	testing.expect_value(tst, sel[0], "http")

	// Verify popup is placed below the trigger (not overlapping) when space allows,
	// and automatically lifts above higher-layer enclosing containers (e.g. Modal).
	ui.begin_frame(&ctx, {480, 320}, 1, 48)
	parent_node: i32
	if ui.column_scope(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320), layer = .Modal}) {
		parent_node = ctx.open[len(ctx.open) - 1]
		_ = multi_select(&ctx, MS_KEY, &st, opts[:], &sel, {all_label = "All sources"})
	}
	_ = ui.end_frame(&ctx)
	trig_idx, trig_ok := ui.lookup_cur(&ctx, MS_KEY)
	pop_idx, pop_ok := ui.lookup_cur(&ctx, pop_k)
	testing.expect(tst, trig_ok && pop_ok, "multi_select trigger and popup declared")
	if trig_ok && pop_ok {
		tr := ui.cur_tree(&ctx)
		pop_z := tr.zs[pop_idx]
		par_z := tr.zs[parent_node]
		testing.expectf(tst, pop_z > par_z && pop_z < ui.layer_z(.Tooltip), "popup z (%d) must auto-lift above Modal (%d) and below Tooltip", pop_z, par_z)
		trig_rc := tr.rects[trig_idx]
		pop_rc := tr.rects[pop_idx]
		testing.expectf(tst, pop_rc.y >= trig_rc.y + trig_rc.h, "popup y (%.1f) must be below trigger bottom (%.1f)", f32(pop_rc.y), f32(trig_rc.y + trig_rc.h))
	}

	// Verify partial style override merges non-zero fields over defaults without zeroing the rest.
	def_modal := modal_style_default(&ctx)
	partial_modal := merge_style(Modal_Style{card_w = ui.dp(&ctx, 512)}, def_modal)
	testing.expect_value(tst, partial_modal.card_w, ui.dp(&ctx, 512))
	testing.expect_value(tst, partial_modal.body_bg, def_modal.body_bg)
	testing.expect_value(tst, partial_modal.scrim, def_modal.scrim)
	testing.expect_value(tst, partial_modal.body_radius, def_modal.body_radius)

	// Multi-select option 2 ("hot") as well, and verify OR filtering in Log_Filter_State.
	append(&sel, "hot")
	flt: Log_Filter_State
	log_filter_state_init(&flt)
	defer log_filter_state_destroy(&flt)
	for s in sel { append(&flt.tag_filters, s) }
	flt.filter_gen += 1

	lines := [3]Log_Line{
		{text = "req ok", tag = "http"},
		{text = "ws ping", tag = "ws"},
		{text = "reloaded", tag = "hot"},
	}
	log_filter_sync(&flt, lines[:])
	testing.expect_value(tst, len(flt.visible), 2)
	testing.expect_value(tst, flt.visible[0], i32(0))
	testing.expect_value(tst, flt.visible[1], i32(2))
}

@(test)
test_log_view_click_expand_and_collapse :: proc(tst: ^testing.T) {
	ctx := ui.new_test_context()
	defer ui.destroy_context(&ctx)

	st: Log_View_State
	log_view_state_init(&st)
	defer log_view_state_destroy(&st)

	lines := [2]Log_Line{
		{text = "line one\nline two\nline three", tag = "http"},
		{text = "short ok", tag = "ws"},
	}
	LV_KEY :: u64(0x9300)

	// Frames 1-2: collapsed to 1 line by default.
	for f in 0 ..< 2 {
		ui.begin_frame(&ctx, {360, 200}, 1, i64(f * 16))
		_ = log_view(&ctx, LV_KEY, &st, lines[:])
		_ = ui.end_frame(&ctx)
	}
	rk0 := ui.vlist_row_key(&st.vlist, 1)
	rc_col, ok0 := ui.last_rect(&ctx, rk0)
	testing.expect(tst, ok0, "row 0 rect recorded")
	testing.expect(tst, !log_row_is_expanded(&st, 0), "row 0 starts collapsed")

	// Click row 0 -> expands to multiple lines.
	cx := rc_col.x + 12
	cy := rc_col.y + rc_col.h * 0.5
	ui.push_event(&ctx, {kind = .Move, pos = {cx, cy}})
	ui.push_event(&ctx, {kind = .Press, pos = {cx, cy}, button = .Left})
	ui.push_event(&ctx, {kind = .Release, pos = {cx, cy}, button = .Left})
	ui.begin_frame(&ctx, {360, 200}, 1, 32)
	_ = log_view(&ctx, LV_KEY, &st, lines[:])
	_ = ui.end_frame(&ctx)
	testing.expect(tst, log_row_is_expanded(&st, 0), "row 0 expanded after click")

	idx0, ok_exp := ui.lookup_cur(&ctx, rk0)
	testing.expect(tst, ok_exp, "expanded row 0 present")
	if ok_exp {
		exp_h := ui.cur_tree(&ctx).rects[idx0].h
		testing.expectf(tst, exp_h > rc_col.h, "expanded height (%.1f) > collapsed height (%.1f)", f32(exp_h), f32(rc_col.h))
	}

	// Click row 0 again -> collapses back.
	ui.push_event(&ctx, {kind = .Move, pos = {cx, cy}})
	ui.push_event(&ctx, {kind = .Press, pos = {cx, cy}, button = .Left})
	ui.push_event(&ctx, {kind = .Release, pos = {cx, cy}, button = .Left})
	ui.begin_frame(&ctx, {360, 200}, 1, 48)
	_ = log_view(&ctx, LV_KEY, &st, lines[:])
	_ = ui.end_frame(&ctx)
	testing.expect(tst, !log_row_is_expanded(&st, 0), "row 0 collapsed after second click")
}
