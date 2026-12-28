package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// search_bar declares a Material 3 pill search bar (48 dp height) with an
// optional leading search icon, embedded `wdg.text_input`, and a clear button
// when non-empty. Returns `(changed, submitted)`.
search_bar :: proc(
	ctx: ^ui.Context,
	key: u64,
	placeholder: string,
	st: ^wdg.Text_Input_State,
	search_icon: wdg.Icon_Draw_Proc = nil,
	search_user: rawptr = nil,
	clear_icon: wdg.Icon_Draw_Proc = nil,
	clear_user: rawptr = nil,
) -> (changed, submitted: bool) {
	if st == nil { return false, false }
	th := wdg.current_theme(ctx)
	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 48)),
		bg       = th.colors.field,
		border   = th.colors.border,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 24),
		pad      = ui.dp_pad_xy(ctx, 14, 0),
		gap      = ui.dp(ctx, 8),
		cross    = .Center,
	}) {
		draw_icon_or_glyph(ctx, search_icon, search_user, "Q", 16, th.colors.on_surface_dim)
		res := wdg.text_input(
			ctx, ui.key_from(key, "in"),
			{width = ui.grow(), height = ui.fill()},
			{placeholder = placeholder},
			st,
			wdg.Text_Input_Style{bg = 0, no_border = true},
		)
		changed = res.changed
		submitted = res.committed
		if len(st.text) > 0 {
			ckey := ui.key_from(key, "clr")
			if ui.signal(ctx, ckey).left_clicked {
				clear(&st.text)
				st.head = 0
				st.anchor = 0
				changed = true
			}
			if ui.row_scope(ctx, ui.Options{
				key       = ckey,
				width     = ui.fixed(ui.dp(ctx, 32)),
				height    = ui.fixed(ui.dp(ctx, 32)),
				radius    = ui.dp(ctx, 16),
				justify   = .Center,
				cross     = .Center,
				clickable = true,
			}) {
				draw_icon_or_glyph(ctx, clear_icon, clear_user, "x", 14, th.colors.on_surface_dim)
			}
		}
	}
	return changed, submitted
}
