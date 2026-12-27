package widgets

// Checkbox with animated fill and crisp vector checkmark or indeterminate
// dash. Supports both boolean and tri-state values.

import ui "chiib:ui"
import t "chiib:text"

// Check_State represents the three states of a tri-state checkbox.
Check_State :: enum u8 {
	Unchecked,
	Checked,
	Indeterminate,
}

// Checkbox_Style configures a checkbox's appearance. Lengths are physical Px.
Checkbox_Style :: struct {
	box_size:     ui.Px,
	gap:          ui.Px,
	radius:       ui.Px,
	border_w:     ui.Px,
	bg_off:       ui.Packed_Color,
	bg_on:        ui.Packed_Color,
	border:       ui.Packed_Color,
	border_hover: ui.Packed_Color,
	check_color:  ui.Packed_Color,
	label_color:  ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// checkbox_style_themed returns a checkbox style derived from `theme`,
// scaled for `ctx`.
checkbox_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Checkbox_Style {
	c := theme.colors
	return Checkbox_Style{
		box_size     = ui.dp(ctx, 16),
		gap          = ui.dp(ctx, theme.spacing.s + 2),
		radius       = ui.dp(ctx, theme.shapes.radius_s),
		border_w     = ui.dp(ctx, theme.shapes.border_w),
		bg_off       = c.field,
		bg_on        = c.accent,
		border       = c.border_raised,
		border_hover = c.border_hover,
		check_color  = c.on_accent,
		label_color  = c.on_surface,
		focus_ring   = c.accent,
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		half_life_ms = 55,
	}
}

// checkbox_style_default resolves a checkbox style from active theme and
// style scopes.
checkbox_style_default :: proc(ctx: ^ui.Context) -> Checkbox_Style {
	theme := current_theme_ptr(ctx)
	st := checkbox_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.label_color, bg = &st.bg_off, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

// checkbox declares a two-state checkbox bound to `checked` and returns
// true on the frame its value changes.
checkbox :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	checked: ^bool,
	style: Checkbox_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "checkbox requires a key")
	assert(checked != nil, "checkbox requires a checked pointer")
	st := checked^ ? Check_State.Checked : Check_State.Unchecked
	if checkbox_tri(ctx, key, label, &st, style, loc) {
		checked^ = st == .Checked
		return true
	}
	return false
}

// checkbox_tri declares a tri-state checkbox bound to `state`. Activating
// an unchecked or indeterminate box transitions it to .Checked; activating
// a checked box transitions it to .Unchecked.
checkbox_tri :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	state: ^Check_State,
	style: Checkbox_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "checkbox requires a key")
	assert(state != nil, "checkbox requires a state pointer")
	sty := merge_style(style, checkbox_style_default(ctx))
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	hovered := !disabled && sig.hovering
	focused := widget_focused(ctx, key, disabled)

	changed := false
	if !disabled && (sig.left_clicked || sig.activated) {
		state^ = state^ == .Checked ? .Unchecked : .Checked
		changed = true
	}
	if hovered { ui.cursor_request(ctx, .Hand) }

	active := state^ != .Unchecked
	target: f32 = active ? 1.0 : 0.0
	k := ui.anim(ctx, key, target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }

	sem_states: ui.Sem_State
	if state^ == .Checked { sem_states |= {.Checked} }
	if disabled { sem_states |= {.Disabled} }

	bg := blend_packed(sty.bg_off, sty.bg_on, k)
	border_col := active ? blend_packed(sty.border, sty.bg_on, k) : (hovered ? sty.border_hover : sty.border)
	border_w := sty.border_w
	if focused && sty.focus_ring != 0 {
		border_col = sty.focus_ring
		border_w = max(border_w, ui.dp(ctx, 1.5))
	}

	if disabled { ui.push_alpha(ctx, 0.45) }
	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		gap = sty.gap,
		cross = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem = ui.Sem_Opts{
			role = .Check_Box,
			label = label,
			states = sem_states,
		},
	})
	ui.debug_name_static(ctx, "checkbox", loc = loc)

	ui.absolute(ctx, ui.Options{
		width = ui.sizing_fixed(sty.box_size),
		height = ui.sizing_fixed(sty.box_size),
		bg = bg,
		border = border_col,
		border_w = border_w,
		radius = sty.radius,
		hit = .Ignore,
	})
	if k > 0.02 {
		s := f32(sty.box_size)
		mark_col := ui.linear(sty.check_color)
		mark_col.a *= k
		sw := ui.Px(max(1.5, s * 0.13))
		stroke := ui.Stroke{color = mark_col, width = sw, cap = .Round, join = .Round}
		if state^ == .Indeterminate {
			pts := [2]ui.Vec2{
				{ui.Px(s * 0.24), ui.Px(s * 0.50)},
				{ui.Px(s * 0.76), ui.Px(s * 0.50)},
			}
			ui.path(ctx, ui.Options{
				width = ui.sizing_fixed(sty.box_size),
				height = ui.sizing_fixed(sty.box_size),
				fixed_pos = {0, 0},
				hit = .Ignore,
			}, pts[:], {}, stroke, .Nonzero, false)
		} else {
			pts := [3]ui.Vec2{
				{ui.Px(s * 0.22), ui.Px(s * 0.52)},
				{ui.Px(s * 0.42), ui.Px(s * 0.72)},
				{ui.Px(s * 0.78), ui.Px(s * 0.30)},
			}
			ui.path(ctx, ui.Options{
				width = ui.sizing_fixed(sty.box_size),
				height = ui.sizing_fixed(sty.box_size),
				fixed_pos = {0, 0},
				hit = .Ignore,
			}, pts[:], {}, stroke, .Nonzero, false)
		}
	}
	ui.end(ctx)

	if label != "" {
		ui.label(ctx, label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.label_color,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.end(ctx)
	if disabled { ui.pop_alpha(ctx) }
	return changed
}
