package material3

import ui "chiib:ui"

// picker declares a touch-friendly scrollable option picker (48 dp rows) with
// highlighted selection. Returns true when `selected^` changes.
picker :: proc(
	ctx: ^ui.Context,
	key: u64,
	options: []string,
	selected: ^i32,
	scroll_st: ^ui.Scroll_State,
	visible_rows: int = 5,
) -> (changed: bool) {
	if len(options) == 0 || selected == nil || scroll_st == nil { return false }
	th := current_scheme(ctx)
	rows := max(visible_rows, 3)
	row_h := ui.dp(ctx, 48)
	box_h := ui.Px(f32(row_h) * f32(rows))

	if ui.column_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(box_h),
		bg       = th.surface,
		border   = th.outline_variant,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 12),
		clip     = .Local,
	}) {
		if ui.scroll_scope(ctx, {key = ui.key_from(key, "sc"), width = ui.fill(), height = ui.fill(), thumbs = {.Y}}, scroll_st) {
			for opt, i in options {
				ikey := ui.key_from_i(key, "opt", u64(i))
				is_sel := selected^ == i32(i)
				if ui.signal(ctx, ikey).left_clicked && !is_sel {
					selected^ = i32(i)
					changed = true
					is_sel = true
				}
				if ui.row_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(row_h),
					bg        = is_sel ? th.secondary_container : ui.Packed_Color(0),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
				}) {
					ui.label(ctx, opt, ui.Options{
						font_size  = ui.dp(ctx, 15),
						text_color = is_sel ? th.primary : th.on_surface,
					})
				}
			}
		}
	}
	return changed
}
