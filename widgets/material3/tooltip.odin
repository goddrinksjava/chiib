package material3

// Material 3 Tooltip (Plain & Rich) displayed while an anchor is hovered or
// keyboard-focused.

import ui "chiib:ui"

// Tooltip_Variant selects Plain (inverse-surface compact pill) or Rich
// (elevated surface_container card with optional title).
Tooltip_Variant :: enum u8 {
	Plain,
	Rich,
}

// tooltip declares a Material 3 tooltip anchored to `anchor_key` whenever that
// anchor is hovered or focused.
tooltip :: proc(
	ctx: ^ui.Context,
	key: u64,
	anchor_key: u64,
	message: string,
	title: string = "",
	variant: Tooltip_Variant = .Plain,
	loc := #caller_location,
) {
	if anchor_key == 0 || (len(message) == 0 && len(title) == 0) { return }
	visible := ui.hovered(ctx, anchor_key) || ui.focus_visible(ctx, anchor_key)
	if !visible { return }

	scheme := current_scheme(ctx)
	fspec := ui.Float_Spec{anchor = anchor_key, at = .Below, dy = ui.dp(ctx, 6), keep_inside = true}
	k := clamp(spring_from(ctx, key ~ u64(0x4D335F5449505F4B), 0.0, 1.0, .Effects_Fast, 0.005), 0, 1)
	ui.push_alpha(ctx, k)
	defer ui.pop_alpha(ctx)

	if variant == .Plain {
		if ui.row_scope(ctx, ui.Options{
			key    = key,
			layer  = .Tooltip,
			float  = fspec,
			width  = ui.fit(),
			height = ui.fit(),
			bg     = scheme.inverse_surface,
			radius = ui.dp(ctx, current_shapes(ctx).extra_small),
			pad    = ui.dp_pad_xy(ctx, 8, 4),
			hit    = .Ignore,
		}, loc) {
			text(ctx, message, .Body_Small, {color = scheme.inverse_on_surface})
			ui.debug_name_static(ctx, "material3.tooltip", loc = loc)
		}
		return
	}

	sh := elevation_shadow(ctx, scheme, .Level2)
	if ui.column_scope(ctx, ui.Options{
		key         = key,
		layer       = .Tooltip,
		float       = fspec,
		width       = ui.Sizing{kind = .Fit, max = ui.dp(ctx, 312)},
		height      = ui.fit(),
		bg          = scheme.surface_container,
		radius      = ui.dp(ctx, current_shapes(ctx).medium),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad_xy(ctx, 16, 12),
		gap         = ui.dp(ctx, 4),
		hit         = .Ignore,
	}, loc) {
		if len(title) > 0 {
			text(ctx, title, .Title_Small, {color = scheme.on_surface_variant})
		}
		if len(message) > 0 {
			text(ctx, message, .Body_Medium, {color = scheme.on_surface_variant})
		}
		ui.debug_name_static(ctx, "material3.tooltip", loc = loc)
	}
}
