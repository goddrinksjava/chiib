package ui

// Immediate draw list for custom draw procs.
// Every primitive bakes the current clip, interned paint transform,
// cumulative alpha, layer, coverage mode and blend mode into one
// CmdList record. Push/pop pairs are save/restore balanced; mis-matched
// stacks restore the parent state and report .Unbalanced.

import "core:math"
import r "chiib:render"
import t "chiib:text"

DL_STACK_CAP :: 32

Clip_Rect :: struct { rect: Rect }
Clip_RRect :: struct { rect: Rect, radii: [4]Px }
// Clip_Path carries node-local points and bounds; dl_push_clip translates
// them to target space and copies points into the CmdList's path side table.
Clip_Path :: struct { rect: Rect, pts: []Vec2 }
Clip_Shape :: union { Clip_Rect, Clip_RRect, Clip_Path }

DL_Clip_Save :: struct {
	clip_idx: i32,
	clip:     r.ClipEntry,
	has_clip: bool,
}

Draw_List :: struct {
	ctx:         ^Context,
	rect:        Rect, // node rect in target space
	base_layer:  u16,
	clip_idx:    i32,
	clip:        r.ClipEntry,
	has_clip:    bool,
	base_xform:  r.Xform, // inherited node transform (used by node-local dl_push_clip)
	xform:       r.Xform,
	alpha:       f32,
	layer:       u16,
	aa:          r.Coverage_Mode,
	blend:       r.Blend_Mode,
	clip_depth:  i32,
	clip_stack:  [DL_STACK_CAP]DL_Clip_Save,
	xform_depth: i32,
	xform_stack: [DL_STACK_CAP]r.Xform,
	alpha_depth: i32,
	alpha_stack: [DL_STACK_CAP]f32,
	layer_depth: i32,
	layer_stack: [DL_STACK_CAP]u16,
	aa_depth:    i32,
	aa_stack:    [DL_STACK_CAP]r.Coverage_Mode,
	blend_depth: i32,
	blend_stack: [DL_STACK_CAP]r.Blend_Mode,
}

// linear decodes a packed sRGB ui color into the render.Color (straight
// linear Rec.709) space custom draw procs emit.
linear :: proc(c: Packed_Color) -> r.Color {
	return r.packed_srgb(u32(c))
}

dl_effective_alpha :: proc(dl: ^Draw_List, c: r.Color) -> r.Color {
	return r.with_alpha(c, dl.alpha)
}

// --- state stacks ---

dl_push_clip :: proc(dl: ^Draw_List, shape: Clip_Shape) {
	ctx := dl.ctx
	if dl.clip_depth >= DL_STACK_CAP {
		record_error(ctx, .Unbalanced)
		return
	}
	own: r.ClipEntry
	switch s in shape {
	case Clip_Rect:
		own.kind = .Rect
		own.rect = dl_local_rect(dl, s.rect)
		own = clip_transform_axis_aligned(own, dl.base_xform)
	case Clip_RRect:
		own.kind = .RRect
		own.rect = dl_local_rect(dl, s.rect)
		for i in 0..<4 { own.radii[i] = f32(s.radii[i]) }
		own = clip_transform_axis_aligned(own, dl.base_xform)
	case Clip_Path:
		own.kind = .Path
		own.rect = dl_local_rect(dl, s.rect)
		cl := &ctx.cmds
		off := i32(len(cl.path_pts))
		for p in s.pts {
			px, py := f32(dl.rect.x + p.x), f32(dl.rect.y + p.y)
			if !r.xform_is_identity(dl.base_xform) && dl.base_xform.b == 0 && dl.base_xform.c == 0 {
				px, py = r.xform_apply(dl.base_xform, px, py)
			}
			append(&cl.path_pts, r.Vec2_Like{px, py})
		}
		own = clip_transform_axis_aligned(own, dl.base_xform)
		own.path_off = off
		own.path_cnt = i32(len(s.pts))
	}
	inter := own
	if dl.has_clip {
		inter = clip_intersect(dl.clip, own, true)
	}
	dl.clip_stack[dl.clip_depth] = DL_Clip_Save{clip_idx = dl.clip_idx, clip = dl.clip, has_clip = dl.has_clip}
	dl.clip_depth += 1
	if !dl.has_clip || !clip_equal(inter, dl.clip) || dl.clip_idx == r.NO_CLIP {
		dl.clip_idx = r.cmdlist_push_clip(&ctx.cmds, inter)
		dl.clip = inter
		dl.has_clip = true
	}
}

dl_pop_clip :: proc(dl: ^Draw_List) {
	if dl.clip_depth <= 0 {
		record_error(dl.ctx, .Unbalanced)
		return
	}
	dl.clip_depth -= 1
	s := dl.clip_stack[dl.clip_depth]
	dl.clip_idx = s.clip_idx
	dl.clip = s.clip
	dl.has_clip = s.has_clip
}

@(private = "file")
dl_stack_push :: proc(ctx: ^Context, stack: ^[DL_STACK_CAP]$T, depth: ^i32, cur: ^T, next: T) {
	if depth^ >= DL_STACK_CAP {
		record_error(ctx, .Unbalanced)
		return
	}
	stack[depth^] = cur^
	depth^ += 1
	cur^ = next
}

@(private = "file")
dl_stack_pop :: proc(ctx: ^Context, stack: ^[DL_STACK_CAP]$T, depth: ^i32, cur: ^T) {
	if depth^ <= 0 {
		record_error(ctx, .Unbalanced)
		return
	}
	depth^ -= 1
	cur^ = stack[depth^]
}

dl_push_xform :: proc(dl: ^Draw_List, xf: r.Xform) {
	dl_stack_push(dl.ctx, &dl.xform_stack, &dl.xform_depth, &dl.xform, r.xform_compose(dl.xform, xf))
}
dl_pop_xform :: proc(dl: ^Draw_List) { dl_stack_pop(dl.ctx, &dl.xform_stack, &dl.xform_depth, &dl.xform) }

dl_push_alpha :: proc(dl: ^Draw_List, a: f32) {
	v := a >= 0 ? min(a, 1) : 0
	dl_stack_push(dl.ctx, &dl.alpha_stack, &dl.alpha_depth, &dl.alpha, dl.alpha * v)
}
dl_pop_alpha :: proc(dl: ^Draw_List) { dl_stack_pop(dl.ctx, &dl.alpha_stack, &dl.alpha_depth, &dl.alpha) }

dl_set_layer :: proc(dl: ^Draw_List, layer: u16) {
	dl_stack_push(dl.ctx, &dl.layer_stack, &dl.layer_depth, &dl.layer, layer)
}
dl_restore_layer :: proc(dl: ^Draw_List) { dl_stack_pop(dl.ctx, &dl.layer_stack, &dl.layer_depth, &dl.layer) }

dl_push_aa :: proc(dl: ^Draw_List, mode: r.Coverage_Mode) {
	dl_stack_push(dl.ctx, &dl.aa_stack, &dl.aa_depth, &dl.aa, mode)
}
dl_pop_aa :: proc(dl: ^Draw_List) { dl_stack_pop(dl.ctx, &dl.aa_stack, &dl.aa_depth, &dl.aa) }

dl_push_blend :: proc(dl: ^Draw_List, mode: r.Blend_Mode) {
	dl_stack_push(dl.ctx, &dl.blend_stack, &dl.blend_depth, &dl.blend, mode)
}
dl_pop_blend :: proc(dl: ^Draw_List) { dl_stack_pop(dl.ctx, &dl.blend_stack, &dl.blend_depth, &dl.blend) }

// dl_stack_depths returns the six push-stack depths (for the walk's
// exit balance check and tests).
dl_stack_depths :: proc(dl: ^Draw_List) -> [6]i32 {
	return {dl.clip_depth, dl.xform_depth, dl.alpha_depth, dl.layer_depth, dl.aa_depth, dl.blend_depth}
}

// --- emission helpers ---

dl_emit_common :: proc(dl: ^Draw_List, cmd: ^r.Cmd) {
	cmd.clip_idx = dl.clip_idx
	cmd.layer = dl.layer
	cmd.coverage = dl.aa
	cmd.blend = dl.blend
	xf_idx := intern_xform(dl.ctx, dl.xform)
	if xf_idx >= 0 { r.cmd_set_xform(cmd, xf_idx) }
}

dl_local_rect :: proc(dl: ^Draw_List, rc: Rect) -> [4]f32 {
	return {f32(dl.rect.x + rc.x), f32(dl.rect.y + rc.y), f32(rc.w), f32(rc.h)}
}

// dl_rect emits one rounded rect (fill, border, shadow) in node-local px.
dl_rect :: proc(dl: ^Draw_List, rect: Rect, fill: r.Color,
	radii: [4]f32 = {}, border: r.Color = {}, border_w: f32 = 0,
	shadow: r.Color = {}, shadow_blur: f32 = 0, shadow_dx: f32 = 0, shadow_dy: f32 = 0) {
	if dl.alpha <= 0 { return }
	cl := &dl.ctx.cmds
	p := r.Rect_Payload{
		fill = dl_effective_alpha(dl, fill),
		radius_tl = radii[0], radius_tr = radii[1], radius_br = radii[2], radius_bl = radii[3],
	}
	if border.a > 0 && border_w > 0 {
		p.border_w = border_w
		p.border = dl_effective_alpha(dl, border)
	}
	if shadow.a > 0 && shadow_blur > 0 {
		p.shadow_dx = shadow_dx
		p.shadow_dy = shadow_dy
		p.shadow_blur = shadow_blur
		p.shadow = dl_effective_alpha(dl, shadow)
	}
	pi := i32(len(cl.rects))
	append(&cl.rects, p)
	cmd := r.Cmd{tag = .Rect, payload = pi, rect = dl_local_rect(dl, rect)}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}

// dl_rect_stroke emits an outline-only rounded rect.
dl_rect_stroke :: proc(dl: ^Draw_List, rect: Rect, color: r.Color, width: f32, radii: [4]f32 = {}) {
	dl_rect(dl, rect, {}, radii, color, width)
}

// dl_line emits a 2-point open stroked path (caps Butt).
dl_line :: proc(dl: ^Draw_List, a, b: Vec2, color: r.Color, width: f32) {
	pts := [2]Vec2{a, b}
	dl_path(dl, {}, pts[:], {}, Stroke{color = color, width = Px(width), cap = .Butt, join = .Miter}, .Nonzero, false)
}

// dl_circle emits an analytic rounded rect with radius = radius. `stroke`
// supplies the border color and width.
dl_circle :: proc(dl: ^Draw_List, center: Vec2, radius: Px, fill: r.Color, stroke: Stroke = {}) {
	rc := Rect{center.x - radius, center.y - radius, radius * 2, radius * 2}
	rad := [4]f32{f32(radius), f32(radius), f32(radius), f32(radius)}
	dl_rect(dl, rc, fill, rad, stroke.color, f32(stroke.width))
}

// dl_circle_stroke emits a circular outline.
dl_circle_stroke :: proc(dl: ^Draw_List, center: Vec2, radius: Px, color: r.Color, width: f32) {
	dl_circle(dl, center, radius, {}, Stroke{color = color, width = Px(width), cap = .Butt, join = .Round})
}

// dl_arc emits an open circular arc stroked with adaptive segment count
// (chord error <= 0.25 px).
dl_arc :: proc(dl: ^Draw_List, center: Vec2, radius: Px, start_rad, end_rad: f32,
	color: r.Color, width: f32, cap: r.Cap_Style = .Butt) {
	if radius <= 0 || dl.alpha <= 0 { return }
	sweep := end_rad - start_rad
	if sweep == 0 { return }
	rf := f32(radius)
	ratio := 1.0 - 0.25 / rf
	if ratio < -1 { ratio = -1 }
	if ratio > 1 { ratio = 1 }
	max_angle := 2.0 * math.acos(ratio)
	if max_angle < 0.05 { max_angle = 0.05 }
	steps_f := math.abs(sweep) / max_angle
	steps := int(dl_ceil(steps_f))
	if steps < 1 { steps = 1 }
	if steps > 512 { steps = 512 }
	out := make([dynamic]Vec2, 0, steps + 1, frame_allocator(dl.ctx))
	for i in 0..=steps {
		a := start_rad + sweep * f32(i) / f32(steps)
		append(&out, Vec2{center.x + Px(math.cos(a) * rf), center.y + Px(math.sin(a) * rf)})
	}
	dl_path(dl, {}, out[:], {}, Stroke{color = color, width = Px(width), cap = cap, join = .Round}, .Nonzero, false)
}

dl_ceil :: proc(v: f32) -> f32 {
	i := int(v)
	if f32(i) >= v { return f32(i) }
	return f32(i + 1)
}

// dl_triangle emits a closed 3-point polygon.
dl_triangle :: proc(dl: ^Draw_List, a, b, c: Vec2, fill: r.Color, stroke: Stroke = {}) {
	pts := [3]Vec2{a, b, c}
	dl_path(dl, {}, pts[:], fill, stroke, .Nonzero, true)
}

// dl_polyline emits a polyline stroke (optionally closed).
dl_polyline :: proc(dl: ^Draw_List, pts: []Vec2, color: r.Color, width: f32,
	cap: r.Cap_Style = .Butt, join: r.Join_Style = .Miter, closed: bool = false) {
	dl_path(dl, {}, pts, {}, Stroke{color = color, width = Px(width), cap = cap, join = join}, .Nonzero, closed)
}

// dl_bezier_cubic flattens a cubic Bezier into an open stroke.
dl_bezier_cubic :: proc(dl: ^Draw_List, p0, p1, p2, p3: Vec2, color: r.Color, width: f32,
	tol: f32 = 0.25, cap: r.Cap_Style = .Butt) {
	out := make([dynamic]Vec2, 0, 16, frame_allocator(dl.ctx))
	append(&out, p0)
	cubic_flatten(&out, p0, p1, p2, p3, max(tol, 1e-3), 0)
	dl_path(dl, {}, out[:], {}, Stroke{color = color, width = Px(width), cap = cap, join = .Round}, .Nonzero, false)
}

// dl_bezier_quad flattens a quadratic Bezier into an open stroke.
dl_bezier_quad :: proc(dl: ^Draw_List, p0, p1, p2: Vec2, color: r.Color, width: f32,
	tol: f32 = 0.25, cap: r.Cap_Style = .Butt) {
	out := make([dynamic]Vec2, 0, 16, frame_allocator(dl.ctx))
	append(&out, p0)
	quad_flatten(&out, p0, p1, p2, max(tol, 1e-3), 0)
	dl_path(dl, {}, out[:], {}, Stroke{color = color, width = Px(width), cap = cap, join = .Round}, .Nonzero, false)
}

dl_emit_text_run :: proc(dl: ^Draw_List, pos: Vec2, run: t.Shaped_Run, size: f32, color: r.Color) {
	ctx := dl.ctx
	cache := ctx.text_cache
	if cache == nil || len(run.glyphs) == 0 || dl.alpha <= 0 { return }
	col := r.with_alpha(color, dl.alpha)
	if col.a <= 0 { return }
	cl := &ctx.cmds
	abs_x := f32(dl.rect.x) + f32(pos.x)
	abs_y := f32(dl.rect.y) + f32(pos.y)
	mets := t.face_metrics_for_face(cache, run.glyphs[0].face, size)
	baseline := abs_y + mets.ascent
	start := i32(len(cl.glyphs))
	pen := abs_x
	for g in run.glyphs {
		entry, err := t.rasterize_glyph(cache, g.face, g.glyph_index, size, true)
		if err != .None {
			ctx.glyph_dropped += 1
		} else {
			append(&cl.glyphs, r.Glyph_Inst{
				glyph_index = g.glyph_index,
				face = u32(g.face),
				atlas = {entry.rect.x, entry.rect.y, entry.rect.w, entry.rect.h},
				advance = g.advance,
				offset = {pen + g.x_offset + f32(entry.left), baseline - f32(entry.top) - g.y_offset},
				cluster = g.cluster,
				is_color = entry.color,
			})
		}
		pen += g.advance
	}
	cnt := i32(len(cl.glyphs)) - start
	if cnt <= 0 { return }
	line_h := mets.ascent + mets.descent + mets.line_gap
	ridx := i32(len(cl.runs))
	append(&cl.runs, r.Glyph_Run{
		inst_off = start, inst_cnt = cnt, size_px = size,
		baseline = mets.ascent, line_h = line_h, color = col,
	})
	cmd := r.Cmd{
		tag = .Text, payload = ridx,
		rect = {abs_x, abs_y, max(run.width, 1), line_h},
	}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}

// dl_text shapes and emits a single line of text through the text cache
// (no-op when no cache is attached).
dl_text :: proc(dl: ^Draw_List, pos: Vec2, str: string, font: t.Font_Id, size: f32, color: r.Color) {
	cache := dl.ctx.text_cache
	if cache == nil || len(str) == 0 { return }
	rf := resolve_ambient_font(dl.ctx, font)
	if rf == t.FONT_NONE { return }
	slot := t.shape_run_slot(cache, str, rf, size, 0)
	run, ok := t.shaped_run_at(cache, slot)
	if !ok { return }
	dl_emit_text_run(dl, pos, run, size, color)
}

// dl_text_run emits a pre-shaped run at local `pos`.
dl_text_run :: proc(dl: ^Draw_List, pos: Vec2, run: ^t.Shaped_Run, size: f32, color: r.Color) {
	if run == nil { return }
	dl_emit_text_run(dl, pos, run^, size, color)
}

// dl_measure_text returns the single-line size of `str` at `size` (real
// text cache when attached, host measure proc otherwise).
dl_measure_text :: proc(dl: ^Draw_List, str: string, font: t.Font_Id, size: f32) -> Vec2 {
	ctx := dl.ctx
	if ctx.text_cache != nil {
		cache := ctx.text_cache
		rf := resolve_ambient_font(ctx, font)
		if rf == t.FONT_NONE { return {} }
		run := t.shape_run(cache, str, rf, size, 0)
		m := t.measure_run(cache, run, str, rf, size, 0, 1, .None)
		return {Px(m.width), Px(m.height)}
	}
	if ctx.measure_proc != nil {
		return ctx.measure_proc(str, Px(size), 0)
	}
	return {}
}

// dl_texture emits a texture sample into local `dst` from texture-space
// `src`; the tint is multiplied by the cumulative stack alpha.
dl_texture :: proc(dl: ^Draw_List, tex: Texture_Id, dst: Rect, src: Rect, tint: r.Color,
	filter: r.Filter_Mode = .Linear, address: r.Address_Mode = .Clamp_To_Edge) {
	if dl.alpha <= 0 { return }
	cl := &dl.ctx.cmds
	p := r.Image_Payload{
		tex_idx = tex.idx,
		tex_gen = tex.gen,
		src = {f32(src.x), f32(src.y), f32(src.w), f32(src.h)},
		tint = dl_effective_alpha(dl, tint),
		filter = filter,
		address = address,
	}
	pi := i32(len(cl.images))
	append(&cl.images, p)
	cmd := r.Cmd{tag = .Image, payload = pi, rect = dl_local_rect(dl, dst)}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}

// dl_effect emits an effect record (gradient or backdrop blur) in local px.
// Rounded corners are clamped to half the rect; the cumulative alpha stack
// scales gradient stop/corner colors and the blur tint.
dl_effect :: proc(dl: ^Draw_List, rect: Rect, desc: Effect_Desc, radii: [4]f32 = {}) {
	if dl.alpha <= 0 { return }
	cl := &dl.ctx.cmds
	p := r.Effect_Payload{
		kind = desc.kind,
		radii = radii,
		noise_amount = desc.noise_amount,
		noise_scale = desc.noise_scale,
		noise_phase = desc.noise_phase,
	}
	half := min(f32(rect.w), f32(rect.h)) * 0.5
	for i in 0..<4 { p.radii[i] = clamp(p.radii[i], 0, half) }
	if desc.kind == .Gradient {
		g := desc.gradient
		p.grad_kind = g.kind
		p.p0 = {f32(g.p0.x), f32(g.p0.y)}
		p.p1 = {f32(g.p1.x), f32(g.p1.y)}
		for i in 0..<4 { p.corners[i] = r.with_alpha(g.corners[i], dl.alpha) }
		cnt := min(len(g.stops), 16)
		p.stop_off = i32(len(cl.grad_stops))
		p.stop_cnt = i32(cnt)
		for i in 0..<cnt {
			s := g.stops[i]
			append(&cl.grad_stops, r.Gradient_Stop{offset = s.offset, color = r.with_alpha(s.color, dl.alpha)})
		}
		if g.kind == .Radial { p.radius = f32(g.p1.x) }
	} else {
		p.radius = f32(desc.blur_radius)
		p.tint = r.with_alpha(desc.tint, dl.alpha)
	}
	pi := i32(len(cl.effects))
	append(&cl.effects, p)
	cmd := r.Cmd{tag = .Effect, payload = pi, rect = dl_local_rect(dl, rect)}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}

// dl_gradient emits a gradient record; radii are clamped to the rect.
dl_gradient :: proc(dl: ^Draw_List, rect: Rect, grad: Gradient, radii: [4]f32 = {}) {
	dl_effect(dl, rect, Effect_Desc{kind = .Gradient, gradient = grad}, radii)
}

// dl_custom_shader emits a custom-shader record. `data` is copied
// into the CmdList's 256-byte-aligned custom_data stream.
dl_custom_shader :: proc(dl: ^Draw_List, rect: Rect, shader_id: u32, data: []u8) {
	if dl.alpha <= 0 { return }
	cl := &dl.ctx.cmds
	off, length := r.cmdlist_push_custom_data(cl, data)
	pi := i32(len(cl.customs))
	append(&cl.customs, r.Custom_Payload{shader_id = shader_id, data_off = off, data_len = length})
	cmd := r.Cmd{tag = .Custom, payload = pi, rect = dl_local_rect(dl, rect)}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}

// dl_path emits a path in node-local points (origin is added to each
// point). The wire point table stays node-local relative to the node
// rect; backends add the rect origin.
dl_path :: proc(dl: ^Draw_List, origin: Vec2, pts: []Vec2, fill: r.Color, stroke: Stroke,
	rule: r.Path_Fill_Rule = .Nonzero, closed: bool = true) {
	if dl.alpha <= 0 || len(pts) == 0 { return }
	fill_c := dl_effective_alpha(dl, fill)
	stroke_c := dl_effective_alpha(dl, stroke.color)
	if fill_c.a <= 0 && stroke_c.a <= 0 { return }
	cl := &dl.ctx.cmds
	start := len(cl.path_pts)
	for p in pts {
		append(&cl.path_pts, r.Vec2_Like{f32(p.x + origin.x), f32(p.y + origin.y)})
	}
	pidx := i32(len(cl.paths))
	append(&cl.paths, r.Path_Payload{
		pts_off = i32(start),
		pts_cnt = i32(len(pts)),
		fill = fill_c,
		stroke = stroke_c,
		stroke_width = f32(stroke.width),
		cap = stroke.cap,
		join = stroke.join,
		rule = rule,
		closed = closed,
	})
	cmd := r.Cmd{
		tag = .Path,
		payload = pidx,
		rect = {f32(dl.rect.x), f32(dl.rect.y), f32(dl.rect.w), f32(dl.rect.h)},
	}
	dl_emit_common(dl, &cmd)
	r.cmdlist_emit(cl, cmd)
}
