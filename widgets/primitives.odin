package widgets

// Core visual primitives: status/count badge pills, themed card containers,
// and 1 px hairline dividers.

import "base:runtime"
import ui "chiib:ui"
import t "chiib:text"

// Badge_Tone selects a semantic color role for a badge pill.
Badge_Tone :: enum u8 {
	Neutral,
	Accent,
	Ok,
	Warn,
	Error,
	Info,
}

// Badge_Style configures a badge pill's appearance. Lengths are physical Px.
Badge_Style :: struct {
	bg:        ui.Packed_Color,
	border:    ui.Packed_Color,
	border_w:  ui.Px,
	radius:    ui.Px,
	text:      ui.Packed_Color,
	font:      t.Font_Id,
	font_size: ui.Px,
	pad:       ui.Inset,
}

// badge_style_themed returns a badge style for `tone` derived from `theme`,
// scaled for `ctx`.
badge_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme, tone: Badge_Tone = .Neutral) -> Badge_Style {
	c := theme.colors
	accent := c.on_surface_dim
	bg := c.surface_raised
	border := c.border
	text_col := c.on_surface_dim
	switch tone {
	case .Neutral:
		bg = c.surface_raised
		border = c.border
		text_col = c.on_surface_dim
	case .Accent:
		accent = c.accent
		bg = with_alpha(accent, 42)
		border = with_alpha(accent, 96)
		text_col = accent
	case .Ok:
		accent = c.ok
		bg = with_alpha(accent, 42)
		border = with_alpha(accent, 96)
		text_col = accent
	case .Warn:
		accent = c.warn
		bg = with_alpha(accent, 42)
		border = with_alpha(accent, 96)
		text_col = accent
	case .Error:
		accent = c.error
		bg = with_alpha(accent, 42)
		border = with_alpha(accent, 96)
		text_col = accent
	case .Info:
		accent = c.info
		bg = with_alpha(accent, 42)
		border = with_alpha(accent, 96)
		text_col = accent
	}
	return Badge_Style{
		bg        = bg,
		border    = border,
		border_w  = ui.dp(ctx, theme.shapes.border_w),
		radius    = ui.dp(ctx, 10),
		text      = text_col,
		font      = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.caption),
		pad       = ui.dp_inset(ctx, 7, 2, 7, 2),
	}
}

// badge_style_default resolves a badge style from active theme and style
// scopes.
badge_style_default :: proc(ctx: ^ui.Context, tone: Badge_Tone = .Neutral) -> Badge_Style {
	theme := current_theme_ptr(ctx)
	st := badge_style_themed(ctx, theme, tone)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, radius = &st.radius)
	return st
}

// badge renders a compact status or count pill.
badge :: proc(ctx: ^ui.Context, text: string, tone: Badge_Tone = .Neutral, style: Badge_Style = {}, loc := #caller_location) {
	if len(text) == 0 { return }
	sty := merge_style(style, badge_style_default(ctx, tone))
	ui.row(ctx, ui.Options{
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		pad = sty.pad,
		cross = .Center,
		hit = .Ignore,
	}, loc)
	ui.label(ctx, text, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.text,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	}, loc)
	ui.end(ctx)
}

// Card_Style configures a card container's appearance. Lengths are physical Px.
Card_Style :: struct {
	bg:       ui.Packed_Color,
	border:   ui.Packed_Color,
	border_w: ui.Px,
	radius:   ui.Px,
	pad:      ui.Inset,
	gap:      ui.Px,
}

// card_style_themed returns a card style derived from `theme`, scaled for `ctx`.
card_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Card_Style {
	c := theme.colors
	return Card_Style{
		bg       = c.surface,
		border   = c.border,
		border_w = ui.dp(ctx, theme.shapes.border_w),
		radius   = ui.dp(ctx, theme.shapes.radius_l),
		pad      = ui.dp_inset(ctx, theme.spacing.l, theme.spacing.l, theme.spacing.l, theme.spacing.l),
		gap      = ui.dp(ctx, theme.spacing.m),
	}
}

// card_style_default resolves a card style from active theme and style scopes.
card_style_default :: proc(ctx: ^ui.Context) -> Card_Style {
	theme := current_theme_ptr(ctx)
	st := card_style_themed(ctx, theme)
	apply_scope_overrides(ctx, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

// card_begin opens a themed rounded surface container. Pair with card_end.
card_begin :: proc(ctx: ^ui.Context, key: u64 = 0, style: Card_Style = {}, loc := #caller_location) {
	sty := merge_style(style, card_style_default(ctx))
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		pad = sty.pad,
		gap = sty.gap,
	})
	ui.debug_name_static(ctx, "card", loc = loc)
}

// card_end closes a card container opened with card_begin.
card_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// card_scope opens a card container and closes it on block exit.
@(deferred_in=card_scope_end)
card_scope :: proc(ctx: ^ui.Context, key: u64 = 0, style: Card_Style = {}, loc := #caller_location) -> bool {
	card_begin(ctx, key, style, loc)
	return true
}

card_scope_end :: proc(ctx: ^ui.Context, _: u64, _: Card_Style, _: runtime.Source_Code_Location) {
	card_end(ctx)
}

// Divider_Style configures a hairline separator. Lengths are physical Px.
Divider_Style :: struct {
	color:     ui.Packed_Color,
	thickness: ui.Px,
}

// divider_style_themed returns a divider style derived from `theme`.
divider_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Divider_Style {
	return Divider_Style{
		color     = theme.colors.border,
		thickness = max(ui.dp(ctx, theme.shapes.border_w), 1),
	}
}

// divider_style_default resolves a divider style from active theme and style
// scopes.
divider_style_default :: proc(ctx: ^ui.Context) -> Divider_Style {
	theme := current_theme_ptr(ctx)
	st := divider_style_themed(ctx, theme)
	if v, ok := style_scope_border(ctx); ok { st.color = v }
	return st
}

// divider renders a 1 px themed hairline separator along the cross axis.
divider :: proc(ctx: ^ui.Context, vertical := false, style: Divider_Style = {}, loc := #caller_location) {
	sty := merge_style(style, divider_style_default(ctx))
	if vertical {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(sty.thickness),
			height = ui.sizing_fill(1),
			bg = sty.color,
			hit = .Ignore,
		}, loc)
	} else {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(sty.thickness),
			bg = sty.color,
			hit = .Ignore,
		}, loc)
	}
}
