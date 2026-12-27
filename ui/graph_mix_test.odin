package ui

import "core:mem"
import "core:testing"
import r "chiib:render"
import t "chiib:text"

// Graph-mix culled arena budget test (slice 7, plan §13): a 2000-node /
// 3000-edge model declares only the viewport-visible nodes and ribbon
// paths. Steady-state heap allocation must stay zero and the transient
// frame arena stays bounded.

GM_NODES :: 2000
GM_EDGES :: 3000
GM_NODE_W :: 140.0
GM_NODE_H :: 64.0
GM_COLS :: 50
GM_SPACING_X :: 80.0
GM_SPACING_Y :: 60.0

GM_Node :: struct { x, y: f32 }
GM_Edge :: struct { from, to: i32 }

GM_State :: struct {
	nodes: [GM_NODES]GM_Node,
	edges: [GM_EDGES]GM_Edge,
	placements: [700]Vec2,
	place_count: int,
	viewport: Vec2,
	content: Vec2,
	font: t.Font_Id,
	decl_nodes: int,
	decl_edges: int,
	buf: [32]byte,
}

gm_stage_layout :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
	pass: Layout_Pass, user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
	st := cast(^GM_State)user
	switch pass {
	case .Width, .Height:
		return {size = st.viewport, content = st.content}
	case .Place:
		for i in 0 ..< len(kids) {
			pos := Vec2{}
			if i < st.place_count { pos = st.placements[i] }
			place(ctx, kids[i], pos)
		}
		return {size = st.viewport, content = st.content}
	}
	return {}
}

gm_init_state :: proc(st: ^GM_State) {
	for i in 0 ..< GM_NODES {
		col := i % GM_COLS
		row := i / GM_COLS
		st.nodes[i] = GM_Node{x = f32(col) * GM_SPACING_X, y = f32(row) * GM_SPACING_Y}
	}
	for e in 0 ..< GM_EDGES {
		from := i32(e % GM_NODES)
		col := int(from) % GM_COLS
		row := int(from) / GM_COLS
		to := from
		if e % 2 == 0 && col < GM_COLS - 1 {
			to = from + 1
		} else if row < GM_NODES / GM_COLS - 1 {
			to = from + GM_COLS
		}
		st.edges[e] = GM_Edge{from = from, to = to}
	}
}

gm_ribbon :: proc(a, b: Vec2, pts: ^[58]Vec2) {
	// 28-step cubic ribbon polygon: centerline sampled at t = i/28,
	// offset +-5 world px perpendicular to the tangent.
	half: f32 = 5.0
	dx := f32(b.x - a.x)
	c1 := Vec2{a.x + Px(dx * 0.4), a.y}
	c2 := Vec2{a.x + Px(dx * 0.6), b.y}
	samples: [29]Vec2
	prev := a
	for i in 0 ..< 29 {
		tt := f32(i) / 28.0
		u := 1.0 - tt
		p := Vec2{
			Px(u*u*u*f32(a.x) + 3*u*u*tt*f32(c1.x) + 3*u*tt*tt*f32(c2.x) + tt*tt*tt*f32(b.x)),
			Px(u*u*u*f32(a.y) + 3*u*u*tt*f32(c1.y) + 3*u*tt*tt*f32(c2.y) + tt*tt*tt*f32(b.y)),
		}
		samples[i] = p
		_ = prev
		prev = p
	}
	for i in 0 ..< 29 {
		p := samples[i]
		prevp := i == 0 ? p : samples[i-1]
		nextp := i == 28 ? p : samples[i+1]
		tx := f32(nextp.x - prevp.x)
		ty := f32(nextp.y - prevp.y)
		l := tx * tx + ty * ty
		sq := l > 1e-9 ? 1.0 / sqrt_f32(l) : 0.0
		nx := -ty * sq * half
		ny := tx * sq * half
		pts[i] = Vec2{p.x + Px(nx), p.y + Px(ny)}
		pts[57 - i] = Vec2{p.x - Px(nx), p.y - Px(ny)}
	}
}

sqrt_f32 :: proc(v: f32) -> f32 {
	if v <= 0 { return 0 }
	bits := transmute(u32)v
	x := transmute(f32)((bits >> 1) + 0x1F800000)
	for _ in 0..<5 { x = 0.5 * (x + v / x) }
	return x
}

gm_build :: proc(ctx: ^Context, st: ^GM_State) {
	begin_frame(ctx, {1280, 800}, 1, 0)
	root_k := key_from(0, "gm_root")
	overlay(ctx, Options{key = root_k, width = sizing_fixed(1280), height = sizing_fixed(800)})
	st.place_count = 0
	st.decl_nodes = 0
	st.decl_edges = 0
	st.viewport = {1280, 800}
	st.content = {4000, 2400}
	view := Rect{0, 0, 1280, 800}
	vx, vy, vw, vh := f32(view.x), f32(view.y), f32(view.w), f32(view.h)
	custom_layout(ctx, Options{key = key_from(root_k, "stage"), width = sizing_fixed(1280), height = sizing_fixed(800)}, gm_stage_layout, st)

	pts: [58]Vec2
	for e in 0 ..< GM_EDGES {
		ed := st.edges[e]
		na := st.nodes[ed.from]
		nb := st.nodes[ed.to]
		// cull by world AABB against viewport (expanded by port margin)
		minx := min(na.x, nb.x) - 12
		maxx := max(na.x, nb.x) + GM_NODE_W + 12
		miny := min(na.y, nb.y) - 12
		maxy := max(na.y, nb.y) + GM_NODE_H + 12
		if maxx < vx || minx > vx + vw || maxy < vy || miny > vy + vh { continue }
		if st.decl_edges >= 300 { break }
		// screen space: world -> screen at pan 0, zoom 1
		a := Vec2{Px(na.x + GM_NODE_W), Px(na.y + GM_NODE_H * 0.5)}
		b := Vec2{Px(nb.x), Px(nb.y + GM_NODE_H * 0.5)}
		gm_ribbon(a, b, &pts)
		minpx, minpy := f32(1e30), f32(1e30)
		maxpx, maxpy := f32(-1e30), f32(-1e30)
		for p in pts {
			if f32(p.x) < minpx { minpx = f32(p.x) }
			if f32(p.y) < minpy { minpy = f32(p.y) }
			if f32(p.x) > maxpx { maxpx = f32(p.x) }
			if f32(p.y) > maxpy { maxpy = f32(p.y) }
		}
		local: [58]Vec2
		for i in 0 ..< 58 {
			local[i] = Vec2{Px(f32(pts[i].x) - minpx), Px(f32(pts[i].y) - minpy)}
		}
		path(ctx, Options{
			key = 0, width = sizing_fixed(Px(maxpx - minpx)), height = sizing_fixed(Px(maxpy - minpy)),
			hit = .Pass,
		}, local[:], r.Color{0.29, 0.55, 0.98, 0.35}, Stroke{color = r.Color{0.5, 0.7, 1, 0.8}, width = 1.5}, .Nonzero, true)
		if st.place_count < len(st.placements) {
			st.placements[st.place_count] = Vec2{Px(minpx), Px(minpy)}
			st.place_count += 1
		}
		st.decl_edges += 1
	}
	for i in 0 ..< GM_NODES {
		n := st.nodes[i]
		if n.x + GM_NODE_W < vx || n.x > vx + vw ||
		   n.y + GM_NODE_H < vy || n.y > vy + vh { continue }
		if st.decl_nodes >= 200 { break }
		box_k := key_from_i(0, "gm_node", u64(i))
		absolute(ctx, Options{
			key = box_k, width = sizing_fixed(GM_NODE_W), height = sizing_fixed(GM_NODE_H),
			bg = pack_srgb8(42, 46, 58, 255), radius = 6, clip = .Bound,
		})
		label(ctx, "node", Options{
			font = st.font, font_size = 14, text_color = pack_srgb8(220, 224, 232, 255),
			width = sizing_fixed(110), height = sizing_fixed(20), fixed_pos = {8, 6},
		})
		end(ctx)
		if st.place_count < len(st.placements) {
			st.placements[st.place_count] = Vec2{Px(n.x), Px(n.y)}
			st.place_count += 1
		}
		st.decl_nodes += 1
	}
	end(ctx)
	end(ctx)
	_ = end_frame(ctx)
}

@(test)
test_graph_mix_culled_zero_alloc_and_arena_budget :: proc(tst: ^testing.T) {
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.text_cache = &cache

	st := new(GM_State)
	defer free(st)
	gm_init_state(st)
	st.font = face

	for _ in 0 ..< 6 { gm_build(&ctx, st) }
	testing.expect(tst, st.decl_nodes >= 150 && st.decl_nodes <= 200, "culled visible node window")
	testing.expect(tst, st.decl_edges >= 150 && st.decl_edges <= 300, "culled visible edge window")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	gm_build(&ctx, st)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "culled graph steady-state allocs %d", track.total_allocation_count)

	used := frame_arena_used_bytes(&ctx)
	testing.expectf(tst, used > 0 && used <= 256 * 1024, "frame arena peak bounded: %d bytes", used)
	testing.expectf(tst, ctx.peak_nodes < 1500, "peak nodes bounded by culling: %d", ctx.peak_nodes)
}
