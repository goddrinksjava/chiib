package ui

// Path declaration and flattening (plan §2.5, slice 3a). `ui.path`
// declares a leaf whose paint is one flattened polygon (the wire's
// Cmd_Path). Points are copied into the frame tree's path-arena at
// declaration — the §2.5 copy contract: caller may reuse/mutate its
// slice immediately; the frame owns its copy until slot reuse.
//
// Coordinates are node-local px. The box's solved rect is the paint
// bounds; points outside it still paint (overflow is visible unless
// the node clips Local) — declared sizing governs the box, points do
// not auto-fit (documented; sashes/graph set Fixed sizes).

import r "chiib:render"

// Path_Cmd is the app-side verb stream consumed by flatten_path.
Path_Cmd_Kind :: enum u8 { Move_To, Line_To, Quad_To, Cubic_To, Close }

Path_Cmd :: struct {
	kind: Path_Cmd_Kind,
	p1:   Vec2, // Quad control / Cubic control1
	p2:   Vec2, // Cubic control2
	p3:   Vec2, // end point (Move/Line position; Quad/Cubic end)
}

path_move :: proc(x, y: Px) -> Path_Cmd { return {kind = .Move_To, p3 = {x, y}} }
path_line :: proc(x, y: Px) -> Path_Cmd { return {kind = .Line_To, p3 = {x, y}} }
path_quad :: proc(cx, cy, x, y: Px) -> Path_Cmd { return {kind = .Quad_To, p1 = {cx, cy}, p3 = {x, y}} }
path_cubic :: proc(c1x, c1y, c2x, c2y, x, y: Px) -> Path_Cmd {
	return {kind = .Cubic_To, p1 = {c1x, c1y}, p2 = {c2x, c2y}, p3 = {x, y}}
}
path_close :: proc() -> Path_Cmd { return {kind = .Close} }

Stroke :: struct {
	color: r.Color, // straight linear; a=0 = no stroke
	width: Px,
	cap:   r.Cap_Style,
	join:  r.Join_Style,
}

stroke_none :: proc() -> Stroke { return {} }

// path declares a flattened polygon leaf. `pts` are already-flattened
// vertices (use flatten_path on verb streams); copied at declaration.
// fill/stroke colors are straight linear (render.Color space).
path :: proc(ctx: ^Context, o: Options, pts: []Vec2, fill: r.Color, stroke: Stroke, rule: r.Path_Fill_Rule, closed: bool = true, starts: []i32 = nil, loc := #caller_location) -> i32 {
	idx := make_box(ctx, o, loc)
	if idx < 0 { return idx }
	t := cur_tree(ctx)
	off := i32(len(t.path_pts))
	for p in pts { append(&t.path_pts, p) }
	soff := i32(len(t.path_starts))
	for s in starts { append(&t.path_starts, s) }
	extra_idx := i32(len(t.extras))
	entry := Extra_Entry{node = idx, kind = .Path}
	entry.data = Path_Extra{
		pts_off = off,
		pts_cnt = i32(len(pts)),
		starts_off = soff,
		starts_cnt = i32(len(starts)),
		fill = {fill.r, fill.g, fill.b, fill.a},
		stroke_color = {stroke.color.r, stroke.color.g, stroke.color.b, stroke.color.a},
		stroke_width = stroke.width,
		packed = path_pack_flags(stroke, rule, closed),
	}
	append(&t.extras, entry)
	t.nodes[idx].extra_idx = extra_idx
	return idx
}

path_pack_flags :: proc(stroke: Stroke, rule: r.Path_Fill_Rule, closed: bool = true) -> u32 {
	// bits: 0-1 rule, 2-3 cap, 4-5 join, 6 closed
	v: u32 = u32(rule)
	v |= u32(stroke.cap) << 2
	v |= u32(stroke.join) << 4
	if closed { v |= 1 << 6 }
	return v
}

// flatten_path subdivides a verb stream into polygon points at the
// given tolerance (physical px; default 0.25 — §2.5 hard rule 1:
// tolerance is the app's responsibility, backends never re-flatten).
// Allocates from `allocator` (frame arena in core; app arena in apps).
// Close emits the subpath start point; Move starts a new subpath
// (consecutive subpaths are concatenated — points only, no separators;
// even-odd fill handles holes, nonzero treats likewise per rule).
flatten_path :: proc(cmds: []Path_Cmd, tol: f32, allocator := context.allocator) -> []Vec2 {
	out := make([dynamic]Vec2, 0, 16, allocator)
	flatten_path_impl(cmds, tol, &out, nil)
	return out[:]
}

// flatten_path_subpaths is flatten_path preserving Move_To subpath start
// indices in `starts`, so compound polygons with holes never bridge across
// separate subpaths during hit-testing.
flatten_path_subpaths :: proc(cmds: []Path_Cmd, tol: f32, allocator := context.allocator) -> (pts: []Vec2, starts: []i32) {
	out := make([dynamic]Vec2, 0, 16, allocator)
	st := make([dynamic]i32, 0, 4, allocator)
	flatten_path_impl(cmds, tol, &out, &st)
	return out[:], st[:]
}

@(private = "file")
flatten_path_impl :: proc(cmds: []Path_Cmd, tol: f32, out: ^[dynamic]Vec2, starts: ^[dynamic]i32) {
	t := tol
	if !(t >= 1e-3) { t = 1e-3 }
	cur: Vec2
	start: Vec2
	in_subpath := false
	for c in cmds {
		switch c.kind {
		case .Move_To:
			if starts != nil { append(starts, i32(len(out^))) }
			cur = c.p3
			start = c.p3
			in_subpath = true
			append(out, c.p3)
		case .Line_To:
			if !in_subpath {
				if starts != nil { append(starts, i32(len(out^))) }
				in_subpath = true
			}
			cur = c.p3
			append(out, c.p3)
		case .Quad_To:
			if !in_subpath {
				if starts != nil { append(starts, i32(len(out^))) }
				in_subpath = true
			}
			quad_flatten(out, cur, c.p1, c.p3, t, 0)
			cur = c.p3
		case .Cubic_To:
			if !in_subpath {
				if starts != nil { append(starts, i32(len(out^))) }
				in_subpath = true
			}
			cubic_flatten(out, cur, c.p1, c.p2, c.p3, t, 0)
			cur = c.p3
		case .Close:
			cur = start
			append(out, start)
			in_subpath = false
		}
	}
}

quad_flatness :: proc(p0, p1, p2: Vec2) -> f32 {
	// perpendicular distance from control point to chord (approx by
	// control-to-midpoint deviation — sufficient for subdivision depth)
	mx := (f32(p0.x) + f32(p2.x)) * 0.5
	my := (f32(p0.y) + f32(p2.y)) * 0.5
	dx := f32(p1.x) - mx
	dy := f32(p1.y) - my
	return dx * dx + dy * dy
}

quad_subdiv :: proc(p0, p1, p2: Vec2) -> (Vec2, Vec2, Vec2, Vec2, Vec2, Vec2) {
	q0 := Vec2{(p0.x + p1.x) / 2, (p0.y + p1.y) / 2}
	q1 := Vec2{(p1.x + p2.x) / 2, (p1.y + p2.y) / 2}
	r := Vec2{(q0.x + q1.x) / 2, (q0.y + q1.y) / 2}
	return p0, q0, r, r, q1, p2
}

quad_flatten :: proc(out: ^[dynamic]Vec2, p0, p1, p2: Vec2, tol: f32, depth: i32) {
	if depth >= 16 || quad_flatness(p0, p1, p2) <= tol * tol {
		append(out, p2)
		return
	}
	a0, a1, a2, b0, b1, b2 := quad_subdiv(p0, p1, p2)
	quad_flatten(out, a0, a1, a2, tol, depth + 1)
	quad_flatten(out, b0, b1, b2, tol, depth + 1)
}

cubic_flatness :: proc(p0, p1, p2, p3: Vec2) -> f32 {
	// squared distance of the controls from the 1/3 and 2/3 chord
	// points: c1 - (2p0+p3)/3 and c2 - (p0+2p3)/3, scaled back by 1/3
	// so the result is an actual deviation squared.
	d1x := 3 * f32(p1.x) - 2 * f32(p0.x) - f32(p3.x)
	d1y := 3 * f32(p1.y) - 2 * f32(p0.y) - f32(p3.y)
	d2x := 3 * f32(p2.x) - f32(p0.x) - 2 * f32(p3.x)
	d2y := 3 * f32(p2.y) - f32(p0.y) - 2 * f32(p3.y)
	a := (d1x * d1x + d1y * d1y) / 9.0
	b := (d2x * d2x + d2y * d2y) / 9.0
	return max(a, b)
}

mid2 :: proc(a, b: Vec2) -> Vec2 { return Vec2{(a.x + b.x) / 2, (a.y + b.y) / 2} }

cubic_flatten :: proc(out: ^[dynamic]Vec2, p0, p1, p2, p3: Vec2, tol: f32, depth: i32) {
	if depth >= 16 || cubic_flatness(p0, p1, p2, p3) <= tol * tol {
		append(out, p3)
		return
	}
	q0 := mid2(p0, p1)
	q1 := mid2(p1, p2)
	q2 := mid2(p2, p3)
	r0 := mid2(q0, q1)
	r1 := mid2(q1, q2)
	s := mid2(r0, r1)
	cubic_flatten(out, p0, q0, r0, s, tol, depth + 1)
	cubic_flatten(out, s, r1, q2, p3, tol, depth + 1)
}
