package ui

// Effect, gradient and custom-shader declarations.
// Effects are leaves painted in place of a fill: gradients are evaluated
// from validated stop/corner data, backdrop blurs copy and blur the
// already-painted target beneath the leaf, and custom shaders hand a
// validated 256-byte-aligned uniform blob to a backend-registered shader.

import r "chiib:render"

Gradient_Stop :: r.Gradient_Stop
Gradient_Kind :: r.Gradient_Kind

// Gradient describes a multi-stop linear/radial gradient or a 4-corner
// bilinear gradient. p0/p1 are rect-local normalized [0, 1] coordinates;
// radial uses p0 as center and p1.x as radius. Stops are straight
// linear Rec.709 colors and are copied at declaration; at most 16 stops
// are retained.
Gradient :: struct {
	kind:    Gradient_Kind,
	p0, p1:  Vec2,
	stops:   []Gradient_Stop,
	corners: [4]r.Color, // tl, tr, br, bl for Four_Corner
}

// Effect_Desc describes one effect leaf. For .Gradient the gradient field
// is used; for .Backdrop_Blur, blur_radius is the blur radius in px and
// tint is the straight linear frosted overlay. Optional `noise_amount` (> 0)
// adds procedural grain/dither (when `noise_phase == 0`) or animated sparkle
// alpha modulation (when `noise_phase != 0`).
Effect_Desc :: struct {
	kind:         r.Effect_Kind,
	blur_radius:  Px,
	tint:         r.Color,
	gradient:     Gradient,
	noise_amount: f32,
	noise_scale:  f32,
	noise_phase:  f32,
}

// Effect_Record is the frame-tree's copied form of an Effect_Desc; the
// stops are stored in Frame_Tree.grad_stops at [stop_off, stop_off+stop_cnt).
Effect_Record :: struct {
	kind:         r.Effect_Kind,
	blur_radius:  Px,
	tint:         r.Color,
	grad_kind:    r.Gradient_Kind,
	p0, p1:       Vec2,
	corners:      [4]r.Color,
	stop_off:     i32,
	stop_cnt:     i32,
	noise_amount: f32,
	noise_scale:  f32,
	noise_phase:  f32,
}

// gradient_linear constructs a normalized linear gradient from p0 to p1.
gradient_linear :: proc(p0, p1: Vec2, stops: []Gradient_Stop) -> Gradient {
	return {kind = .Linear, p0 = p0, p1 = p1, stops = stops}
}

// gradient_radial constructs a normalized radial gradient centered at
// `center` with `radius` in normalized rect-local units (p1.x).
gradient_radial :: proc(center: Vec2, radius: Px, stops: []Gradient_Stop) -> Gradient {
	return {kind = .Radial, p0 = center, p1 = {radius, 0}, stops = stops}
}

// gradient_corners constructs a 4-corner bilinear gradient (tl, tr, br, bl).
gradient_corners :: proc(tl, tr, br, bl: r.Color) -> Gradient {
	return {kind = .Four_Corner, corners = {tl, tr, br, bl}}
}

// effect_blur constructs a backdrop-blur effect with a straight linear tint
// and optional frosted-glass grain (`noise_amount` in [0, 1], 0 = off).
effect_blur :: proc(radius: Px, tint: r.Color = {}, noise_amount: f32 = 0) -> Effect_Desc {
	return {kind = .Backdrop_Blur, blur_radius = radius, tint = tint, noise_amount = noise_amount}
}

// attach_effect attaches an Effect_Desc (gradient or backdrop blur) to an
// existing node (leaf or open container). For containers, the effect paints
// behind children and beneath any border on the node.
attach_effect :: proc(ctx: ^Context, node: i32, desc: Effect_Desc) {
	if node < 0 { return }
	t := cur_tree(ctx)
	rec := Effect_Record{
		kind = desc.kind,
		blur_radius = desc.blur_radius,
		tint = desc.tint,
		noise_amount = desc.noise_amount,
		noise_scale = desc.noise_scale,
		noise_phase = desc.noise_phase,
	}
	if desc.kind == .Gradient {
		g := desc.gradient
		rec.grad_kind = g.kind
		rec.p0 = g.p0
		rec.p1 = g.p1
		rec.corners = g.corners
		if g.kind != .Four_Corner {
			assert(len(g.stops) <= 16, "gradient supports at most 16 stops")
			cnt := min(len(g.stops), 16)
			rec.stop_off = i32(len(t.grad_stops))
			rec.stop_cnt = i32(cnt)
			for i in 0..<cnt { append(&t.grad_stops, g.stops[i]) }
		}
	}
	effect_idx := i32(len(t.effects))
	append(&t.effects, rec)
	extra_idx := i32(len(t.extras))
	entry := Extra_Entry{node = node, kind = .Effect}
	entry.data = Effect_Extra{index = effect_idx}
	append(&t.extras, entry)
	t.nodes[node].extra_idx = extra_idx
}

// effect declares an effect leaf. Stop and corner data are copied into
// the frame tree at declaration.
effect :: proc(ctx: ^Context, o: Options, desc: Effect_Desc, loc := #caller_location) -> i32 {
	node := make_box(ctx, o, loc)
	if node < 0 { return node }
	attach_effect(ctx, node, desc)
	return node
}

// gradient declares a gradient leaf (Effect_Desc with kind Gradient).
gradient :: proc(ctx: ^Context, o: Options, grad: Gradient, loc := #caller_location) -> i32 {
	return effect(ctx, o, Effect_Desc{kind = .Gradient, gradient = grad}, loc)
}

// custom_shader declares a leaf whose paint is a backend-registered
// custom shader. `data` is copied into the frame tree at declaration.
custom_shader :: proc(ctx: ^Context, o: Options, shader_id: u32, data: []u8, loc := #caller_location) -> i32 {
	node := make_box(ctx, o, loc)
	if node < 0 { return node }
	t := cur_tree(ctx)
	off := i32(len(t.custom_bytes))
	for b in data { append(&t.custom_bytes, b) }
	extra_idx := i32(len(t.extras))
	entry := Extra_Entry{node = node, kind = .Custom_Shader}
	entry.data = Custom_Shader_Extra{shader_id = shader_id, data_off = off, data_len = i32(len(data))}
	append(&t.extras, entry)
	t.nodes[node].extra_idx = extra_idx
	return node
}
