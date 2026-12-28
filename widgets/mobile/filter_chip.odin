package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// filter_chip declares a Material 3 filter chip pill (36 dp height, >=44 dp
// touch width) with tonal selection highlight. Returns true when tapped.
filter_chip :: proc(ctx: ^ui.Context, key: u64, label: string, selected: bool) -> bool {
	th := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	bg := selected ? th.colors.surface_selected : th.colors.surface
	bdr := selected ? th.colors.accent : th.colors.border
	ink := selected ? th.colors.accent : th.colors.on_surface
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 36)),
		bg        = bg,
		border    = bdr,
		border_w  = ui.dp(ctx, 1),
		radius    = ui.dp(ctx, 18),
		pad       = ui.dp_pad_xy(ctx, 14, 0),
		gap       = ui.dp(ctx, 6),
		cross     = .Center,
		clickable = true,
		focusable = true,
	}) {
		if selected {
			ui.label(ctx, "✓", ui.Options{font_size = ui.dp(ctx, 13), text_color = ink})
		}
		ui.label(ctx, label, ui.Options{font_size = ui.dp(ctx, 13), text_color = ink})
	}
	return sig.left_clicked
}
