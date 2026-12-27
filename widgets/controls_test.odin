package widgets

import "core:testing"
import ui "chiib:ui"

@(private = "file")
ctrl_center :: proc(ctx: ^ui.Context, key: u64) -> ui.Vec2 {
	r, ok := ui.last_rect(ctx, key)
	if !ok { return {} }
	return {r.x + r.w * 0.5, r.y + r.h * 0.5}
}

@(private = "file")
ctrl_has_sem :: proc(ctx: ^ui.Context, key: u64, role: ui.Sem_Role) -> (ui.Sem_Entry, bool) {
	for e in ui.sem_entries(ctx) {
		if e.key == key && e.role == role { return e, true }
	}
	return {}, false
}

@(test)
test_button_and_icon_button :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	BTN :: u64(0xB07001)
	ICON :: u64(0xB07002)

	frame :: proc(ctx: ^ui.Context, disable: bool, now: i64) -> (b, ib: bool) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200), gap = 8})
		if disable { ui.push_disabled(ctx, true) }
		b = button(ctx, BTN, "Save", .Primary)
		ib = icon_button(ctx, ICON, "+", "Add item")
		if disable { ui.pop_disabled(ctx) }
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return b, ib
	}

	_, _ = frame(&ctx, false, 0)
	c := ctrl_center(&ctx, BTN)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c, button = .Left})
	_, _ = frame(&ctx, false, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c, button = .Left})
	clicked, _ := frame(&ctx, false, 32)
	testing.expect(t, clicked, "button activates on click")

	se, ok := ctrl_has_sem(&ctx, ICON, .Button)
	testing.expect(t, ok, "icon_button emits Button role")
	testing.expect(t, ui.sem_label(&ctx, se) == "Add item", "icon_button uses aria_label")

	// Enter activates focused button.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	clicked_k, _ := frame(&ctx, false, 48)
	testing.expect(t, clicked_k, "focused button activates on Enter")

	// Disabled blocks click.
	_, _ = frame(&ctx, true, 64)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c, button = .Left})
	_, _ = frame(&ctx, true, 80)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c, button = .Left})
	clicked_dis, _ := frame(&ctx, true, 96)
	testing.expect(t, !clicked_dis, "disabled button ignores click")
}

@(test)
test_checkbox_and_tristate :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	CB1 :: u64(0xCB01)
	CB2 :: u64(0xCB02)
	checked := false
	tri := Check_State.Indeterminate

	frame :: proc(ctx: ^ui.Context, checked: ^bool, tri: ^Check_State, now: i64) -> (c1, c2: bool) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200), gap = 6})
		c1 = checkbox(ctx, CB1, "Enable", checked)
		c2 = checkbox_tri(ctx, CB2, "Select all", tri)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return c1, c2
	}

	_, _ = frame(&ctx, &checked, &tri, 0)
	p1 := ctrl_center(&ctx, CB1)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = p1, button = .Left})
	_, _ = frame(&ctx, &checked, &tri, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = p1, button = .Left})
	c1, _ := frame(&ctx, &checked, &tri, 32)
	testing.expect(t, c1 && checked, "checkbox toggles true")

	se, ok := ctrl_has_sem(&ctx, CB1, .Check_Box)
	testing.expect(t, ok && .Checked in se.states, "checkbox reports Checked")

	// Indeterminate -> Checked on activation
	p2 := ctrl_center(&ctx, CB2)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = p2, button = .Left})
	_, _ = frame(&ctx, &checked, &tri, 48)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = p2, button = .Left})
	_, c2 := frame(&ctx, &checked, &tri, 64)
	testing.expect(t, c2 && tri == .Checked, "indeterminate transitions to Checked")
}

@(test)
test_radio_group_arrow_keys :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	GRP :: u64(0xAD1000)
	R0 :: u64(0xAD1001)
	R1 :: u64(0xAD1002)
	R2 :: u64(0xAD1003)
	sel: i32 = 0

	frame :: proc(ctx: ^ui.Context, sel: ^i32, now: i64) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		radio_group_begin(ctx, GRP, sel, 3)
		if radio(ctx, R0, "One", sel^ == 0) { sel^ = 0 }
		if radio(ctx, R1, "Two", sel^ == 1) { sel^ = 1 }
		if radio(ctx, R2, "Three", sel^ == 2) { sel^ = 2 }
		radio_group_end(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	frame(&ctx, &sel, 0)
	ui.push_sem_action(&ctx, R0, .Focus)
	frame(&ctx, &sel, 16)
	se, ok := ctrl_has_sem(&ctx, R0, .Radio)
	testing.expect(t, ok && .Checked in se.states, "radio emits Radio role + Checked")

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	frame(&ctx, &sel, 32)
	testing.expect_value(t, sel, i32(1))

	// Wrap backwards: Up from 1 -> 0, Up from 0 -> 2
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Up})
	frame(&ctx, &sel, 48)
	testing.expect_value(t, sel, i32(0))

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Up})
	frame(&ctx, &sel, 64)
	testing.expect_value(t, sel, i32(2))
}

@(test)
test_slider_keyboard_and_click :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	SL :: u64(0x511D01)
	TRK := ui.key_from(SL, "track")
	val: f32 = 5.0
	opts := Slider_Opts{min = 0, max = 10, step = 1, show_value = true, value_suffix = "ms"}

	frame :: proc(ctx: ^ui.Context, val: ^f32, opts: Slider_Opts, now: i64) -> bool {
		ui.begin_frame(ctx, {300, 100}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(100)})
		ch := slider(ctx, SL, val, opts)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return ch
	}

	_ = frame(&ctx, &val, opts, 0)
	se, ok := ctrl_has_sem(&ctx, TRK, .Slider)
	testing.expect(t, ok, "slider emits Slider role")
	_ = se

	ui.push_sem_action(&ctx, TRK, .Focus)
	_ = frame(&ctx, &val, opts, 16)

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Right})
	testing.expect(t, frame(&ctx, &val, opts, 32), "Right steps up")
	testing.expect_value(t, val, f32(6.0))

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .End})
	testing.expect(t, frame(&ctx, &val, opts, 48), "End jumps to max")
	testing.expect_value(t, val, f32(10.0))

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Home})
	testing.expect(t, frame(&ctx, &val, opts, 64), "Home jumps to min")
	testing.expect_value(t, val, f32(0.0))

	// Click near middle of track.
	c := ctrl_center(&ctx, TRK)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c, button = .Left})
	_ = frame(&ctx, &val, opts, 80)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c, button = .Left})
	_ = frame(&ctx, &val, opts, 96)
	testing.expect_value(t, val, f32(5.0))
}

@(test)
test_progress_and_spinner_motion_scale :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	ctx.motion_scale = 0
	PR :: u64(0x980601)
	SP :: u64(0x980602)

	// With motion_scale == 0, indeterminate progress and spinner never wake.
	ui.begin_frame(&ctx, {300, 100}, 1, 100)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(100), gap = 8})
	progress(&ctx, PR, -1)
	spinner(&ctx, SP)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, ctx.wake_at_ms < 0, "no wakeup when motion_scale == 0")

	se, ok := ctrl_has_sem(&ctx, PR, .Progress_Bar)
	testing.expect(t, ok, "progress emits Progress_Bar role")
	_ = se

	// With motion_scale > 0, indeterminate wakes next frame.
	ctx.motion_scale = 1
	ui.begin_frame(&ctx, {300, 100}, 1, 200)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(100), gap = 8})
	progress(&ctx, PR, -1)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, ctx.wake_at_ms >= 0, "indeterminate progress wakes when motion enabled")
}

@(test)
test_tabs_keyboard_skip_disabled_and_primitives :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	TB :: u64(0x7AB001)
	items := []Tab_Item{
		{label = "Overview", badge = "4"},
		{label = "Disabled", disabled = true},
		{label = "Metrics"},
	}
	active: i32 = 0

	frame :: proc(ctx: ^ui.Context, items: []Tab_Item, active: ^i32, variant: Tab_Variant, now: i64) -> bool {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200), gap = 8})
		ch := tabs(ctx, TB, items, active, variant)
		card_begin(ctx, 0xCA4D01)
		badge(ctx, "Running", .Ok)
		divider(ctx)
		card_end(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return ch
	}

	_ = frame(&ctx, items, &active, .Underline, 0)
	_, ok_list := ctrl_has_sem(&ctx, TB, .Tab_List)
	testing.expect(t, ok_list, "tabs emits Tab_List")

	t0 := ui.key_from_i(TB, "tab", 0)
	ui.push_sem_action(&ctx, t0, .Focus)
	_ = frame(&ctx, items, &active, .Underline, 16)

	// Right skips disabled tab 1 -> lands on tab 2.
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Right})
	testing.expect(t, frame(&ctx, items, &active, .Underline, 32), "Right changes active tab")
	testing.expect_value(t, active, i32(2))

	// Segmented variant builds cleanly too.
	_ = frame(&ctx, items, &active, .Segmented, 48)
}
