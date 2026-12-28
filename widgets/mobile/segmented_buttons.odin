package mobile

import "core:fmt"
import ui "chiib:ui"
import wdg "chiib:widgets"

// segmented_buttons declares a Material 3 pill-outlined segmented button bar
// (>=44 dp touch height). Returns true when `selected^` changes.
segmented_buttons :: proc(ctx: ^ui.Context, key: u64, labels: []string, selected: ^i32) -> (changed: bool) {
	if len(labels) == 0 || selected == nil { return false }
	th := wdg.current_theme(ctx)
	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 44)),
		border   = th.colors.border,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 22),
		clip     = .Local,
	}) {
		for lbl, i in labels {
			ikey := ui.key_from_i(key, "seg", u64(i))
			is_sel := selected^ == i32(i)
			if ui.signal(ctx, ikey).left_clicked && !is_sel {
				selected^ = i32(i)
				changed = true
				is_sel = true
			}
			if i > 0 { wdg.divider(ctx, true) }
			if ui.row_scope(ctx, ui.Options{
				key       = ikey,
				width     = ui.grow(),
				height    = ui.fill(),
				bg        = is_sel ? th.colors.surface_selected : ui.Packed_Color(0),
				justify   = .Center,
				cross     = .Center,
				clickable = true,
				focusable = true,
			}) {
				txt := is_sel ? fmt.tprintf("✓ %s", lbl) : lbl
				ui.label(ctx, txt, ui.Options{
					font_size  = ui.dp(ctx, 13),
					text_color = is_sel ? th.colors.accent : th.colors.on_surface,
				})
			}
		}
	}
	return changed
}
