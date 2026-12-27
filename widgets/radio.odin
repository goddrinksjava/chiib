package widgets

// Radio button and scoped radio group with keyboard arrow navigation
// (Up/Down for vertical groups, Left/Right for horizontal groups) and
// animated inner dot scaling.

import ui "chiib:ui"
import t "chiib:text"

// Radio_Style configures a radio button's appearance. Lengths are physical Px.
Radio_Style :: struct {
	outer_d:      ui.Px,
	inner_d:      ui.Px,
	gap:          ui.Px,
	border_w:     ui.Px,
	bg:           ui.Packed_Color,
	border:       ui.Packed_Color,
	border_on:    ui.Packed_Color,
	border_hover: ui.Packed_Color,
	dot_color:    ui.Packed_Color,
	label_color:  ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// radio_style_themed returns a radio style derived from `theme`, scaled
// for `ctx`.
radio_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Radio_Style {
	c := theme.colors
	return Radio_Style{
		outer_d      = ui.dp(ctx, 16),
		inner_d      = ui.dp(ctx, 8),
		gap          = ui.dp(ctx, theme.spacing.s + 2),
		border_w     = ui.dp(ctx, 1.5),
		bg           = c.field,
		border       = c.border_raised,
		border_on    = c.accent,
		border_hover = c.border_hover,
		dot_color    = c.accent,
		label_color  = c.on_surface,
		focus_ring   = c.accent,
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		half_life_ms = 55,
	}
}

// radio_style_default resolves a radio style from active theme and style
// scopes.
radio_style_default :: proc(ctx: ^ui.Context) -> Radio_Style {
	theme := current_theme_ptr(ctx)
	st := radio_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.label_color, bg = &st.bg, border = &st.border, border_w = &st.border_w)
	return st
}

// radio_group_begin opens a scoped radio group container and handles arrow
// key navigation (Up/Down vertical, Left/Right horizontal) with wrap-around
// across focusable child items found in the previous frame's subtree.
radio_group_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	selected: ^i32,
	count: i32,
	horizontal := false,
	gap: ui.Px = -1,
	loc := #caller_location,
) {
	assert(key != 0, "radio_group_begin requires a key")
	assert(selected != nil, "radio_group_begin requires a selected pointer")

	if count > 0 && !ui.scope_disabled(ctx) && !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev != 0 {
		if idx, ok := ui.lookup_prev(ctx, key); ok {
			pt := ui.prev_tree(ctx)
			end := pt.ends[idx]
			if end < 0 { end = idx + 1 }
			keys := make([dynamic]u64, 0, max(int(count), 4), ui.frame_allocator(ctx))
			focused_i := -1
			for i := idx + 1; i < end; i += 1 {
				n := &pt.nodes[i]
				if n.key == 0 || !ui.node_flag(n, .Focusable) || ui.node_flag(n, .Disabled) || ui.node_flag(n, .Hidden) {
					continue
				}
				if n.key == ctx.focus_id_prev {
					focused_i = len(keys)
				}
				append(&keys, n.key)
			}
			if focused_i >= 0 && len(keys) > 0 {
				prev_k: ui.Key_Code = horizontal ? .Left : .Up
				next_k: ui.Key_Code = horizontal ? .Right : .Down
				delta: i32 = 0
				if ui.key_press(ctx, keys[focused_i], prev_k, 0, 0) {
					delta = -1
				} else if ui.key_press(ctx, keys[focused_i], next_k, 0, 0) {
					delta = 1
				}
				if delta != 0 {
					n := i32(len(keys))
					nxt := (i32(focused_i) + delta + n) % n
					selected^ = min(nxt, count - 1)
					ui.set_focus(ctx, keys[nxt])
				}
			}
		}
	}

	g := gap
	if g < 0 {
		th := current_theme_ptr(ctx)
		g = horizontal ? ui.dp(ctx, th.spacing.l) : ui.dp(ctx, th.spacing.s)
	}
	opts := ui.Options{
		key = key,
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		gap = g,
		sem = ui.Sem_Opts{role = .List, label = "Radio group"},
	}
	if horizontal {
		ui.row(ctx, opts)
	} else {
		ui.column(ctx, opts)
	}
	ui.debug_name_static(ctx, "radio_group", loc = loc)
}

// radio_group_end closes a radio group opened by radio_group_begin.
radio_group_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// radio declares a single radio button and returns true on the frame it is
// activated by click or by Enter/Space while focused.
radio :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	selected: bool,
	style: Radio_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "radio requires a key")
	sty := merge_style(style, radio_style_default(ctx))
	disabled := ui.scope_disabled(ctx)
	sig := ui.signal(ctx, key)
	hovered := !disabled && sig.hovering
	focused := widget_focused(ctx, key, disabled)

	activated := false
	if !disabled && (sig.left_clicked || sig.activated) {
		activated = true
	}
	if hovered { ui.cursor_request(ctx, .Hand) }

	target: f32 = selected ? 1.0 : 0.0
	k := ui.anim(ctx, key, target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }

	sem_states: ui.Sem_State
	if selected { sem_states |= {.Checked} }
	if disabled { sem_states |= {.Disabled} }

	border_col := selected ? blend_packed(sty.border, sty.border_on, k) : (hovered ? sty.border_hover : sty.border)
	border_w := sty.border_w
	if focused && sty.focus_ring != 0 {
		border_col = sty.focus_ring
		border_w = max(border_w, ui.dp(ctx, 2))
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
			role = .Radio,
			label = label,
			states = sem_states,
		},
	})
	ui.debug_name_static(ctx, "radio", loc = loc)
	ui.absolute(ctx, ui.Options{
		width = ui.sizing_fixed(sty.outer_d),
		height = ui.sizing_fixed(sty.outer_d),
		bg = sty.bg,
		border = border_col,
		border_w = border_w,
		radius = sty.outer_d * 0.5,
		hit = .Ignore,
	})
	if k > 0.01 {
		d := ui.Px(f32(sty.inner_d) * k)
		off := (sty.outer_d - d) * 0.5
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(d),
			height = ui.sizing_fixed(d),
			bg = sty.dot_color,
			radius = d * 0.5,
			fixed_pos = {off, off},
			hit = .Ignore,
		})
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
	return activated
}
