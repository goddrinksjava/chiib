package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// List_Tile_Opts configures a touch-friendly Material 3 list tile (56–72 dp).
List_Tile_Opts :: struct {
	title:         string,
	subtitle:      string,
	leading_badge: string, // optional circular avatar/icon text
	trailing_text: string,
	selected:      bool,
	show_divider:  bool,
}

// list_tile declares a 56–72 dp touch-friendly mobile list row. Returns true
// when tapped.
list_tile :: proc(ctx: ^ui.Context, key: u64, opts: List_Tile_Opts) -> bool {
	th := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	bg := opts.selected ? th.colors.surface_selected : (ui.hovered(ctx, key) ? th.colors.surface_hover : ui.Packed_Color(0))
	h := len(opts.subtitle) > 0 ? ui.dp(ctx, 68) : ui.dp(ctx, 56)

	if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit()}) {
		if ui.row_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fixed(h),
			bg        = bg,
			pad       = ui.dp_pad_xy(ctx, 16, 8),
			gap       = ui.dp(ctx, 14),
			cross     = .Center,
			clickable = true,
			focusable = true,
		}) {
			if len(opts.leading_badge) > 0 {
				if ui.row_scope(ctx, ui.Options{
					width   = ui.fixed(ui.dp(ctx, 40)),
					height  = ui.fixed(ui.dp(ctx, 40)),
					bg      = th.colors.surface_selected,
					radius  = ui.dp(ctx, 20),
					justify = .Center,
					cross   = .Center,
				}) {
					ui.label(ctx, opts.leading_badge, ui.Options{
						font_size  = ui.dp(ctx, 14),
						text_color = th.colors.accent,
					})
				}
			}
			if ui.column_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), gap = ui.dp(ctx, 2)}) {
				wdg.text(ctx, opts.title)
				if len(opts.subtitle) > 0 { wdg.text(ctx, opts.subtitle, .Caption) }
			}
			if len(opts.trailing_text) > 0 {
				wdg.text(ctx, opts.trailing_text, .Caption)
			}
		}
		if opts.show_divider { wdg.divider(ctx) }
	}
	return sig.left_clicked
}
