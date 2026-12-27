package mobile

import "core:fmt"
import ui "chiib:ui"
import wdg "chiib:widgets"

// Pull_Refresh_State tracks overscroll pull-to-refresh state.
Pull_Refresh_State :: struct {
	refreshing:   bool,
	pull_px:      f32,
	dragging:     bool,
	drag_start_y: f32,
}

// pull_to_refresh declares a pull-to-refresh header indicator above a scroll
// list. Returns true on the edge when the user releases past `threshold_dp`
// (default 64 dp) and transitions `st.refreshing = true`. Caller clears
// `st.refreshing = false` when the refresh finishes.
pull_to_refresh :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Pull_Refresh_State,
	scroll_st: ^ui.Scroll_State = nil,
	threshold_dp: f32 = 64,
) -> (triggered: bool) {
	if st == nil { return false }
	th := wdg.current_theme(ctx)
	thresh := f32(ui.dp(ctx, threshold_dp > 0 ? threshold_dp : 64))
	at_top := scroll_st == nil || scroll_st.scroll_y <= 0.5

	sig := ui.signal(ctx, key)
	if !st.refreshing && at_top && sig.pressed {
		if !st.dragging {
			st.dragging = true
			st.drag_start_y = f32(ctx.mouse.y)
		}
		st.pull_px = max(f32(ctx.mouse.y) - st.drag_start_y, 0)
	} else if st.dragging {
		st.dragging = false
		if st.pull_px >= thresh {
			st.refreshing = true
			triggered = true
		}
		st.pull_px = 0
	}

	if st.refreshing || st.pull_px > 2 {
		h := st.refreshing ? f32(ui.dp(ctx, 40)) : min(st.pull_px * 0.6, f32(ui.dp(ctx, 56)))
		if ui.row_scope(ctx, ui.Options{
			key     = key,
			width   = ui.fill(),
			height  = ui.fixed(ui.Px(h)),
			justify = .Center,
			cross   = .Center,
			gap     = ui.dp(ctx, 8),
		}) {
			if st.refreshing {
				wdg.badge(ctx, "Refreshing...", .Accent)
			} else {
				pct := min(int((st.pull_px / thresh) * 100), 100)
				lbl := pct >= 100 ? "Release to refresh" : fmt.tprintf("Pull to refresh (%d%%)", pct)
				ui.label(ctx, lbl, ui.Options{font_size = ui.dp(ctx, 12), text_color = th.colors.on_surface_dim})
			}
		}
	}
	return triggered
}

// Swipe_Row_State holds revealed state for a horizontal swipe-to-action row.
Swipe_Row_State :: struct {
	revealed:     bool,
	drag_dx:      f32,
	dragging:     bool,
	drag_start_x: f32,
}

// swipe_row_action declares a touch-friendly row that reveals a trailing action
// button (e.g. "Delete") when swiped left. Returns `(row_clicked, action_clicked)`.
swipe_row :: proc(
	ctx: ^ui.Context,
	key: u64,
	title: string,
	action_label: string,
	st: ^Swipe_Row_State,
	subtitle := "",
	action_bg: ui.Packed_Color = 0,
) -> (row_clicked: bool, action_clicked: bool) {
	if st == nil { return false, false }
	th := wdg.current_theme(ctx)
	row_key := ui.key_from(key, "row")
	act_key := ui.key_from(key, "act")

	sig := ui.signal(ctx, row_key)
	if sig.pressed {
		if !st.dragging {
			st.dragging = true
			st.drag_start_x = f32(ctx.mouse.x)
		}
		st.drag_dx = f32(ctx.mouse.x) - st.drag_start_x
	} else if st.dragging {
		st.dragging = false
		if st.drag_dx < -f32(ui.dp(ctx, 40)) {
			st.revealed = true
		} else if st.drag_dx > f32(ui.dp(ctx, 30)) {
			st.revealed = false
		}
		st.drag_dx = 0
	}
	if sig.left_clicked {
		if st.revealed {
			st.revealed = false
		} else {
			row_clicked = true
		}
	}

	if ui.row_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fixed(ui.dp(ctx, 56)),
		bg     = th.colors.surface,
		radius = ui.dp(ctx, 8),
		clip   = .Local,
	}) {
		if ui.column_scope(ctx, ui.Options{
			key       = row_key,
			width     = ui.grow(),
			height    = ui.fill(),
			pad       = ui.dp_pad_xy(ctx, 14, 8),
			justify   = .Center,
			gap       = ui.dp(ctx, 2),
			clickable = true,
		}) {
			wdg.text(ctx, title)
			if len(subtitle) > 0 { wdg.text(ctx, subtitle, .Caption) }
		}
		if st.revealed {
			asig := ui.signal(ctx, act_key)
			if asig.left_clicked {
				action_clicked = true
				st.revealed = false
			}
			bg := action_bg != 0 ? action_bg : th.colors.error
			if ui.row_scope(ctx, ui.Options{
				key       = act_key,
				width     = ui.fixed(ui.dp(ctx, 88)),
				height    = ui.fill(),
				bg        = bg,
				justify   = .Center,
				cross     = .Center,
				clickable = true,
			}) {
				ui.label(ctx, action_label, ui.Options{font_size = ui.dp(ctx, 13), text_color = ui.rgb(255, 255, 255)})
			}
		}
	}
	return row_clicked, action_clicked
}

// Action_Item is one option in a mobile `action_sheet`.
Action_Item :: struct {
	label:       string,
	destructive: bool,
}

// action_sheet declares a bottom action menu with >=52 dp touch targets and a
// Cancel button. Dismisses on scrim tap, Cancel tap, or `ui.back_take`.
// Returns `(chosen_index, true)` when an item is tapped, or `(-1, false)`.
action_sheet :: proc(
	ctx: ^ui.Context,
	key: u64,
	open: ^bool,
	title: string,
	items: []Action_Item,
) -> (chosen: i32, picked: bool) {
	if open == nil || !open^ { return -1, false }
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)
	scrim_key := ui.key_from(key, "scrim")
	cancel_key := ui.key_from(key, "cancel")

	if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) ||
	   ui.signal(ctx, scrim_key).left_clicked || ui.signal(ctx, cancel_key).left_clicked {
		open^ = false
		return -1, false
	}

	if ui.column_scope(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		bg        = ui.rgba(0, 0, 0, 140),
		layer     = .Modal,
		justify   = .End,
		pad       = {l = max(ui.dp(ctx, 12), ui.Px(ins.left)), r = max(ui.dp(ctx, 12), ui.Px(ins.right)), b = max(ui.dp(ctx, 12), ui.Px(ins.bottom))},
		gap       = ui.dp(ctx, 8),
		clickable = true,
	}) {
		if ui.column_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fit(),
			bg        = th.colors.surface_raised,
			radius    = ui.dp(ctx, 16),
			clickable = true,
		}) {
			if len(title) > 0 {
				if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 40)), justify = .Center, cross = .Center}) {
					wdg.text(ctx, title, .Caption)
				}
				wdg.divider(ctx)
			}
			for item, i in items {
				ikey := ui.key_from_i(key, "act", u64(i))
				if ui.signal(ctx, ikey).left_clicked {
					open^ = false
					chosen = i32(i)
					picked = true
				}
				if i > 0 { wdg.divider(ctx) }
				ink := item.destructive ? th.colors.error : th.colors.on_surface
				if ui.row_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(ui.dp(ctx, 52)),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
				}) {
					ui.label(ctx, item.label, ui.Options{font_size = ui.dp(ctx, 15), text_color = ink})
				}
			}
		}
		if ui.row_scope(ctx, ui.Options{
			key       = cancel_key,
			width     = ui.fill(),
			height    = ui.fixed(ui.dp(ctx, 52)),
			bg        = th.colors.surface_raised,
			radius    = ui.dp(ctx, 16),
			justify   = .Center,
			cross     = .Center,
			clickable = true,
		}) {
			ui.label(ctx, "Cancel", ui.Options{font_size = ui.dp(ctx, 15), text_color = th.colors.accent})
		}
	}
	return chosen, picked
}
