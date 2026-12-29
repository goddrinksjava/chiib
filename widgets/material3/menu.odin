package material3

// Material 3 Dropdown Menu popup anchored to a trigger key with Level2
// elevation shadow, state layers, sparkle ripples, and click-outside dismiss.

import ui "chiib:ui"

// Menu_Item describes one entry in a Material 3 menu.
Menu_Item :: struct {
	label:         string,
	icon:          string,
	draw_icon:     Icon_Draw_Proc,
	icon_user:     rawptr,
	trailing:      string,
	disabled:      bool,
	divider_after: bool,
}

// menu declares a Material 3 floating menu anchored below `anchor_key` when
// `open^` is true. Returns the picked item index (0..len(items)-1), or -1 if
// no item was activated this frame. Closes `open^` on pick, Escape, or
// outside click.
menu :: proc(
	ctx: ^ui.Context,
	key: u64,
	anchor_key: u64,
	open: ^bool,
	items: []Menu_Item,
	min_width_dp: f32 = 160,
	loc := #caller_location,
) -> (picked: i32) {
	picked = -1
	if open == nil || !open^ || len(items) == 0 { return -1 }

	if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) || ui.press_outside(ctx, key) {
		open^ = false
		return -1
	}

	scheme := current_scheme(ctx)
	sh := elevation_shadow(ctx, scheme, .Level2)
	mw := ui.dp(ctx, min_width_dp > 0 ? min_width_dp : 160)
	k := clamp(spring_from(ctx, key ~ u64(0x4D335F4D454E555F), 0.0, 1.0, .Spatial_Fast, 0.005), 0, 1)
	ui.push_alpha(ctx, k)
	defer ui.pop_alpha(ctx)

	if ui.column_scope(ctx, ui.Options{
		key         = key,
		layer       = .Overlay,
		float       = ui.Float_Spec{anchor = anchor_key, at = .Below, dy = ui.dp(ctx, 4), keep_inside = true},
		squish      = 0.06 * (1.0 - k),
		width       = ui.Sizing{kind = .Fit, min = mw, max = ui.inf_px()},
		height      = ui.fit(),
		bg          = scheme.surface_container,
		radius      = ui.dp(ctx, current_shapes(ctx).extra_small),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad_xy(ctx, 0, 8),
		clickable   = true,
		sem         = ui.Sem_Opts{role = .Menu},
	}, loc) {
		for it, i in items {
			ikey := ui.key_from_i(key, "item", u64(i))
			dis := it.disabled || ui.scope_disabled(ctx)
			sig := ui.signal(ctx, ikey)
			if !dis && (sig.left_clicked || sig.activated) {
				picked = i32(i)
				open^ = false
			}
			if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }

			ink := dis ? with_alpha_muted(scheme.on_surface) : scheme.on_surface
			bg := state_layer_bg(ctx, ikey, 0, scheme.on_surface, sig, dis)
			node := ui.row(ctx, ui.Options{
				key       = ikey,
				width     = ui.fill(),
				height    = ui.fixed(ui.dp(ctx, 48)),
				bg        = bg,
				pad       = ui.dp_pad_xy(ctx, 12, 0),
				gap       = ui.dp(ctx, 12),
				cross     = .Center,
				clickable = !dis,
				focusable = !dis,
				sem       = ui.Sem_Opts{role = .Menu_Item, label = it.label},
			})
			ripple_attach(ctx, node, ikey, scheme.on_surface, sig, dis)
			if len(it.icon) > 0 || it.draw_icon != nil {
				draw_icon_or_glyph(ctx, it.draw_icon, it.icon_user, it.icon, 20, dis ? ink : scheme.on_surface_variant)
			}
			if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), hit = .Ignore}) {
				text(ctx, it.label, .Body_Large, {color = ink})
			}
			if len(it.trailing) > 0 {
				text(ctx, it.trailing, .Body_Small, {color = dis ? ink : scheme.on_surface_variant})
			}
			ui.end(ctx)
			if it.divider_after { divider(ctx) }
		}
		ui.debug_name_static(ctx, "material3.menu", loc = loc)
	}
	return picked
}
