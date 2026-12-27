package widgets

import "core:testing"
import ui "chiib:ui"

@(private = "file")
w2_center :: proc(ctx: ^ui.Context, key: u64) -> ui.Vec2 {
	r, ok := ui.last_rect(ctx, key)
	if !ok { return {} }
	return {r.x + r.w * 0.5, r.y + r.h * 0.5}
}

@(test)
test_list_row_and_collapsible :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	ROW_K :: u64(0x115701)
	COL_K :: u64(0xC01101)
	open := false

	frame :: proc(ctx: ^ui.Context, open: ^bool, now: i64) -> (row_clicked: bool, body_open: bool) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300), gap = 6})
		rsig := list_row(ctx, ROW_K, List_Row_Opts{title = "Overview", subtitle = "Live stats", trailing_text = "12", selected = true})
		row_clicked = rsig.left_clicked
		body_open = collapsible_begin(ctx, COL_K, "Details", open)
		if body_open {
			ui.label(ctx, "Hidden content", ui.Options{wrap = .None})
			collapsible_end(ctx)
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return row_clicked, body_open
	}

	_, b0 := frame(&ctx, &open, 0)
	testing.expect(t, !b0, "collapsible starts closed")

	// Click list row.
	rp := w2_center(&ctx, ROW_K)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = rp, button = .Left})
	_, _ = frame(&ctx, &open, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = rp, button = .Left})
	rc, _ := frame(&ctx, &open, 32)
	testing.expect(t, rc, "list_row reports click")

	// Click collapsible header to open.
	hp := w2_center(&ctx, ui.key_from(COL_K, "hdr"))
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = hp, button = .Left})
	_, _ = frame(&ctx, &open, 48)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = hp, button = .Left})
	_, b1 := frame(&ctx, &open, 64)
	testing.expect(t, open && b1, "collapsible opens on header click")
}

@(test)
test_text_input_leading_trailing_slots :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	TI :: u64(0x5EA8C401)
	CLR :: u64(0x5EA8C402)
	st: Text_Input_State
	defer delete(st.text)
	append(&st.text, 'h', 'i')
	st.head = 2
	st.anchor = 2

	Slot_Ctx :: struct {
		st:        ^Text_Input_State,
		clear_key: u64,
		cleared:   bool,
	}
	sctx := Slot_Ctx{st = &st, clear_key = CLR}

	draw_leading :: proc(ctx: ^ui.Context, user: rawptr) {
		ui.label(ctx, "Q", ui.Options{wrap = .None, hit = .Ignore})
	}
	draw_trailing :: proc(ctx: ^ui.Context, user: rawptr) {
		sc := cast(^Slot_Ctx)user
		if len(sc.st.text) == 0 { return }
		if ui.signal(ctx, sc.clear_key).left_clicked {
			clear(&sc.st.text)
			sc.st.anchor = 0
			sc.st.head = 0
			sc.cleared = true
		}
		ui.box(ctx, ui.Options{key = sc.clear_key, width = ui.sizing_fixed(18), height = ui.sizing_fixed(18), clickable = true})
	}

	frame :: proc(ctx: ^ui.Context, sc: ^Slot_Ctx, now: i64) {
		ui.begin_frame(ctx, {300, 80}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(80)})
		opts := text_input_default()
		opts.placeholder = "Filter…"
		opts.leading = draw_leading
		opts.trailing = draw_trailing
		opts.trailing_user = sc
		_ = text_input(ctx, TI, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(30)}, opts, sc.st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	frame(&ctx, &sctx, 0)
	frame(&ctx, &sctx, 16)
	cp := w2_center(&ctx, CLR)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = cp, button = .Left})
	frame(&ctx, &sctx, 32)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = cp, button = .Left})
	frame(&ctx, &sctx, 48)
	testing.expect(t, sctx.cleared && len(st.text) == 0, "trailing clear slot clicks inside text_input")
}

@(test)
test_palette_outside_root_container :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	PAL :: u64(0x9A1E7701)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{{title = "Action A"}}

	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(&ctx, ui.Options{width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
	ui.end(&ctx)
	// Palette declared after the root container closed (and root was anonymous):
	// must not assert and must emit palette nodes.
	out := palette(&ctx, PAL, entries, {}, &pst)
	err := ui.end_frame(&ctx)
	testing.expect_value(t, err, ui.Error.None)
	testing.expect(t, out.kind == .Open, "palette opens cleanly outside root container")
	pidx := find_node_index(&ctx, PAL)
	testing.expect(t, pidx >= 0, "palette node present in tree")
	if pidx >= 0 {
		r0 := ui.cur_tree(&ctx).rects[0]
		pr := ui.cur_tree(&ctx).rects[pidx]
		testing.expect(t, r0.w == 480 && r0.h == 320, "primary root stays laid out behind multi-root palette")
		testing.expect(t, pr.w > 0 && pr.h > 0 && pr.x > 0 && pr.y > 0, "multi-root palette centered in viewport")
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

@(test)
test_bars_and_breadcrumb_click :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	BC :: u64(0xB8C01)
	BN :: u64(0xB41101)
	crumbs := []string{"Cluster", "Default", "Pods"}
	nav_items := []Tab_Item{{label = "Home"}, {label = "Logs"}}
	active: i32 = 0

	frame :: proc(ctx: ^ui.Context, crumbs: []string, nav: []Tab_Item, active: ^i32, now: i64) -> i32 {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		toolbar_begin(ctx, 0x7001)
		clicked := breadcrumb(ctx, BC, crumbs)
		toolbar_end(ctx)
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)})
		_ = bottom_nav(ctx, BN, nav, active, 12)
		status_bar_begin(ctx, 0x57A7)
		badge(ctx, "OK", .Ok)
		status_bar_end(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return clicked
	}

	_ = frame(&ctx, crumbs, nav_items, &active, 0)
	_ = frame(&ctx, crumbs, nav_items, &active, 8)
	c1 := w2_center(&ctx, ui.key_from_i(BC, "crumb", 1))
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c1, button = .Left})
	_ = frame(&ctx, crumbs, nav_items, &active, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c1, button = .Left})
	clicked := frame(&ctx, crumbs, nav_items, &active, 32)
	testing.expect_value(t, clicked, i32(1))
}

@(test)
test_toast_ttl_wake_and_dismiss :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	HOST :: u64(0x405701)
	TQ :: u64(0x70A5701)
	q: Toast_Queue
	defer toast_queue_destroy(&q)

	id := toast_push(&q, 1000, "Saved", "Config updated", .Ok, 2500)
	testing.expect(t, id == 1, "first toast id is 1")

	frame :: proc(ctx: ^ui.Context, q: ^Toast_Queue, now: i64) {
		ui.begin_frame(ctx, {640, 480}, 1, now)
		ui.column(ctx, ui.Options{key = HOST, width = ui.sizing_fixed(640), height = ui.sizing_fixed(480)})
		_ = banner(ctx, 0xBA11E8, "Info message", .Info, true)
		_ = toasts(ctx, TQ, q, HOST)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	// Let entrance animation settle.
	for i in 0..<25 {
		frame(&ctx, &q, 1000 + i64(i * 16))
	}
	testing.expect(t, ctx.wake_at_ms == 3500, "toast schedules exact expiry wakeup without polling")

	// Advance past expiry; toast transitions to closing and eventually drops.
	frame(&ctx, &q, 3500)
	testing.expect(t, len(q.items) == 1 && q.items[0].closing, "toast enters closing state at TTL")
	for i in 1..<40 {
		frame(&ctx, &q, 3500 + i64(i * 16))
	}
	testing.expect_value(t, len(q.items), 0)
}
