package widgets

import "core:testing"
import ui "chiib:ui"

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
	c1 := widget_center(&ctx, ui.key_from_i(BC, "crumb", 1))
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = c1, button = .Left})
	_ = frame(&ctx, crumbs, nav_items, &active, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = c1, button = .Left})
	clicked := frame(&ctx, crumbs, nav_items, &active, 32)
	testing.expect_value(t, clicked, i32(1))
}
