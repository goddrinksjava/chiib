package widgets

// Collapsible accordion/disclosure section with animated height clipping
// and a rotating chevron indicator.

import "core:math"
import ui "chiib:ui"
import t "chiib:text"

// Collapsible_Style configures a collapsible section's appearance. Lengths
// are physical Px.
Collapsible_Style :: struct {
	header_bg:    ui.Packed_Color,
	header_hover: ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	radius:       ui.Px,
	pad:          ui.Inset,
	body_pad:     ui.Inset,
	gap:          ui.Px,
	title_color:  ui.Packed_Color,
	chevron_col:  ui.Packed_Color,
	focus_ring:   ui.Packed_Color,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// collapsible_style_themed returns a collapsible style derived from `theme`,
// scaled for `ctx`.
collapsible_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Collapsible_Style {
	c := theme.colors
	return Collapsible_Style{
		header_bg    = c.surface,
		header_hover = c.surface_hover,
		border       = c.border,
		border_w     = ui.dp(ctx, theme.shapes.border_w),
		radius       = ui.dp(ctx, theme.shapes.radius_m),
		pad          = ui.dp_inset(ctx, theme.spacing.m, theme.spacing.s + 1, theme.spacing.m, theme.spacing.s + 1),
		body_pad     = ui.dp_inset(ctx, theme.spacing.m, theme.spacing.s, theme.spacing.m, theme.spacing.m),
		gap          = ui.dp(ctx, theme.spacing.s),
		title_color  = c.on_surface,
		chevron_col  = c.on_surface_dim,
		focus_ring   = c.accent,
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.body),
		half_life_ms = 65,
	}
}

// collapsible_style_default resolves a collapsible style from active theme
// and style scopes.
collapsible_style_default :: proc(ctx: ^ui.Context) -> Collapsible_Style {
	theme := current_theme_ptr(ctx)
	st := collapsible_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.body))
	apply_scope_overrides(ctx, text_color = &st.title_color, bg = &st.header_bg, border = &st.border)
	return st
}

// collapsible_begin declares a disclosure header and animated body clip.
// Returns true while the body should be declared (open^ || animating shut).
// When it returns true, callers must call collapsible_end.
collapsible_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	title: string,
	open: ^bool,
	style: Collapsible_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "collapsible_begin requires a key")
	assert(open != nil, "collapsible_begin requires an open pointer")
	sty := merge_style(style, collapsible_style_default(ctx))
	disabled := ui.scope_disabled(ctx)

	hdr_key := ui.key_from(key, "hdr")
	body_key := ui.key_from(key, "body")
	sig := ui.signal(ctx, hdr_key)
	hovered := !disabled && sig.hovering
	focused := widget_focused(ctx, hdr_key, disabled)

	if hovered { ui.cursor_request(ctx, .Hand) }
	if !disabled && (sig.left_clicked || sig.activated) {
		open^ = !open^
	}

	target: f32 = open^ ? 1.0 : 0.0
	k := ui.anim(ctx, ui.key_from(key, "open"), target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }

	hk := ui.anim(ctx, ui.key_from(key, "hover"), hovered ? 1.0 : 0.0, 1000.0 / 60.0, 0.005)
	if hk != (hovered ? 1.0 : 0.0) { ui.wake_next_frame(ctx) }

	sem_states: ui.Sem_State
	if open^ { sem_states |= {.Expanded} }
	if disabled { sem_states |= {.Disabled} }

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
	})
	ui.debug_name_static(ctx, "collapsible", loc = loc)

	hbg := blend_packed(sty.header_bg, sty.header_hover, hk)
	hborder := focused && sty.focus_ring != 0 ? sty.focus_ring : 0
	hborder_w := focused && sty.focus_ring != 0 ? ui.dp(ctx, 1.5) : 0

	ui.row(ctx, ui.Options{
		key = hdr_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = hbg,
		border = hborder,
		border_w = hborder_w,
		radius = sty.radius,
		pad = sty.pad,
		gap = sty.gap,
		cross = .Center,
		clickable = !disabled,
		focusable = !disabled,
		sem = ui.Sem_Opts{
			role = .Button,
			label = title,
			states = sem_states,
		},
	})

	// Rotating chevron (0 deg closed -> 90 deg open).
	Draw_Chev :: struct {
		angle: f32,
		color: ui.Packed_Color,
	}
	dc := Draw_Chev{angle = k * (math.PI * 0.5), color = sty.chevron_col}
	draw_chev := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Chev)(user)
		cx := f32(rect.w) * 0.5
		cy := f32(rect.h) * 0.5
		r := min(cx, cy) * 0.55
		cs := math.cos(d.angle)
		sn := math.sin(d.angle)
		rot :: proc(x, y, cx, cy, cs, sn: f32) -> ui.Vec2 {
			return {ui.Px(cx + x * cs - y * sn), ui.Px(cy + x * sn + y * cs)}
		}
		pts := [3]ui.Vec2{
			rot(-r * 0.45, -r * 0.85, cx, cy, cs, sn),
			rot(r * 0.55, 0, cx, cy, cs, sn),
			rot(-r * 0.45, r * 0.85, cx, cy, cs, sn),
		}
		ui.dl_polyline(dl, pts[:], ui.linear(d.color), 1.6, .Round, .Round, false)
	}
	chev_sz := ui.dp(ctx, 14)
	ui.custom_draw_val(ctx, ui.Options{
		width = ui.sizing_fixed(chev_sz),
		height = ui.sizing_fixed(chev_sz),
		hit = .Ignore,
	}, draw_chev, dc)

	ui.label(ctx, title, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.title_color,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	})
	ui.end(ctx) // header

	show_body := open^ || k > 0
	if !show_body {
		ui.end(ctx) // outer column
		return false
	}

	height_scale_begin(ctx, k)
	// Inner natural-height body.
	ui.column(ctx, ui.Options{
		key = body_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		pad = sty.body_pad,
		gap = sty.gap,
	})
	return true
}

// height_scale_begin opens a custom-layout clip container that measures its
// child's natural height in the same frame and scales its own height by
// `scale` (0..1). Eliminates 1-frame last_rect lag for animated disclosures
// and nested trees.
@(private = "package")
height_scale_begin :: proc(ctx: ^ui.Context, scale: f32) {
	p := new(f32, ui.frame_allocator(ctx))
	p^ = clamp(scale, 0, 1)
	ui.column(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		clip = .Local,
		layout_proc = height_scale_layout_proc,
		layout_user = p,
	})
}

@(private = "file")
height_scale_layout_proc :: proc(
	ctx: ^ui.Context,
	_: i32,
	kids: []i32,
	space: ui.Space,
	pass: ui.Layout_Pass,
	user: rawptr,
	measure: proc(ctx: ^ui.Context, kid: i32, space: ui.Space) -> ui.Vec2,
	place: proc(ctx: ^ui.Context, kid: i32, pos: ui.Vec2),
) -> ui.Layout_Result {
	scale := (^f32)(user)^
	avail_w := space.has_forced_x ? space.forced.x : space.avail.x
	switch pass {
	case .Width:
		max_w: ui.Px = 0
		for kid in kids {
			sz := measure(ctx, kid, ui.Space{
				avail = {avail_w, space.avail.y},
				has_forced_x = avail_w > 0,
				forced = {avail_w, 0},
			})
			if sz.x > max_w { max_w = sz.x }
		}
		w := avail_w > 0 ? avail_w : max_w
		return {size = {w, 0}, content = {w, 0}}
	case .Height:
		max_h: ui.Px = 0
		for kid in kids {
			sz := measure(ctx, kid, ui.Space{
				avail = {avail_w, ui.inf_px()},
				has_forced_x = avail_w > 0,
				forced = {avail_w, 0},
			})
			if sz.y > max_h { max_h = sz.y }
		}
		h := ui.Px(f32(max_h) * scale)
		return {size = {avail_w, h}, content = {avail_w, h}}
	case .Place:
		for kid in kids {
			place(ctx, kid, {0, 0})
		}
		h := space.has_forced_y ? space.forced.y : space.avail.y
		return {size = {avail_w, h}, content = {avail_w, h}}
	}
	return {}
}

// collapsible_end closes a body opened when collapsible_begin returned true.
collapsible_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx) // body
	ui.end(ctx) // clip wrapper
	ui.end(ctx) // outer column
}
