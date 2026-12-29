package material3

// Material 3 Icon Button (Standard, Filled, Tonal, Outlined) with optional
// toggle selection state, state layer, and radial sparkle ripple.

import ui "chiib:ui"

// Icon_Button_Variant selects a Material 3 icon button emphasis.
Icon_Button_Variant :: enum u8 {
	Standard,
	Filled,
	Tonal,
	Outlined,
}

// Icon_Button_Opts configures a Material 3 icon button.
Icon_Button_Opts :: struct {
	icon:       string,         // text/glyph fallback when draw_icon is nil
	draw_icon:  Icon_Draw_Proc, // optional vector icon proc
	icon_user:  rawptr,
	label:      string,         // accessible semantic label
	selected:   bool,           // toggle selected state
	toggleable: bool,           // when true, uses M3 selected/unselected toggle roles
	disabled:   bool,
	size_dp:    f32,            // 0 defaults to 40 dp
}

// icon_button declares a Material 3 circular icon button (40 dp default) and
// returns true when clicked or activated.
icon_button :: proc(
	ctx: ^ui.Context,
	key: u64,
	variant: Icon_Button_Variant = .Standard,
	opts: Icon_Button_Opts = {},
	loc := #caller_location,
) -> bool {
	scheme := current_scheme(ctx)
	disabled := opts.disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	activated := !disabled && (sig.left_clicked || sig.activated)
	if sig.hovering && !disabled { ui.cursor_request(ctx, .Hand) }

	bg: ui.Packed_Color
	fg: ui.Packed_Color
	border: ui.Packed_Color
	switch variant {
	case .Standard:
		bg = 0
		fg = (opts.toggleable && opts.selected) ? scheme.primary : scheme.on_surface_variant
	case .Filled:
		if opts.toggleable && !opts.selected {
			bg = scheme.surface_container_highest
			fg = scheme.primary
		} else {
			bg = scheme.primary
			fg = scheme.on_primary
		}
	case .Tonal:
		if opts.toggleable && !opts.selected {
			bg = scheme.surface_container_highest
			fg = scheme.on_surface_variant
		} else {
			bg = scheme.secondary_container
			fg = scheme.on_secondary_container
		}
	case .Outlined:
		if opts.toggleable && opts.selected {
			bg = scheme.inverse_surface
			fg = scheme.inverse_on_surface
		} else {
			bg = 0
			fg = scheme.on_surface_variant
			border = scheme.outline
		}
	}
	if disabled {
		bg = 0
		fg = with_alpha_muted(fg)
	} else {
		bg = state_layer_bg(ctx, key, bg, fg, sig, disabled)
	}

	sz_dp := opts.size_dp > 0 ? opts.size_dp : 40
	sz := ui.dp(ctx, sz_dp)
	sem_states: ui.Sem_State
	if opts.toggleable && opts.selected { sem_states += {.Checked} }
	node := ui.row(ctx, ui.Options{
		key       = key,
		width     = ui.fixed(sz),
		height    = ui.fixed(sz),
		bg        = bg,
		border    = border,
		border_w  = border != 0 ? ui.dp(ctx, 1) : 0,
		radius    = sz * 0.5,
		justify   = .Center,
		cross     = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{
			role   = .Button,
			label  = len(opts.label) > 0 ? opts.label : opts.icon,
			states = sem_states,
		},
	}, loc)
	ripple_attach(ctx, node, key, fg, sig, disabled)
	draw_icon_or_glyph(ctx, opts.draw_icon, opts.icon_user, opts.icon, sz_dp * 0.5, fg)
	ui.debug_name_static(ctx, "material3.icon_button", loc = loc)
	ui.end(ctx)
	return activated
}
