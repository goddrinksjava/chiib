package material3

// Material 3 motion tokens: Standard & Expressive spring physics presets,
// duration scale, and cubic-bezier easing helpers.

import ui "chiib:ui"

// Motion_Scheme selects between Material 3 Standard (subtle, utilitarian) and
// Expressive (bouncier, playful spatial springs) motion physics.
Motion_Scheme :: enum u8 {
	Standard,
	Expressive,
}

// Spring_Token names the six Material 3 spring roles: three spatial (position,
// size, scale, shape) and three effects (color, opacity — critically damped).
Spring_Token :: enum u8 {
	Spatial_Fast,
	Spatial_Default,
	Spatial_Slow,
	Effects_Fast,
	Effects_Default,
	Effects_Slow,
}

// Spring_Spec holds damped-spring physics parameters (unit mass).
Spring_Spec :: struct {
	stiffness:     f32,
	damping_ratio: f32,
}

// Material 3 Standard spring token table.
MOTION_STANDARD :: [Spring_Token]Spring_Spec{
	.Spatial_Fast    = {stiffness = 1400, damping_ratio = 0.9},
	.Spatial_Default = {stiffness = 700,  damping_ratio = 0.9},
	.Spatial_Slow    = {stiffness = 300,  damping_ratio = 0.9},
	.Effects_Fast    = {stiffness = 3800, damping_ratio = 1.0},
	.Effects_Default = {stiffness = 1600, damping_ratio = 1.0},
	.Effects_Slow    = {stiffness = 800,  damping_ratio = 1.0},
}

// Material 3 Expressive spring token table.
MOTION_EXPRESSIVE :: [Spring_Token]Spring_Spec{
	.Spatial_Fast    = {stiffness = 800,  damping_ratio = 0.6},
	.Spatial_Default = {stiffness = 380,  damping_ratio = 0.8},
	.Spatial_Slow    = {stiffness = 200,  damping_ratio = 0.8},
	.Effects_Fast    = {stiffness = 3800, damping_ratio = 1.0},
	.Effects_Default = {stiffness = 1600, damping_ratio = 1.0},
	.Effects_Slow    = {stiffness = 800,  damping_ratio = 1.0},
}

// Classic Material 3 duration tokens in milliseconds.
DURATION_SHORT_1  :: f32(50)
DURATION_SHORT_2  :: f32(100)
DURATION_SHORT_3  :: f32(150)
DURATION_SHORT_4  :: f32(200)
DURATION_MEDIUM_1 :: f32(250)
DURATION_MEDIUM_2 :: f32(300)
DURATION_MEDIUM_3 :: f32(350)
DURATION_MEDIUM_4 :: f32(400)
DURATION_LONG_1   :: f32(450)
DURATION_LONG_2   :: f32(500)
DURATION_LONG_3   :: f32(550)
DURATION_LONG_4   :: f32(600)

// spring_spec returns the Spring_Spec for `token` under `scheme`.
spring_spec :: proc(token: Spring_Token, scheme: Motion_Scheme = .Standard) -> Spring_Spec {
	if scheme == .Expressive {
		tbl := MOTION_EXPRESSIVE
		return tbl[token]
	}
	tbl := MOTION_STANDARD
	return tbl[token]
}

// spring animates `key` toward `target` using a Material 3 spring token.
// Pass `scheme = nil` (default) to inherit from `motion_scope` / `.Standard`.
spring :: proc(
	ctx: ^ui.Context,
	key: u64,
	target: f32,
	token: Spring_Token = .Spatial_Default,
	eps: f32 = 0.001,
	scheme: Maybe(Motion_Scheme) = nil,
) -> f32 {
	ms := scheme.? or_else current_motion(ctx)
	sp := spring_spec(token, ms)
	return ui.spring(ctx, key, target, sp.stiffness, sp.damping_ratio, eps)
}

// spring_from animates `key` from `from` toward `target` using a Material 3
// spring token (for entrance animations).
spring_from :: proc(
	ctx: ^ui.Context,
	key: u64,
	from, target: f32,
	token: Spring_Token = .Spatial_Default,
	eps: f32 = 0.001,
	scheme: Maybe(Motion_Scheme) = nil,
) -> f32 {
	ms := scheme.? or_else current_motion(ctx)
	sp := spring_spec(token, ms)
	return ui.spring_from(ctx, key, from, target, sp.stiffness, sp.damping_ratio, eps)
}

// ease_cubic_bezier evaluates a CSS/Material cubic-bezier easing curve at
// normalized time `t` in [0, 1] via 6 Newton-Raphson iterations.
ease_cubic_bezier :: proc "contextless" (x1, y1, x2, y2, t: f32) -> f32 {
	if t <= 0 { return 0 }
	if t >= 1 { return 1 }
	// Solve x(u) = t for u in [0, 1].
	u := t
	cx := 3.0 * x1
	bx := 3.0 * (x2 - x1) - cx
	ax := 1.0 - cx - bx
	for _ in 0..<6 {
		x := ((ax * u + bx) * u + cx) * u - t
		dx := (3.0 * ax * u + 2.0 * bx) * u + cx
		if abs(dx) < 1e-6 { break }
		u = clamp(u - x / dx, 0, 1)
	}
	cy := 3.0 * y1
	by := 3.0 * (y2 - y1) - cy
	ay := 1.0 - cy - by
	return clamp(((ay * u + by) * u + cy) * u, 0, 1)
}

// ease_standard evaluates Material 3 Standard easing (0.2, 0.0, 0.0, 1.0).
ease_standard :: proc "contextless" (t: f32) -> f32 {
	return ease_cubic_bezier(0.2, 0.0, 0.0, 1.0, t)
}

// ease_emphasized_decelerate evaluates Material 3 Emphasized Decelerate (0.05, 0.7, 0.1, 1.0).
ease_emphasized_decelerate :: proc "contextless" (t: f32) -> f32 {
	return ease_cubic_bezier(0.05, 0.7, 0.1, 1.0, t)
}

// ease_emphasized_accelerate evaluates Material 3 Emphasized Accelerate (0.3, 0.0, 0.8, 0.15).
ease_emphasized_accelerate :: proc "contextless" (t: f32) -> f32 {
	return ease_cubic_bezier(0.3, 0.0, 0.8, 0.15, t)
}
