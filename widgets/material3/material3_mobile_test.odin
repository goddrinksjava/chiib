package material3

import "core:testing"
import ui "chiib:ui"
import pm "chiib:platform/mobile"

@(test)
test_safe_area_and_scaffold_bars :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.set_safe_insets(&ctx, {left = 0, top = 24, right = 0, bottom = 34})
	base := default_theme()
	scheme := scheme_for(&base.schemes, true)

	active: i32 = 0
	items := []Bottom_Nav_Item{
		{label = "Home", icon = "H"},
		{label = "Search", icon = "S", badge = 3},
	}

	ui.begin_frame(&ctx, {390, 844}, 1.0, 0)
	if theme_scope(&ctx, scheme) {
		if pm.safe_area_scope(&ctx, pm.SAFE_ALL, ui.key_from(0, "safe")) {
			_ = top_bar(&ctx, ui.key_from(0, "top"), "Feed", {show_back = true, subtitle = "Today"})
			ui.box(&ctx, ui.Options{width = ui.fill(), height = ui.grow()})
			_ = fab(&ctx, ui.key_from(0, "fab"), {icon = "+", label = "Compose"})
			_ = bottom_bar(&ctx, ui.key_from(0, "bot"), items, &active)
		}
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	// Verify top_bar positioned below top safe inset (y >= 24).
	slot, ok, _ := ui.keymap_lookup(&ctx, ui.key_from(0, "top"))
	testing.expect(t, ok)
	rect := ui.rect_of(&ctx, ctx.keymap[slot].cur_idx)
	testing.expect(t, rect.y >= 24, "top_bar respects safe_insets.t")
}

@(test)
test_app_view_transition_and_predictive_back :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	View :: enum { Home, Detail }
	current := View.Detail

	// Predictive back progress drives transition_predictive_back without committing yet.
	ui.push_event(&ctx, ui.Event{kind = .Back_Progress, back_progress = 0.6})
	ui.begin_frame(&ctx, {390, 844}, 1.0, 16)
	prog, back_live := ui.back_progress(&ctx)
	spec := transition_predictive_back(prog)
	if ui.transition_scope(&ctx) {
		for side in ui.transition_sides(spec.order) {
			if ui.transition_layer(&ctx, side, spec, active = back_live) {
				if side == .Outgoing {
					if ui.key_scope(&ctx, "detail") {
						text(&ctx, "Detail")
					}
				} else {
					if ui.key_scope(&ctx, "home") {
						text(&ctx, "Home")
					}
				}
			}
		}
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, back_live)
	testing.expect(t, prog > 0.59 && prog < 0.61, "back_progress forwarded")
	testing.expect_value(t, current, View.Detail)

	// Back_Commit lets app switch view to Home.
	ui.push_event(&ctx, ui.Event{kind = .Back_Commit})
	ui.begin_frame(&ctx, {390, 844}, 1.0, 32)
	if ui.back_take(&ctx) {
		current = .Home
	}
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, current, View.Home)
}

@(test)
test_bottom_sheet_and_action_sheet_back_dismiss :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	bs := Bottom_Sheet_State{open = true, snap = .Half}
	ui.begin_frame(&ctx, {390, 844}, 1.0, 0)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	opened := false
	if bottom_sheet_scope(&ctx, ui.key_from(0, "sheet"), &bs) {
		opened = true
		text(&ctx, "Sheet Content")
	}
	ui.end(&ctx)
	testing.expect(t, opened)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	// Back_Commit dismisses bottom sheet cleanly.
	dismissed := false
	ui.push_event(&ctx, ui.Event{kind = .Back_Commit})
	ui.begin_frame(&ctx, {390, 844}, 1.0, 16)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	if bottom_sheet_scope(&ctx, ui.key_from(0, "sheet"), &bs, &dismissed) {
		text(&ctx, "Should not render")
	}
	ui.end(&ctx)
	testing.expect(t, dismissed && !bs.open, "Back_Commit dismissed bottom sheet")
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	// Action sheet + swipe row + pull to refresh smoke.
	as_open := true
	pr: Pull_Refresh_State
	sr: Swipe_Row_State
	ui.begin_frame(&ctx, {390, 844}, 1.0, 32)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	_ = pull_to_refresh(&ctx, ui.key_from(0, "ptr"), &pr)
	_, _ = swipe_row(&ctx, ui.key_from(0, "sr"), "Episode 1", "Delete", &sr, "Season 1")
	_, _ = action_sheet(&ctx, ui.key_from(0, "as"), &as_open, "Options", {
		{label = "Play"},
		{label = "Remove", destructive = true},
	})
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
}

@(test)
test_snackbar_dialog_picker_tiles_segmented_and_rail :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	sb: Snackbar_State
	defer snackbar_destroy(&sb)
	snackbar_show(&sb, 100, "Saved draft", "Undo", 2000)

	dlg_open := true
	pick_idx: i32 = 1
	pick_sc: ui.Scroll_State
	seg_idx: i32 = 0
	rail_idx: i32 = 0
	nav_items := []Bottom_Nav_Item{{label = "Feed", icon = "F"}, {label = "Profile", icon = "P"}}

	ui.begin_frame(&ctx, {800, 600}, 1.0, 100)
	if ui.row_scope(&ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
		_ = nav_rail(&ctx, ui.key_from(0, "rail"), nav_items, &rail_idx)
		if ui.column_scope(&ctx, ui.Options{width = ui.grow(), height = ui.fill(), gap = 8}) {
			_ = segmented_buttons(&ctx, ui.key_from(0, "seg"), {"All", "Unread", "Starred"}, &seg_idx)
			_ = list_tile(&ctx, ui.key_from(0, "tile"), {
				title = "Notifications", subtitle = "Push & email", leading_badge = "N",
				trailing_text = "On", show_divider = true,
			})
			_ = picker(&ctx, ui.key_from(0, "pk"), {"10m", "30m", "1h", "2h"}, &pick_idx, &pick_sc)
		}
		_ = snackbar(&ctx, ui.key_from(0, "sb"), &sb)
		_ = alert_dialog(&ctx, ui.key_from(0, "dlg"), &dlg_open, "Delete?", "Cannot be undone.", "Delete", "Cancel", true)
	}
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect_value(t, ctx.wake_at_ms, i64(2100)) // snackbar expiry wake

	// After expiry, snackbar auto-hides and schedules no wake (0 Hz idle).
	dlg_open = false
	ui.begin_frame(&ctx, {800, 600}, 1.0, 2200)
	ui.column(&ctx, ui.Options{width = ui.fill(), height = ui.fill()})
	_ = snackbar(&ctx, ui.key_from(0, "sb"), &sb)
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	testing.expect(t, !sb.active)
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
}
