package widgets

// Standardized selectable list row for ui.vlist and sidebars. Supports
// animated hover fill, selected accent highlight, and custom leading/
// trailing slots via list_row_begin/list_row_end.

import ui "chiib:ui"
import t "chiib:text"

// List_Row_Opts configures the convenience list_row helper.
List_Row_Opts :: struct {
	title:         string,
	subtitle:      string,
	trailing_text: string,
	selected:      bool,
	disabled:      bool,
}

// List_Row_Style configures a list row's appearance. Lengths are physical Px.
List_Row_Style :: struct {
	bg:            ui.Packed_Color,
	bg_hover:      ui.Packed_Color,
	bg_selected:   ui.Packed_Color,
	border:        ui.Packed_Color,
	border_sel:    ui.Packed_Color,
	border_w:      ui.Px,
	radius:        ui.Px,
	pad:           ui.Inset,
	gap:           ui.Px,
	title_color:   ui.Packed_Color,
	sub_color:     ui.Packed_Color,
	trail_color:   ui.Packed_Color,
	font:          t.Font_Id,
	font_size:     ui.Px,
	sub_font_size: ui.Px,
	half_life_ms:  f32,
}

// list_row_style_themed returns a list row style derived from `theme`,
// scaled for `ctx`.
list_row_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> List_Row_Style {
	c := theme.colors
	return List_Row_Style{
		bg            = 0,
		bg_hover      = c.surface_hover,
		bg_selected   = c.surface_selected,
		border        = 0,
		border_sel    = with_alpha(c.accent, 110),
		border_w      = ui.dp(ctx, theme.shapes.border_w),
		radius        = ui.dp(ctx, theme.shapes.radius_m),
		pad           = ui.dp_inset(ctx, theme.spacing.m, theme.spacing.s, theme.spacing.m, theme.spacing.s),
		gap           = ui.dp(ctx, theme.spacing.m),
		title_color   = c.on_surface,
		sub_color     = c.on_surface_dim,
		trail_color   = c.on_surface_faint,
		font          = theme.fonts.body,
		font_size     = ui.dp(ctx, theme.text.body),
		sub_font_size = ui.dp(ctx, theme.text.caption),
		half_life_ms  = 1000.0 / 60.0,
	}
}

// list_row_style_default resolves a list row style from active theme and
// style scopes.
list_row_style_default :: proc(ctx: ^ui.Context) -> List_Row_Style {
	theme := current_theme_ptr(ctx)
	st := list_row_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.title_color, bg = &st.bg, border = &st.border, radius = &st.radius)
	return st
}

// list_row_begin opens a selectable row container for custom leading and
// trailing slots. Pair with list_row_end.
list_row_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	selected: bool,
	disabled := false,
	style: List_Row_Style = {},
	aria_label := "",
	loc := #caller_location,
) -> ui.Signal {
	assert(key != 0, "list_row_begin requires a key")
	sty := merge_style(style, list_row_style_default(ctx))
	is_disabled := disabled || ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	hovered := !is_disabled && sig.hovering

	if hovered { ui.cursor_request(ctx, .Hand) }

	hk := ui.anim(ctx, ui.key_from(key, "hover"), hovered ? 1.0 : 0.0, sty.half_life_ms, 0.005)
	if hk != (hovered ? 1.0 : 0.0) { ui.wake_next_frame(ctx) }

	bg := selected ? sty.bg_selected : blend_packed(sty.bg, sty.bg_hover, hk)
	border_col := selected ? sty.border_sel : sty.border
	border_w := border_col != 0 ? sty.border_w : 0

	sem_states: ui.Sem_State
	if selected { sem_states |= {.Selected} }
	if is_disabled { sem_states |= {.Disabled} }

	if is_disabled { ui.push_alpha(ctx, 0.45) }
	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = bg,
		border = border_col,
		border_w = border_w,
		radius = sty.radius,
		pad = sty.pad,
		gap = sty.gap,
		cross = .Center,
		clickable = !is_disabled,
		focusable = !is_disabled,
		sem = ui.Sem_Opts{
			role = .List_Item,
			label = aria_label,
			states = sem_states,
		},
	})
	ui.debug_name_static(ctx, "list_row", loc = loc)
	if is_disabled {
		sig.left_clicked = false
		sig.right_pressed = false
		sig.middle_clicked = false
		sig.double_clicked = false
		sig.activated = false
		sig.hovering = false
		sig.mouse_over = false
	}
	return sig
}

// list_row_end closes a row opened with list_row_begin. Pass the same
// `disabled` flag if the caller passed `disabled = true` explicitly.
list_row_end :: proc(ctx: ^ui.Context, disabled := false) {
	ui.end(ctx)
	if disabled || ui.scope_disabled(ctx) {
		ui.pop_alpha(ctx)
	}
}

// list_row declares a standard list row with title, optional subtitle, and
// optional trailing text, returning its interaction signal.
list_row :: proc(
	ctx: ^ui.Context,
	key: u64,
	opts: List_Row_Opts,
	style: List_Row_Style = {},
	loc := #caller_location,
) -> ui.Signal {
	sty := merge_style(style, list_row_style_default(ctx))
	sig := list_row_begin(ctx, key, opts.selected, opts.disabled, sty, opts.title, loc)

	ui.column(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		gap = ui.dp(ctx, 2),
		hit = .Ignore,
	})
	ui.label(ctx, opts.title, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.title_color,
		wrap = .None,
		ellipsize = true,
		no_select = true,
		hit = .Ignore,
	})
	if opts.subtitle != "" {
		ui.label(ctx, opts.subtitle, ui.Options{
			font = sty.font,
			font_size = sty.sub_font_size,
			text_color = sty.sub_color,
			wrap = .None,
			ellipsize = true,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)

	if opts.trailing_text != "" {
		ui.label(ctx, opts.trailing_text, ui.Options{
			font = sty.font,
			font_size = sty.sub_font_size,
			text_color = sty.trail_color,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	list_row_end(ctx, opts.disabled)
	return sig
}
