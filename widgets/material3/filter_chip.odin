package material3

// Material 3 Chip family: Filter, Assist, Input (with dismiss button), and
// Suggestion chips with state layers and radial sparkle ink ripples.

import ui "chiib:ui"

// Chip_Opts configures an assist, input, or suggestion chip.
Chip_Opts :: struct {
	icon:      string,
	draw_icon: Icon_Draw_Proc,
	icon_user: rawptr,
	elevated:  bool,
	disabled:  bool,
}

// filter_chip declares a Material 3 filter chip pill (36 dp height) with tonal
// selection highlight, state layer, and sparkle ripple. Returns true when tapped.
filter_chip :: proc(ctx: ^ui.Context, key: u64, label: string, selected: bool) -> bool {
	th := current_scheme(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	bg := selected ? th.secondary_container : th.surface
	bdr := selected ? th.primary : th.outline_variant
	ink := selected ? th.on_secondary_container : th.on_surface
	bg = state_layer_bg(ctx, key, bg, ink, sig)
	node := ui.row(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 36)),
		bg        = bg,
		border    = bdr,
		border_w  = ui.dp(ctx, 1),
		radius    = ui.dp(ctx, current_shapes(ctx).small),
		pad       = ui.dp_pad_xy(ctx, 14, 0),
		gap       = ui.dp(ctx, 6),
		cross     = .Center,
		clickable = true,
		focusable = true,
	})
	ripple_attach(ctx, node, key, ink, sig)
	if selected {
		ui.label(ctx, "✓", ui.Options{font_size = ui.dp(ctx, 13), text_color = ink, hit = .Ignore})
	}
	text(ctx, label, .Label_Large, {color = ink, hit = .Ignore})
	ui.end(ctx)
	return sig.left_clicked || sig.activated
}

// assist_chip declares a Material 3 Assist Chip (action trigger with optional
// leading icon). Returns true when clicked or activated.
assist_chip :: proc(ctx: ^ui.Context, key: u64, label: string, opts: Chip_Opts = {}, loc := #caller_location) -> bool {
	return chip_common(ctx, key, label, opts, false, loc)
}

// suggestion_chip declares a Material 3 Suggestion Chip (dynamically generated
// recommendation pill). Returns true when clicked or activated.
suggestion_chip :: proc(ctx: ^ui.Context, key: u64, label: string, opts: Chip_Opts = {}, loc := #caller_location) -> bool {
	return chip_common(ctx, key, label, opts, false, loc)
}

// input_chip declares a Material 3 Input Chip (e.g. tag or recipient) with
// optional selection state and trailing dismiss button (`×`). Returns
// `(clicked, dismissed)`.
input_chip :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	selected := false,
	dismissible := true,
	opts: Chip_Opts = {},
	loc := #caller_location,
) -> (clicked, dismissed: bool) {
	th := current_scheme(ctx)
	dis := opts.disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }

	bg := selected ? th.secondary_container : th.surface
	bdr := selected ? ui.Packed_Color(0) : th.outline
	ink := selected ? th.on_secondary_container : th.on_surface_variant
	if dis {
		ink = with_alpha_muted(ink)
		bdr = with_alpha_muted(th.outline)
	} else {
		bg = state_layer_bg(ctx, key, bg, ink, sig, dis)
	}

	node := ui.row(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 32)),
		bg        = bg,
		border    = bdr,
		border_w  = bdr != 0 ? ui.dp(ctx, 1) : 0,
		radius    = ui.dp(ctx, current_shapes(ctx).small),
		pad       = ui.Inset{l = ui.dp(ctx, 12), r = ui.dp(ctx, dismissible ? 6 : 12)},
		gap       = ui.dp(ctx, 6),
		cross     = .Center,
		clickable = !dis,
		focusable = !dis,
	}, loc)
	ripple_attach(ctx, node, key, ink, sig, dis)
	if len(opts.icon) > 0 || opts.draw_icon != nil {
		draw_icon_or_glyph(ctx, opts.draw_icon, opts.icon_user, opts.icon, 16, ink)
	}
	text(ctx, label, .Label_Large, {color = ink, hit = .Ignore})
	if dismissible {
		dkey := ui.key_from(key, "dismiss")
		dsig := ui.signal(ctx, dkey)
		if !dis && (dsig.left_clicked || dsig.activated) { dismissed = true }
		if ui.row_scope(ctx, ui.Options{
			key       = dkey,
			width     = ui.fixed(ui.dp(ctx, 22)),
			height    = ui.fixed(ui.dp(ctx, 22)),
			radius    = ui.dp(ctx, 11),
			bg        = state_layer_bg(ctx, dkey, 0, ink, dsig, dis),
			justify   = .Center,
			cross     = .Center,
			clickable = !dis,
			focusable = !dis,
			sem       = ui.Sem_Opts{role = .Button, label = "Remove"},
		}) {
			ui.label(ctx, "×", ui.Options{font_size = ui.dp(ctx, 14), text_color = ink, hit = .Ignore})
		}
	}
	ui.end(ctx)
	clicked = !dis && !dismissed && (sig.left_clicked || sig.activated)
	return clicked, dismissed
}

@(private = "file")
chip_common :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	opts: Chip_Opts,
	selected: bool,
	loc := #caller_location,
) -> bool {
	th := current_scheme(ctx)
	dis := opts.disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	if sig.hovering && !dis { ui.cursor_request(ctx, .Hand) }

	bg := opts.elevated ? th.surface_container_low : (selected ? th.secondary_container : th.surface)
	bdr := opts.elevated ? ui.Packed_Color(0) : th.outline
	ink := th.on_surface
	elev: Elevation_Level = opts.elevated && !dis ? (sig.hovering ? .Level2 : .Level1) : .Level0
	if dis {
		ink = with_alpha_muted(ink)
		bdr = opts.elevated ? 0 : with_alpha_muted(th.outline)
	} else {
		bg = state_layer_bg(ctx, key, bg, ink, sig, dis)
	}
	sh := elevation_shadow(ctx, th, elev)

	node := ui.row(ctx, ui.Options{
		key         = key,
		width       = ui.fit(),
		height      = ui.fixed(ui.dp(ctx, 32)),
		bg          = bg,
		border      = bdr,
		border_w    = bdr != 0 ? ui.dp(ctx, 1) : 0,
		radius      = ui.dp(ctx, current_shapes(ctx).small),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad_xy(ctx, 12, 0),
		gap         = ui.dp(ctx, 6),
		cross       = .Center,
		clickable   = !dis,
		focusable   = !dis,
	}, loc)
	ripple_attach(ctx, node, key, ink, sig, dis)
	if len(opts.icon) > 0 || opts.draw_icon != nil {
		draw_icon_or_glyph(ctx, opts.draw_icon, opts.icon_user, opts.icon, 16, dis ? ink : th.primary)
	}
	text(ctx, label, .Label_Large, {color = ink, hit = .Ignore})
	ui.end(ctx)
	return !dis && (sig.left_clicked || sig.activated)
}
