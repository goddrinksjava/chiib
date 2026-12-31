package widgets

// Tab bar supporting Underline and Segmented variants, optional count badges,
// animated active indicator interpolated from last frame's tab rect, and
// keyboard navigation (Left/Right/Home/End) skipping disabled tabs.

import ui "chiib:ui"
import t "chiib:text"

// Tab_Item describes one tab in a tab bar.
Tab_Item :: struct {
	label:    string,
	badge:    string,
	disabled: bool,
}

// Tab_Variant selects the visual indicator style for a tab bar.
Tab_Variant :: enum u8 {
	Underline,
	Segmented,
}

// Tabs_Style configures a tab bar's appearance. Lengths are physical Px.
Tabs_Style :: struct {
	bg:           ui.Packed_Color,
	tab_hover:    ui.Packed_Color,
	indicator:    ui.Packed_Color,
	text:         ui.Packed_Color,
	text_active:  ui.Packed_Color,
	border:       ui.Packed_Color,
	badge_bg:     ui.Packed_Color,
	badge_text:   ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	border_w:     ui.Px,
	indicator_h:  ui.Px,
	radius:       ui.Px,
	pad:          ui.Inset,
	gap:          ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
	badge_size:   ui.Px,
	half_life_ms: f32,
}

// tabs_style_themed returns a tab bar style derived from `theme`, scaled
// for `ctx`.
tabs_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme, variant: Tab_Variant = .Underline) -> Tabs_Style {
	c := theme.colors
	st := Tabs_Style{
		tab_hover    = c.surface_hover,
		text         = c.on_surface_dim,
		text_active  = c.on_surface,
		border       = c.border,
		badge_bg     = c.surface_raised,
		badge_text   = c.on_surface_dim,
		focus_ring   = c.accent,
		border_w     = ui.dp(ctx, theme.shapes.border_w),
		indicator_h  = ui.dp(ctx, 2),
		radius       = ui.dp(ctx, theme.shapes.radius_m),
		pad          = ui.dp_inset(ctx, theme.spacing.m + 2, theme.spacing.s + 1, theme.spacing.m + 2, theme.spacing.s + 1),
		gap          = ui.dp(ctx, theme.spacing.xs),
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		badge_size   = ui.dp(ctx, theme.text.caption),
		half_life_ms = 55,
	}
	if variant == .Underline {
		st.bg        = 0
		st.indicator = c.accent
	} else {
		st.bg          = c.surface
		st.indicator   = c.surface_raised
		st.text_active = c.on_surface
	}
	return st
}

// tabs_style_default resolves a tab bar style from active theme and style
// scopes.
tabs_style_default :: proc(ctx: ^ui.Context, variant: Tab_Variant = .Underline) -> Tabs_Style {
	theme := current_theme_ptr(ctx)
	st := tabs_style_themed(ctx, theme, variant)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.text_active, bg = &st.bg, border = &st.border)
	return st
}

// tabs declares a tab bar bound to `active` and returns true on the frame
// the active tab index changes.
tabs :: proc(
	ctx: ^ui.Context,
	key: u64,
	items: []Tab_Item,
	active: ^i32,
	variant: Tab_Variant = .Underline,
	style: Tabs_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "tabs requires a key")
	assert(active != nil, "tabs requires an active pointer")
	sty := merge_style(style, tabs_style_default(ctx, variant))
	disabled_scope := ui.scope_disabled(ctx)

	n := i32(len(items))
	if n == 0 { return false }
	active_i := clamp(active^, 0, n - 1)
	changed := false

	// Keyboard navigation while any tab holds focus.
	if !disabled_scope && !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev != 0 {
		focused_i: i32 = -1
		for i: i32 = 0; i < n; i += 1 {
			if ctx.focus_id_prev == ui.key_from_i(key, "tab", u64(i)) {
				focused_i = i
				break
			}
		}
		if focused_i >= 0 {
			fk := ui.key_from_i(key, "tab", u64(focused_i))
			target_i: i32 = -1
			if ui.key_press(ctx, fk, .Right, 0, 0) {
				target_i = tab_next_enabled(items, focused_i, 1)
			} else if ui.key_press(ctx, fk, .Left, 0, 0) {
				target_i = tab_next_enabled(items, focused_i, -1)
			} else if ui.key_press(ctx, fk, .Home, 0, 0) {
				target_i = tab_first_enabled(items, true)
			} else if ui.key_press(ctx, fk, .End, 0, 0) {
				target_i = tab_first_enabled(items, false)
			}
			if target_i >= 0 {
				active_i = target_i
				changed = true
				ui.set_focus(ctx, ui.key_from_i(key, "tab", u64(target_i)))
			}
		}
	}

	// Animate indicator x/w from previous frame's active tab rect.
	ind_x: f32 = 0
	ind_w: f32 = 0
	ind_h: f32 = f32(sty.indicator_h)
	has_ind := false
	bar_rect, bar_ok := ui.last_rect(ctx, key)
	tab_rect, tab_ok := ui.last_rect(ctx, ui.key_from_i(key, "tab", u64(active_i)))
	if bar_ok && tab_ok {
		tx := f32(tab_rect.x - bar_rect.x)
		tw := f32(tab_rect.w)
		ind_x = ui.anim(ctx, ui.key_from(key, "ind_x"), tx, sty.half_life_ms, 0.25)
		ind_w = ui.anim(ctx, ui.key_from(key, "ind_w"), tw, sty.half_life_ms, 0.25)
		if ind_x != tx || ind_w != tw { ui.wake_next_frame(ctx) }
		if variant == .Segmented {
			ind_h = max(f32(bar_rect.h) - 2 * f32(ui.dp(ctx, 3)), 0)
		}
		has_ind = true
	}

	bar_pad := variant == .Segmented ? ui.dp_inset(ctx, 3, 3, 3, 3) : ui.Inset{}
	bar_border := variant == .Segmented ? sty.border : 0
	bar_border_w := variant == .Segmented ? sty.border_w : 0

	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		bg = sty.bg,
		border = bar_border,
		border_w = bar_border_w,
		radius = variant == .Segmented ? sty.radius : 0,
		pad = bar_pad,
		gap = sty.gap,
		cross = .Center,
		sem = ui.Sem_Opts{role = .Tab_List, label = "Tabs"},
	})
	ui.debug_name_static(ctx, "tabs", loc = loc)

	if has_ind && variant == .Segmented {
		Draw_Ind :: struct {
			x, w, h, r: f32,
			col:        ui.Packed_Color,
		}
		di := Draw_Ind{x = ind_x, w = ind_w, h = ind_h, r = f32(max(sty.radius - ui.dp(ctx, 2), 0)), col = sty.indicator}
		draw_seg := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
			d := (^Draw_Ind)(user)
			pad_y := max((f32(rect.h) - d.h) * 0.5, 0)
			ui.dl_rect(dl, ui.Rect{ui.Px(d.x), ui.Px(pad_y), ui.Px(d.w), ui.Px(d.h)}, ui.linear(d.col), {d.r, d.r, d.r, d.r})
		}
		ui.custom_draw_val(ctx, ui.Options{
			width = ui.sizing_fixed(0),
			height = ui.sizing_fixed(0),
			fixed_pos = {0, 0},
			hit = .Ignore,
		}, draw_seg, di)
	}

	for item, i in items {
		tk := ui.key_from_i(key, "tab", u64(i))
		is_active := i32(i) == active_i
		is_disabled := disabled_scope || item.disabled
		sig := ui.signal(ctx, tk)
		hovered := !is_disabled && sig.hovering
		focused := !is_disabled && !ui.inert_has(ctx, .Keyboard) && ui.focus_visible(ctx, tk)

		if hovered { ui.cursor_request(ctx, .Hand) }
		if !is_disabled && (sig.left_clicked || sig.activated) && i32(i) != active_i {
			active_i = i32(i)
			changed = true
		}

		bg: ui.Packed_Color = 0
		if variant == .Segmented && is_active && !has_ind {
			bg = sty.indicator
		} else if hovered && !is_active {
			bg = sty.tab_hover
		}
		text_col := is_active ? sty.text_active : sty.text
		border_col: ui.Packed_Color = 0
		border_w: ui.Px = 0
		if focused && sty.focus_ring != 0 {
			border_col = sty.focus_ring
			border_w = ui.dp(ctx, 1.5)
		}

		sem_states: ui.Sem_State
		if is_active { sem_states |= {.Selected} }
		if is_disabled { sem_states |= {.Disabled} }

		if is_disabled { ui.push_alpha(ctx, 0.45) }
		ui.row(ctx, ui.Options{
			key = tk,
			width = ui.sizing_fit(),
			height = ui.sizing_fit(),
			bg = bg,
			border = border_col,
			border_w = border_w,
			radius = sty.radius,
			pad = sty.pad,
			gap = ui.dp(ctx, 6),
			cross = .Center,
			clickable = !is_disabled,
			focusable = !is_disabled,
			sem = ui.Sem_Opts{
				role = .Tab,
				label = item.label,
				states = sem_states,
			},
		})
		ui.debug_name_static(ctx, "tab", loc = loc)
		ui.label(ctx, item.label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = text_col,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		if item.badge != "" {
			ui.row(ctx, ui.Options{
				width = ui.sizing_fit(),
				height = ui.sizing_fit(),
				bg = sty.badge_bg,
				radius = ui.dp(ctx, 8),
				pad = ui.dp_inset(ctx, 5, 1, 5, 1),
				hit = .Ignore,
			})
			ui.label(ctx, item.badge, ui.Options{
				font = sty.font,
				font_size = sty.badge_size,
				text_color = sty.badge_text,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
			})
			ui.end(ctx)
		}
		ui.end(ctx)
		if is_disabled { ui.pop_alpha(ctx) }
	}

	if variant == .Underline && has_ind {
		Draw_Line :: struct {
			x, w, h: f32,
			col:     ui.Packed_Color,
		}
		dl_data := Draw_Line{x = ind_x, w = ind_w, h = ind_h, col = sty.indicator}
		draw_ul := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
			d := (^Draw_Line)(user)
			ui.dl_rect(dl, ui.Rect{ui.Px(d.x), ui.Px(f32(rect.h) - d.h), ui.Px(d.w), ui.Px(d.h)}, ui.linear(d.col))
		}
		ui.custom_draw_val(ctx, ui.Options{
			width = ui.sizing_fixed(0),
			height = ui.sizing_fixed(0),
			fixed_pos = {0, 0},
			hit = .Ignore,
		}, draw_ul, dl_data)
	}

	ui.end(ctx)
	if changed {
		active^ = active_i
	}
	return changed
}

@(private = "file")
tab_next_enabled :: proc(items: []Tab_Item, from, delta: i32) -> i32 {
	n := i32(len(items))
	if n == 0 { return -1 }
	for step: i32 = 1; step <= n; step += 1 {
		idx := (from + delta * step + n * step) % n
		if !items[idx].disabled { return idx }
	}
	return -1
}

@(private = "file")
tab_first_enabled :: proc(items: []Tab_Item, from_start: bool) -> i32 {
	if from_start {
		for item, i in items {
			if !item.disabled { return i32(i) }
		}
		return -1
	}
	for i := len(items) - 1; i >= 0; i -= 1 {
		if !items[i].disabled { return i32(i) }
	}
	return -1
}
