package material3

// Material 3 state layers (hover/focus/press overlays) and procedural radial
// sparkle ink ripples backed by chiib's built-in Effect_Payload noise.

import ui "chiib:ui"
import r "chiib:render"

STATE_LAYER_HOVER   :: f32(0.08)
STATE_LAYER_FOCUS   :: f32(0.10)
STATE_LAYER_PRESSED :: f32(0.10)
STATE_LAYER_DRAGGED :: f32(0.16)

@(private = "file")
STATE_LAYER_SALT :: u64(0x4D335F5354415445)
@(private = "file")
RIPPLE_GROW_SALT :: u64(0x4D335F5249505F47)
@(private = "file")
RIPPLE_FADE_SALT :: u64(0x4D335F5249505F46)

// state_layer_alpha returns the animated Material 3 state-layer opacity for
// an interactive surface (0 when disabled/idle, 0.08 hovered, 0.10 focused or
// pressed, 0.16 dragged).
state_layer_alpha :: proc(
	ctx: ^ui.Context,
	key: u64,
	sig: ui.Signal,
	disabled := false,
) -> f32 {
	target: f32 = 0
	if !disabled {
		if sig.dragging {
			target = STATE_LAYER_DRAGGED
		} else if sig.pressed {
			target = STATE_LAYER_PRESSED
		} else if key != 0 && ui.focus_visible(ctx, key) {
			target = STATE_LAYER_FOCUS
		} else if sig.hovering {
			target = STATE_LAYER_HOVER
		}
	}
	return spring(ctx, key ~ STATE_LAYER_SALT, target, .Effects_Fast, 0.002)
}

// blend_state_layer composites `content_color` at `alpha` over `bg` in sRGB8
// (packed ARGB/RGBA matching ui.Packed_Color: R<<24 | G<<16 | B<<8 | A).
// Wait: ui.Packed_Color stores A<<24 | B<<16 | G<<8 | R or R<<24 | G<<16 | B<<8 | A?
// Uses ui.rgba / r.packed_srgb so byte order is always exact.
blend_state_layer :: proc(bg, content_color: ui.Packed_Color, alpha: f32) -> ui.Packed_Color {
	if !(alpha > 0.001) { return bg }
	a := clamp(alpha, 0, 1)
	sr := f32((u32(content_color) >> 24) & 0xFF)
	sg := f32((u32(content_color) >> 16) & 0xFF)
	sb := f32((u32(content_color) >> 8) & 0xFF)
	if bg == 0 {
		return ui.rgba(u8(sr), u8(sg), u8(sb), u8(clamp(a * 255.0 + 0.5, 0, 255)))
	}
	br := f32((u32(bg) >> 24) & 0xFF)
	bg_g := f32((u32(bg) >> 16) & 0xFF)
	bb := f32((u32(bg) >> 8) & 0xFF)
	ba := f32(u32(bg) & 0xFF) / 255.0
	out_a := a + ba * (1.0 - a)
	if out_a <= 0.0001 { return 0 }
	inv := 1.0 / out_a
	rr := clamp((sr * a + br * ba * (1.0 - a)) * inv + 0.5, 0, 255)
	rg := clamp((sg * a + bg_g * ba * (1.0 - a)) * inv + 0.5, 0, 255)
	rb := clamp((sb * a + bb * ba * (1.0 - a)) * inv + 0.5, 0, 255)
	return ui.rgba(u8(rr), u8(rg), u8(rb), u8(clamp(out_a * 255.0 + 0.5, 0, 255)))
}

// state_layer_bg returns `bg` with the animated Material 3 state layer for
// `content_color` composited on top.
state_layer_bg :: proc(
	ctx: ^ui.Context,
	key: u64,
	bg, content_color: ui.Packed_Color,
	sig: ui.Signal,
	disabled := false,
) -> ui.Packed_Color {
	a := state_layer_alpha(ctx, key, sig, disabled)
	return blend_state_layer(bg, content_color, a)
}

// lerp_packed_color linearly interpolates two packed sRGB8 colors by `t` in [0, 1].
lerp_packed_color :: proc(a, b: ui.Packed_Color, t: f32) -> ui.Packed_Color {
	k := clamp(t, 0, 1)
	ar := f32((u32(a) >> 24) & 0xFF); ag := f32((u32(a) >> 16) & 0xFF)
	ab := f32((u32(a) >> 8) & 0xFF);  aa := f32(u32(a) & 0xFF)
	br := f32((u32(b) >> 24) & 0xFF); bg := f32((u32(b) >> 16) & 0xFF)
	bb := f32((u32(b) >> 8) & 0xFF);  ba := f32(u32(b) & 0xFF)
	return ui.rgba(
		u8(clamp(ar + (br - ar) * k + 0.5, 0, 255)),
		u8(clamp(ag + (bg - ag) * k + 0.5, 0, 255)),
		u8(clamp(ab + (bb - ab) * k + 0.5, 0, 255)),
		u8(clamp(aa + (ba - aa) * k + 0.5, 0, 255)),
	)
}

// ripple_attach attaches a Material 3 radial ink ripple (with optional
// procedural sparkle noise via Effect_Payload) onto an already-declared node.
// Zero heap allocations; state automatically sweeps once faded out.
ripple_attach :: proc(
	ctx: ^ui.Context,
	node: i32,
	key: u64,
	content_color: ui.Packed_Color,
	sig: ui.Signal,
	disabled := false,
	sparkle := true,
) {
	if node < 0 || disabled { return }
	active_press := sig.pressed || sig.activated
	fade := ui.anim(ctx, key ~ RIPPLE_FADE_SALT, active_press ? 1.0 : 0.0, 55, 0.005)
	if !active_press && fade <= 0.005 { return }

	// Grow starts fresh at 0.08 on every new press because it is unqueried while idle.
	radius := ui.anim_from(ctx, key ~ RIPPLE_GROW_SALT, 0.08, 1.15, 75, 0.005)

	// Normalized press origin inside the widget rect (falls back to center for keyboard).
	u: f32 = 0.5
	v: f32 = 0.5
	if sig.pressed && (sig.press_pos.x != 0 || sig.press_pos.y != 0) {
		if pr, ok := ui.last_rect(ctx, key); ok && pr.w > 0 && pr.h > 0 {
			u = clamp(f32(sig.press_pos.x - pr.x) / f32(pr.w), 0, 1)
			v = clamp(f32(sig.press_pos.y - pr.y) / f32(pr.h), 0, 1)
		}
	}

	base_col := r.packed_srgb(u32(content_color))
	peak_a := clamp(0.14 * fade, 0, 1)
	stops := [3]ui.Gradient_Stop{
		{offset = 0.0,  color = r.Color{base_col.r, base_col.g, base_col.b, peak_a}},
		{offset = 0.72, color = r.Color{base_col.r, base_col.g, base_col.b, peak_a}},
		{offset = 1.0,  color = r.Color{base_col.r, base_col.g, base_col.b, 0}},
	}
	phase := sparkle ? f32(ctx.now_ms % 60000) * 0.001 + 0.1 : 0
	if sparkle && fade > 0.005 {
		ui.wake_next_frame(ctx)
	}
	ui.attach_effect(ctx, node, ui.Effect_Desc{
		kind         = .Gradient,
		gradient     = ui.gradient_radial({ui.Px(u), ui.Px(v)}, ui.Px(radius), stops[:]),
		noise_amount = sparkle ? 0.35 : 0,
		noise_scale  = 2.0,
		noise_phase  = phase,
	})
}
