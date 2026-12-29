package widgets

// The menu: a popup list of actions anchored to another box.
// The app owns the open
// state — declare the menu only while open — and the widget answers
// this frame's outcome: still open, an item chosen, or dismissed
// (press outside, or Escape). A choice/dismissal is answered only
// once the popup has shrunk shut (anim k reaches 0).
//
// Rows are mouse-only and non-focusable (stated contract). The popup
// floats (anchored, keep-inside) and paints squished about the
// anchor corner while fading. Escape is taken at the popup tier
// (key_take) before document consumers see it.

import "core:math"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"

Menu_Side :: enum u8 { Above, Below }
Menu_Align :: enum u8 { Start, End }

Menu_At :: struct {
	anchor: u64, // anchor box key (must be declared before the menu)
	side:   Menu_Side,
	align:  Menu_Align,
}

Menu_Item :: struct {
	label:    string,
	enabled:  bool, // disabled rows show dim and do not react
	selected: bool, // radio-like current choice (drawn selected)
}

menu_item :: proc(label: string) -> Menu_Item {
	return Menu_Item{label = label, enabled = true}
}

Menu_Outcome_Kind :: enum u8 { Open, Chosen, Dismissed }

Menu_Outcome :: struct {
	kind:  Menu_Outcome_Kind,
	index: i32, // valid when kind == .Chosen
}

menu_outcome_open :: proc() -> Menu_Outcome { return {kind = .Open} }
menu_outcome_chosen :: proc(i: i32) -> Menu_Outcome { return {kind = .Chosen, index = i} }
menu_outcome_dismissed :: proc() -> Menu_Outcome { return {kind = .Dismissed} }

// Menu_Anim is app state next to the open flag: make a fresh one when
// the menu opens. The closing outcome is reported once faded.
Menu_Anim :: struct {
	closing:   Menu_Outcome,
	has_closing: bool,
}

MENU_OPEN_MS :: f32(1000.0 / 70.0)
MENU_HOVER_MS :: f32(1000.0 / 60.0)
MENU_EPS :: f32(0.005)
MENU_SQUISH :: f32(0.1)

// Menu_Style is the popup's look. Lengths are physical Px (scaled by
// menu_style_default(ctx)); colors are packed sRGB8.
Menu_Style :: struct {
	body_bg:       ui.Packed_Color,
	body_border:   ui.Packed_Color,
	body_border_w: ui.Px,
	body_radius:   ui.Px,
	row_radius:   ui.Px,
	row_bg:        ui.Packed_Color,
	row_text:      ui.Packed_Color,
	hover_bg:      ui.Packed_Color,
	selected_bg:   ui.Packed_Color,
	selected_text: ui.Packed_Color,
	disabled_text: ui.Packed_Color,
	font:          t.Font_Id,
	font_size:     ui.Px,
	pad:           ui.Inset,
	row_pad:       ui.Inset,
	offset:        ui.Px,
	min_width:     ui.Px,
	shadow:        ui.Packed_Color,
	shadow_blur:   ui.Px,
	shadow_dy:     ui.Px,
	backdrop_blur: ui.Px,
	backdrop_noise: f32,
}

// menu_style_themed returns the look derived from theme, lengths scaled
// at the context's display scale.
menu_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Menu_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Menu_Style{
		body_bg = body_bg,
		body_border = c.border_raised,
		body_border_w = ui.dp(ctx, theme.shapes.border_w),
		body_radius = ui.dp(ctx, theme.shapes.radius_m),
		row_radius = ui.dp(ctx, theme.shapes.radius_s),
		row_bg = 0,
		row_text = c.on_surface,
		hover_bg = with_alpha(c.accent, 41),
		selected_bg = with_alpha(c.accent, 23),
		selected_text = c.accent,
		disabled_text = c.on_surface_faint,
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.small),
		pad = ui.dp_inset(ctx, theme.spacing.xs, theme.spacing.xs, theme.spacing.xs, theme.spacing.xs),
		row_pad = ui.dp_inset(ctx, theme.spacing.m + 2, 5, theme.spacing.m + 2, 5),
		offset = ui.dp(ctx, 4),
		min_width = ui.dp(ctx, 160),
		shadow = sh_col,
		shadow_blur = sh_blur,
		shadow_dy = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
	}
}

// menu_style_default returns the dark-theme look, lengths scaled at
// the context's display scale.
menu_style_default :: proc(ctx: ^ui.Context) -> Menu_Style {
	theme := current_theme_ptr(ctx)
	st := menu_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.small))
	apply_scope_overrides(ctx, text_color = &st.row_text, bg = &st.body_bg, border = &st.body_border, border_w = &st.body_border_w, radius = &st.body_radius)
	if v, ok := style_scope_selection_color(ctx); ok { st.selected_bg = v }
	if v, ok := style_scope_selection_text_color(ctx); ok { st.selected_text = v }
	return st
}

menu_open_key :: proc(menu_key: u64) -> u64 {
	return ui.key_from(menu_key, "open")
}

menu_hover_key :: proc(menu_key: u64, i: i32) -> u64 {
	return ui.key_from_i(menu_key, "hover", u64(i))
}

// menu declares an open menu at `at` and returns this frame's
// outcome. Call only while open; the float placement is sure from
// the first frame (anchor rect + float size are this frame's).
// `key` is the menu body's key (popup identity for anim + z).
// Schedules wake_next_frame when emitting a terminal outcome at k == 0.
menu :: proc(ctx: ^ui.Context, key: u64, at: Menu_At, items: []Menu_Item, style: Menu_Style = {}, anim: ^Menu_Anim, loc := #caller_location) -> Menu_Outcome {
	assert(key != 0, "menu requires a key")
	assert(anim != nil, "menu requires anim state")
	st := style
	if st == {} { st = menu_style_default(ctx) }
	anchor_at, squish_at := menu_anchor_map(at.side, at.align)
	target: f32 = anim.has_closing ? 0 : 1
	k := ui.anim_from(ctx, menu_open_key(key), 0, target, MENU_OPEN_MS, MENU_EPS)
	if k != target { ui.wake_next_frame(ctx) }

	blur_k := st.backdrop_blur * ui.Px(k)
	fopts := ui.Options{
		key = key,
		width = ui.sizing_fit(), height = ui.sizing_fit(),
		bg = overlay_blur_active(st.body_bg, blur_k) ? 0 : st.body_bg,
		border = st.body_border, border_w = st.body_border_w,
		radius = st.body_radius,
		shadow = st.shadow, shadow_blur = st.shadow_blur,
		shadow_dy = st.shadow_dy,
		layer = .Popover,
		clickable = true,
		hit = anim.has_closing ? .Ignore : .Auto,
		squish = MENU_SQUISH * (1 - k),
		squish_at = squish_at,
		float = ui.Float_Spec{anchor = at.anchor, at = anchor_at, dy = st.offset, keep_inside = true},
		pad = st.pad,
		cross = .Stretch,
		sem = ui.Sem_Opts{role = .Menu},
	}
	fopts.width.min = st.min_width
	ui.push_alpha(ctx, k)
	menu_node := ui.column(ctx, fopts)
	apply_overlay_backdrop(ctx, menu_node, st.body_bg, blur_k, st.backdrop_noise * k)
	ui.debug_name_static(ctx, "menu", menu_node, loc)

	chosen := i32(-1)
	for i in 0..<len(items) {
		item := items[i]
		row_key := ui.key_from_i(key, "row", u64(i))
		hovered_row := item.enabled && !anim.has_closing && ui.hovered(ctx, row_key)
		want: f32 = hovered_row ? 1 : 0
		h := ui.anim_from(ctx, menu_hover_key(key, i32(i)), 0, want, MENU_HOVER_MS, MENU_EPS)
		rest_bg := st.row_bg
		rest_text := st.row_text
		if item.selected {
			rest_bg = st.selected_bg
			rest_text = st.selected_text
		}
		if !item.enabled { rest_text = st.disabled_text }
		bg := blend_packed(rest_bg, st.hover_bg, h)

		ui.row(ctx, ui.Options{
			key = row_key,
			width = ui.sizing_fit(), height = ui.sizing_fit(),
			bg = bg,
			radius = st.row_radius,
			clickable = item.enabled && !anim.has_closing,
			pad = st.row_pad,
			cross = .Center,
			sem = ui.Sem_Opts{
				role = .Menu_Item,
				label = item.label,
				states = (item.selected ? ui.Sem_State{.Selected} : ui.Sem_State{}) |
				         (!item.enabled ? ui.Sem_State{.Disabled} : ui.Sem_State{}),
			},
		})
		ui.debug_name_static(ctx, "menu_item", loc = loc)
		ui.label(ctx, item.label, ui.Options{
			font = st.font,
			font_size = st.font_size,
			text_color = rest_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
		if item.enabled && !anim.has_closing && ui.signal(ctx, row_key).left_clicked {
			chosen = i32(i)
		}
	}
	ui.end(ctx)
	ui.pop_alpha(ctx)

	if anim.has_closing {
		if k == 0 {
			ui.wake_next_frame(ctx)
			return anim.closing
		}
		return menu_outcome_open()
	}
	if chosen >= 0 {
		anim.closing = menu_outcome_chosen(chosen)
		anim.has_closing = true
		ui.wake_next_frame(ctx)
		return menu_outcome_open()
	}
	if ui.key_take(ctx, .Escape, 0, 0) || ui.press_outside(ctx, key) {
		anim.closing = menu_outcome_dismissed()
		anim.has_closing = true
		ui.wake_next_frame(ctx)
	}
	return menu_outcome_open()
}

menu_anchor_map :: proc(side: Menu_Side, align: Menu_Align) -> (ui.Anchor_At, ui.Squish_At) {
	switch side {
	case .Above:
		if align == .Start { return .Above, .BottomLeft }
		return .AboveEnd, .BottomRight
	case .Below:
		if align == .Start { return .Below, .TopLeft }
		return .BelowEnd, .TopRight
	}
	return .Below, .TopLeft
}

blend_packed :: proc(a, b: ui.Packed_Color, t: f32) -> ui.Packed_Color {
	if t <= 0 { return a }
	if t >= 1 { return b }
	pa := r.premultiplied(r.packed_srgb(u32(a)))
	pb := r.premultiplied(r.packed_srgb(u32(b)))
	cm: r.Color
	cm.r = pa.r + (pb.r - pa.r) * t
	cm.g = pa.g + (pb.g - pa.g) * t
	cm.b = pa.b + (pb.b - pa.b) * t
	cm.a = pa.a + (pb.a - pa.a) * t
	if cm.a > 0 {
		cm.r /= cm.a
		cm.g /= cm.a
		cm.b /= cm.a
	}
	enc8 :: proc(v: f32) -> u8 {
		x := r.linear_to_srgb(v)
		if !(x >= 0) { x = 0 }
		if x > 1 { x = 1 }
		return u8(math.floor(x * 255.0 + 0.5))
	}
	return ui.pack_srgb8(enc8(cm.r), enc8(cm.g), enc8(cm.b), enc8(cm.a))
}
