package material3

import "core:fmt"
import ui "chiib:ui"

// segmented_buttons declares a Material 3 pill-outlined segmented button bar
// (>=44 dp touch height). Returns true when `selected^` changes.
segmented_buttons :: proc(ctx: ^ui.Context, key: u64, labels: []string, selected: ^i32) -> (changed: bool) {
	if len(labels) == 0 || selected == nil { return false }
	th := current_scheme(ctx)
	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 44)),
		border   = th.outline_variant,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 22),
		clip     = .Local,
	}) {
		for lbl, i in labels {
			ikey := ui.key_from_i(key, "seg", u64(i))
			is_sel := selected^ == i32(i)
			sig := ui.signal(ctx, ikey)
			if sig.left_clicked && !is_sel {
				selected^ = i32(i)
				changed = true
				is_sel = true
			}
			if i > 0 { divider(ctx, true) }
			ink := is_sel ? th.on_secondary_container : th.on_surface
			seg_bg := state_layer_bg(ctx, ikey, is_sel ? th.secondary_container : ui.Packed_Color(0), ink, sig)
			node := ui.row(ctx, ui.Options{
				key       = ikey,
				width     = ui.grow(),
				height    = ui.fill(),
				bg        = seg_bg,
				justify   = .Center,
				cross     = .Center,
				clickable = true,
				focusable = true,
			})
			ripple_attach(ctx, node, ikey, ink, sig)
			txt := is_sel ? fmt.tprintf("✓ %s", lbl) : lbl
			ui.label(ctx, txt, ui.Options{
				font_size  = ui.dp(ctx, 13),
				text_color = ink,
			})
			ui.end(ctx)
		}
	}
	return changed
}
