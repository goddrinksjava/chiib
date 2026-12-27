package widgets

// Standard push button and square icon button with animated hover/press
// states, visible accent focus ring, and variant presets derived from Theme.

import "base:runtime"
import ui "chiib:ui"
import t "chiib:text"

// Button_Variant selects a semantic button appearance.
Button_Variant :: enum u8 {
	Default,
	Primary,
	Secondary,
	Ghost,
	Danger,
}

// Button_Style configures a button's appearance. Lengths are physical Px.
Button_Style :: struct {
	bg:           ui.Packed_Color,
	bg_hover:     ui.Packed_Color,
	bg_active:    ui.Packed_Color,
	border:       ui.Packed_Color,
	border_hover: ui.Packed_Color,
	text:         ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	border_w:     ui.Px,
	radius:       ui.Px,
	pad:          ui.Inset,
	gap:          ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// button_style_themed returns a variant's button style derived from `theme`,
// scaled for `ctx`.
button_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme, variant: Button_Variant = .Default) -> Button_Style {
	c := theme.colors
	bw := ui.dp(ctx, theme.shapes.border_w)
	st := Button_Style{
		focus_ring   = c.accent,
		border_w     = bw,
		radius       = ui.dp(ctx, theme.shapes.radius_m),
		pad          = ui.dp_inset(ctx, theme.spacing.m + 2, theme.spacing.s, theme.spacing.m + 2, theme.spacing.s),
		gap          = ui.dp(ctx, theme.spacing.s),
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		half_life_ms = 1000.0 / 60.0,
	}
	switch variant {
	case .Default:
		st.bg           = c.surface_raised
		st.bg_hover     = c.surface_hover
		st.bg_active    = c.surface_selected
		st.border       = c.border
		st.border_hover = c.border_hover
		st.text         = c.on_surface
	case .Primary:
		st.bg           = c.accent
		st.bg_hover     = blend_packed(c.accent, c.on_surface, 0.12)
		st.bg_active    = blend_packed(c.accent, c.background, 0.18)
		st.border       = c.accent
		st.border_hover = st.bg_hover
		st.text         = c.on_accent
	case .Secondary:
		st.bg           = c.surface
		st.bg_hover     = c.surface_hover
		st.bg_active    = c.surface_selected
		st.border       = c.border_raised
		st.border_hover = c.border_hover
		st.text         = c.on_surface
	case .Ghost:
		st.bg           = 0
		st.bg_hover     = c.surface_hover
		st.bg_active    = c.surface_selected
		st.border       = 0
		st.border_hover = 0
		st.text         = c.on_surface_dim
		st.border_w     = 0
	case .Danger:
		st.bg           = c.error
		st.bg_hover     = blend_packed(c.error, c.on_surface, 0.12)
		st.bg_active    = blend_packed(c.error, c.background, 0.18)
		st.border       = c.error
		st.border_hover = st.bg_hover
		st.text         = c.on_accent
	}
	return st
}

// button_style_default resolves a variant's button style from active theme
// and style scopes.
button_style_default :: proc(ctx: ^ui.Context, variant: Button_Variant = .Default) -> Button_Style {
	theme := current_theme_ptr(ctx)
	st := button_style_themed(ctx, theme, variant)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

@(private = "file")
button_impl :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	aria_label: string,
	debug_name: string,
	square: bool,
	variant: Button_Variant,
	style: Button_Style,
	loc: runtime.Source_Code_Location,
) -> ui.Signal {
	sty := merge_style(style, button_style_default(ctx, variant))
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	hovered := !disabled && sig.hovering
	pressed := !disabled && sig.dragging
	focused := widget_focused(ctx, key, disabled)

	if hovered { ui.cursor_request(ctx, .Hand) }

	hover_key := ui.key_from(key, "hover")
	target: f32 = hovered ? 1.0 : 0.0
	hk := ui.anim(ctx, hover_key, target, sty.half_life_ms, 0.005)
	if hk != target { ui.wake_next_frame(ctx) }

	bg := blend_packed(sty.bg, sty.bg_hover, hk)
	if pressed && sty.bg_active != 0 { bg = sty.bg_active }

	border_col := blend_packed(sty.border, sty.border_hover, hk)
	border_w := sty.border_w
	if focused && sty.focus_ring != 0 {
		border_col = sty.focus_ring
		border_w = max(border_w, ui.dp(ctx, 1.5))
	}

	w_sz := ui.sizing_fit()
	h_sz := ui.sizing_fit()
	pad := sty.pad
	gap := sty.gap
	if square {
		side := max(sty.font_size + sty.pad.t + sty.pad.b, ui.dp(ctx, 28))
		w_sz = ui.sizing_fixed(side)
		h_sz = ui.sizing_fixed(side)
		pad = {}
		gap = 0
	}

	if disabled { ui.push_alpha(ctx, 0.45) }
	ui.row(ctx, ui.Options{
		key = key,
		width = w_sz,
		height = h_sz,
		bg = bg,
		border = border_col,
		border_w = border_w,
		radius = sty.radius,
		pad = pad,
		gap = gap,
		justify = .Center,
		cross = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem = ui.Sem_Opts{
			role = .Button,
			label = aria_label != "" ? aria_label : label,
			states = disabled ? ui.Sem_State{.Disabled} : ui.Sem_State{},
		},
	})
	ui.debug_name_static(ctx, debug_name, loc = loc)
	if label != "" {
		ui.label(ctx, label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	if disabled {
		ui.pop_alpha(ctx)
		sig = {}
	}
	return sig
}

// button_signal declares a button and returns its interaction signal.
// Activates on left click or Enter/Space while focused. Disabled scope
// suppresses hover, cursor changes, and activation signals.
button_signal :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	variant: Button_Variant = .Default,
	style: Button_Style = {},
	loc := #caller_location,
) -> ui.Signal {
	assert(key != 0, "button requires a key")
	return button_impl(ctx, key, label, "", "button", false, variant, style, loc)
}

// button declares a button and returns true on the frame it is activated
// by click or by Enter/Space while focused.
button :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	variant: Button_Variant = .Default,
	style: Button_Style = {},
	loc := #caller_location,
) -> bool {
	sig := button_signal(ctx, key, label, variant, style, loc)
	return sig.left_clicked || sig.activated
}

// icon_button_glyph declares a square glyph-text icon button with an accessible
// aria_label and returns true on the frame it is activated.
icon_button_glyph :: proc(
	ctx: ^ui.Context,
	key: u64,
	icon_label: string,
	aria_label: string,
	variant: Button_Variant = .Ghost,
	style: Button_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "icon_button requires a key")
	sig := button_impl(ctx, key, icon_label, aria_label, "icon_button", true, variant, style, loc)
	return sig.left_clicked || sig.activated
}
