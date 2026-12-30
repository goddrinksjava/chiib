package material3

import "core:testing"
import ui "chiib:ui"

@(test)
test_adaptive_scaffold_switches_chrome_and_layout :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	run :: proc(ctx: ^ui.Context, w, h: ui.Px, now: i64) -> (Nav_Chrome_Kind, ui.Rect, ui.Rect) {
		kind: Nav_Chrome_Kind
		ui.begin_frame(ctx, {w, h}, 1.0, now)
		if adaptive_scaffold_scope(ctx, ui.key_from(0, "sc"), {mode = .Auto}) {
			kind = current_scaffold_kind(ctx)
			if adaptive_nav_scope(ctx) {
				if _, open := adaptive_nav_item_scope(ctx, ui.key(ctx, "i0"), true, "For You"); open {
					text(ctx, "For You", .Label_Medium)
				}
				if _, open := adaptive_nav_item_scope(ctx, ui.key(ctx, "i1"), false, "Saved"); open {
					text(ctx, "Saved", .Label_Medium)
				}
			}
			if adaptive_content_scope(ctx) {
				text(ctx, "Main Content")
			}
		}
		err := ui.end_frame(ctx)
		if err != .None { return kind, {}, {} }
		sc_k := ui.key_from(0, "sc")
		nav_slot, nok, _ := ui.keymap_lookup(ctx, ui.key_from(sc_k, "nav"))
		cnt_slot, cok, _ := ui.keymap_lookup(ctx, ui.key_from(sc_k, "content"))
		nav_r := nok ? ui.rect_of(ctx, ctx.keymap[nav_slot].cur_idx) : ui.Rect{}
		cnt_r := cok ? ui.rect_of(ctx, ctx.keymap[cnt_slot].cur_idx) : ui.Rect{}
		return kind, nav_r, cnt_r
	}

	// Compact (< 600dp): Bottom_Bar placed below content.
	k1, nav1, cnt1 := run(&ctx, 390, 844, 100)
	testing.expect_value(t, k1, Nav_Chrome_Kind.Bottom_Bar)
	testing.expect(t, nav1.y > cnt1.y && cnt1.y == 0, "bottom bar sits below content")

	// Medium (600..839dp): Nav_Rail placed to the left of content.
	k2, nav2, cnt2 := run(&ctx, 720, 844, 116)
	testing.expect_value(t, k2, Nav_Chrome_Kind.Nav_Rail)
	testing.expect(t, nav2.x == 0 && cnt2.x >= nav2.w && nav2.w >= 80, "nav rail sits left of content")

	// Expanded (>= 840dp): Permanent_Drawer placed to the left of content (280dp).
	k3, nav3, cnt3 := run(&ctx, 1100, 844, 132)
	testing.expect_value(t, k3, Nav_Chrome_Kind.Permanent_Drawer)
	testing.expect(t, nav3.x == 0 && cnt3.x >= nav3.w && nav3.w >= 280, "permanent drawer sits left of content")
}

@(test)
test_list_detail_single_vs_two_pane :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	// Compact with has_detail = false: only list renders.
	list_ran, detail_ran := false, false
	ui.begin_frame(&ctx, {400, 800}, 1.0, 100)
	if list_detail_scope(&ctx, ui.key_from(0, "ld"), has_detail = false) {
		testing.expect(t, !list_detail_two_pane(&ctx))
		if list_detail_list(&ctx) { list_ran = true; text(&ctx, "List") }
		if list_detail_detail(&ctx) { detail_ran = true; text(&ctx, "Detail") }
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, list_ran && !detail_ran)

	// Compact with has_detail = true: only detail renders.
	list_ran, detail_ran = false, false
	ui.begin_frame(&ctx, {400, 800}, 1.0, 116)
	if list_detail_scope(&ctx, ui.key_from(0, "ld"), has_detail = true) {
		if list_detail_list(&ctx) { list_ran = true; text(&ctx, "List") }
		if list_detail_detail(&ctx) { detail_ran = true; text(&ctx, "Detail") }
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, !list_ran && detail_ran)

	// Expanded: both panes render side by side.
	list_ran, detail_ran = false, false
	ui.begin_frame(&ctx, {1000, 800}, 1.0, 132)
	if list_detail_scope(&ctx, ui.key_from(0, "ld"), has_detail = false, opts = {list_width_dp = 320}) {
		testing.expect(t, list_detail_two_pane(&ctx))
		if list_detail_list(&ctx) { list_ran = true; text(&ctx, "List") }
		if list_detail_detail(&ctx) { detail_ran = true; text(&ctx, "Detail") }
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, list_ran && detail_ran)
}

@(test)
test_top_bar_scroll_collapse_behaviors :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx)
	defer ui.destroy_context(&ctx)

	sc: ui.Scroll_State
	tb: Top_Bar_Scroll_State

	// Exit_Until_Collapsed starts at 112dp when scroll_y == 0.
	ui.begin_frame(&ctx, {400, 800}, 1.0, 100)
	_ = top_bar(&ctx, ui.key_from(0, "tb"), "Title", {scroll = &sc, scroll_behavior = .Exit_Until_Collapsed, scroll_state = &tb})
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	slot0, ok0, _ := ui.keymap_lookup(&ctx, ui.key_from(0, "tb"))
	testing.expect(t, ok0)
	h0 := ui.rect_of(&ctx, ctx.keymap[slot0].cur_idx).h
	testing.expect(t, h0 >= 112, "large top bar starts >= 112dp")

	// Scrolling down 56px collapses it to compact 56dp.
	sc.scroll_y = 56
	ui.begin_frame(&ctx, {400, 800}, 1.0, 116)
	_ = top_bar(&ctx, ui.key_from(0, "tb"), "Title", {scroll = &sc, scroll_behavior = .Exit_Until_Collapsed, scroll_state = &tb})
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	slot1, ok1, _ := ui.keymap_lookup(&ctx, ui.key_from(0, "tb"))
	testing.expect(t, ok1)
	h1 := ui.rect_of(&ctx, ctx.keymap[slot1].cur_idx).h
	testing.expect(t, h1 < h0 && h1 >= 56 && h1 <= 60, "collapsed top bar shrinks to ~56dp")

	// Enter_Always hides on scroll down and returns on scroll up.
	tb2: Top_Bar_Scroll_State
	sc.scroll_y = 0
	ui.begin_frame(&ctx, {400, 800}, 1.0, 132)
	_ = top_bar(&ctx, ui.key_from(0, "tb2"), "Feed", {scroll = &sc, scroll_behavior = .Enter_Always, scroll_state = &tb2})
	_ = ui.end_frame(&ctx)

	sc.scroll_y = 60
	ui.begin_frame(&ctx, {400, 800}, 1.0, 148)
	_ = top_bar(&ctx, ui.key_from(0, "tb2"), "Feed", {scroll = &sc, scroll_behavior = .Enter_Always, scroll_state = &tb2})
	_ = ui.end_frame(&ctx)
	testing.expect(t, tb2.collapse_px >= 55, "Enter_Always fully collapses after 60px scroll down")

	sc.scroll_y = 40 // scroll up 20px
	ui.begin_frame(&ctx, {400, 800}, 1.0, 164)
	_ = top_bar(&ctx, ui.key_from(0, "tb2"), "Feed", {scroll = &sc, scroll_behavior = .Enter_Always, scroll_state = &tb2})
	_ = ui.end_frame(&ctx)
	testing.expect(t, tb2.collapse_px <= 37, "Enter_Always immediately re-emerges on scroll up")
}
