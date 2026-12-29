package material3

import ui "chiib:ui"
import r "chiib:render"

// Icon_Draw_Proc paints a vector icon inside node-local bounds with a linear
// color, compatible with chiib-icons generated draw procs.
Icon_Draw_Proc :: #type proc(dl: ^ui.Draw_List, box: ui.Rect, col: r.Color, user: rawptr)

// Divider_Style configures a Material 3 divider. Zero fields use the active
// scheme outline-variant and a 1 dp hairline.
Divider_Style :: struct {
	color:     ui.Packed_Color,
	thickness: ui.Px,
}

// divider declares a horizontal or vertical Material 3 divider.
divider :: proc(
	ctx: ^ui.Context,
	vertical := false,
	style: Divider_Style = {},
	loc := #caller_location,
) {
	scheme := current_scheme(ctx)
	color := style.color != 0 ? style.color : scheme.outline_variant
	thickness := style.thickness > 0 ? style.thickness : ui.dp(ctx, 1)
	ui.box(ctx, ui.Options{
		width  = vertical ? ui.fixed(thickness) : ui.fill(),
		height = vertical ? ui.fill() : ui.fixed(thickness),
		bg     = color,
		hit    = .Ignore,
	}, loc)
}

// Badge_Style configures a Material 3 badge pill. Zero fields use the active
// scheme primary-container / on-primary-container roles.
Badge_Style :: struct {
	bg: ui.Packed_Color,
	fg: ui.Packed_Color,
}

// badge declares a compact Material 3 badge pill.
badge :: proc(ctx: ^ui.Context, label: string, style: Badge_Style = {}, loc := #caller_location) {
	scheme := current_scheme(ctx)
	bg := style.bg != 0 ? style.bg : scheme.primary_container
	fg := style.fg != 0 ? style.fg : scheme.on_primary_container
	if ui.row_scope(ctx, ui.Options{
		width  = ui.fit(),
		height = ui.fit(),
		bg     = bg,
		radius = ui.dp(ctx, 8),
		pad    = ui.dp_pad_xy(ctx, 8, 2),
		cross  = .Center,
	}) {
		text(ctx, label, .Label_Small, {color = fg})
	}
}

// Button_Variant selects a Material 3 button emphasis.
Button_Variant :: enum u8 { Filled, Tonal, Outlined, Text, Elevated, Danger }

// Button_Opts configures a Material 3 button.
Button_Opts :: struct {
	height:   ui.Px,
	disabled: bool,
}

// button declares a Material 3 button and returns true when clicked or
// activated. It uses the active Material 3 color scheme directly.
button :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	variant: Button_Variant = .Filled,
	opts: Button_Opts = {},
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
	case .Filled:
		bg = scheme.primary
		fg = scheme.on_primary
	case .Tonal:
		bg = scheme.secondary_container
		fg = scheme.on_secondary_container
	case .Outlined:
		bg = 0
		fg = scheme.primary
		border = scheme.outline
	case .Text:
		bg = 0
		fg = scheme.primary
	case .Elevated:
		bg = scheme.surface_container_low
		fg = scheme.primary
	case .Danger:
		bg = scheme.error
		fg = scheme.on_error
	}
	if disabled {
		bg = 0
		fg = with_alpha_muted(fg)
	}
	h := opts.height > 0 ? opts.height : ui.dp(ctx, 40)
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(h),
		bg        = bg,
		border    = border,
		border_w  = border != 0 ? ui.dp(ctx, 1) : 0,
		radius    = ui.dp(ctx, 20),
		pad       = ui.dp_pad_xy(ctx, 24, 0),
		justify   = .Center,
		cross     = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{role = .Button, label = label},
	}) {
		text(ctx, label, .Label_Large, {color = fg})
		ui.debug_name_static(ctx, "material3.button", loc = loc)
	}
	return activated
}

// with_alpha_muted dims a disabled label color.
@(private = "file")
with_alpha_muted :: proc(c: ui.Packed_Color) -> ui.Packed_Color {
	return ui.rgba(u8(c >> 24), u8(c >> 16), u8(c >> 8), 115)
}

// toggle declares a Material 3 switch row bound to `value`; returns true on
// the frame it is toggled by click or activation.
toggle :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	value: ^bool,
	loc := #caller_location,
) -> bool {
	if value == nil { return false }
	scheme := current_scheme(ctx)
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	toggled := false
	if !disabled && (sig.left_clicked || sig.activated) {
		value^ = !value^
		toggled = true
	}
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 40)),
		gap       = ui.dp(ctx, 12),
		cross     = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem       = ui.Sem_Opts{role = .Check_Box, label = label, states = value^ ? ui.Sem_State{.Checked} : {}},
	}) {
		track_bg := value^ ? scheme.primary : scheme.surface_container_highest
		track_border := value^ ? scheme.primary : scheme.outline
		thumb_bg := value^ ? scheme.on_primary : scheme.outline
		ui.debug_name_static(ctx, "material3.toggle", loc = loc)
		if ui.row_scope(ctx, ui.Options{
			width   = ui.fixed(ui.dp(ctx, 52)),
			height  = ui.fixed(ui.dp(ctx, 32)),
			bg      = track_bg,
			border  = track_border,
			border_w = ui.dp(ctx, 2),
			radius  = ui.dp(ctx, 16),
			pad     = ui.dp_pad(ctx, 4),
			justify = value^ ? .End : .Start,
			cross   = .Center,
			hit     = .Ignore,
		}) {
			ui.box(ctx, ui.Options{
				width  = ui.fixed(ui.dp(ctx, 24)),
				height = ui.fixed(ui.dp(ctx, 24)),
				bg     = thumb_bg,
				radius = ui.dp(ctx, 12),
				hit    = .Ignore,
			})
		}
		if len(label) > 0 {
			text(ctx, label, .Body_Large, {color = scheme.on_surface})
		}
	}
	return toggled
}
