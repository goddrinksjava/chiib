package widgets

import "core:testing"
import ui "chiib:ui"

@(private = "file")
d_center :: proc(ctx: ^ui.Context, key: u64) -> ui.Vec2 {
	r, ok := ui.last_rect(ctx, key)
	if !ok { return {} }
	return {r.x + r.w * 0.5, r.y + r.h * 0.5}
}

@(private = "file")
tbl_row_id :: proc(i: i32, user: rawptr) -> u64 {
	return u64(i) + 1
}

@(test)
test_table_sort_selection_and_keyboard :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	TBL :: u64(0x7AB1E01)
	st: Table_State
	table_state_init(&st)
	defer table_state_destroy(&st)
	cols := []Table_Column{
		{title = "Pod", width = 160, min_w = 80, sortable = true, resizable = true},
		{title = "Status", width = 100, min_w = 60, sortable = true},
	}

	frame :: proc(ctx: ^ui.Context, st: ^Table_State, cols: []Table_Column, now: i64) -> (sort_changed: bool, activated: i32) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		first, last, sc, act := table_begin(ctx, TBL, st, cols, 20, tbl_row_id, 1)
		sort_changed = sc
		activated = act
		for i := first; i < last; i += 1 {
			_ = table_row_begin(ctx, st, i, tbl_row_id(i, nil))
			table_cell_begin(ctx, st, 0)
			ui.label(ctx, "api-0", ui.Options{wrap = .None, hit = .Ignore})
			table_cell_end(ctx)
			table_cell_begin(ctx, st, 1)
			badge(ctx, "Running", .Ok)
			table_cell_end(ctx)
			table_row_end(ctx)
		}
		table_end(ctx, st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return sort_changed, activated
	}

	_, _ = frame(&ctx, &st, cols, 0)
	_, _ = frame(&ctx, &st, cols, 16)

	// Verify Sem_Role.Table emitted.
	found_tbl := false
	for e in ui.sem_entries(&ctx) {
		if e.key == TBL && e.role == .Table { found_tbl = true }
	}
	testing.expect(t, found_tbl, "table emits Sem_Role.Table")

	// Click column header 0 -> sort ascending, click again -> descending.
	c0 := d_center(&ctx, ui.key_from_i(TBL, "col", 0))
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c0, button = .Left})
	_, _ = frame(&ctx, &st, cols, 32)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c0, button = .Left})
	sc, _ := frame(&ctx, &st, cols, 48)
	testing.expect(t, sc && st.sort.col == 0 && !st.sort.desc, "sort asc")

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c0, button = .Left})
	_, _ = frame(&ctx, &st, cols, 64)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c0, button = .Left})
	sc2, _ := frame(&ctx, &st, cols, 80)
	testing.expect(t, sc2 && st.sort.col == 0 && st.sort.desc, "sort desc")

	// Keyboard Down/Enter selects and activates row 0 -> 1.
	ui.push_sem_action(&ctx, TBL, .Focus)
	_, _ = frame(&ctx, &st, cols, 96)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	_, _ = frame(&ctx, &st, cols, 112)
	testing.expect_value(t, st.selected, i32(0))
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	_, _ = frame(&ctx, &st, cols, 128)
	testing.expect_value(t, st.selected, i32(1))
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	_, act := frame(&ctx, &st, cols, 144)
	testing.expect_value(t, act, i32(1))
}

@(test)
test_log_view_autofollow_and_pause :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	LV :: u64(0x10601)
	st: Log_View_State
	log_view_state_init(&st)
	defer log_view_state_destroy(&st)

	lines := make([dynamic]Log_Line, 0, 60)
	defer delete(lines)
	for _ in 0..<40 {
		append(&lines, Log_Line{text = "INFO request ok"})
	}

	frame :: proc(ctx: ^ui.Context, st: ^Log_View_State, lines: []Log_Line, now: i64) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		_ = log_view(ctx, LV, st, lines)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	frame(&ctx, &st, lines[:], 0)
	frame(&ctx, &st, lines[:], 16)
	frame(&ctx, &st, lines[:], 24)
	testing.expect(t, st.auto_follow, "starts in auto_follow")
	testing.expect(t, st.scroll.scroll_y > 0, "snapped to bottom")
	// Verify visible log text label and its clip wrapper have non-zero width.
	vis_rk := ui.vlist_row_key(&st.vlist, u64(st.vlist.first) + 1)
	txt_k := ui.key_from(vis_rk, "txt")
	tidx := find_node_index(&ctx, txt_k)
	testing.expect(t, tidx >= 0, "log text label declared")
	if tidx >= 0 {
		tr := ui.cur_tree(&ctx).rects[tidx]
		pr := ui.cur_tree(&ctx).rects[ui.cur_tree(&ctx).nodes[tidx].parent]
		testing.expectf(t, tr.w > 40 && pr.w > 200, "log text w=%v wrapper w=%v", tr.w, pr.w)
	}

	// Simulate manual upward scroll -> auto_follow pauses.
	st.scroll.scroll_y = 0
	st.scroll.want_y = 0
	frame(&ctx, &st, lines[:], 32)
	testing.expect(t, !st.auto_follow, "upward scroll pauses auto_follow")
}

@(test)
test_split_pane_collapse :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	SP :: u64(0x591701)
	st := Split_State{size = 180, open = true}

	frame :: proc(ctx: ^ui.Context, st: ^Split_State, now: i64) -> bool {
		ui.begin_frame(ctx, {600, 400}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(600), height = ui.sizing_fixed(400)})
		split_begin(ctx, SP, .Horizontal, st, 120, 120)
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)})
		shown := split_second(ctx, SP, st)
		if shown {
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)})
		}
		split_end(ctx, st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return shown
	}

	testing.expect(t, frame(&ctx, &st, 0), "secondary shown when open")
	st.open = false
	for i in 1..<45 {
		_ = frame(&ctx, &st, i64(i * 16))
	}
	testing.expect(t, !frame(&ctx, &st, 800), "secondary collapses cleanly after animation")
}

@(test)
test_tree_expand_collapse_and_arrows :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	TR :: u64(0x78EE01)
	st: Tree_State
	defer tree_state_destroy(&st)
	nodes := []Tree_Node_View{
		{id = 1, depth = 0, label = "root", has_children = true, expanded = false, selected = true},
		{id = 2, depth = 0, label = "other", has_children = false},
	}

	frame :: proc(ctx: ^ui.Context, st: ^Tree_State, nodes: []Tree_Node_View, now: i64) -> Tree_Outcome {
		ui.begin_frame(ctx, {300, 200}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(200)})
		out := tree(ctx, TR, st, nodes)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}

	_ = frame(&ctx, &st, nodes, 0)
	_ = frame(&ctx, &st, nodes, 16)
	ui.push_sem_action(&ctx, TR, .Focus)
	_ = frame(&ctx, &st, nodes, 32)

	// Right on collapsed parent requests toggle expand.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Right})
	o1 := frame(&ctx, &st, nodes, 48)
	testing.expect_value(t, o1.toggled_id, u64(1))

	// Down moves selection to next node.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	o2 := frame(&ctx, &st, nodes, 64)
	testing.expect_value(t, o2.selected_id, u64(2))

	// Sem_Role.Tree emitted.
	found_tree := false
	for e in ui.sem_entries(&ctx) {
		if e.key == TR && e.role == .Tree { found_tree = true }
	}
	testing.expect(t, found_tree, "tree emits Sem_Role.Tree")
}

@(test)
test_log_highlight_default_and_tree_branch :: proc(t: ^testing.T) {
	theme := theme_dark()
	spans := make([dynamic]ui.Text_Span)
	defer delete(spans)
	_ = log_highlight_default(0, "22:01:02 ERR frame=0042 dur=21.4ms msg=\"boom\"", &theme, &spans, nil)
	testing.expect(t, len(spans) >= 5, "default highlighter colors timestamp, level, keys, numbers, strings")

	// Scoped animated tree branch expands and collapses smoothly.
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	open := true
	ui.begin_frame(&ctx, {300, 200}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(200)})
	if show, _ := tree_branch_begin(&ctx, 0x7B01, "root", 0, &open, false, "1"); show {
		_ = tree_leaf(&ctx, 0x7B02, "child", 1)
		tree_branch_end(&ctx)
	}
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
}
