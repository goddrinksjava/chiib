package software

// Path scan conversion (plan §8 CPU twin): bucketed edge table with
// 8x8 supersampled coverage (quantization 1/64 ≈ 2/255 at hard edges
// — inside the §8 visual tolerance; subpixel-edge coverage is a named
// exception vs GPU analytic). Aliased mode samples once at pixel
// centers (SS=1 shares the same code path).
//
// Stroke = outer ring fill minus inner ring fill (nonzero winding on
// both rings regardless of fill rule; tight concave corners may
// self-intersect the inner ring — documented approximation). Open
// subpath caps don't exist in wire v1 (ui.path polygons are closed);
// cap style is reserved. Miter joins clamp to bevel past the limit.
//
// Coverage accumulates into u16 per-pixel cells in supersample units
// (max SS*SS=64). Callers normalize by 1/(SS*SS) at blend time;
// stroke subtraction uses signed i16 cells instead (separate buffer).

import r "chiib:render"

SS :: 8

Edge :: struct {
	x:      f32, // crossing x at current sub-scanline center
	dxdy:   f32, // dx per unit y
	y1_sub: i32, // exclusive end sub-scanline (bounds-relative)
	wind:   i32, // +1 descending edge, -1 ascending (nonzero rule)
}

// scan_fill adds polygon coverage into cov (u16 cells over bounds
// rect w*h at rect origin). pts are in target space (already offset
// by caller into rect-relative coords — see paint paths: points are
// node-local + rect origin added here via rect[0..1]... contract:
// pts are ABSOLUTE target coords; rect is the bounds clip region).
scan_fill :: proc(b: ^Backend, cov: []u16, bw, bh: i32, rect: [4]f32, pts: []r.Vec2_Like, rule: r.Path_Fill_Rule, aliased: bool) {
	ss: i32 = aliased ? 1 : SS
	ox, oy := rect[0], rect[1]
	total_sub := int(bh) * int(ss)
	if total_sub <= 0 || bw <= 0 || len(cov) < int(bw) * int(bh) { return }

	edges := make([dynamic]Edge, 0, 16, b.allocator)
	defer delete(edges)
	// counting sort edges by start sub-scanline
	keys := make([dynamic]i32, 0, 16, b.allocator)
	defer delete(keys)
	np := len(pts)
	for i in 0..<np {
		a := pts[i]
		c := pts[(i + 1) % np]
		if a.y == c.y { continue }
		ymin := min(a.y, c.y)
		ymax := max(a.y, c.y)
		s0 := sub_of(ymin, oy, ss, total_sub)
		s1 := sub_of(ymax, oy, ss, total_sub)
		if s1 <= s0 { continue }
		dxdy := (c.x - a.x) / (c.y - a.y)
		x_ymin := ymin == a.y ? a.x : c.x
		// x at center of start sub-scanline
		yc0 := oy + (f32(s0) + 0.5) / f32(ss)
		x0 := x_ymin + dxdy * (yc0 - ymin)
		wind: i32 = c.y > a.y ? 1 : -1
		append(&edges, Edge{x = x0, dxdy = dxdy, y1_sub = s1, wind = wind})
		append(&keys, s0)
	}
	if len(edges) == 0 { return }

	// bucket starts via counting sort on keys (edges+keys parallel)
	starts := make([]i32, total_sub + 1, b.allocator)
	defer delete(starts, b.allocator)
	for k in keys { starts[int(k)] += 1 }
	sum: i32 = 0
	for i in 0..<total_sub {
		c := starts[i]
		starts[i] = sum
		sum += c
	}
	starts[total_sub] = i32(len(edges))
	sorted := make([]Edge, len(edges), b.allocator)
	defer delete(sorted, b.allocator)
	cursor := make([]i32, total_sub, b.allocator)
	defer delete(cursor, b.allocator)
	copy(cursor, starts[:total_sub])
	for i in 0..<len(edges) {
		k := int(keys[i])
		sorted[cursor[k]] = edges[i]
		cursor[k] += 1
	}

	active := make([dynamic]Edge, 0, 16, b.allocator)
	defer delete(active)
	xs := make([dynamic]f32, 0, 16, b.allocator)
	defer delete(xs)
	ws := make([dynamic]i32, 0, 16, b.allocator)
	defer delete(ws)

	step := 1.0 / f32(ss)
	for sy in 0..<total_sub {
		for ei := starts[sy]; ei < starts[sy + 1]; ei += 1 {
			append(&active, sorted[ei])
		}
		if len(active) == 0 { continue }
		// compact expired, then gather crossings
		w := 0
		for ai in 0..<len(active) {
			if sy >= int(active[ai].y1_sub) { continue }
			active[w] = active[ai]
			w += 1
		}
		resize(&active, w)
		if w == 0 { continue }

		clear(&xs)
		clear(&ws)
		for e in active {
			append(&xs, e.x)
			append(&ws, e.wind)
		}
		// insertion sort by x (active sets are small)
		for i in 1..<len(xs) {
			for j := i; j > 0 && xs[j] < xs[j-1]; j -= 1 {
				xs[j], xs[j-1] = xs[j-1], xs[j]
				ws[j], ws[j-1] = ws[j-1], ws[j]
			}
		}
		row := sy / int(ss)
		fill_row(cov, bw, i32(row), ox, xs[:], ws[:], rule, ss)
		// advance crossings to next sub-scanline center
		for ai in 0..<len(active) {
			active[ai].x += active[ai].dxdy * step
		}
	}
}

sub_of :: proc(y_abs, oy: f32, ss: i32, total: int) -> i32 {
	s := int((y_abs - oy) * f32(ss))
	if s < 0 { s = 0 }
	if s > total { s = total }
	return i32(s)
}

// fill_row adds coverage for one sub-scanline: spans between crossing
// pairs (even-odd) or winding runs (nonzero), sampled at subpixel
// centers within [x_left, x_right).
fill_row :: proc(cov: []u16, bw: i32, row: i32, ox: f32, xs: []f32, ws: []i32, rule: r.Path_Fill_Rule, ss: i32) {
	add_span :: proc(cov: []u16, bw: i32, row: i32, ox: f32, xa, xb: f32, ss: i32) {
		if xb <= xa { return }
		ssi := int(ss)
		bwi := int(bw)
		max_sx := bwi * ssi
		sx0 := int(ceil_f((xa - ox) * f32(ss) - 0.5))
		sx1 := int(ceil_f((xb - ox) * f32(ss) - 0.5))
		if sx0 < 0 { sx0 = 0 }
		if sx1 > max_sx { sx1 = max_sx }
		if sx1 <= sx0 { return }
		row_base := int(row) * bwi
		if row_base < 0 || row_base + bwi > len(cov) { return }
		px0 := sx0 / ssi
		rem0 := sx0 % ssi
		px1 := (sx1 - 1) / ssi
		rem1 := (sx1 - 1) % ssi
		if px0 == px1 {
			v := cov[row_base + px0] + u16(sx1 - sx0)
			if v > 64 { v = 64 }
			cov[row_base + px0] = v
			return
		}
		// Left partial pixel
		v0 := cov[row_base + px0] + u16(ssi - rem0)
		if v0 > 64 { v0 = 64 }
		cov[row_base + px0] = v0
		// Interior full pixels: add ss directly (8x fewer iterations)
		ss16 := u16(ssi)
		for px in px0 + 1 ..< px1 {
			v := cov[row_base + px] + ss16
			if v > 64 { v = 64 }
			cov[row_base + px] = v
		}
		// Right partial pixel
		v1 := cov[row_base + px1] + u16(rem1 + 1)
		if v1 > 64 { v1 = 64 }
		cov[row_base + px1] = v1
	}
	if rule == .Even_Odd {
		for i := 0; i + 1 < len(xs); i += 2 {
			add_span(cov, bw, row, ox, xs[i], xs[i+1], ss)
		}
		return
	}
	winding: i32 = 0
	open := false
	start_x: f32
	for i in 0..<len(xs) {
		before := winding
		winding += ws[i]
		if before == 0 && winding != 0 {
			start_x = xs[i]
			open = true
		} else if before != 0 && winding == 0 && open {
			add_span(cov, bw, row, ox, start_x, xs[i], ss)
			open = false
		}
	}
}

ceil_f :: proc(v: f32) -> f32 {
	i := int(v)
	if f32(i) >= v { return f32(i) }
	return f32(i + 1)
}

div_floor :: proc(a, b: int) -> int {
	q := a / b
	r := a % b
	if r != 0 && ((r < 0) != (b < 0)) { q -= 1 }
	return q
}

// offset_ring expands (sign +1) or contracts (sign -1) a closed
// polygon by d px along vertex bisectors. Miter clamped: joins past
// the miter limit (4x) fall back to bevel points. Round joins insert
// arc points when join == .Round. Output appended to out (caller owns
// scratch); returns false on degenerate input (zero-length edges).
offset_ring :: proc(pts: []r.Vec2_Like, d: f32, join: r.Join_Style, out: ^[dynamic]r.Vec2_Like, allocator := context.allocator) -> bool {
	// drop duplicate consecutive vertices (including wrap duplicate)
	clean := make([dynamic]r.Vec2_Like, 0, len(pts), allocator)
	defer delete(clean)
	for p in pts {
		if len(clean) > 0 && clean[len(clean)-1] == p { continue }
		append(&clean, p)
	}
	if len(clean) > 1 && clean[len(clean)-1] == clean[0] { resize(&clean, len(clean)-1) }
	cpts := clean[:]
	n := len(cpts)
	if n < 3 { return false }
	// outward sign from signed area (y-down): left normals point inward
	// for positive-area (screen-clockwise) winding — flip so +d is out
	area2: f32 = 0
	for i in 0..<n {
		a := cpts[i]
		c := cpts[(i + 1) % n]
		area2 += a.x * c.y - c.x * a.y
	}
	flip: f32 = area2 > 0 ? -1 : 1
	for i in 0..<n {
		p := cpts[i]
		p_prev := cpts[(i - 1 + n) % n]
		p_next := cpts[(i + 1) % n]
		// edge normals (left side of travel direction)
		e1 := norm2(p.x - p_prev.x, p.y - p_prev.y)
		e2 := norm2(p_next.x - p.x, p_next.y - p.y)
		if e1.x == 0 && e1.y == 0 { return false }
		if e2.x == 0 && e2.y == 0 { return false }
		// miter: bisector of the two offset edge lines
		n1 := r.Vec2_Like{-e1.y * flip, e1.x * flip}
		n2 := r.Vec2_Like{-e2.y * flip, e2.x * flip}
		if join == .Bevel {
			append(out, r.Vec2_Like{p.x + n1.x * d, p.y + n1.y * d})
			append(out, r.Vec2_Like{p.x + n2.x * d, p.y + n2.y * d})
			continue
		}
		bx := n1.x + n2.x
		by := n1.y + n2.y
		bl := sqrtf(bx * bx + by * by)
		if bl < 1e-6 {
			// 180-degree reversal: bevel points at both normals
			append(out, r.Vec2_Like{p.x + n1.x * d, p.y + n1.y * d})
			append(out, r.Vec2_Like{p.x + n2.x * d, p.y + n2.y * d})
			continue
		}
		bx /= bl
		by /= bl
		// miter scale: d / dot(bisector, n1)
		cos_half := bx * n1.x + by * n1.y
		if cos_half < 0.25 { // miter too sharp -> bevel (limit ~4x)
			if join == .Round {
				append_arc(out, p, n1, n2, d)
			} else {
				append(out, r.Vec2_Like{p.x + n1.x * d, p.y + n1.y * d})
				append(out, r.Vec2_Like{p.x + n2.x * d, p.y + n2.y * d})
			}
			continue
		}
		m := d / cos_half
		if join == .Round && cos_half < 0.94 {
			append_arc(out, p, n1, n2, d)
			continue
		}
		append(out, r.Vec2_Like{p.x + bx * m, p.y + by * m})
	}
	return true
}

// stroke_open_outline builds one closed outline polygon for an open
// polyline stroked with half-width hw, honoring cap and join styles.
// The outline is filled with .Nonzero coverage by the caller.
stroke_open_outline :: proc(pts: []r.Vec2_Like, hw: f32, cap: r.Cap_Style, join: r.Join_Style,
	out: ^[dynamic]r.Vec2_Like, allocator := context.allocator) -> bool {
	clean := make([dynamic]r.Vec2_Like, 0, len(pts), allocator)
	defer delete(clean)
	for p in pts {
		if len(clean) > 0 && clean[len(clean)-1] == p { continue }
		append(&clean, p)
	}
	n := len(clean)
	if n < 2 { return false }
	nseg := n - 1
	tan := make([]r.Vec2_Like, nseg, allocator)
	defer delete(tan, allocator)
	nrm := make([]r.Vec2_Like, nseg, allocator)
	defer delete(nrm, allocator)
	for i in 0..<nseg {
		a := clean[i]
		b := clean[i+1]
		t := norm2(b.x - a.x, b.y - a.y)
		if t.x == 0 && t.y == 0 { return false }
		tan[i] = t
		nrm[i] = r.Vec2_Like{-t.y, t.x}
	}
	start_p := clean[0]
	end_p := clean[n-1]
	if cap == .Square {
		start_p = r.Vec2_Like{clean[0].x - tan[0].x * hw, clean[0].y - tan[0].y * hw}
		end_p = r.Vec2_Like{clean[n-1].x + tan[nseg-1].x * hw, clean[n-1].y + tan[nseg-1].y * hw}
	}
	left := make([dynamic]r.Vec2_Like, 0, n + 8, allocator)
	defer delete(left)
	right := make([dynamic]r.Vec2_Like, 0, n + 8, allocator)
	defer delete(right)
	append(&left, r.Vec2_Like{start_p.x + nrm[0].x * hw, start_p.y + nrm[0].y * hw})
	append(&right, r.Vec2_Like{start_p.x - nrm[0].x * hw, start_p.y - nrm[0].y * hw})
	for i in 1..<n-1 {
		p := clean[i]
		n1 := nrm[i-1]
		n2 := nrm[i]
		stroke_side_join(&left, p, n1, n2, hw, join)
		stroke_side_join(&right, p, r.Vec2_Like{-n1.x, -n1.y}, r.Vec2_Like{-n2.x, -n2.y}, hw, join)
	}
	append(&left, r.Vec2_Like{end_p.x + nrm[nseg-1].x * hw, end_p.y + nrm[nseg-1].y * hw})
	append(&right, r.Vec2_Like{end_p.x - nrm[nseg-1].x * hw, end_p.y - nrm[nseg-1].y * hw})

	for p in left { append(out, p) }
	if cap == .Round {
		nl := nrm[nseg-1]
		append_arc_sweep(out, end_p, hw, atan2f(nl.y, nl.x), -3.14159265)
	}
	for i := len(right) - 1; i >= 0; i -= 1 {
		append(out, right[i])
	}
	if cap == .Round {
		n0 := nrm[0]
		append_arc_sweep(out, start_p, hw, atan2f(-n0.y, -n0.x), -3.14159265)
	}
	return true
}

// stroke_side_join appends the offset points at an interior vertex for
// one side (signed normals). Miter clamps to bevel past the 4x limit.
stroke_side_join :: proc(out: ^[dynamic]r.Vec2_Like, p, n1, n2: r.Vec2_Like, hw: f32, join: r.Join_Style) {
	bevel :: proc(out: ^[dynamic]r.Vec2_Like, p, n1, n2: r.Vec2_Like, hw: f32) {
		append(out, r.Vec2_Like{p.x + n1.x * hw, p.y + n1.y * hw})
		append(out, r.Vec2_Like{p.x + n2.x * hw, p.y + n2.y * hw})
	}
	bx := n1.x + n2.x
	by := n1.y + n2.y
	bl := sqrtf(bx * bx + by * by)
	if join == .Bevel || bl < 1e-6 {
		bevel(out, p, n1, n2, hw)
		return
	}
	bx /= bl
	by /= bl
	cos_half := bx * n1.x + by * n1.y
	if cos_half <= 0.0 {
		bevel(out, p, n1, n2, hw)
		return
	}
	if join == .Round {
		if cos_half < 0.94 {
			append_arc(out, p, n1, n2, hw)
			return
		}
	} else if cos_half < 0.25 {
		bevel(out, p, n1, n2, hw)
		return
	}
	m := hw / cos_half
	append(out, r.Vec2_Like{p.x + bx * m, p.y + by * m})
}

append_arc_sweep :: proc(out: ^[dynamic]r.Vec2_Like, p: r.Vec2_Like, radius, a0, sweep: f32) {
	steps := int(absf(sweep) / 0.52359878) + 1
	if steps < 2 { steps = 2 }
	for k in 1..<steps {
		a := a0 + sweep * f32(k) / f32(steps)
		append(out, r.Vec2_Like{p.x + cosf(a) * radius, p.y + sinf(a) * radius})
	}
}

append_arc :: proc(out: ^[dynamic]r.Vec2_Like, p, n1, n2: r.Vec2_Like, d: f32) {
	a1 := atan2f(n1.y, n1.x)
	a2 := atan2f(n2.y, n2.x)
	// sweep the short way (join arc turns with travel direction)
	diff := a2 - a1
	for diff > 3.14159265 { diff -= 2 * 3.14159265 }
	for diff < -3.14159265 { diff += 2 * 3.14159265 }
	steps := int(absf(diff) / 0.52359878) + 1 // <=30 deg steps
	if steps < 1 { steps = 1 }
	for i in 0..=steps {
		a := a1 + diff * f32(i) / f32(steps)
		append(out, r.Vec2_Like{p.x + cosf(a) * d, p.y + sinf(a) * d})
	}
}

norm2 :: proc(x, y: f32) -> r.Vec2_Like {
	l := sqrtf(x * x + y * y)
	if l < 1e-9 { return {} }
	return {x / l, y / l}
}

absf :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

cosf :: proc(v: f32) -> f32 {
	// polynomial cos on [-pi, pi] via range reduction to [0, pi/2]
	x := v
	for x > 3.14159265 { x -= 2 * 3.14159265 }
	for x < -3.14159265 { x += 2 * 3.14159265 }
	if x < 0 { x = -x }
	flip := false
	if x > 1.57079633 {
		x = 3.14159265 - x
		flip = true
	}
	x2 := x * x
	p := 1.0 - x2 * (0.5 - x2 * (0.041666667 - x2 * (0.0013888889 - x2 * 0.000024801587)))
	return flip ? -p : p
}

sinf :: proc(v: f32) -> f32 { return cosf(v - 1.57079633) }

atan2f :: proc(y, x: f32) -> f32 {
	if x > 0 { return atanf(y / x) }
	if x < 0 {
		if y >= 0 { return atanf(y / x) + 3.14159265 }
		return atanf(y / x) - 3.14159265
	}
	if y > 0 { return 1.57079633 }
	if y < 0 { return -1.57079633 }
	return 0
}

atanf :: proc(v: f32) -> f32 {
	// atan via series on reduced argument
	sign: f32 = 1
	x := v
	if x < 0 { sign = -1; x = -x }
	inv := false
	if x > 1 {
		inv = true
		x = 1.0 / x
	}
	x2 := x * x
	p := x * (1.0 - x2 * (0.33333333 - x2 * (0.2 - x2 * (0.14285714 - x2 * (0.11111111 - x2 * 0.09090909)))))
	if inv { p = 1.57079633 - p }
	return sign * p
}
