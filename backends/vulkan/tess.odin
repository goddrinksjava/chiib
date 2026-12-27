package vk_backend

// CPU path tessellation (slice 7): fills via scanline trapezoidation
// with exact Nonzero/Even_Odd span selection plus a 1 px outward AA
// fringe; strokes via core/fringe quad strips with butt/square/round
// caps and miter/bevel/round joins. Emits local-space Path_Vert data
// for the two-binding path pipeline (binding 0 per-vertex, binding 1
// per-instance Path_Batch; no fragment edge loop, no SSBO).

import "core:math"
import "core:mem"
import "core:slice"
import r "chiib:render"

Path_Vert :: struct {
	pos: [2]f32,
	cov: f32,
}

Path_Batch :: struct {
	color:  [4]f32,
	clip0:  [4]f32,
	clip1:  [4]f32,
	ctype:  u32,
	offset: [2]f32,
	_pad:   u32,
}

Path_Draw_Range :: struct {
	vert_first: u32,
	vert_count: u32,
}

Fill_Cross :: struct {
	x0, x1, xm: f32,
	slope:      f32,
	wind:       i32,
}

Fill_Horiz :: struct {
	y:             f32,
	xmin, xmax:    f32,
	interior_down: bool,
}

Fill_Edge :: struct {
	ax, ay, bx, by: f32,
	ymin, ymax:     f32,
	xmin, xmax:     f32,
	dxdy:           f32,
	wind:           i32,
	idx:            i32,
}

Tess_Scratch :: struct {
	allocator: mem.Allocator,
	tpts:      [dynamic]r.Vec2_Like,
	ys:        [dynamic]f32,
	uy:        [dynamic]f32,
	crossings: [dynamic]Fill_Cross,
	edges:     [dynamic]Fill_Edge,
	active:    [dynamic]int,
	clean:     [dynamic]r.Vec2_Like,
	tan:       [dynamic]r.Vec2_Like,
	nrm:       [dynamic]r.Vec2_Like,
	valid:     [dynamic]bool,
	hedges:    [dynamic]Fill_Horiz,
	cuts:      [dynamic]f32,
}

// tess_scratch_init binds `allocator` to a scratch store so retained
// arrays reuse the backend allocator and keep capacity across calls.
tess_scratch_init :: proc(sc: ^Tess_Scratch, allocator: mem.Allocator) {
	sc.allocator = allocator
	sc.tpts.allocator = allocator
	sc.ys.allocator = allocator
	sc.uy.allocator = allocator
	sc.crossings.allocator = allocator
	sc.edges.allocator = allocator
	sc.active.allocator = allocator
	sc.clean.allocator = allocator
	sc.tan.allocator = allocator
	sc.nrm.allocator = allocator
	sc.valid.allocator = allocator
	sc.hedges.allocator = allocator
	sc.cuts.allocator = allocator
}

// tess_scratch_destroy frees every retained scratch array.
tess_scratch_destroy :: proc(sc: ^Tess_Scratch) {
	delete(sc.tpts)
	delete(sc.ys)
	delete(sc.uy)
	delete(sc.crossings)
	delete(sc.edges)
	delete(sc.active)
	delete(sc.clean)
	delete(sc.tan)
	delete(sc.nrm)
	delete(sc.valid)
	delete(sc.hedges)
	delete(sc.cuts)
	sc^ = Tess_Scratch{}
}

@(private = "file")
tess_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

@(private = "file")
tess_norm :: proc(x, y: f32) -> (r.Vec2_Like, bool) {
	l := math.sqrt(x * x + y * y)
	if l < 1e-9 { return {}, false }
	return {x / l, y / l}, true
}

@(private = "file")
tess_emit_vert :: proc(verts: ^[dynamic]Path_Vert, p: [2]f32, cov: f32) {
	append(verts, Path_Vert{pos = p, cov = cov})
}

@(private = "file")
tess_emit_tri :: proc(verts: ^[dynamic]Path_Vert, a, b, c: [2]f32, ca, cb, cc: f32) {
	tess_emit_vert(verts, a, ca)
	tess_emit_vert(verts, b, cb)
	tess_emit_vert(verts, c, cc)
}

@(private = "file")
tess_quad_cov :: proc(verts: ^[dynamic]Path_Vert, p0, p1, p2, p3: [2]f32, c0, c1, c2, c3: f32) {
	tess_emit_tri(verts, p0, p1, p2, c0, c1, c2)
	tess_emit_tri(verts, p0, p2, p3, c0, c2, c3)
}

@(private = "file")
tess_inside :: proc(px, py: f32, pts: []r.Vec2_Like, rule: r.Path_Fill_Rule) -> bool {
	n := len(pts)
	if n < 3 { return false }
	if rule == .Even_Odd {
		inside := false
		j := n - 1
		for i in 0..<n {
			ax, ay := pts[i].x, pts[i].y
			bx, by := pts[j].x, pts[j].y
			if (ay > py) != (by > py) {
				xint := ax + (py - ay) * (bx - ax) / (by - ay)
				if px < xint { inside = !inside }
			}
			j = i
		}
		return inside
	}
	winding := 0
	j := n - 1
	for i in 0..<n {
		ax, ay := pts[i].x, pts[i].y
		bx, by := pts[j].x, pts[j].y
		if ay <= py {
			if by > py {
				if (bx - ax) * (py - ay) - (px - ax) * (by - ay) > 0 { winding += 1 }
			}
		} else {
			if by <= py {
				if (bx - ax) * (py - ay) - (px - ax) * (by - ay) < 0 { winding -= 1 }
			}
		}
		j = i
	}
	return winding != 0
}

@(private = "file")
fill_inset_for_slope :: proc(slope: f32) -> f32 {
	sh := 0.5 * math.sqrt(1.0 + slope * slope)
	if sh > 2.0 { sh = 2.0 }
	return sh
}

Fill_Bounds :: struct {
	li, ri:       f32,
	lc, rc:       f32,
	lo, ro:       f32,
}

@(private = "file")
fill_bounds_at :: proc(L, R, il, ir, xa, xb: f32, is_first, is_last: bool) -> Fill_Bounds {
	b: Fill_Bounds
	if is_first && is_last {
		li := L + il
		ri := R - ir
		if li <= ri {
			b.li, b.lc = li, 1
			b.ri, b.rc = ri, 1
		} else {
			// thin tip: split the two edge ramps where their coverages meet
			den := il + ir
			xm := den > 1e-6 ? (ir * L + il * R) / den : (L + R) * 0.5
			cm := clamp(0.5 + (R - L) / (2 * max(den, 1e-6)), 0, 1)
			b.li, b.lc = xm, cm
			b.ri, b.rc = xm, cm
		}
		b.lo = L - il
		b.ro = R + ir
		return b
	}
	if is_first {
		b.li, b.lc = L + il, 1
		b.lo = L - il
	} else {
		b.li, b.lc = xa, 1
	}
	if is_last {
		b.ri, b.rc = R - ir, 1
		b.ro = R + ir
	} else {
		b.ri, b.rc = xb, 1
	}
	return b
}

@(private = "file")
fill_emit_span :: proc(verts: ^[dynamic]Path_Vert, hedges: []Fill_Horiz, cuts: ^[dynamic]f32,
	l0, r0, l1, r1, lslope, rslope, y0, y1: f32) {
	domain_lo := min(min(l0, r0), min(l1, r1))
	domain_hi := max(max(l0, r0), max(l1, r1))
	if domain_hi - domain_lo < 1e-6 { return }
	clear(cuts)
	append(cuts, domain_lo)
	append(cuts, domain_hi)
	for h in hedges {
		if tess_abs(h.y - y0) > 1e-4 && tess_abs(h.y - y1) > 1e-4 { continue }
		a := max(h.xmin, domain_lo)
		b := min(h.xmax, domain_hi)
		if b - a > 1e-5 {
			append(cuts, a)
			append(cuts, b)
		}
	}
	for ci in 1..<len(cuts) {
		j := ci
		for j > 0 && cuts[j] < cuts[j - 1] {
			cuts[j], cuts[j - 1] = cuts[j - 1], cuts[j]
			j -= 1
		}
	}
	w := 1
	for i in 1..<len(cuts) {
		if cuts[i] - cuts[w - 1] > 1e-4 {
			cuts[w] = cuts[i]
			w += 1
		}
	}
	resize(cuts, w)
	if len(cuts) < 2 { return }
	il := fill_inset_for_slope(lslope)
	ir := fill_inset_for_slope(rslope)
	l_at :: proc(l0, lslope, y0, y: f32) -> f32 { return l0 + lslope * (y - y0) }
	r_at :: proc(r0, rslope, y0, y: f32) -> f32 { return r0 + rslope * (y - y0) }
	for ci in 0..<len(cuts) - 1 {
		xa := cuts[ci]
		xb := cuts[ci + 1]
		if xb - xa < 1e-5 { continue }
		xm := (xa + xb) * 0.5
		top_trim := false
		bot_trim := false
		for h in hedges {
			if xm <= h.xmin || xm >= h.xmax { continue }
			if tess_abs(h.y - y0) < 1e-4 && h.interior_down { top_trim = true }
			if tess_abs(h.y - y1) < 1e-4 && !h.interior_down { bot_trim = true }
		}
		cy0 := y0 + (top_trim ? 0.5 : 0)
		cy1 := y1 - (bot_trim ? 0.5 : 0)
		is_first := ci == 0
		is_last := ci == len(cuts) - 2
		b0 := fill_bounds_at(l_at(l0, lslope, y0, cy0), r_at(r0, rslope, y0, cy0), il, ir, xa, xb, is_first, is_last)
		b1 := fill_bounds_at(l_at(l0, lslope, y0, cy1), r_at(r0, rslope, y0, cy1), il, ir, xa, xb, is_first, is_last)
		// Split the y span where the two edge ramps finish overlapping (a
		// narrow tip), so full-coverage core vertices never depress interior
		// pixels via linear interpolation.
		ycs: [4]f32
		ycn := 0
		ycs[ycn] = cy0; ycn += 1
		if is_first && is_last && cy1 > cy0 {
			W0 := r_at(r0, rslope, y0, cy0) - l_at(l0, lslope, y0, cy0)
			W1 := r_at(r0, rslope, y0, cy1) - l_at(l0, lslope, y0, cy1)
			thr := il + ir
			if (W0 < thr) != (W1 < thr) && y1 > y0 {
				t := (thr - W0) / (W1 - W0)
				ysp := cy0 + t * (cy1 - cy0)
				if ysp > cy0 + 1e-5 && ysp < cy1 - 1e-5 {
					ycs[ycn] = ysp; ycn += 1
				}
			}
		}
		ycs[ycn] = cy1; ycn += 1
		for yi in 0..<ycn - 1 {
			ya := ycs[yi]
			yb := ycs[yi + 1]
			if yb - ya < 1e-6 { continue }
			ba := yi == 0 ? b0 : fill_bounds_at(l_at(l0, lslope, y0, ya), r_at(r0, rslope, y0, ya), il, ir, xa, xb, is_first, is_last)
			bb := yi + 2 == ycn ? b1 : fill_bounds_at(l_at(l0, lslope, y0, yb), r_at(r0, rslope, y0, yb), il, ir, xa, xb, is_first, is_last)
			if bb.ri > ba.li + 1e-5 || ba.ri > ba.li + 1e-5 || bb.ri > bb.li + 1e-5 {
				tess_emit_tri(verts, {ba.li, ya}, {ba.ri, ya}, {bb.ri, yb}, ba.lc, ba.rc, bb.rc)
				tess_emit_tri(verts, {ba.li, ya}, {bb.ri, yb}, {bb.li, yb}, ba.lc, bb.rc, bb.lc)
			}
			if is_first {
				tess_quad_cov(verts, {ba.lo, ya}, {ba.li, ya}, {bb.li, yb}, {bb.lo, yb}, 0, ba.lc, bb.lc, 0)
			}
			if is_last {
				tess_quad_cov(verts, {ba.ri, ya}, {ba.ro, ya}, {bb.ro, yb}, {bb.ri, yb}, ba.rc, 0, 0, bb.rc)
			}
		}
		if top_trim {
			y_out := y0 - 0.5
			bo := fill_bounds_at(l_at(l0, lslope, y0, y_out), r_at(r0, rslope, y0, y_out), il, ir, xa, xb, is_first, is_last)
			tess_quad_cov(verts, {bo.li, y_out}, {bo.ri, y_out}, {b0.ri, cy0}, {b0.li, cy0}, 0, 0, b0.rc, b0.lc)
			if is_first {
				tess_quad_cov(verts, {b0.li, cy0}, {b0.li, y_out}, {bo.lo, y_out}, {b0.lo, cy0}, b0.lc, 0, 0, 0)
			}
			if is_last {
				tess_quad_cov(verts, {b0.ri, cy0}, {b0.ro, cy0}, {bo.ro, y_out}, {b0.ri, y_out}, b0.rc, 0, 0, 0)
			}
		}
		if bot_trim {
			y_out := y1 + 0.5
			bo := fill_bounds_at(l_at(l0, lslope, y0, y_out), r_at(r0, rslope, y0, y_out), il, ir, xa, xb, is_first, is_last)
			tess_quad_cov(verts, {b1.li, cy1}, {b1.ri, cy1}, {bo.ri, y_out}, {bo.li, y_out}, b1.lc, b1.rc, 0, 0)
			if is_first {
				tess_quad_cov(verts, {b1.li, cy1}, {b1.lo, cy1}, {bo.lo, y_out}, {b1.li, y_out}, b1.lc, 0, 0, 0)
			}
			if is_last {
				tess_quad_cov(verts, {b1.ri, cy1}, {b1.ri, y_out}, {bo.ro, y_out}, {b1.ro, cy1}, b1.rc, 0, 0, 0)
			}
		}
	}
}

// tess_fill triangulates a closed polygon (target-space points) with
// scanline trapezoidation and an optional 1 px analytic AA fringe.
// `sc` may be nil (allocates a temporary scratch and frees it); calls
// with a retained scratch do not allocate in steady state.
tess_fill :: proc(verts: ^[dynamic]Path_Vert, pts: []r.Vec2_Like, rule: r.Path_Fill_Rule,
	aliased: bool, sc: ^Tess_Scratch = nil) {
	if len(pts) < 3 { return }
	local_sc: Tess_Scratch
	sf := sc
	if sf == nil { sf = &local_sc }
	defer if sc == nil { tess_scratch_destroy(sf) }
	if sc == nil { tess_scratch_init(sf, context.allocator) }
	n := len(pts)
	clear(&sf.ys)
	for p in pts { append(&sf.ys, p.y) }

	// Non-horizontal edges sorted by ymin; an active-edge sweep collects
	// proper edge intersections without the all-pairs loop.
	clear(&sf.edges)
	for i in 0..<n {
		a := pts[i]
		b := pts[(i + 1) % n]
		if a.y == b.y { continue }
		append(&sf.edges, Fill_Edge{
			ax = a.x, ay = a.y, bx = b.x, by = b.y,
			ymin = min(a.y, b.y), ymax = max(a.y, b.y),
			xmin = min(a.x, b.x), xmax = max(a.x, b.x),
			dxdy = (b.x - a.x) / (b.y - a.y),
			wind = b.y > a.y ? 1 : -1,
			idx = i32(i),
		})
	}
	slice.sort_by(sf.edges[:], proc(a, b: Fill_Edge) -> bool { return a.ymin < b.ymin })
	clear(&sf.active)
	for ei in 0..<len(sf.edges) {
		e := sf.edges[ei]
		w := 0
		for ai in 0..<len(sf.active) {
			ae := sf.active[ai]
			if sf.edges[ae].ymax <= e.ymin { continue }
			sf.active[w] = ae
			w += 1
		}
		resize(&sf.active, w)
		for ai in 0..<len(sf.active) {
			o := sf.edges[sf.active[ai]]
			if o.xmax < e.xmin || e.xmax < o.xmin { continue }
			d := e.idx - o.idx
			if d < 0 { d = -d }
			if d <= 1 || int(d) >= n - 1 { continue }
			den := (e.bx - e.ax) * (o.by - o.ay) - (e.by - e.ay) * (o.bx - o.ax)
			if den == 0 { continue }
			t := ((o.ax - e.ax) * (o.by - o.ay) - (o.ay - e.ay) * (o.bx - o.ax)) / den
			u := ((o.ax - e.ax) * (e.by - e.ay) - (o.ay - e.ay) * (e.bx - e.ax)) / den
			if t > 0 && t < 1 && u > 0 && u < 1 {
				append(&sf.ys, e.ay + t * (e.by - e.ay))
			}
		}
		append(&sf.active, ei)
	}
	slice.sort(sf.ys[:])
	clear(&sf.uy)
	for y in sf.ys {
		if len(sf.uy) > 0 && tess_abs(y - sf.uy[len(sf.uy)-1]) < 1e-5 { continue }
		append(&sf.uy, y)
	}
	clear(&sf.hedges)
	for i in 0..<n {
		a := pts[i]
		b := pts[(i + 1) % n]
		if tess_abs(b.y - a.y) > 1e-5 || tess_abs(b.x - a.x) <= 1e-5 { continue }
		below := 0
		above := 0
		for t in ([?]f32{0.2, 0.4, 0.6, 0.8}) {
			sx := a.x + (b.x - a.x) * t
			if tess_inside(sx, a.y + 1e-3, pts, rule) { below += 1 }
			if tess_inside(sx, a.y - 1e-3, pts, rule) { above += 1 }
		}
		if below == above { continue }
		append(&sf.hedges, Fill_Horiz{
			y = a.y,
			xmin = min(a.x, b.x),
			xmax = max(a.x, b.x),
			interior_down = below > above,
		})
	}

	for k in 0..<len(sf.uy) - 1 {
		y0 := sf.uy[k]
		y1 := sf.uy[k + 1]
		if y1 - y0 <= 1e-5 { continue }
		ym := (y0 + y1) * 0.5
		clear(&sf.crossings)
		for e in sf.edges {
			if !(ym > e.ymin && ym < e.ymax) { continue }
			append(&sf.crossings, Fill_Cross{
				x0 = e.ax + e.dxdy * (y0 - e.ay),
				x1 = e.ax + e.dxdy * (y1 - e.ay),
				xm = e.ax + e.dxdy * (ym - e.ay),
				slope = e.dxdy,
				wind = e.wind,
			})
		}
		nc := len(sf.crossings)
		if nc < 2 { continue }
		// insertion sort by xm (active sets are small)
		for ci in 1..<nc {
			j := ci
			for j > 0 && sf.crossings[j].xm < sf.crossings[j-1].xm {
				sf.crossings[j], sf.crossings[j-1] = sf.crossings[j-1], sf.crossings[j]
				j -= 1
			}
		}
		if rule == .Even_Odd {
			ci := 0
			for ci + 1 < nc {
				l := sf.crossings[ci]
				r := sf.crossings[ci + 1]
				if !aliased {
					fill_emit_span(verts, sf.hedges[:], &sf.cuts, l.x0, r.x0, l.x1, r.x1, l.slope, r.slope, y0, y1)
				} else {
					tess_emit_tri(verts, {l.x0, y0}, {r.x0, y0}, {r.x1, y1}, 1, 1, 1)
					tess_emit_tri(verts, {l.x0, y0}, {r.x1, y1}, {l.x1, y1}, 1, 1, 1)
				}
				ci += 2
			}
		} else {
			winding: i32 = 0
			have_start := false
			start: Fill_Cross
			for ci in 0..<nc {
				c := sf.crossings[ci]
				before := winding
				winding += c.wind
				if before == 0 && winding != 0 {
					start = c
					have_start = true
				} else if before != 0 && winding == 0 && have_start {
					if !aliased {
						fill_emit_span(verts, sf.hedges[:], &sf.cuts, start.x0, c.x0, start.x1, c.x1, start.slope, c.slope, y0, y1)
					} else {
						tess_emit_tri(verts, {start.x0, y0}, {c.x0, y0}, {c.x1, y1}, 1, 1, 1)
						tess_emit_tri(verts, {start.x0, y0}, {c.x1, y1}, {start.x1, y1}, 1, 1, 1)
					}
					have_start = false
				}
			}
		}
	}
}

@(private = "file")
tess_add :: proc(p: r.Vec2_Like, d: r.Vec2_Like, s: f32) -> [2]f32 {
	return {p.x + d.x * s, p.y + d.y * s}
}

@(private = "file")
tess_arc_max_angle :: proc(radius: f32) -> f32 {
	r := max(radius, 0.25)
	ratio := 1.0 - 0.25 / r
	if ratio < -1 { ratio = -1 }
	if ratio > 1 { ratio = 1 }
	a := 2.0 * math.acos(ratio)
	if a < 0.05 { a = 0.05 }
	return a
}

@(private = "file")
stroke_offset_intersection :: proc(p, n1, n2: r.Vec2_Like, side, R: f32) -> (r.Vec2_Like, f32, bool) {
	n1s := r.Vec2_Like{n1.x * side, n1.y * side}
	n2s := r.Vec2_Like{n2.x * side, n2.y * side}
	bx := n1s.x + n2s.x
	by := n1s.y + n2s.y
	bl := math.sqrt(bx * bx + by * by)
	if bl < 1e-6 { return {}, 0, false }
	bx /= bl
	by /= bl
	cos_half := bx * n1s.x + by * n1s.y
	if cos_half <= 1e-4 { return {}, cos_half, false }
	d := R / cos_half
	return r.Vec2_Like{p.x + bx * d, p.y + by * d}, cos_half, true
}

// stroke_vertex_offset returns the offset boundary point at vertex `v` for
// segment `seg` on `side` (+1/-1) at radius R. Inner sides share the offset
// intersection so adjacent segments never overlap; outer sides either share
// the miter point or keep their own perpendicular endpoint for bevel/round
// join wedges (which are filled once by stroke_emit_join).
@(private = "file")
stroke_vertex_offset :: proc(pts: []r.Vec2_Like, tan, nrm: []r.Vec2_Like, valid: []bool,
	v, seg: int, side, R, outer_hint: f32, join: r.Join_Style, closed: bool) -> [2]f32 {
	nseg := len(tan)
	p := pts[v]
	endpoint_pt :: proc(p: r.Vec2_Like, n: r.Vec2_Like, side, R: f32) -> [2]f32 {
		return {p.x + side * n.x * R, p.y + side * n.y * R}
	}
	prev, cur := -1, -1
	if closed {
		prev = (v - 1 + nseg) % nseg
		cur = v % nseg
	} else if v > 0 && v < nseg {
		prev = v - 1
		cur = v
	} else {
		if seg < 0 || seg >= nseg { return {p.x, p.y} }
		return endpoint_pt(p, nrm[seg], side, R)
	}
	if prev < 0 || prev >= nseg || cur < 0 || cur >= nseg || !valid[prev] || !valid[cur] {
		if seg < 0 || seg >= nseg { return {p.x, p.y} }
		return endpoint_pt(p, nrm[seg], side, R)
	}
	t1, t2 := tan[prev], tan[cur]
	n1, n2 := nrm[prev], nrm[cur]
	cross := t1.x * t2.y - t1.y * t2.x
	dot := t1.x * t2.x + t1.y * t2.y
	if tess_abs(cross) < 1e-6 {
		if seg < 0 || seg >= nseg { return {p.x, p.y} }
		return endpoint_pt(p, nrm[seg], side, R)
	}
	outer_side := cross > 0 ? f32(-1) : f32(1)
	tiny := dot > 0 && outer_hint * tess_abs(cross) < 0.25
	if side == outer_side && !tiny && (join == .Bevel || join == .Round) {
		if seg < 0 || seg >= nseg { return {p.x, p.y} }
		return endpoint_pt(p, nrm[seg], side, R)
	}
	ip, cos_half, ok := stroke_offset_intersection(p, n1, n2, side, R)
	if ok {
		if side == outer_side && join == .Miter && !tiny && cos_half < 0.25 {
			if seg < 0 || seg >= nseg { return {p.x, p.y} }
			return endpoint_pt(p, nrm[seg], side, R)
		}
		return {ip.x, ip.y}
	}
	if seg < 0 || seg >= nseg { return {p.x, p.y} }
	return endpoint_pt(p, nrm[seg], side, R)
}

@(private = "file")
stroke_emit_join :: proc(verts: ^[dynamic]Path_Vert,
	p, t1, t2, n1, n2: r.Vec2_Like, join: r.Join_Style, core, outer: f32, aliased: bool, outer_hint: f32) {
	cross := t1.x * t2.y - t1.y * t2.x
	dot := t1.x * t2.x + t1.y * t2.y
	if tess_abs(cross) < 1e-6 { return }
	if dot > 0 && outer_hint * tess_abs(cross) < 0.25 { return }
	outer_side := cross > 0 ? f32(-1) : f32(1)
	n1s := r.Vec2_Like{n1.x * outer_side, n1.y * outer_side}
	n2s := r.Vec2_Like{n2.x * outer_side, n2.y * outer_side}
	eff := join
	if join == .Miter {
		_, cos_half, ok := stroke_offset_intersection(p, n1, n2, outer_side, outer)
		if ok && cos_half >= 0.25 { return } // shared miter vertices close the join
		eff = .Bevel // miter limit fallback
	}
	inner_side := -outer_side
	ip_core := r.Vec2_Like{p.x, p.y}
	if core > 0 {
		if ip, _, ok := stroke_offset_intersection(p, n1, n2, inner_side, core); ok {
			ip_core = ip
		}
	}
	if eff == .Bevel {
		o1_c := tess_add(p, n1s, core)
		o2_c := tess_add(p, n2s, core)
		o1_o := tess_add(p, n1s, outer)
		o2_o := tess_add(p, n2s, outer)
		if aliased {
			if core > 1e-4 {
				tess_emit_tri(verts, {ip_core.x, ip_core.y}, o1_c, o2_c, 1, 1, 1)
			}
			return
		}
		if core > 1e-4 {
			tess_emit_tri(verts, {ip_core.x, ip_core.y}, o1_c, o2_c, 1, 1, 1)
		}
		// fringe band between the core bevel edge and the outer bevel edge
		tess_quad_cov(verts, o1_c, o2_c, o2_o, o1_o, 1, 1, 0, 0)
		return
	}
	// round join: fan around the outer corner; core polygon fan from the
	// shared inner intersection, fringe band between the core and outer arcs
	a1 := math.atan2(n1s.y, n1s.x)
	a2 := math.atan2(n2s.y, n2s.x)
	diff := a2 - a1
	PI :: f32(3.14159265358979)
	for diff > PI { diff -= 2 * PI }
	for diff < -PI { diff += 2 * PI }
	max_a := tess_arc_max_angle(max(core, outer))
	steps := max(int(math.ceil(tess_abs(diff) / max_a)), 1)
	if steps > 64 { steps = 64 }
	for k in 0..<steps {
		b0 := a1 + diff * f32(k) / f32(steps)
		b1 := a1 + diff * f32(k + 1) / f32(steps)
		d0 := r.Vec2_Like{math.cos(b0), math.sin(b0)}
		d1 := r.Vec2_Like{math.cos(b1), math.sin(b1)}
		if aliased {
			if core > 1e-4 {
				tess_emit_tri(verts, {ip_core.x, ip_core.y},
					tess_add(p, d0, core), tess_add(p, d1, core), 1, 1, 1)
			}
		} else {
			c0 := tess_add(p, d0, core)
			c1 := tess_add(p, d1, core)
			if core > 1e-4 {
				tess_emit_tri(verts, {ip_core.x, ip_core.y}, c0, c1, 1, 1, 1)
			}
			o0 := tess_add(p, d0, outer)
			o1 := tess_add(p, d1, outer)
			tess_quad_cov(verts, c0, c1, o1, o0, 1, 1, 0, 0)
		}
	}
}

@(private = "file")
tess_emit_cap :: proc(verts: ^[dynamic]Path_Vert,
	p: r.Vec2_Like, t, n: r.Vec2_Like, start: bool, cap: r.Cap_Style, core, outer: f32, aliased: bool) {
	outv := start ? r.Vec2_Like{-t.x, -t.y} : t
	if cap == .Round {
		a0, sweep: f32
		if start {
			a0 = math.atan2(-n.y, -n.x)
			sweep = -3.14159265358979
		} else {
			a0 = math.atan2(n.y, n.x)
			sweep = -3.14159265358979
		}
		max_a := tess_arc_max_angle(outer)
		steps := max(int(math.ceil(tess_abs(sweep) / max_a)), 2)
		if steps > 64 { steps = 64 }
		pv := [2]f32{p.x, p.y}
		for k in 0..<steps {
			b0 := a0 + sweep * f32(k) / f32(steps)
			b1 := a0 + sweep * f32(k + 1) / f32(steps)
			d0 := r.Vec2_Like{math.cos(b0), math.sin(b0)}
			d1 := r.Vec2_Like{math.cos(b1), math.sin(b1)}
			if aliased {
				tess_emit_tri(verts, pv, tess_add(p, d0, outer), tess_add(p, d1, outer), 1, 1, 1)
			} else {
				if core > 1e-4 {
					tess_emit_tri(verts, pv, tess_add(p, d0, core), tess_add(p, d1, core), 1, 1, 1)
				}
				tess_quad_cov(verts,
					tess_add(p, d0, core), tess_add(p, d1, core),
					tess_add(p, d1, outer), tess_add(p, d0, outer), 1, 1, 0, 0)
			}
		}
		return
	}
	if aliased { return } // butt / extended square: straight end, no fringe
	// butt cap AA fringe along the end line
	if core > 1e-4 {
		a := tess_add(p, n, -core)
		b := tess_add(p, n, core)
		a2 := [2]f32{a[0] + outv.x, a[1] + outv.y}
		b2 := [2]f32{b[0] + outv.x, b[1] + outv.y}
		tess_quad_cov(verts, a, b, b2, a2, 1, 1, 0, 0)
	} else {
		l := tess_add(p, outv, 1.0)
		l = tess_add(r.Vec2_Like{l[0], l[1]}, n, -outer)
		rr := tess_add(p, outv, 1.0)
		rr = tess_add(r.Vec2_Like{rr[0], rr[1]}, n, outer)
		tess_emit_tri(verts, {p.x, p.y}, l, rr, 1, 0, 0)
	}
	// side-corner fringes continue the perpendicular fade past the inset
	// endpoint (bilinear: cov 1 on the core edge at p -> 0 at outer/out)
	for side in 0..<2 {
		sign: f32 = side == 0 ? 1 : -1
		ac := tess_add(p, n, core * sign)
		ao := tess_add(p, n, outer * sign)
		ao2 := [2]f32{ao[0] + outv.x, ao[1] + outv.y}
		ac2 := [2]f32{ac[0] + outv.x, ac[1] + outv.y}
		tess_quad_cov(verts, ac, ao, ao2, ac2, 1, 0, 0, 0)
	}
}

// tess_stroke expands a polyline into core/fringe strips with shared
// per-vertex join offsets (inner sides trim to the offset intersection; outer
// join gaps are filled once) so translucent strokes never double-blend at
// segment/join seams. Points are target-space px; closed loops have no caps.
// `sc` may be nil (allocates a temporary scratch and frees it); calls with a
// retained scratch do not allocate in steady state.
tess_stroke :: proc(verts: ^[dynamic]Path_Vert, pts: []r.Vec2_Like, closed: bool, width: f32,
	cap: r.Cap_Style, join: r.Join_Style, aliased: bool, sc: ^Tess_Scratch = nil) {
	if width <= 0 || len(pts) < 2 { return }
	local_sc: Tess_Scratch
	sf := sc
	if sf == nil { sf = &local_sc }
	defer if sc == nil { tess_scratch_destroy(sf) }
	if sc == nil { tess_scratch_init(sf, context.allocator) }
	clear(&sf.clean)
	for p in pts {
		if len(sf.clean) > 0 && sf.clean[len(sf.clean)-1] == p { continue }
		append(&sf.clean, p)
	}
	if closed && len(sf.clean) > 1 && sf.clean[len(sf.clean)-1] == sf.clean[0] {
		resize(&sf.clean, len(sf.clean) - 1)
	}
	if len(sf.clean) < 2 { return }

	hw := width * 0.5
	if !aliased && width < 1.0 {
		hw = 0.5
	}
	core: f32 = aliased ? hw : max(hw - 0.5, 0)
	outer: f32 = aliased ? hw : hw + 0.5

	// square caps: extend the endpoint geometry by hw and treat as butt
	cap_eff := cap
	if !closed && cap_eff == .Square {
		t0, ok0 := tess_norm(sf.clean[1].x - sf.clean[0].x, sf.clean[1].y - sf.clean[0].y)
		tl, okl := tess_norm(sf.clean[len(sf.clean)-1].x - sf.clean[len(sf.clean)-2].x, sf.clean[len(sf.clean)-1].y - sf.clean[len(sf.clean)-2].y)
		if ok0 {
			sf.clean[0].x -= t0.x * hw
			sf.clean[0].y -= t0.y * hw
		}
		if okl {
			sf.clean[len(sf.clean)-1].x += tl.x * hw
			sf.clean[len(sf.clean)-1].y += tl.y * hw
		}
		cap_eff = .Butt
	}

	// analytic straight caps: inset the endpoints 0.5 px so the 1 px
	// cap fringe (1 -> 0) is centered on the geometric cap boundary
	if !aliased && !closed && cap_eff != .Round {
		t0, ok0 := tess_norm(sf.clean[1].x - sf.clean[0].x, sf.clean[1].y - sf.clean[0].y)
		tl, okl := tess_norm(sf.clean[len(sf.clean)-1].x - sf.clean[len(sf.clean)-2].x, sf.clean[len(sf.clean)-1].y - sf.clean[len(sf.clean)-2].y)
		if ok0 {
			sf.clean[0].x += t0.x * 0.5
			sf.clean[0].y += t0.y * 0.5
		}
		if okl {
			sf.clean[len(sf.clean)-1].x -= tl.x * 0.5
			sf.clean[len(sf.clean)-1].y -= tl.y * 0.5
		}
	}

	n := len(sf.clean)
	nseg := closed ? n : n - 1
	resize(&sf.tan, nseg)
	resize(&sf.nrm, nseg)
	resize(&sf.valid, nseg)
	for i in 0..<nseg {
		a := sf.clean[i]
		b := sf.clean[(i + 1) % n]
		t, ok := tess_norm(b.x - a.x, b.y - a.y)
		sf.valid[i] = ok
		if !ok { continue }
		sf.tan[i] = t
		sf.nrm[i] = r.Vec2_Like{-t.y, t.x}
	}

	for i in 0..<nseg {
		if !sf.valid[i] { continue }
		a := sf.clean[i]
		b := sf.clean[(i + 1) % n]
		va := i
		vb := (i + 1) % n
		if !closed && i == nseg - 1 { vb = n - 1 }
		// shared per-vertex offsets at both radii on both sides
		al_c := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], va, i, 1, core, outer, join, closed)
		ar_c := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], va, i, -1, core, outer, join, closed)
		bl_c := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], vb, i, 1, core, outer, join, closed)
		br_c := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], vb, i, -1, core, outer, join, closed)
		if aliased {
			if core > 1e-4 {
				tess_quad_cov(verts, al_c, ar_c, br_c, bl_c, 1, 1, 1, 1)
			}
		} else {
			if core > 1e-4 {
				tess_quad_cov(verts, al_c, ar_c, br_c, bl_c, 1, 1, 1, 1)
			}
			al_o := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], va, i, 1, outer, outer, join, closed)
			ar_o := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], va, i, -1, outer, outer, join, closed)
			bl_o := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], vb, i, 1, outer, outer, join, closed)
			br_o := stroke_vertex_offset(sf.clean[:], sf.tan[:], sf.nrm[:], sf.valid[:], vb, i, -1, outer, outer, join, closed)
			// +n side fringe band and -n side fringe band (core -> outer fade)
			tess_quad_cov(verts, al_c, bl_c, bl_o, al_o, 1, 1, 0, 0)
			tess_quad_cov(verts, ar_o, br_o, br_c, ar_c, 0, 0, 1, 1)
		}
		_ = a
		_ = b
	}
	if closed {
		for i in 0..<nseg {
			prev := (i - 1 + nseg) % nseg
			if !sf.valid[prev] || !sf.valid[i] { continue }
			stroke_emit_join(verts, sf.clean[i], sf.tan[prev], sf.tan[i], sf.nrm[prev], sf.nrm[i],
				join, core, outer, aliased, outer)
		}
	} else {
		for i in 1..<n - 1 {
			if !sf.valid[i-1] || !sf.valid[i] { continue }
			stroke_emit_join(verts, sf.clean[i], sf.tan[i-1], sf.tan[i], sf.nrm[i-1], sf.nrm[i],
				join, core, outer, aliased, outer)
		}
		if sf.valid[0] {
			tess_emit_cap(verts, sf.clean[0], sf.tan[0], sf.nrm[0], true, cap_eff, core, outer, aliased)
		}
		if sf.valid[nseg-1] {
			tess_emit_cap(verts, sf.clean[n-1], sf.tan[nseg-1], sf.nrm[nseg-1], false, cap_eff, core, outer, aliased)
		}
	}
}
