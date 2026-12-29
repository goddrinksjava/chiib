package material3

import ui "chiib:ui"

// List_Tile_Opts configures a touch-friendly Material 3 list tile (56–72 dp).
List_Tile_Opts :: struct {
	title:         string,
	subtitle:      string,
	leading_badge: string, // optional circular avatar/icon text
	trailing_text: string,
	selected:      bool,
	show_divider:  bool,
}

// List_Tile_Scope_Opts configures a composable Material 3 list tile row.
List_Tile_Scope_Opts :: struct {
	selected:     bool,
	show_divider: bool,
	height_dp:    f32, // 0 defaults to 56 dp
	bg:           ui.Packed_Color,
}

// list_tile_scope opens a composable Material 3 list row (with state layer,
// sparkle ripple, and optional divider) for custom leading/body/trailing
// children. Query `ui.signal(ctx, key).left_clicked` for tap detection.
@(deferred_in = list_tile_scope_end)
list_tile_scope :: proc(ctx: ^ui.Context, key: u64, opts: List_Tile_Scope_Opts = {}) -> bool {
	th := current_scheme(ctx)
	sig := ui.signal(ctx, key)
	base_bg := opts.bg != 0 ? opts.bg : (opts.selected ? th.secondary_container : ui.Packed_Color(0))
	ink := opts.selected ? th.on_secondary_container : th.on_surface
	bg := state_layer_bg(ctx, key, base_bg, ink, sig)
	h := ui.dp(ctx, opts.height_dp > 0 ? opts.height_dp : 56)

	ui.column(ctx, ui.Options{width = ui.fill(), height = ui.fit()})
	node := ui.row(ctx, ui.Options{
		key       = key,
		width     = ui.fill(),
		height    = ui.fixed(h),
		bg        = bg,
		pad       = ui.dp_pad_xy(ctx, 16, 8),
		gap       = ui.dp(ctx, 14),
		cross     = .Center,
		clickable = true,
		focusable = true,
	})
	ripple_attach(ctx, node, key, ink, sig)
	return true
}

list_tile_scope_end :: proc(ctx: ^ui.Context, _: u64, opts: List_Tile_Scope_Opts) {
	ui.end(ctx) // row
	if opts.show_divider { divider(ctx) }
	ui.end(ctx) // column
}

// list_tile declares a 56–68 dp touch-friendly mobile list row (thin wrapper
// over `list_tile_scope`). Returns true when tapped.
list_tile :: proc(ctx: ^ui.Context, key: u64, opts: List_Tile_Opts) -> bool {
	th := current_scheme(ctx)
	sig := ui.signal(ctx, key)
	h_dp: f32 = len(opts.subtitle) > 0 ? 68 : 56
	if list_tile_scope(ctx, key, {selected = opts.selected, show_divider = opts.show_divider, height_dp = h_dp}) {
		if len(opts.leading_badge) > 0 {
			if ui.row_scope(ctx, ui.Options{
				width   = ui.fixed(ui.dp(ctx, 40)),
				height  = ui.fixed(ui.dp(ctx, 40)),
				bg      = th.secondary_container,
				radius  = ui.dp(ctx, 20),
				justify = .Center,
				cross   = .Center,
			}) {
				ui.label(ctx, opts.leading_badge, ui.Options{
					font_size  = ui.dp(ctx, 14),
					text_color = th.primary,
				})
			}
		}
		if ui.column_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), gap = ui.dp(ctx, 2)}) {
			text(ctx, opts.title)
			if len(opts.subtitle) > 0 { text(ctx, opts.subtitle, .Body_Small) }
		}
		if len(opts.trailing_text) > 0 {
			text(ctx, opts.trailing_text, .Body_Small)
		}
	}
	return sig.left_clicked
}
