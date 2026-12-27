package widgets

import "core:testing"
import ui "chiib:ui"

@(private = "file")
tb_mock_measure :: proc(text: string, font_size: ui.Px, max_width: ui.Px) -> ui.Vec2 {
	_ = max_width
	return {ui.Px(f32(len(text)) * f32(font_size) * 0.55), font_size}
}

@(private = "file")
tb_step :: proc(ctx: ^ui.Context, key: u64, title: string, active: bool, maximized: bool, st: Titlebar_Style, evs: []ui.Event, now_ms: i64) -> Titlebar_Result {
	for ev in evs { ui.push_event(ctx, ev) }
	ui.begin_frame(ctx, {400, 200}, 1, now_ms)
	ui.column(ctx, ui.Options{width = ui.sizing_grow(), height = ui.sizing_grow()})
	res := titlebar(ctx, key, title, active, maximized, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return res
}

@(test)
test_titlebar_buttons_and_theme_defaults :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)
	ctx.measure_proc = tb_mock_measure
	ctx.measure_font_size = 16

	KEY :: u64(0x1001)
	// Two frames populate prev_tree so ui.last_rect returns solved rects.
	_ = tb_step(&ctx, KEY, "App", true, false, {}, nil, 90)
	res0 := tb_step(&ctx, KEY, "App", true, false, {}, nil, 100)
	testing.expect_value(t, res0.action, Titlebar_Action.None)

	// Locate Close, Maximize, Minimize button rects from prev frame.
	close_k := KEY ~ 0x5442_0003
	max_k   := KEY ~ 0x5442_0002
	min_k   := KEY ~ 0x5442_0001
	drag_k  := KEY ~ 0x5442_0004

	cr, ok_c := ui.last_rect(&ctx, close_k)
	mr, ok_m := ui.last_rect(&ctx, max_k)
	nr, ok_n := ui.last_rect(&ctx, min_k)
	dr, ok_d := ui.last_rect(&ctx, drag_k)
	testing.expect(t, ok_c && ok_m && ok_n && ok_d, "all titlebar parts laid out")
	testing.expect(t, nr.x < mr.x && mr.x < cr.x, "right-side order: Minimize, Maximize, Close")

	// Click Close button.
	cx := cr.x + cr.w * 0.5
	cy := cr.y + cr.h * 0.5
	_ = tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Move, pos = {cx, cy}},
		ui.Event{kind = .Press, pos = {cx, cy}, button = .Left},
	}, 116)
	res_close := tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Release, pos = {cx, cy}, button = .Left},
	}, 132)
	testing.expect_value(t, res_close.action, Titlebar_Action.Close)

	// Click Maximize button.
	mx := mr.x + mr.w * 0.5
	my := mr.y + mr.h * 0.5
	_ = tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Move, pos = {mx, my}},
		ui.Event{kind = .Press, pos = {mx, my}, button = .Left},
	}, 200)
	res_max := tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Release, pos = {mx, my}, button = .Left},
	}, 216)
	testing.expect_value(t, res_max.action, Titlebar_Action.Toggle_Maximize)

	// Right-click drag strip -> Show_Menu.
	dx := dr.x + dr.w * 0.5
	dy := dr.y + dr.h * 0.5
	res_menu := tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Move, pos = {dx, dy}},
		ui.Event{kind = .Press, pos = {dx, dy}, button = .Right},
	}, 300)
	testing.expect_value(t, res_menu.action, Titlebar_Action.Show_Menu)
	testing.expect(t, res_menu.menu_pos.x == dx && res_menu.menu_pos.y == dy, "menu_pos matches pointer")

	// Drag on drag strip (> slop) -> Drag_Move.
	_ = tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Release, pos = {dx, dy}, button = .Right},
		ui.Event{kind = .Press, pos = {dx, dy}, button = .Left},
	}, 400)
	res_drag := tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Move, pos = {dx + 20, dy}},
	}, 416)
	testing.expect_value(t, res_drag.action, Titlebar_Action.Drag_Move)
	_ = tb_step(&ctx, KEY, "App", true, false, {}, {
		ui.Event{kind = .Release, pos = {dx + 20, dy}, button = .Left},
	}, 432)
}

@(test)
test_titlebar_left_side_and_subset_buttons :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)
	ctx.measure_proc = tb_mock_measure
	ctx.measure_font_size = 16

	KEY :: u64(0x2002)
	th := theme_dark()
	th.titlebar.button_side = .Left
	th.titlebar.buttons = {.Close, .Minimize}
	for f in 0 ..< 2 {
		ui.begin_frame(&ctx, {400, 200}, 1, 100 + i64(f * 16))
		if theme_scope(&ctx, &th) {
			defer theme_scope_end(&ctx, &th)
			ui.column(&ctx, ui.Options{width = ui.sizing_grow(), height = ui.sizing_grow()})
			_ = titlebar(&ctx, KEY, "Left", true, false)
			ui.end(&ctx)
		}
		_ = ui.end_frame(&ctx)
	}

	cr, ok_c := ui.last_rect(&ctx, KEY ~ 0x5442_0003)
	_,  ok_m := ui.last_rect(&ctx, KEY ~ 0x5442_0002)
	nr, ok_n := ui.last_rect(&ctx, KEY ~ 0x5442_0001)
	testing.expect(t, ok_c && ok_n, "Close and Minimize present")
	testing.expect(t, !ok_m, "Maximize omitted when excluded from Theme.titlebar.buttons")
	testing.expect(t, cr.x < nr.x, "left-side order: Close before Minimize")
}
