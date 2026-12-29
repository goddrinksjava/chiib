package material3

// Material 3 Tabs (Primary and Secondary) with state layers, sparkle ripples,
// and active indicator bar.

import ui "chiib:ui"

// Tab_Variant selects Material 3 Primary or Secondary tabs.
Tab_Variant :: enum u8 {
	Primary,
	Secondary,
}

// Tab_Item describes one tab destination.
Tab_Item :: struct {
	label:     string,
	icon:      string,
	draw_icon: Icon_Draw_Proc,
	icon_user: rawptr,
}

// tabs declares a Material 3 tab bar and updates `active^` on click or
// keyboard activation. Returns true when `active^` changes.
tabs :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Tab_Item,
	active: ^i32,
	variant: Tab_Variant = .Primary,
	loc := #caller_location,
) -> (changed: bool) {
	if len(items) == 0 || active == nil { return false }
	scheme := current_scheme(ctx)

	has_icons := false
	for it in items {
		if len(it.icon) > 0 || it.draw_icon != nil {
			has_icons = true
			break
		}
	}
	tab_h := (variant == .Primary && has_icons) ? ui.dp(ctx, 64) : ui.dp(ctx, 48)

	if ui.column_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fit(),
		bg     = scheme.surface,
	}, loc) {
		if ui.row_scope(ctx, ui.Options{
			width  = ui.fill(),
			height = ui.fixed(tab_h),
		}) {
			for it, i in items {
				ikey := ui.key_from_i(key, "tab", u64(i))
				is_sel := active^ == i32(i)
				sig := ui.signal(ctx, ikey)
				if (sig.left_clicked || sig.activated) && !is_sel {
					active^ = i32(i)
					changed = true
					is_sel = true
				}
				if sig.hovering { ui.cursor_request(ctx, .Hand) }

				ink := is_sel ? (variant == .Primary ? scheme.primary : scheme.on_surface) : scheme.on_surface_variant
				tab_bg := state_layer_bg(ctx, ikey, 0, ink, sig)

				node := ui.column(ctx, ui.Options{
					key       = ikey,
					width     = ui.grow(),
					height    = ui.fill(),
					bg        = tab_bg,
					justify   = .End,
					cross     = .Center,
					clickable = true,
					focusable = true,
					sem       = ui.Sem_Opts{
						role   = .Tab,
						label  = it.label,
						states = is_sel ? ui.Sem_State{.Selected} : {},
					},
				})
				ripple_attach(ctx, node, ikey, ink, sig)
				if ui.column_scope(ctx, ui.Options{
					width   = ui.fill(),
					height  = ui.grow(),
					justify = .Center,
					cross   = .Center,
					gap     = ui.dp(ctx, 2),
					hit     = .Ignore,
				}) {
					if variant == .Primary && (len(it.icon) > 0 || it.draw_icon != nil) {
						draw_icon_or_glyph(ctx, it.draw_icon, it.icon_user, it.icon, 20, ink)
					}
					if len(it.label) > 0 {
						text(ctx, it.label, .Title_Small, {color = ink})
					}
				}
				// Spring-animated active indicator bar
				ind_t := spring(ctx, ikey ~ u64(0x4D335F5441425F49), is_sel ? 1.0 : 0.0, .Spatial_Fast, 0.01)
				ind_h := variant == .Primary ? ui.dp(ctx, 3) : ui.dp(ctx, 2)
				ind_w := variant == .Primary ? ui.fixed(ui.dp(ctx, 48 * clamp(ind_t, 0, 1.1))) : ui.sizing_pct(clamp(ind_t, 0, 1))
				ui.box(ctx, ui.Options{
					width  = ind_w,
					height = ui.fixed(ind_h),
					bg     = ind_t > 0.01 ? scheme.primary : 0,
					radius = variant == .Primary ? ui.dp(ctx, 2) : 0,
					hit    = .Ignore,
				})
				ui.end(ctx)
			}
		}
		divider(ctx)
		ui.debug_name_static(ctx, "material3.tabs", loc = loc)
	}
	return changed
}
