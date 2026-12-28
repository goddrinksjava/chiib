package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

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
