package widgets

// Chrome bars and navigation: toolbar, bottom_nav (mobile safe-area aware),
// status_bar, and clickable breadcrumb trail.

import ui "chiib:ui"
import t "chiib:text"

// Bar_Style configures toolbar, bottom_nav, and status_bar chrome. Lengths
// are physical Px.
Bar_Style :: struct {
	bg:          ui.Packed_Color,
	border:      ui.Packed_Color,
	border_w:    ui.Px,
	height:      ui.Px,
	pad:         ui.Inset,
	gap:         ui.Px,
	text:        ui.Packed_Color,
	text_dim:    ui.Packed_Color,
	accent:      ui.Packed_Color,
	hover_bg:    ui.Packed_Color,
	font:        t.Font_Id,
	font_size:   ui.Px,
}

// toolbar_style_themed returns the toolbar style derived from `theme`.
toolbar_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Bar_Style {
	c := theme.colors
	return Bar_Style{
		bg        = c.surface,
		border    = c.border,
		border_w  = ui.dp(ctx, theme.shapes.border_w),
		height    = ui.dp(ctx, 40),
		pad       = ui.dp_inset(ctx, theme.spacing.m, theme.spacing.xs, theme.spacing.m, theme.spacing.xs),
		gap       = ui.dp(ctx, theme.spacing.s),
		text      = c.on_surface,
		text_dim  = c.on_surface_dim,
		accent    = c.accent,
		hover_bg  = c.surface_hover,
		font      = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.body),
	}
}

// toolbar_style_default resolves toolbar style from active theme/scopes.
toolbar_style_default :: proc(ctx: ^ui.Context) -> Bar_Style {
	theme := current_theme_ptr(ctx)
	st := toolbar_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w)
	return st
}

// status_bar_style_themed returns a compact bottom status bar style.
status_bar_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Bar_Style {
	st := toolbar_style_themed(ctx, theme)
	st.bg = theme.colors.background
	st.height = ui.dp(ctx, 26)
	st.font_size = ui.dp(ctx, theme.text.caption)
	st.pad = ui.dp_inset(ctx, theme.spacing.m, 0, theme.spacing.m, 0)
	return st
}

// status_bar_style_default resolves status bar style from active theme/scopes.
status_bar_style_default :: proc(ctx: ^ui.Context) -> Bar_Style {
	theme := current_theme_ptr(ctx)
	st := status_bar_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w)
	return st
}

// toolbar_begin opens a horizontal top chrome bar with bottom hairline border.
// Pair with toolbar_end.
toolbar_begin :: proc(ctx: ^ui.Context, key: u64 = 0, style: Bar_Style = {}) {
	sty := merge_style(style, toolbar_style_default(ctx))
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = sty.bg,
	})
	ui.row(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.height),
		pad = sty.pad,
		gap = sty.gap,
		cross = .Center,
	})
}

// toolbar_end closes a toolbar opened with toolbar_begin and emits its
// bottom border separator.
toolbar_end :: proc(ctx: ^ui.Context, style: Bar_Style = {}) {
	sty := merge_style(style, toolbar_style_default(ctx))
	ui.end(ctx)
	if sty.border != 0 && sty.border_w > 0 {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(sty.border_w),
			bg = sty.border,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
}

// toolbar_scope opens a toolbar and closes it on block exit.
@(deferred_in=toolbar_scope_end)
toolbar_scope :: proc(ctx: ^ui.Context, key: u64 = 0, style: Bar_Style = {}) -> bool {
	toolbar_begin(ctx, key, style)
	return true
}

toolbar_scope_end :: proc(ctx: ^ui.Context, _: u64, style: Bar_Style) {
	toolbar_end(ctx, style)
}

// status_bar_begin opens a compact bottom strip with top hairline border.
// Pair with status_bar_end.
status_bar_begin :: proc(ctx: ^ui.Context, key: u64 = 0, style: Bar_Style = {}) {
	sty := merge_style(style, status_bar_style_default(ctx))
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = sty.bg,
	})
	if sty.border != 0 && sty.border_w > 0 {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(sty.border_w),
			bg = sty.border,
			hit = .Ignore,
		})
	}
	ui.row(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.height),
		pad = sty.pad,
		gap = sty.gap,
		cross = .Center,
	})
}

// status_bar_end closes a status bar opened with status_bar_begin.
status_bar_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
	ui.end(ctx)
}

// bottom_nav declares a mobile-friendly bottom navigation bar respecting
// `safe_bottom` inset. Returns true when `active^` changes.
bottom_nav :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Tab_Item,
	active: ^i32,
	safe_bottom: ui.Px = 0,
	style: Bar_Style = {},
) -> bool {
	assert(key != 0, "bottom_nav requires a key")
	assert(active != nil, "bottom_nav requires an active pointer")
	sty := merge_style(style, toolbar_style_default(ctx))
	if len(items) == 0 { return false }

	changed := false
	disabled_scope := ui.scope_disabled(ctx)
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = sty.bg,
		pad = {0, 0, 0, max(safe_bottom, 0)},
		sem = ui.Sem_Opts{role = .Tab_List, label = "Bottom navigation"},
	})
	if sty.border != 0 && sty.border_w > 0 {
		ui.box(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(sty.border_w),
			bg = sty.border,
			hit = .Ignore,
		})
	}
	ui.row(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(max(sty.height, ui.dp(ctx, 48))),
		cross = .Center,
	})
	for item, i in items {
		tk := ui.key_from_i(key, "nav", u64(i))
		is_active := i32(i) == active^
		is_disabled := disabled_scope || item.disabled
		sig := ui.signal(ctx, tk)
		if !is_disabled && sig.hovering { ui.cursor_request(ctx, .Hand) }
		if !is_disabled && (sig.left_clicked || sig.activated) && !is_active {
			active^ = i32(i)
			changed = true
		}
		sem_states: ui.Sem_State
		if is_active { sem_states |= {.Selected} }
		if is_disabled { sem_states |= {.Disabled} }
		ui.column(ctx, ui.Options{
			key = tk,
			width = ui.sizing_fill(1),
			height = ui.sizing_fill(1),
			bg = (!is_disabled && sig.hovering && !is_active) ? sty.hover_bg : 0,
			justify = .Center,
			cross = .Center,
			gap = ui.dp(ctx, 2),
			clickable = !is_disabled,
			focusable = !is_disabled,
			sem = ui.Sem_Opts{role = .Tab, label = item.label, states = sem_states},
		})
		if is_active {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(ui.dp(ctx, 20)),
				height = ui.sizing_fixed(ui.dp(ctx, 2)),
				bg = sty.accent,
				radius = 1,
				hit = .Ignore,
			})
		}
		ui.label(ctx, item.label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = is_active ? sty.accent : sty.text_dim,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
	}
	ui.end(ctx)
	ui.end(ctx)
	return changed
}

// breadcrumb renders a clickable path trail separated by "›" and returns
// the clicked segment index, or -1 if none was clicked.
breadcrumb :: proc(
	ctx: ^ui.Context,
	key: u64,
	crumbs: []string,
	style: Bar_Style = {},
) -> (clicked: i32) {
	assert(key != 0, "breadcrumb requires a key")
	sty := merge_style(style, toolbar_style_default(ctx))
	clicked = -1
	if len(crumbs) == 0 { return clicked }
	disabled := ui.scope_disabled(ctx)

	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		gap = ui.dp(ctx, 4),
		cross = .Center,
		sem = ui.Sem_Opts{role = .List, label = "Breadcrumb"},
	})
	for c, i in crumbs {
		is_last := i == len(crumbs) - 1
		ck := ui.key_from_i(key, "crumb", u64(i))
		sig := ui.signal(ctx, ck)
		if !disabled && !is_last && sig.hovering { ui.cursor_request(ctx, .Hand) }
		if !disabled && !is_last && (sig.left_clicked || sig.activated) {
			clicked = i32(i)
		}
		ui.row(ctx, ui.Options{
			key = ck,
			width = ui.sizing_fit(),
			height = ui.sizing_fit(),
			bg = (!disabled && !is_last && sig.hovering) ? sty.hover_bg : 0,
			radius = ui.dp(ctx, 4),
			pad = ui.dp_inset(ctx, 4, 2, 4, 2),
			clickable = !disabled && !is_last,
			focusable = !disabled && !is_last,
			sem = ui.Sem_Opts{role = is_last ? .Label : .Link, label = c},
		})
		ui.label(ctx, c, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = is_last ? sty.text : sty.text_dim,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
		if !is_last {
			ui.label(ctx, "›", ui.Options{
				font = sty.font,
				font_size = sty.font_size,
				text_color = sty.text_dim,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
			})
		}
	}
	ui.end(ctx)
	return clicked
}
