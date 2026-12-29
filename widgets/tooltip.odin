package widgets

// The tooltip: a small label naming the box under the pointer after
// a rest. One
// Tooltip_State serves a whole anchor set: the first tooltip waits
// 400 ms; while one shows, moving to the next anchor switches at
// once. Opens/fades like the menu (squish + alpha). Never focusable,
// never Esc-closing, non-clickable (hit passes through).

import "core:math"
import ui "chiib:ui"
import t "chiib:text"

TOOLTIP_DELAY_MS :: f32(400)
TOOLTIP_HALF_LIFE_MS :: f32(1000.0 / 60.0)
TOOLTIP_EPS :: f32(0.005)
TOOLTIP_SQUISH :: f32(0.1)

// Tooltip_State remembers one anchor set's tooltip life. App state:
// one per strip, zero value ready.
Tooltip_State :: struct {
	over:            u64, // anchor under pointer last frame (0 = none)
	waited:          f32, // ms rested with nothing showing
	hover_since_ms:  i64, // wall-clock now_ms when rest on `over` started
	has_hover_since: bool,
	shown:           bool,
	shown_at:        Menu_At,
	label:           [dynamic]u8, // shown label copy (frame-independent)
	muted:           u64, // anchor a press muted (until pointer moves)
}

// Tip is the tooltip a frame's pointer asks for.
Tip :: struct {
	at:   Menu_At,
	text: string,
}

tooltip_visible :: proc(st: ^Tooltip_State) -> bool { return st.shown }

tooltip_label :: proc(st: ^Tooltip_State) -> (string, bool) {
	if !st.shown { return "", false }
	return string(st.label[:]), true
}

tooltip_destroy :: proc(st: ^Tooltip_State) {
	delete(st.label)
}

tooltip_open_key :: proc(key: u64) -> u64 {
	return ui.key_from(key, "open")
}

// Tooltip_Style is the tooltip's look (physical Px lengths, packed colors).
Tooltip_Style :: struct {
	body_bg:       ui.Packed_Color,
	body_border:   ui.Packed_Color,
	body_border_w: ui.Px,
	body_radius:   ui.Px,
	text:        ui.Packed_Color,
	font:        t.Font_Id,
	font_size:   ui.Px,
	pad:         ui.Inset,
	offset:      ui.Px,
	shadow:        ui.Packed_Color,
	shadow_blur:   ui.Px,
	shadow_dy:     ui.Px,
	backdrop_blur: ui.Px,
	backdrop_noise: f32,
}

tooltip_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Tooltip_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Tooltip_Style{
		body_bg = body_bg,
		body_border = c.border_raised,
		body_border_w = ui.dp(ctx, theme.shapes.border_w),
		body_radius = ui.dp(ctx, theme.shapes.radius_m),
		text = c.on_surface,
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.small),
		pad = ui.dp_inset(ctx, theme.spacing.s + 2, theme.spacing.xs + 1, theme.spacing.s + 2, theme.spacing.xs + 1),
		offset = ui.dp(ctx, 6),
		shadow = sh_col,
		shadow_blur = sh_blur,
		shadow_dy = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
	}
}

tooltip_style_default :: proc(ctx: ^ui.Context) -> Tooltip_Style {
	theme := current_theme_ptr(ctx)
	st := tooltip_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.small))
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.body_bg, border = &st.body_border, border_w = &st.body_border_w, radius = &st.body_radius)
	return st
}

// tooltip steps one anchor set and declares the showing tooltip.
// Call ONCE per frame after the anchors, with the tip of the anchor
// under the pointer (has_tip=false when over none). `key` is the
// tooltip body's key. A press anywhere hides it until the pointer
// moves to another anchor or off this one. Suppressed when the active
// inert scope suppresses .Pointer.
tooltip :: proc(ctx: ^ui.Context, key: u64, st: ^Tooltip_State, tip: Tip, has_tip: bool, style: Tooltip_Style = {}, loc := #caller_location) {
	sty := merge_style(style, tooltip_style_default(ctx))
	inert_ptr := ui.inert_has(ctx, .Pointer)
	anchor: u64 = 0
	if has_tip && !inert_ptr { anchor = tip.at.anchor }
	if anchor != st.over {
		st.over = anchor
		st.muted = 0
		st.waited = 0
		st.hover_since_ms = ctx.now_ms
		st.has_hover_since = anchor != 0
	}
	// any mouse button down mutes the current anchor
	if has_tip && !inert_ptr && ctx.mouse_down != {} {
		st.muted = anchor
	}
	want := has_tip && !inert_ptr && st.muted != anchor
	target: f32 = 0
	born := false
	open_key := tooltip_open_key(key)
	if want {
		on_it := st.shown && st.shown_at.anchor == tip.at.anchor
		if on_it {
			target = 1
			if string(st.label[:]) != tip.text || st.shown_at != tip.at {
				tooltip_set_label(st, tip.text)
				st.shown_at = tip.at
			}
		} else if st.shown {
			// another is showing: switch at once, from nothing
			tooltip_set_label(st, tip.text)
			st.shown_at = tip.at
			born = true
			target = 1
		} else {
			if !st.has_hover_since {
				st.hover_since_ms = ctx.now_ms
				st.has_hover_since = true
			}
			elapsed := max(ctx.now_ms - st.hover_since_ms, 0)
			st.waited = f32(elapsed)
			if st.waited >= TOOLTIP_DELAY_MS {
				tooltip_set_label(st, tip.text)
				st.shown = true
				st.shown_at = tip.at
				born = true
				target = 1
			} else {
				remaining := TOOLTIP_DELAY_MS - st.waited
				if remaining < 0 { remaining = 0 }
				ui.wake(ctx, ctx.now_ms + i64(math.ceil(remaining)))
			}
		}
	} else {
		st.waited = 0
		st.has_hover_since = false
	}
	if !st.shown { return }
	k := ui.anim_from(ctx, open_key, 0, target, TOOLTIP_HALF_LIFE_MS, TOOLTIP_EPS)
	if born {
		// the frame a tooltip starts shows it at nothing: a nonzero dt_ms
		// must not jump it partway open
		anim_set(ctx, open_key, 0)
		k = 0
	}
	if k != target { ui.wake_next_frame(ctx) }
	if target == 0 && k == 0 {
		st.shown = false
		return
	}
	at := st.shown_at
	anchor_at, squish_at := menu_anchor_map(at.side, at.align)
	blur_k := sty.backdrop_blur * ui.Px(k)
	ui.push_alpha(ctx, k)
	tip_node := ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fit(), height = ui.sizing_fit(),
		bg = overlay_blur_active(sty.body_bg, blur_k) ? 0 : sty.body_bg,
		border = sty.body_border, border_w = sty.body_border_w,
		radius = sty.body_radius,
		shadow = sty.shadow, shadow_blur = sty.shadow_blur,
		shadow_dy = sty.shadow_dy,
		layer = .Tooltip,
		hit = .Pass, // not clickable: hover passes through
		squish = TOOLTIP_SQUISH * (1 - k),
		squish_at = squish_at,
		float = ui.Float_Spec{anchor = at.anchor, at = anchor_at, dy = sty.offset, keep_inside = true},
		pad = sty.pad,
	})
	apply_overlay_backdrop(ctx, tip_node, sty.body_bg, blur_k, sty.backdrop_noise * k)
	ui.debug_name_static(ctx, "tooltip", tip_node, loc)
	ui.label(ctx, string(st.label[:]), ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.text,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	})
	ui.end(ctx)
	ui.pop_alpha(ctx)
}

tooltip_set_label :: proc(st: ^Tooltip_State, text: string) {
	clear(&st.label)
	for i in 0..<len(text) { append(&st.label, text[i]) }
}

// anim_set plants a born value in the anim store:
// the next anim_from for the key starts from it. Odin: prime via a
// fresh entry whose current is the planted value.
@(private = "package")
anim_set :: proc(ctx: ^ui.Context, key: u64, value: f32) {
	e := ui.anim_entry(ctx, key)
	e.current = value
	e.just_born = false
	e.touched = ctx.frame_no
}
