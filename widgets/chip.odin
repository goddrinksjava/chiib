package widgets

// The chip: a small clickable label — view toggles, filters, actions
// (Rust widgets/chip.rs, slice 6 wave 1). Look is idle, then hover (last
// frame's hit), then active; each state layer merges only the fields it
// names (background, text, border, border width, radius). The label is
// NO_SELECT; disabled scope suppresses reaction and cursor.

import ui "chiib:ui"
import t "chiib:text"

// Chip_Layer carries one style layer's fields; has_* marks the fields
// the layer names (idle is the base, hover and active merge over it).
Chip_Layer :: struct {
	bg, text: ui.Packed_Color,
	border:   ui.Packed_Color,
	border_w: ui.Px,
	radius:   ui.Px,
	has_bg, has_text, has_border, has_border_w, has_radius: bool,
}

// Chip_Style is a chip's look. Lengths are physical Px.
Chip_Style :: struct {
	idle:      Chip_Layer,
	hover:     Chip_Layer,
	active:    Chip_Layer,
	font:      t.Font_Id,
	font_size: ui.Px,
	pad:       ui.Inset,
}

chip_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Chip_Style {
	c := theme.colors
	return Chip_Style{
		idle = Chip_Layer{
			bg = 0, has_bg = true,
			text = c.on_surface_dim, has_text = true,
			radius = ui.dp(ctx, theme.shapes.radius_m), has_radius = true,
		},
		hover = Chip_Layer{bg = c.surface_hover, has_bg = true, text = c.on_surface, has_text = true},
		active = Chip_Layer{bg = c.accent, has_bg = true, text = c.on_accent, has_text = true},
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.caption),
		pad = ui.dp_inset(ctx, theme.spacing.s + 2, 3, theme.spacing.s + 2, 3),
	}
}

chip_style_default :: proc(ctx: ^ui.Context) -> Chip_Style {
	theme := current_theme_ptr(ctx)
	st := chip_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.caption))
	if v, ok := style_scope_text_color(ctx); ok {
		st.idle.text = v; st.idle.has_text = true
		st.hover.text = v; st.hover.has_text = true
		st.active.text = v; st.active.has_text = true
	}
	if v, ok := style_scope_background(ctx); ok { st.idle.bg = v; st.idle.has_bg = true }
	if v, ok := style_scope_border(ctx); ok { st.idle.border = v; st.idle.has_border = true }
	if v, ok := style_scope_border_width(ctx); ok { st.idle.border_w = v; st.idle.has_border_w = true }
	if v, ok := style_scope_radius(ctx); ok { st.idle.radius = v; st.idle.has_radius = true }
	return st
}

@(private = "file")
chip_merge :: proc(base, over: Chip_Layer) -> Chip_Layer {
	out := base
	if over.has_bg { out.bg = over.bg; out.has_bg = true }
	if over.has_text { out.text = over.text; out.has_text = true }
	if over.has_border { out.border = over.border; out.has_border = true }
	if over.has_border_w { out.border_w = over.border_w; out.has_border_w = true }
	if over.has_radius { out.radius = over.radius; out.has_radius = true }
	return out
}

// chip_signal declares a chip and returns its full signal.
// `active` marks the selected chip. Requires a nonzero key.
chip_signal :: proc(ctx: ^ui.Context, key: u64, label: string, active: bool, style: Chip_Style = {}, loc := #caller_location) -> ui.Signal {
	assert(key != 0, "chip requires a key")
	st := style
	if st == {} { st = chip_style_default(ctx) }
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	hovered := !disabled && sig.hovering
	if hovered { ui.cursor_request(ctx, .Hand) }

	look := st.idle
	if hovered { look = chip_merge(look, st.hover) }
	if active { look = chip_merge(look, st.active) }

	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(), height = ui.sizing_fit(),
		bg = look.bg,
		border = look.border, border_w = look.border_w,
		radius = look.radius,
		clickable = !disabled,
		pad = st.pad,
		justify = .Center, cross = .Center,
		sem = ui.Sem_Opts{
			role = .Button,
			label = label,
			states = active ? ui.Sem_State{.Selected} : ui.Sem_State{},
		},
	})
	ui.debug_name_static(ctx, "chip", loc = loc)
	ui.label(ctx, label, ui.Options{
		font = st.font,
		font_size = st.font_size,
		text_color = look.text,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	})
	ui.end(ctx)
	if disabled {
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

// chip declares a chip and returns true on the frame it was clicked.
// `active` marks the selected chip. Requires a nonzero key.
chip :: proc(ctx: ^ui.Context, key: u64, label: string, active: bool, style: Chip_Style = {}, loc := #caller_location) -> bool {
	return chip_signal(ctx, key, label, active, style, loc).left_clicked
}
