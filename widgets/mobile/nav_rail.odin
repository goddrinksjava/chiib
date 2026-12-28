package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// nav_rail declares an adaptive vertical Navigation Rail (80 dp wide, left
// safe-area aware) for landscape phones and tablets. Returns true when
// `active^` changes.
nav_rail :: proc(ctx: ^ui.Context, key: u64, items: []Bottom_Nav_Item, active: ^i32) -> (changed: bool) {
	if len(items) == 0 || active == nil { return false }
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)

	if ui.row_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fit(),
		height = ui.fill(),
		bg     = th.colors.surface,
		pad    = {l = ui.Px(ins.left), t = ui.Px(ins.top), b = ui.Px(ins.bottom)},
	}) {
		if ui.column_scope(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, 80)),
			height = ui.fill(),
			pad    = ui.dp_pad_xy(ctx, 8, 12),
			gap    = ui.dp(ctx, 12),
			cross  = .Center,
		}) {
			for item, i in items {
				ikey := ui.key_from_i(key, "rail", u64(i))
				is_sel := active^ == i32(i)
				if ui.signal(ctx, ikey).left_clicked && !is_sel {
					active^ = i32(i)
					changed = true
					is_sel = true
				}
				if ui.column_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(ui.dp(ctx, 56)),
					justify   = .Center,
					cross     = .Center,
					gap       = ui.dp(ctx, 4),
					clickable = true,
					focusable = true,
				}) {
					ink := is_sel ? th.colors.accent : th.colors.on_surface_dim
					if ui.row_scope(ctx, ui.Options{
						width   = ui.fixed(ui.dp(ctx, 56)),
						height  = ui.fixed(ui.dp(ctx, 32)),
						bg      = is_sel ? th.colors.surface_selected : ui.Packed_Color(0),
						radius  = ui.dp(ctx, 16),
						justify = .Center,
						cross   = .Center,
					}) {
						glyph := len(item.icon) > 0 ? item.icon : (len(item.label) > 0 ? item.label[:1] : "")
						draw_icon_or_glyph(ctx, item.draw_icon, item.icon_user, glyph, 16, ink)
					}
					ui.label(ctx, item.label, ui.Options{font_size = ui.dp(ctx, 11), text_color = ink})
				}
			}
		}
		wdg.divider(ctx, true)
	}
	return changed
}
