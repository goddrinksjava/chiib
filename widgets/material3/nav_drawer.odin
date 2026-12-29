package material3

// Material 3 Navigation Drawer (Standard & Modal) with pill-shaped active
// destinations, badges, elevation shadow, and scrim dismiss.

import ui "chiib:ui"

// Nav_Drawer_Variant selects Standard (persistent inline) or Modal (overlay
// with scrim) navigation drawer behavior.
Nav_Drawer_Variant :: enum u8 {
	Standard,
	Modal,
}

// Nav_Drawer_Item describes one navigation drawer destination.
Nav_Drawer_Item :: struct {
	label:     string,
	icon:      string,
	draw_icon: Icon_Draw_Proc,
	icon_user: rawptr,
	badge:     string,
}

// nav_drawer declares a Material 3 navigation drawer. For `.Modal`, `open^`
// controls visibility and is set to false on scrim click, Escape, or item pick.
// Returns true when `active^` changes.
nav_drawer :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Nav_Drawer_Item,
	active: ^i32,
	open: ^bool = nil,
	variant: Nav_Drawer_Variant = .Standard,
	header: string = "",
	width_dp: f32 = 300,
	loc := #caller_location,
) -> (changed: bool) {
	if active == nil { return false }
	if variant == .Modal && (open == nil || !open^) { return false }

	scheme := current_scheme(ctx)
	w_dp := width_dp > 0 ? width_dp : 300

	if variant == .Modal {
		if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) {
			open^ = false
			return false
		}
		scrim_key := ui.key_from(key, "scrim")
		if ui.signal(ctx, scrim_key).left_clicked {
			open^ = false
			return false
		}
		open_k := clamp(spring_from(ctx, key ~ u64(0x4D335F4452415752), 0.0, 1.0, .Spatial_Default, 0.005), 0, 1)
		scrim_col := ui.rgba(
			u8((u32(scheme.scrim) >> 24) & 0xFF),
			u8((u32(scheme.scrim) >> 16) & 0xFF),
			u8((u32(scheme.scrim) >> 8) & 0xFF),
			u8(82.0 * open_k),
		)
		if ui.row_scope(ctx, ui.Options{
			key       = scrim_key,
			layer     = .Modal,
			width     = ui.fixed(ctx.avail.x),
			height    = ui.fixed(ctx.avail.y),
			bg        = scrim_col,
			clickable = true,
		}) {
			changed = nav_drawer_body(ctx, key, items, active, open, true, header, max(w_dp * open_k, 1.0), loc)
		}
		return changed
	}

	return nav_drawer_body(ctx, key, items, active, open, false, header, w_dp, loc)
}

@(private = "file")
nav_drawer_body :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Nav_Drawer_Item,
	active: ^i32,
	open: ^bool,
	is_modal: bool,
	header: string,
	width_dp: f32,
	loc := #caller_location,
) -> (changed: bool) {
	scheme := current_scheme(ctx)
	sh := elevation_shadow(ctx, scheme, is_modal ? .Level1 : .Level0)
	panel_bg := is_modal ? scheme.surface_container_low : scheme.surface

	if ui.column_scope(ctx, ui.Options{
		key         = key,
		width       = ui.fixed(ui.dp(ctx, width_dp)),
		height      = ui.fill(),
		bg          = panel_bg,
		radius      = is_modal ? ui.dp(ctx, DEFAULT_SHAPES.large) : 0,
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad(ctx, 12),
		gap         = ui.dp(ctx, 4),
		clickable   = is_modal, // absorb clicks inside modal drawer
	}, loc) {
		if len(header) > 0 {
			if ui.row_scope(ctx, ui.Options{
				width  = ui.fill(),
				height = ui.fixed(ui.dp(ctx, 48)),
				pad    = ui.dp_pad_xy(ctx, 16, 0),
				cross  = .Center,
			}) {
				text(ctx, header, .Title_Small, {color = scheme.on_surface_variant})
			}
		}
		for it, i in items {
			ikey := ui.key_from_i(key, "item", u64(i))
			is_sel := active^ == i32(i)
			sig := ui.signal(ctx, ikey)
			if sig.left_clicked || sig.activated {
				if !is_sel {
					active^ = i32(i)
					changed = true
					is_sel = true
				}
				if is_modal && open != nil { open^ = false }
			}
			if sig.hovering { ui.cursor_request(ctx, .Hand) }

			ink := is_sel ? scheme.on_secondary_container : scheme.on_surface_variant
			base_bg := is_sel ? scheme.secondary_container : ui.Packed_Color(0)
			bg := state_layer_bg(ctx, ikey, base_bg, ink, sig)

			node := ui.row(ctx, ui.Options{
				key       = ikey,
				width     = ui.fill(),
				height    = ui.fixed(ui.dp(ctx, 56)),
				bg        = bg,
				radius    = ui.dp(ctx, 28),
				pad       = ui.dp_pad_xy(ctx, 16, 0),
				gap       = ui.dp(ctx, 12),
				cross     = .Center,
				clickable = true,
				focusable = true,
				sem       = ui.Sem_Opts{
					role   = .List_Item,
					label  = it.label,
					states = is_sel ? ui.Sem_State{.Selected} : {},
				},
			})
			ripple_attach(ctx, node, ikey, ink, sig)
			if len(it.icon) > 0 || it.draw_icon != nil {
				draw_icon_or_glyph(ctx, it.draw_icon, it.icon_user, it.icon, 20, ink)
			}
			if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), hit = .Ignore}) {
				text(ctx, it.label, .Label_Large, {color = ink})
			}
			if len(it.badge) > 0 {
				text(ctx, it.badge, .Label_Large, {color = ink})
			}
			ui.end(ctx)
		}
		ui.debug_name_static(ctx, "material3.nav_drawer", loc = loc)
	}
	return changed
}
