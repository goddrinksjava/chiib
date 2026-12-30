package material3

// Material 3 screen/view transition presets.
//
// Each proc is a pure function of normalized progress `t` in [0, 1]
// (`0` = outgoing fully visible, `1` = incoming fully visible) returning a
// plain `ui.Transition_Spec`. Callers ease `t` beforehand (e.g. via
// `ease_standard` or `ui.spring`) and feed the spec to `ui.transition_scope` /
// `ui.transition_layer`.

import ui "chiib:ui"

// transition_shared_axis_x evaluates a Material 3 Shared Axis X transition:
// outgoing fades out over the first 30% and slides away by `distance` px;
// incoming fades in over the remaining 70% and slides in by `distance` px.
transition_shared_axis_x :: proc "contextless" (
	t:        f32,
	forward:  bool = true,
	distance: ui.Px = 30,
) -> ui.Transition_Spec {
	p := clamp(t, 0, 1)
	dir: f32 = forward ? 1.0 : -1.0
	out_alpha := 1.0 - clamp(p / 0.3, 0, 1)
	in_alpha := clamp((p - 0.3) / 0.7, 0, 1)
	return {
		outgoing = {
			alpha  = out_alpha,
			offset = {ui.Px(-dir * f32(distance) * p), 0},
			scale  = 1,
		},
		incoming = {
			alpha  = in_alpha,
			offset = {ui.Px(dir * f32(distance) * (1.0 - p)), 0},
			scale  = 1,
		},
		order = forward ? .Incoming_Above : .Outgoing_Above,
	}
}

// transition_fade_through evaluates a Material 3 Fade Through transition:
// outgoing fades out over the first 35%; incoming fades in and scales from
// `enter_scale` (default 0.92) to 1.0 over the remaining 65%.
transition_fade_through :: proc "contextless" (
	t:           f32,
	enter_scale: f32 = 0.92,
) -> ui.Transition_Spec {
	p := clamp(t, 0, 1)
	out_alpha := 1.0 - clamp(p / 0.35, 0, 1)
	in_p := clamp((p - 0.35) / 0.65, 0, 1)
	sc := enter_scale + (1.0 - enter_scale) * in_p
	return {
		outgoing = {alpha = out_alpha, scale = 1},
		incoming = {alpha = in_p, scale = sc, origin = .Center},
		order    = .Incoming_Above,
	}
}

// transition_slide_push evaluates a full-width horizontal push transition
// (incoming enters from the right edge; outgoing shifts left by `parallax`).
transition_slide_push :: proc "contextless" (
	t:        f32,
	parallax: f32 = 0.25,
) -> ui.Transition_Spec {
	p := clamp(t, 0, 1)
	return {
		outgoing = {
			alpha       = 1,
			offset_frac = {ui.Px(-parallax * p), 0},
			scale       = 1,
		},
		incoming = {
			alpha       = 1,
			offset_frac = {ui.Px(1.0 - p), 0},
			scale       = 1,
		},
		order = .Incoming_Above,
	}
}

// transition_slide_pop evaluates a full-width horizontal pop transition
// (outgoing exits to the right edge above incoming; incoming reveals from left).
transition_slide_pop :: proc "contextless" (
	t:        f32,
	parallax: f32 = 0.25,
) -> ui.Transition_Spec {
	p := clamp(t, 0, 1)
	return {
		outgoing = {
			alpha       = 1,
			offset_frac = {ui.Px(p), 0},
			scale       = 1,
		},
		incoming = {
			alpha       = 1,
			offset_frac = {ui.Px(-parallax * (1.0 - p)), 0},
			scale       = 1,
		},
		order = .Outgoing_Above,
	}
}

// transition_predictive_back evaluates an Android Material 3 predictive-back
// pop transition: outgoing scales down to `min_scale` and shifts right by
// `shift_frac` of width above incoming, fading out near commit (`t > 0.7`).
transition_predictive_back :: proc "contextless" (
	t:          f32,
	min_scale:  f32 = 0.9,
	shift_frac: f32 = 0.08,
) -> ui.Transition_Spec {
	p := clamp(t, 0, 1)
	out_scale := 1.0 - (1.0 - min_scale) * p
	out_alpha := 1.0 - clamp((p - 0.7) / 0.3, 0, 1)
	in_alpha := 0.85 + 0.15 * p
	return {
		outgoing = {
			alpha       = out_alpha,
			offset_frac = {ui.Px(shift_frac * p), 0},
			scale       = out_scale,
			origin      = .Center,
		},
		incoming = {
			alpha = in_alpha,
			scale = 1,
		},
		order = .Outgoing_Above,
	}
}
