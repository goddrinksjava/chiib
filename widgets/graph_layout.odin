package widgets

// Pure geometry, layered DAG auto-layout, Bezier/orthogonal edge routing,
// curve hit-testing, and magnetic detent latching for the Node Graph widget.
// No UI context or rendering calls live here; everything is headless-testable.

import "core:math"
import "core:slice"

// Graph_Direction selects the primary flow axis for auto-layout and port tangents.
Graph_Direction :: enum u8 {
	Left_To_Right,
	Top_To_Bottom,
}

// Graph_Bounds is an axis-aligned rectangle in graph world units (logical px at zoom 1).
Graph_Bounds :: struct {
	x0, y0: f32,
	x1, y1: f32,
}

// Graph_View maps graph world coordinates to canvas-local coordinates:
// `screen = world * zoom + pan`.
Graph_View :: struct {
	pan:  [2]f32,
	zoom: f32,
}

// Graph_Layout_Node describes one node for `graph_auto_layout`.
Graph_Layout_Node :: struct {
	width:    f32,
	height:   f32,
	group_id: u64,    // 0 = ungrouped; grouped nodes stay clustered and avoid group overlap
	pinned:   bool,   // keep `pos` instead of moving during auto-layout
	pos:      [2]f32,
}

// Graph_Layout_Edge connects node index `from` -> `to` (`to` depends on `from`).
Graph_Layout_Edge :: struct {
	from: int,
	to:   int,
}

// Graph_Layout_Opts configures `graph_auto_layout`.
Graph_Layout_Opts :: struct {
	direction: Graph_Direction,
	layer_gap: f32, // gap between layers along primary axis (<= 0 -> 120)
	node_gap:  f32, // gap between sibling nodes along secondary axis (<= 0 -> 56)
	group_gap: f32, // extra separation between distinct groups (<= 0 -> 64)
}

// Graph_Latch_Axis holds per-axis magnetic detent state during a node drag.
Graph_Latch_Axis :: struct {
	latched:        bool,
	target:         f32,
	accum_dp:       f32,
	has_unlatched:  bool,
	last_unlatched: f32,
}

// graph_view_default returns an identity Graph_View (zoom 1, pan 0).
graph_view_default :: proc() -> Graph_View {
	return Graph_View{zoom = 1.0}
}

// graph_view_to_screen converts world point `w` into canvas-local coordinates.
graph_view_to_screen :: proc(v: Graph_View, w: [2]f32) -> [2]f32 {
	z := v.zoom > 0.001 ? v.zoom : 1.0
	return {w.x * z + v.pan.x, w.y * z + v.pan.y}
}

// graph_view_to_world converts canvas-local point `s` into graph world coordinates.
graph_view_to_world :: proc(v: Graph_View, s: [2]f32) -> [2]f32 {
	z := v.zoom > 0.001 ? v.zoom : 1.0
	return {(s.x - v.pan.x) / z, (s.y - v.pan.y) / z}
}

// graph_view_zoom_about scales `v` by `factor`, keeping the world point under
// canvas-local `screen_pt` stationary, clamped to `[min_zoom, max_zoom]`.
graph_view_zoom_about :: proc(
	v: Graph_View,
	screen_pt: [2]f32,
	factor: f32,
	min_zoom: f32 = 0.2,
	max_zoom: f32 = 2.5,
) -> Graph_View {
	old_z := v.zoom > 0.001 ? v.zoom : 1.0
	new_z := clamp(old_z * factor, min_zoom, max_zoom)
	w := graph_view_to_world(v, screen_pt)
	return Graph_View{
		zoom = new_z,
		pan  = {screen_pt.x - w.x * new_z, screen_pt.y - w.y * new_z},
	}
}

// graph_view_fit returns a `Graph_View` framing `b` centered inside `viewport`
// with `margin` padding, never magnifying past `max_zoom` or shrinking below `min_zoom`.
graph_view_fit :: proc(
	b: Graph_Bounds,
	viewport: [2]f32,
	margin: f32 = 64.0,
	min_zoom: f32 = 0.2,
	max_zoom: f32 = 1.0,
) -> Graph_View {
	bw := max(b.x1 - b.x0, 1.0)
	bh := max(b.y1 - b.y0, 1.0)
	aw := max(viewport.x - 2 * margin, 1.0)
	ah := max(viewport.y - 2 * margin, 1.0)
	z := clamp(min(aw / bw, ah / bh), min_zoom, max_zoom)
	return Graph_View{
		zoom = z,
		pan  = {
			(viewport.x - bw * z) * 0.5 - b.x0 * z,
			(viewport.y - bh * z) * 0.5 - b.y0 * z,
		},
	}
}

// graph_bounds computes the world-space bounding box of `nodes` at `positions`.
graph_bounds :: proc(positions: [][2]f32, sizes: [][2]f32) -> (b: Graph_Bounds, ok: bool) {
	n := min(len(positions), len(sizes))
	if n == 0 { return {}, false }
	b = Graph_Bounds{x0 = 1e30, y0 = 1e30, x1 = -1e30, y1 = -1e30}
	for i in 0 ..< n {
		p := positions[i]
		s := sizes[i]
		b.x0 = min(b.x0, p.x)
		b.y0 = min(b.y0, p.y)
		b.x1 = max(b.x1, p.x + s.x)
		b.y1 = max(b.y1, p.y + s.y)
	}
	return b, true
}

// graph_would_cycle reports whether adding edge `from -> to` would introduce
// a directed cycle in a graph of `node_count` nodes.
graph_would_cycle :: proc(node_count: int, edges: []Graph_Layout_Edge, from, to: int) -> bool {
	if from < 0 || to < 0 || from >= node_count || to >= node_count { return false }
	if from == to { return true }
	seen := make([]bool, node_count, context.temp_allocator)
	stack := make([dynamic]int, 0, min(node_count, 32), context.temp_allocator)
	append(&stack, to)
	for len(stack) > 0 {
		cur := pop(&stack)
		if cur == from { return true }
		if seen[cur] { continue }
		seen[cur] = true
		for e in edges {
			if e.from == cur && e.to >= 0 && e.to < node_count && !seen[e.to] {
				append(&stack, e.to)
			}
		}
	}
	return false
}

// graph_auto_layout computes cycle-safe layered DAG positions for `nodes` and
// `edges`, writing results into `out_pos` (must have `len(out_pos) >= len(nodes)`).
// Nodes with `pinned == true` retain their existing `pos`.
graph_auto_layout :: proc(
	nodes: []Graph_Layout_Node,
	edges: []Graph_Layout_Edge,
	opts: Graph_Layout_Opts,
	out_pos: [][2]f32,
) {
	n := len(nodes)
	if n == 0 || len(out_pos) < n { return }

	layer_gap := opts.layer_gap > 0 ? opts.layer_gap : 120.0
	node_gap := opts.node_gap > 0 ? opts.node_gap : 56.0
	group_gap := opts.group_gap > 0 ? opts.group_gap : 64.0

	// 1. Cycle-safe topological layering (longest path from roots).
	Mark :: enum u8 { New, Open, Done }
	marks := make([]Mark, n, context.temp_allocator)
	layers := make([]int, n, context.temp_allocator)

	depth_of :: proc(i: int, edges: []Graph_Layout_Edge, marks: []Mark, layers: []int) -> int {
		if marks[i] == .Done { return layers[i] }
		if marks[i] == .Open { return 0 } // cut cycle
		marks[i] = .Open
		d := 0
		for e in edges {
			if e.to == i && e.from >= 0 && e.from < len(marks) {
				d = max(d, depth_of(e.from, edges, marks, layers) + 1)
			}
		}
		marks[i] = .Done
		layers[i] = d
		return d
	}

	max_layer := 0
	for i in 0 ..< n {
		l := depth_of(i, edges, marks, layers)
		if l > max_layer { max_layer = l }
	}

	cols := make([][dynamic]int, max_layer + 1, context.temp_allocator)
	for l in 0 ..= max_layer {
		cols[l].allocator = context.temp_allocator
	}
	for i in 0 ..< n {
		append(&cols[layers[i]], i)
	}

	// 2. Barycenter row ordering within each layer (keeping same-group nodes
	//    contiguous so group backdrops never interleave or overlap).
	row := make([]f32, n, context.temp_allocator)
	Keyed :: struct { grp_bary: f32, grp: u64, bary: f32, idx: int }
	for l in 0 ..= max_layer {
		col := &cols[l]
		if len(col^) > 1 {
			keyed := make([]Keyed, len(col^), context.temp_allocator)
			for idx, k in col^ {
				sum: f32 = 0
				cnt := 0
				if l > 0 {
					for e in edges {
						if e.to == idx && e.from >= 0 && e.from < n {
							sum += row[e.from]
							cnt += 1
						}
					}
				}
				bary := cnt > 0 ? sum / f32(cnt) : f32(idx)
				keyed[k] = Keyed{grp = nodes[idx].group_id, bary = bary, idx = idx}
			}
			// Compute mean barycenter per group inside this layer so grouped
			// siblings stay adjacent.
			for &item in keyed {
				if item.grp == 0 {
					item.grp_bary = item.bary
					continue
				}
				gsum: f32 = 0
				gcnt := 0
				for other in keyed {
					if other.grp == item.grp {
						gsum += other.bary
						gcnt += 1
					}
				}
				item.grp_bary = gcnt > 0 ? gsum / f32(gcnt) : item.bary
			}
			slice.sort_by(keyed, proc(a, b: Keyed) -> bool {
				if a.grp_bary != b.grp_bary { return a.grp_bary < b.grp_bary }
				if a.grp != b.grp { return a.grp < b.grp }
				if a.bary != b.bary { return a.bary < b.bary }
				return a.idx < b.idx
			})
			for k in 0 ..< len(keyed) {
				col^[k] = keyed[k].idx
			}
		}
		for idx, r in col^ {
			row[idx] = f32(r)
		}
	}

	// 3. Measure primary/secondary extents per layer (including extra group_gap
	//    between distinct groups) and center each layer.
	layer_primary := make([]f32, max_layer + 1, context.temp_allocator)
	layer_secondary := make([]f32, max_layer + 1, context.temp_allocator)
	max_secondary: f32 = 0
	for l in 0 ..= max_layer {
		p_max: f32 = 0
		s_sum: f32 = 0
		prev_grp: u64 = 0
		for idx, r in cols[l] {
			w := nodes[idx].width > 0 ? nodes[idx].width : 248.0
			h := nodes[idx].height > 0 ? nodes[idx].height : 96.0
			cur_grp := nodes[idx].group_id
			if r > 0 {
				s_sum += node_gap
				if cur_grp != prev_grp && (cur_grp != 0 || prev_grp != 0) {
					s_sum += group_gap
				}
			}
			if opts.direction == .Left_To_Right {
				p_max = max(p_max, w)
				s_sum += h
			} else {
				p_max = max(p_max, h)
				s_sum += w
			}
			prev_grp = cur_grp
		}
		layer_primary[l] = p_max
		layer_secondary[l] = s_sum
		max_secondary = max(max_secondary, s_sum)
	}

	// Check whether layer `l` and layer `l + 1` belong to different groups
	// (no shared non-zero group_id, and at least one layer has a group).
	layers_different_groups :: proc(nodes: []Graph_Layout_Node, a, b: []int) -> bool {
		a_has, b_has := false, false
		for ia in a {
			ga := nodes[ia].group_id
			if ga == 0 { continue }
			a_has = true
			for ib in b {
				if nodes[ib].group_id == ga { return false }
			}
		}
		for ib in b {
			if nodes[ib].group_id != 0 { b_has = true; break }
		}
		return a_has || b_has
	}

	primary_cursor: f32 = 0
	for l in 0 ..= max_layer {
		sec_cursor := (max_secondary - layer_secondary[l]) * 0.5
		prev_grp: u64 = 0
		for idx, r in cols[l] {
			w := nodes[idx].width > 0 ? nodes[idx].width : 248.0
			h := nodes[idx].height > 0 ? nodes[idx].height : 96.0
			cur_grp := nodes[idx].group_id
			if r > 0 {
				sec_cursor += node_gap
				if cur_grp != prev_grp && (cur_grp != 0 || prev_grp != 0) {
					sec_cursor += group_gap
				}
			}
			if nodes[idx].pinned {
				out_pos[idx] = nodes[idx].pos
			} else if opts.direction == .Left_To_Right {
				out_pos[idx] = {primary_cursor, sec_cursor}
			} else {
				out_pos[idx] = {sec_cursor, primary_cursor}
			}
			sec_cursor += (opts.direction == .Left_To_Right ? h : w)
			prev_grp = cur_grp
		}
		primary_cursor += layer_primary[l] + layer_gap
		if l < max_layer && layers_different_groups(nodes, cols[l][:], cols[l+1][:]) {
			primary_cursor += group_gap
		}
	}
}

// graph_bezier_points samples a smooth cubic Bezier curve from `from` to `to`
// (leaving and arriving tangentially along `dir`) into `out` and returns the
// number of points written.
graph_bezier_points :: proc(from, to: [2]f32, dir: Graph_Direction, out: [][2]f32) -> int {
	n := len(out)
	if n < 2 { return 0 }
	c1, c2: [2]f32
	if dir == .Left_To_Right {
		pull := max(math.abs(to.x - from.x) * 0.5, 48.0)
		c1 = {from.x + pull, from.y}
		c2 = {to.x - pull, to.y}
	} else {
		pull := max(math.abs(to.y - from.y) * 0.5, 48.0)
		c1 = {from.x, from.y + pull}
		c2 = {to.x, to.y - pull}
	}
	steps := n - 1
	for i in 0 ..= steps {
		t := f32(i) / f32(steps)
		u := 1.0 - t
		a := u * u * u
		b := 3 * u * u * t
		c := 3 * u * t * t
		d := t * t * t
		out[i] = {
			a * from.x + b * c1.x + c * c2.x + d * to.x,
			a * from.y + b * c1.y + c * c2.y + d * to.y,
		}
	}
	return n
}

// graph_orthogonal_points computes a clean 4-point orthogonal stepped path
// from `from` to `to` into `out` (requires `len(out) >= 4`).
graph_orthogonal_points :: proc(from, to: [2]f32, dir: Graph_Direction, out: [][2]f32) -> int {
	if len(out) < 4 { return 0 }
	if dir == .Left_To_Right {
		mid_x := (from.x + to.x) * 0.5
		out[0] = from
		out[1] = {mid_x, from.y}
		out[2] = {mid_x, to.y}
		out[3] = to
	} else {
		mid_y := (from.y + to.y) * 0.5
		out[0] = from
		out[1] = {from.x, mid_y}
		out[2] = {to.x, mid_y}
		out[3] = to
	}
	return 4
}

// graph_point_to_curve_dist returns the minimum Euclidean distance from `p` to
// the polyline `pts`.
graph_point_to_curve_dist :: proc(p: [2]f32, pts: [][2]f32) -> f32 {
	if len(pts) < 2 { return 1e30 }
	best: f32 = 1e30
	for i in 0 ..< len(pts) - 1 {
		a := pts[i]
		b := pts[i + 1]
		dx := b.x - a.x
		dy := b.y - a.y
		len2 := dx * dx + dy * dy
		t: f32 = 0
		if len2 > 1e-8 {
			t = clamp(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0, 1)
		}
		cx := a.x + t * dx
		cy := a.y + t * dy
		d := math.sqrt((p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy))
		if d < best { best = d }
	}
	return best
}

// graph_latch_step advances one axis of magnetic detent latching (mirroring
// `number_input`'s latching model). When `bypass` is true, moves freely.
// Otherwise, crossing a candidate alignment coordinate (or an optional
// `grid_step > 0` multiple) latches at that target until accumulated pointer
// travel exceeds `resistance_dp`, then breaks free smoothly with overflow.
graph_latch_step :: proc(
	axis: ^Graph_Latch_Axis,
	cur_world: f32,
	delta_world: f32,
	zoom: f32,
	candidates: []f32,
	grid_step: f32,
	resistance_dp: f32,
	bypass: bool,
) -> (new_world: f32, guide_world: f32, has_guide: bool) {
	z := zoom > 0.001 ? zoom : 1.0
	res_dp := resistance_dp > 0 ? resistance_dp : 10.0

	if bypass {
		axis.latched = false
		axis.accum_dp = 0
		axis.has_unlatched = false
		return cur_world + delta_world, 0, false
	}

	delta_dp := delta_world * z
	if axis.latched {
		axis.accum_dp += delta_dp
		if math.abs(axis.accum_dp) < res_dp {
			return axis.target, axis.target, true
		}
		// Breakaway with smooth overflow and hysteresis so we don't
		// immediately re-latch onto the same target on the next pixel.
		sign: f32 = axis.accum_dp > 0 ? 1.0 : -1.0
		overflow_world := (axis.accum_dp - sign * res_dp) / z
		out := axis.target + overflow_world
		axis.last_unlatched = axis.target
		axis.has_unlatched = true
		axis.latched = false
		axis.accum_dp = 0
		return out, 0, false
	}

	next_world := cur_world + delta_world
	if delta_world == 0 {
		return cur_world, 0, false
	}

	// Capture window in world units (~4.5dp). Clear unlatch hysteresis once
	// the node has moved well outside the capture zone of `last_unlatched`.
	capture_world := 4.5 / z
	if axis.has_unlatched && math.abs(next_world - axis.last_unlatched) > capture_world * 1.8 {
		axis.has_unlatched = false
	}

	lo := min(cur_world, next_world) - capture_world * 0.25
	hi := max(cur_world, next_world) + capture_world * 0.25

	best_target: f32 = 0
	best_dist: f32 = 1e30
	found := false

	for cand in candidates {
		if axis.has_unlatched && math.abs(cand - axis.last_unlatched) < 0.5 {
			continue
		}
		if cand >= lo && cand <= hi {
			d := math.abs(next_world - cand)
			if d <= capture_world && d < best_dist {
				best_dist = d
				best_target = cand
				found = true
			}
		}
	}

	if !found && grid_step > 0 {
		snapped := math.round(next_world / grid_step) * grid_step
		if (!axis.has_unlatched || math.abs(snapped - axis.last_unlatched) >= 0.5) &&
		   snapped >= lo && snapped <= hi {
			d := math.abs(next_world - snapped)
			if d <= capture_world {
				best_target = snapped
				found = true
			}
		}
	}

	if found {
		axis.latched = true
		axis.target = best_target
		axis.accum_dp = (next_world - best_target) * z
		return best_target, best_target, true
	}

	return next_world, 0, false
}
